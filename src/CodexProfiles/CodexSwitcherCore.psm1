Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:CodexSwitcherMutexName = 'Local\CodexProfiles.AccountSwitcher'

function Get-CodexSwitcherMutexName {
    return $script:CodexSwitcherMutexName
}

function Enter-CodexSwitcherMutex {
    $mutex = New-Object Threading.Mutex($false, $script:CodexSwitcherMutexName)
    if (-not $mutex.WaitOne(0)) {
        $mutex.Dispose()
        throw 'Outro alternador ou perfil legado está usando o estado compartilhado. Aguarde e tente de novo.'
    }
    return $mutex
}

function New-CodexSwitcherMutex {
    [CmdletBinding()]
    param([ValidateRange(0,60000)][int]$WaitMilliseconds = 0)
    $mutex = New-Object Threading.Mutex($false, $script:CodexSwitcherMutexName)
    $acquired = $false
    try {
        $acquired = $mutex.WaitOne($WaitMilliseconds)
        if (-not $acquired) { throw 'Outra operação do alternador ou do modo legado está ativa. Aguarde e tente novamente.' }
        return $mutex
    }
    catch {
        $mutex.Dispose()
        throw
    }
}

function Set-CodexSecretAcl {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) { throw "Não encontrei o arquivo ou diretório a proteger: $Path" }
    $item = Get-Item -LiteralPath $Path -Force
    $userSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $systemSid = 'S-1-5-18'
    $adminsSid = 'S-1-5-32-544'
    $icacls = Join-Path $env:SystemRoot 'System32\icacls.exe'
    if (-not (Test-Path -LiteralPath $icacls -PathType Leaf)) { throw 'O utilitário icacls do Windows não está disponível; não foi possível proteger os dados locais.' }

    # icacls alters only the DACL. Set-Acl can attempt to write an inherited
    # SACL too, which requires SeSecurityPrivilege and fails for ordinary users.
    if ($item.PSIsContainer) {
        & $icacls $Path '/inheritance:r' '/grant:r' "*${userSid}:(OI)(CI)F" "*${systemSid}:(OI)(CI)F" "*${adminsSid}:(OI)(CI)F" | Out-Null
    }
    else {
        & $icacls $Path '/inheritance:r' '/grant:r' "*${userSid}:F" "*${systemSid}:F" "*${adminsSid}:F" | Out-Null
    }
    if ($LASTEXITCODE -ne 0) { throw "O Windows não conseguiu restringir as permissões do arquivo ou diretório. Código icacls: $LASTEXITCODE" }
}

function Write-CodexAtomicJson {
    param(
        [Parameter(Mandatory = $true)]$Value,
        [Parameter(Mandatory = $true)][string]$Path
    )

    $parent = Split-Path -Parent $Path
    New-Item -ItemType Directory -Path $parent -Force | Out-Null
    $temporaryPath = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    $backupPath = "$Path.$([guid]::NewGuid().ToString('N')).bak"
    try {
        $json = ConvertTo-Json -InputObject $Value -Depth 20
        [IO.File]::WriteAllText($temporaryPath, $json, (New-Object System.Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            [IO.File]::Replace($temporaryPath, $Path, $backupPath)
            if (Test-Path -LiteralPath $backupPath -PathType Leaf) { [IO.File]::Delete($backupPath) }
        }
        else {
            [IO.File]::Move($temporaryPath, $Path)
        }
    }
    finally {
        if (Test-Path -LiteralPath $temporaryPath -PathType Leaf) { [IO.File]::Delete($temporaryPath) }
        if (Test-Path -LiteralPath $backupPath -PathType Leaf) { [IO.File]::Delete($backupPath) }
    }
}

function Get-CodexSwitcherState {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$StoreRoot)

    $path = Join-Path $StoreRoot 'switcher-state.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return [pscustomobject]@{ version = 1; preparedProfile = $null; appLaunchedProfile = $null; confirmedProfile = $null; launchedAt = $null; confirmedAt = $null }
    }
    try {
        $state = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw 'O estado do alternador está inválido. A autenticação não foi alterada; preserve o arquivo switcher-state.json para diagnóstico.'
    }
    if ($state.version -ne 1) { throw 'A versão do estado do alternador não é compatível; preserve switcher-state.json e não altere a autenticação manualmente.' }
    foreach ($property in @('preparedProfile','appLaunchedProfile','confirmedProfile','launchedAt','confirmedAt')) {
        if (-not ($state.PSObject.Properties.Name -contains $property)) { Add-Member -InputObject $state -MemberType NoteProperty -Name $property -Value $null }
    }
    return $state
}

function Set-CodexSwitcherStateInternal {
    param(
        [Parameter(Mandatory = $true)][string]$StoreRoot,
        [Parameter(Mandatory = $true)]$State
    )
    New-Item -ItemType Directory -Path $StoreRoot -Force | Out-Null
    Set-CodexSecretAcl -Path $StoreRoot
    $path = Join-Path $StoreRoot 'switcher-state.json'
    Write-CodexAtomicJson -Value $State -Path $path
    Set-CodexSecretAcl -Path $path
}

function Set-CodexAppLaunched {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$StoreRoot,
        [Parameter(Mandatory = $true)][string]$ProfileKey,
        [switch]$Reset
    )
    $state = Get-CodexSwitcherState -StoreRoot $StoreRoot
    if (-not $Reset) {
        if ($state.preparedProfile -ne $ProfileKey) { throw 'O app só pode ser associado à conta preparada nesta troca.' }
        $state.appLaunchedProfile = $ProfileKey
        $state.launchedAt = [DateTime]::UtcNow.ToString('o')
        $state.confirmedProfile = $null
        $state.confirmedAt = $null
    }
    else {
        $state.appLaunchedProfile = $null
        $state.launchedAt = $null
        $state.confirmedProfile = $null
        $state.confirmedAt = $null
    }
    Set-CodexSwitcherStateInternal -StoreRoot $StoreRoot -State $state
}

function Set-CodexIdentityConfirmed {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$StoreRoot,
        [Parameter(Mandatory = $true)][string]$ProfileKey,
        [Parameter(Mandatory = $true)][switch]$Confirmed
    )
    $state = Get-CodexSwitcherState -StoreRoot $StoreRoot
    if ($Confirmed) {
        if ($state.appLaunchedProfile -ne $ProfileKey) { throw 'Confirme a identidade somente depois que o ChatGPT tiver iniciado para essa conta.' }
        $state.confirmedProfile = $ProfileKey
        $state.confirmedAt = [DateTime]::UtcNow.ToString('o')
    }
    else {
        $state.confirmedProfile = $null
        $state.confirmedAt = $null
    }
    Set-CodexSwitcherStateInternal -StoreRoot $StoreRoot -State $state
}

function Set-CodexManualIdentityConfirmed {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$StoreRoot,
        [Parameter(Mandatory = $true)][string]$ProfileKey,
        [Parameter(Mandatory = $true)][switch]$Confirmed
    )
    if (-not $Confirmed) { throw 'A confirmação manual precisa ser explícita.' }
    if ($ProfileKey -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$') { throw 'A chave da conta não é válida.' }
    if (-not (Test-Path -LiteralPath (Join-Path (Join-Path $StoreRoot $ProfileKey) 'auth.json') -PathType Leaf)) { throw 'Salve a autenticação da conta antes de confirmar a identidade.' }
    $state = Get-CodexSwitcherState -StoreRoot $StoreRoot
    $state.preparedProfile = $ProfileKey
    $state.appLaunchedProfile = $null
    $state.launchedAt = $null
    $state.confirmedProfile = $ProfileKey
    $state.confirmedAt = [DateTime]::UtcNow.ToString('o')
    Set-CodexSwitcherStateInternal -StoreRoot $StoreRoot -State $state
}

function Get-CodexAccountState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$StoreRoot,
        [Parameter(Mandatory = $true)][string]$ProfilesRoot,
        [Parameter(Mandatory = $true)][string]$ProfileKey
    )
    $authPath = Join-Path (Join-Path $ProfilesRoot $ProfileKey) 'auth.json'
    $state = Get-CodexSwitcherState -StoreRoot $StoreRoot
    [pscustomobject]@{
        hasCredential = Test-Path -LiteralPath $authPath -PathType Leaf
        authPrepared = $state.preparedProfile -eq $ProfileKey
        appLaunched = $state.appLaunchedProfile -eq $ProfileKey
        identityConfirmed = ($state.confirmedProfile -eq $ProfileKey)
        confirmedAt = if ($state.confirmedProfile -eq $ProfileKey) { $state.confirmedAt } else { $null }
    }
}

function Get-CodexFileSha256 {
    param([Parameter(Mandatory = $true)][string]$Path)
    $stream = [IO.File]::OpenRead($Path)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '') }
    finally { $sha.Dispose(); $stream.Dispose() }
}

function Write-CodexAuthJournal {
    param([string]$StoreRoot, $Journal)
    $journalPath = Join-Path (Join-Path $StoreRoot 'auth-swap') 'transaction.json'
    Write-CodexAtomicJson -Value $Journal -Path $journalPath
    Set-CodexSecretAcl -Path $journalPath
}

function Restore-CodexAuthenticationTransaction {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$StoreRoot)

    $journalPath = Join-Path (Join-Path $StoreRoot 'auth-swap') 'transaction.json'
    if (-not (Test-Path -LiteralPath $journalPath -PathType Leaf)) { return $false }
    $journal = [IO.File]::ReadAllText($journalPath, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
    foreach ($required in @('version','destinationPath','sideBackupPath','temporaryPath','hadDestination','phase','previousState')) {
        if (-not ($journal.PSObject.Properties.Name -contains $required)) { throw 'O diário de recuperação não está completo. Preserve-o e não altere a autenticação manualmente.' }
    }
    if ($journal.version -ne 1) { throw 'A versão do diário de recuperação não é compatível.' }

    $destination = [IO.Path]::GetFullPath([string]$journal.destinationPath)
    $sideBackup = [IO.Path]::GetFullPath([string]$journal.sideBackupPath)
    $temporary = [IO.Path]::GetFullPath([string]$journal.temporaryPath)
    $persistentBackup = $null
    if ($journal.PSObject.Properties.Name -contains 'persistentBackupPath' -and $journal.persistentBackupPath) {
        $persistentBackup = [IO.Path]::GetFullPath([string]$journal.persistentBackupPath)
        $backupRoot = [IO.Path]::GetFullPath((Join-Path (Join-Path $StoreRoot 'auth-swap') 'backups')).TrimEnd('\') + '\'
        if (-not $persistentBackup.StartsWith($backupRoot, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'O caminho do backup persistente saiu da pasta de recuperação. O diário foi preservado.'
        }
    }

    if ($journal.phase -eq 'committed') {
        if (($journal.PSObject.Properties.Name -contains 'committedState') -and $journal.committedState) {
            Set-CodexSwitcherStateInternal -StoreRoot $StoreRoot -State $journal.committedState
        }
    }
    else {
        if ([bool]$journal.hadDestination) {
            $hashProperty = $journal.PSObject.Properties['originalDestinationSha256']
            $expectedHash = if ($hashProperty) { [string]$hashProperty.Value } else { '' }
            if ($expectedHash -and $expectedHash -notmatch '^[A-Fa-f0-9]{64}$') {
                throw 'O hash original no diário não é válido. Preserve o diário e os backups.'
            }
            if (-not $expectedHash) {
                # Older journals did not record a hash. Prefer the verified
                # persistent snapshot; a staging journal has not replaced auth.
                if ($journal.phase -eq 'staging' -and (Test-Path -LiteralPath $destination -PathType Leaf)) {
                    $expectedHash = Get-CodexFileSha256 -Path $destination
                }
                elseif ($persistentBackup -and (Test-Path -LiteralPath $persistentBackup -PathType Leaf)) {
                    $expectedHash = Get-CodexFileSha256 -Path $persistentBackup
                }
                elseif (Test-Path -LiteralPath $sideBackup -PathType Leaf) {
                    $expectedHash = Get-CodexFileSha256 -Path $sideBackup
                }
                else {
                    throw 'Não há cópia verificável da autenticação anterior. O diário e o destino foram preservados para recuperação manual.'
                }
            }

            $restoreSource = $null
            foreach ($candidate in @($sideBackup, $persistentBackup, $destination)) {
                if (-not $candidate -or -not (Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
                try {
                    if ((Get-CodexFileSha256 -Path $candidate) -eq $expectedHash) { $restoreSource = $candidate; break }
                }
                catch { }
            }
            if (-not $restoreSource) {
                throw 'Nenhuma cópia da autenticação corresponde ao hash original. O diário, destino e backups foram preservados.'
            }

            if (-not [string]::Equals($restoreSource, $destination, [StringComparison]::OrdinalIgnoreCase)) {
                $restoreTemp = "$destination.restore-$([guid]::NewGuid().ToString('N')).tmp"
                $discardPath = "$destination.discard-$([guid]::NewGuid().ToString('N')).tmp"
                [IO.File]::Copy($restoreSource, $restoreTemp, $false)
                if ((Get-CodexFileSha256 -Path $restoreTemp) -ne $expectedHash) { throw 'A cópia temporária de recuperação não passou na verificação; os backups foram preservados.' }
                Set-CodexSecretAcl -Path $restoreTemp
                if (Test-Path -LiteralPath $destination -PathType Leaf) {
                    [IO.File]::Replace($restoreTemp, $destination, $discardPath)
                }
                else { [IO.File]::Move($restoreTemp, $destination) }
                Set-CodexSecretAcl -Path $destination
                if ((Get-CodexFileSha256 -Path $destination) -ne $expectedHash) { throw 'A autenticação restaurada não passou na verificação; o diário e os backups foram preservados.' }
                if (Test-Path -LiteralPath $discardPath -PathType Leaf) { [IO.File]::Delete($discardPath) }
            }
            else {
                Set-CodexSecretAcl -Path $destination
            }
        }
        elseif ($journal.phase -eq 'replacing' -and (Test-Path -LiteralPath $destination -PathType Leaf) -and -not (Test-Path -LiteralPath $temporary -PathType Leaf)) {
            [IO.File]::Delete($destination)
        }
        elseif ($journal.phase -eq 'staging' -and (Test-Path -LiteralPath $destination -PathType Leaf)) {
            throw 'O destino mudou durante a preparação sem existir antes da troca. O diário foi preservado.'
        }
        Set-CodexSwitcherStateInternal -StoreRoot $StoreRoot -State $journal.previousState
    }

    if (Test-Path -LiteralPath $temporary -PathType Leaf) { [IO.File]::Delete($temporary) }
    if (Test-Path -LiteralPath $sideBackup -PathType Leaf) { [IO.File]::Delete($sideBackup) }
    if ($persistentBackup -and (Test-Path -LiteralPath $persistentBackup -PathType Leaf)) {
        if ($journal.phase -eq 'staging' -and [bool]$journal.hadDestination) {
            $hashProperty = $journal.PSObject.Properties['originalDestinationSha256']
            $stagingHash = if ($hashProperty -and $hashProperty.Value) { [string]$hashProperty.Value } elseif (Test-Path -LiteralPath $destination -PathType Leaf) { Get-CodexFileSha256 -Path $destination } else { $null }
            if ($stagingHash -and (Get-CodexFileSha256 -Path $persistentBackup) -ne $stagingHash) { [IO.File]::Delete($persistentBackup) }
        }
    }
    [IO.File]::Delete($journalPath)
    return $true
}

function Set-CodexAuthentication {
    [CmdletBinding(DefaultParameterSetName = 'Install')]
    param(
        [Parameter(Mandatory = $true, ParameterSetName = 'Install')][string]$SourcePath,
        [Parameter(Mandatory = $true)][string]$DestinationPath,
        [Parameter(Mandatory = $true)][string]$StoreRoot,
        [Parameter(Mandatory = $true)][string]$PreparedProfile,
        [Parameter(Mandatory = $true, ParameterSetName = 'Clear')][switch]$Clear
    )

    if ($PSCmdlet.ParameterSetName -eq 'Install' -and -not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) { throw 'A autenticação de origem não existe.' }
    if ($PSCmdlet.ParameterSetName -eq 'Install') { Set-CodexSecretAcl -Path $SourcePath }
    New-Item -ItemType Directory -Path $StoreRoot -Force | Out-Null
    Set-CodexSecretAcl -Path $StoreRoot
    $authSwapRoot = Join-Path $StoreRoot 'auth-swap'
    $backupRoot = Join-Path $authSwapRoot 'backups'
    New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
    Set-CodexSecretAcl -Path $authSwapRoot
    Set-CodexSecretAcl -Path $backupRoot

    $null = Restore-CodexAuthenticationTransaction -StoreRoot $StoreRoot
    $destinationDirectory = Split-Path -Parent $DestinationPath
    New-Item -ItemType Directory -Path $destinationDirectory -Force | Out-Null
    $hadDestination = Test-Path -LiteralPath $DestinationPath -PathType Leaf
    if ($hadDestination) { Set-CodexSecretAcl -Path $DestinationPath }
    if ($hadDestination -and $PSCmdlet.ParameterSetName -eq 'Install' -and (Get-CodexFileSha256 -Path $SourcePath) -eq (Get-CodexFileSha256 -Path $DestinationPath)) {
        Set-CodexSecretAcl -Path $DestinationPath
        $state = Get-CodexSwitcherState -StoreRoot $StoreRoot
        $state.preparedProfile = $PreparedProfile
        $state.appLaunchedProfile = $null
        $state.confirmedProfile = $null
        $state.launchedAt = $null
        $state.confirmedAt = $null
        Set-CodexSwitcherStateInternal -StoreRoot $StoreRoot -State $state
        return [pscustomobject]@{ PreparedProfile = $PreparedProfile; Changed = $false; BackupCreated = $false }
    }

    $transactionId = [guid]::NewGuid().ToString('N')
    $temporaryPath = "$DestinationPath.codex-switcher-$transactionId.tmp"
    $sideBackupPath = "$DestinationPath.codex-switcher-$transactionId.bak"
    $persistentBackupPath = Join-Path $backupRoot ("auth-$transactionId.json")
    $previousState = Get-CodexSwitcherState -StoreRoot $StoreRoot
    $originalDestinationSha256 = if ($hadDestination) { Get-CodexFileSha256 -Path $DestinationPath } else { $null }
    $journal = [pscustomobject]@{
        version = 1
        destinationPath = [IO.Path]::GetFullPath($DestinationPath)
        sideBackupPath = [IO.Path]::GetFullPath($sideBackupPath)
        temporaryPath = [IO.Path]::GetFullPath($temporaryPath)
        persistentBackupPath = [IO.Path]::GetFullPath($persistentBackupPath)
        originalDestinationSha256 = $originalDestinationSha256
        hadDestination = [bool]$hadDestination
        phase = 'staging'
        previousState = $previousState
        committedState = $null
    }
    try {
        Write-CodexAuthJournal -StoreRoot $StoreRoot -Journal $journal
        if ($hadDestination) {
            [IO.File]::Copy($DestinationPath, $persistentBackupPath, $false)
            if ((Get-CodexFileSha256 -Path $DestinationPath) -ne (Get-CodexFileSha256 -Path $persistentBackupPath)) { throw 'O backup local da autenticação não passou na verificação.' }
            Set-CodexSecretAcl -Path $persistentBackupPath
        }
        if ($PSCmdlet.ParameterSetName -eq 'Install') {
            [IO.File]::Copy($SourcePath, $temporaryPath, $false)
            if ((Get-CodexFileSha256 -Path $SourcePath) -ne (Get-CodexFileSha256 -Path $temporaryPath)) { throw 'A cópia temporária da autenticação não passou na verificação.' }
            Set-CodexSecretAcl -Path $temporaryPath
        }
        $journal.phase = 'replacing'
        Write-CodexAuthJournal -StoreRoot $StoreRoot -Journal $journal

        if ($PSCmdlet.ParameterSetName -eq 'Clear') {
            if ($hadDestination) { [IO.File]::Move($DestinationPath, $sideBackupPath) }
        }
        elseif ($hadDestination) {
            [IO.File]::Replace($temporaryPath, $DestinationPath, $sideBackupPath)
            if (Test-Path -LiteralPath $sideBackupPath -PathType Leaf) { Set-CodexSecretAcl -Path $sideBackupPath }
        }
        else {
            [IO.File]::Move($temporaryPath, $DestinationPath)
        }

        if (Test-Path -LiteralPath $DestinationPath -PathType Leaf) { Set-CodexSecretAcl -Path $DestinationPath }
        $newState = Get-CodexSwitcherState -StoreRoot $StoreRoot
        $newState.preparedProfile = $PreparedProfile
        $newState.appLaunchedProfile = $null
        $newState.confirmedProfile = $null
        $newState.launchedAt = $null
        $newState.confirmedAt = $null
        Set-CodexSwitcherStateInternal -StoreRoot $StoreRoot -State $newState
        $journal.phase = 'committed'
        $journal.committedState = $newState
        Write-CodexAuthJournal -StoreRoot $StoreRoot -Journal $journal
    }
    catch {
        $originalError = $_
        try { $null = Restore-CodexAuthenticationTransaction -StoreRoot $StoreRoot }
        catch { throw "A troca falhou e a recuperação automática precisa de atenção. Preserve auth-swap\transaction.json. Detalhe: $($_.Exception.Message)" }
        throw $originalError
    }

    if (Test-Path -LiteralPath $temporaryPath -PathType Leaf) { [IO.File]::Delete($temporaryPath) }
    if (Test-Path -LiteralPath $sideBackupPath -PathType Leaf) { [IO.File]::Delete($sideBackupPath) }
    $journalPath = Join-Path $authSwapRoot 'transaction.json'
    if (Test-Path -LiteralPath $journalPath -PathType Leaf) { [IO.File]::Delete($journalPath) }
    return [pscustomobject]@{ PreparedProfile = $PreparedProfile; Changed = $true; BackupCreated = $hadDestination }
}

function New-CodexAccountStore {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    if (Test-Path -LiteralPath $Path -PathType Leaf) { return @(Get-CodexAccounts -Path $Path) }
    $accounts = @(
        [pscustomobject]@{ Key = 'trabalho'; Name = 'Trabalho' }
        [pscustomobject]@{ Key = 'pessoal'; Name = 'Pessoal' }
    )
    $root = Split-Path -Parent $Path
    $oldNames = @{ trabalho2 = 'Trabalho 2' }
    foreach ($directory in Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue) {
        $key = $directory.Name.ToLowerInvariant()
        $savedAuth = Join-Path $directory.FullName 'auth.json'
        if ($key -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$' -or $key -in @('auth-swap','shortcut-backups') -or $accounts.Key -contains $key) { continue }
        $hasSavedAuth = Test-Path -LiteralPath $savedAuth -PathType Leaf
        if (-not $hasSavedAuth -and $key -ne 'trabalho2') { continue }
        $name = if ($oldNames.ContainsKey($key)) { $oldNames[$key] } else { (Get-Culture).TextInfo.ToTitleCase(($key -replace '-', ' ')) }
        $accounts += [pscustomobject]@{ Key = $key; Name = $name }
    }
    Save-CodexAccounts -Path $Path -Accounts $accounts
    return $accounts
}

function Save-CodexAuthSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $true)][string]$DestinationPath
    )
    if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) { throw 'O login atual não está disponível para ser salvo.' }
    Set-CodexSecretAcl -Path $SourcePath
    $directory = Split-Path -Parent $DestinationPath
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
    Set-CodexSecretAcl -Path $directory
    $temporaryPath = "$DestinationPath.$([guid]::NewGuid().ToString('N')).tmp"
    $backupPath = "$DestinationPath.$([guid]::NewGuid().ToString('N')).bak"
    $hadDestination = Test-Path -LiteralPath $DestinationPath -PathType Leaf
    if ($hadDestination) { Set-CodexSecretAcl -Path $DestinationPath }
    $oldHash = if ($hadDestination) { Get-CodexFileSha256 -Path $DestinationPath } else { $null }
    $newHash = Get-CodexFileSha256 -Path $SourcePath
    $committed = $false
    $rolledBack = $false
    try {
        [IO.File]::Copy($SourcePath, $temporaryPath, $false)
        if ($newHash -ne (Get-CodexFileSha256 -Path $temporaryPath)) { throw 'A cópia do login salvo não passou na verificação.' }
        Set-CodexSecretAcl -Path $temporaryPath
        if ($hadDestination) {
            [IO.File]::Replace($temporaryPath, $DestinationPath, $backupPath)
        }
        else { [IO.File]::Move($temporaryPath, $DestinationPath) }
        Set-CodexSecretAcl -Path $DestinationPath
        if ((Get-CodexFileSha256 -Path $DestinationPath) -ne $newHash) { throw 'A autenticação salva não passou na verificação final.' }
        $committed = $true
    }
    catch {
        $failure = $_
        try {
            if ($hadDestination) {
                if (-not (Test-Path -LiteralPath $backupPath -PathType Leaf) -or (Get-CodexFileSha256 -Path $backupPath) -ne $oldHash) {
                    if ((Test-Path -LiteralPath $DestinationPath -PathType Leaf) -and (Get-CodexFileSha256 -Path $DestinationPath) -eq $oldHash) { }
                    else { throw 'O backup anterior da autenticação não está disponível ou não confere.' }
                }
                else {
                    $restorePath = "$DestinationPath.$([guid]::NewGuid().ToString('N')).restore"
                    [IO.File]::Copy($backupPath, $restorePath, $false)
                    if ((Get-CodexFileSha256 -Path $restorePath) -ne $oldHash) { throw 'A cópia de recuperação da autenticação não confere.' }
                    Set-CodexSecretAcl -Path $restorePath
                    $failedReplacementPath = "$DestinationPath.$([guid]::NewGuid().ToString('N')).rollback-new"
                    [IO.File]::Replace($restorePath, $DestinationPath, $failedReplacementPath)
                    Set-CodexSecretAcl -Path $DestinationPath
                    if ((Get-CodexFileSha256 -Path $DestinationPath) -ne $oldHash) { throw 'A autenticação anterior não foi restaurada integralmente.' }
                    if (Test-Path -LiteralPath $failedReplacementPath -PathType Leaf) { [IO.File]::Delete($failedReplacementPath) }
                }
                $rolledBack = $true
            }
            elseif (Test-Path -LiteralPath $DestinationPath -PathType Leaf) { [IO.File]::Delete($DestinationPath); $rolledBack = $true }
        }
        catch { throw "Falhou salvar o login e restaurar a cópia anterior. Preserve '$backupPath'. Erro ao salvar: $($failure.Exception.Message) Erro ao recuperar: $($_.Exception.Message)" }
        throw $failure
    }
    finally {
        if (Test-Path -LiteralPath $temporaryPath -PathType Leaf) { [IO.File]::Delete($temporaryPath) }
        if (($committed -or $rolledBack) -and (Test-Path -LiteralPath $backupPath -PathType Leaf)) { [IO.File]::Delete($backupPath) }
    }
    return $DestinationPath
}

function Get-CodexAccounts {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @(Initialize-CodexAccountStore -Path $Path) }
    try { $document = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop }
    catch { throw 'A lista de contas está inválida. Nenhuma autenticação foi alterada.' }
    if ($document.Version -ne 1 -or -not $document.Accounts) { throw 'A versão ou o conteúdo da lista de contas não é compatível.' }
    $accounts = @($document.Accounts | ForEach-Object {
        $key = [string]$_.Key
        $name = ([string]$_.Name).Trim()
        if ($key -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$' -or $key -in @('auth-swap','shortcut-backups') -or -not $name -or $name.Length -gt 36) {
            throw 'A lista de contas contém uma chave ou nome inválido.'
        }
        [pscustomobject]@{ Key = $key; Name = $name }
    })
    if (-not $accounts.Count -or (@($accounts.Key | Select-Object -Unique).Count -ne $accounts.Count) -or (@($accounts.Name | ForEach-Object { $_.ToLowerInvariant() } | Select-Object -Unique).Count -ne $accounts.Count)) {
        throw 'A lista de contas está vazia ou tem nomes/chaves duplicados.'
    }
    return $accounts
}

function Save-CodexAccounts {
    param([string]$Path, [object[]]$Accounts)
    $document = [pscustomobject]@{ Version = 1; Accounts = @($Accounts) }
    Write-CodexAtomicJson -Value $document -Path $Path
}

function Get-CodexAccountKeyFromName {
    param([string]$Name)
    $normalized = $Name.Normalize([Text.NormalizationForm]::FormD)
    $normalized = [regex]::Replace($normalized, '\p{Mn}', '')
    $key = [regex]::Replace($normalized.ToLowerInvariant(), '[^a-z0-9]+', '-').Trim('-')
    if (-not $key) { $key = 'conta-' + [guid]::NewGuid().ToString('N').Substring(0, 8) }
    return $key
}

function Add-CodexAccountRecord {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Name)
    $cleanName = $Name.Trim()
    if (-not $cleanName -or $cleanName.Length -gt 36) { throw 'Use um nome de conta entre 1 e 36 caracteres.' }
    $accounts = @(Get-CodexAccounts -Path $Path)
    if (@($accounts | Where-Object { $_.Name -ieq $cleanName }).Count) { throw 'Já existe uma conta com esse nome.' }
    $baseKey = Get-CodexAccountKeyFromName -Name $cleanName
    $key = $baseKey
    $suffix = 2
    while (@($accounts | Where-Object Key -EQ $key).Count -or (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $Path) $key))) { $key = "$baseKey-$suffix"; $suffix++ }
    $account = [pscustomobject]@{ Key = $key; Name = $cleanName }
    Save-CodexAccounts -Path $Path -Accounts (@($accounts) + $account)
    return $account
}

function Rename-CodexAccountRecord {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Key, [Parameter(Mandatory = $true)][string]$Name)
    $cleanName = $Name.Trim()
    if (-not $cleanName -or $cleanName.Length -gt 36) { throw 'Use um nome de conta entre 1 e 36 caracteres.' }
    $accounts = @(Get-CodexAccounts -Path $Path)
    if (@($accounts | Where-Object { $_.Name -ieq $cleanName -and $_.Key -ne $Key }).Count) { throw 'Já existe uma conta com esse nome.' }
    $account = @($accounts | Where-Object Key -EQ $Key)[0]
    if (-not $account) { throw 'A conta selecionada não existe.' }
    $account.Name = $cleanName
    Save-CodexAccounts -Path $Path -Accounts $accounts
    return $account
}

function Remove-CodexAccountRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$ProfilesRoot,
        [Parameter(Mandatory = $true)][string]$Key,
        [Parameter(Mandatory = $true)][switch]$Confirmed
    )
    if (-not $Confirmed) { throw 'A remoção exige confirmação explícita.' }
    $state = Get-CodexSwitcherState -StoreRoot $ProfilesRoot
    if ($state.preparedProfile -eq $Key -or $state.appLaunchedProfile -eq $Key) { throw 'Prepare outra conta antes de remover esta; ela ainda está associada ao app aberto ou à autenticação preparada.' }
    $accounts = @(Get-CodexAccounts -Path $Path)
    if ($accounts.Count -le 1) { throw 'Mantenha pelo menos uma conta cadastrada.' }
    $remaining = @($accounts | Where-Object Key -NE $Key)
    if ($remaining.Count -eq $accounts.Count) { throw 'A conta selecionada não existe.' }
    $accountDirectory = Join-Path $ProfilesRoot $Key
    $accountAuth = Join-Path $accountDirectory 'auth.json'
    $quarantinedAuth = $null
    if (Test-Path -LiteralPath $accountDirectory -PathType Container) {
        $resolvedRoot = [IO.Path]::GetFullPath($ProfilesRoot).TrimEnd('\') + '\'
        $resolvedAccount = [IO.Path]::GetFullPath($accountDirectory)
        if (-not $resolvedAccount.StartsWith($resolvedRoot, [StringComparison]::OrdinalIgnoreCase)) { throw 'O diretório da conta saiu da pasta de perfis.' }
        $accountAuth = Join-Path $resolvedAccount 'auth.json'
        if (Test-Path -LiteralPath $accountAuth -PathType Leaf) {
            $quarantine = Join-Path (Join-Path $ProfilesRoot 'auth-swap') 'quarantine'
            New-Item -ItemType Directory -Path $quarantine -Force | Out-Null
            Set-CodexSecretAcl -Path (Join-Path $ProfilesRoot 'auth-swap')
            Set-CodexSecretAcl -Path $quarantine
            $quarantinedAuth = Join-Path $quarantine ("{0}-auth-{1}.json" -f $Key, (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
            [IO.File]::Move($accountAuth, $quarantinedAuth)
            try { Set-CodexSecretAcl -Path $quarantinedAuth }
            catch {
                $aclError = $_
                try { [IO.File]::Move($quarantinedAuth, $accountAuth); Set-CodexSecretAcl -Path $accountAuth }
                catch { $restoreError = $_; throw "A permissão da quarentena falhou. A autenticação foi preservada em '$quarantinedAuth'. Erro de permissão: $($aclError.Exception.Message) Erro ao restaurar: $($restoreError.Exception.Message)" }
                throw $aclError
            }
        }
    }
    try { Save-CodexAccounts -Path $Path -Accounts $remaining }
    catch {
        $saveError = $_
        if ($quarantinedAuth -and (Test-Path -LiteralPath $quarantinedAuth -PathType Leaf) -and -not (Test-Path -LiteralPath $accountAuth -PathType Leaf)) {
            try { [IO.File]::Move($quarantinedAuth, $accountAuth); Set-CodexSecretAcl -Path $accountAuth }
            catch { $restoreError = $_; throw "Não foi possível salvar a lista nem devolver a autenticação. Ela permanece preservada em '$quarantinedAuth'. Erro ao salvar: $($saveError.Exception.Message) Erro ao restaurar: $($restoreError.Exception.Message)" }
        }
        throw $saveError
    }
    if ((Test-Path -LiteralPath $accountDirectory -PathType Container) -and -not (Get-ChildItem -LiteralPath $accountDirectory -Force | Select-Object -First 1)) { Remove-Item -LiteralPath $accountDirectory -Force }
    return $true
}

function Install-CodexSwitcherFiles {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$SourceRoot, [Parameter(Mandatory = $true)][string]$InstallRoot)
    $relativeFiles = @(
        'scripts\windows\Start-CodexAccountSwitcher.vbs',
        'scripts\windows\Start-CodexAccountSwitcher.ps1',
        'scripts\windows\Start-CodexDesktopProfile.ps1',
        'src\CodexProfiles\CodexSwitcherCore.psm1',
        'src\CodexProfiles\CodexProfiles.psm1',
        'src\CodexProfiles\CodexProfiles.psd1'
    )
    $sourceFull = [IO.Path]::GetFullPath($SourceRoot).TrimEnd('\')
    $installFull = [IO.Path]::GetFullPath($InstallRoot).TrimEnd('\')
    if ($installFull.StartsWith($sourceFull + '\', [StringComparison]::OrdinalIgnoreCase) -or $installFull -eq $sourceFull) { throw 'A pasta de instalação não pode ficar dentro do checkout do projeto.' }
    foreach ($relative in $relativeFiles) { if (-not (Test-Path -LiteralPath (Join-Path $SourceRoot $relative) -PathType Leaf)) { throw "O arquivo de instalação está ausente: $relative" } }

    $parent = Split-Path -Parent $installFull
    New-Item -ItemType Directory -Path $parent -Force | Out-Null
    $leaf = Split-Path -Leaf $installFull
    $journalPath = Join-Path $parent (".$leaf.update.json")
    if (Test-Path -LiteralPath $journalPath -PathType Leaf) {
        try { $journal = [IO.File]::ReadAllText($journalPath, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop }
        catch { throw "O diário de atualização está inválido. Preserve '$journalPath' e o backup de instalação antes de continuar." }
        $backup = [IO.Path]::GetFullPath([string]$journal.backup)
        $stage = [IO.Path]::GetFullPath([string]$journal.stage)
        $safeSiblingPattern = '^' + [regex]::Escape($parent.TrimEnd('\') + '\.' + $leaf) + '\.(?:backup|stage)-[0-9a-f]{32}$'
        if ($backup -notmatch $safeSiblingPattern -or $stage -notmatch $safeSiblingPattern -or $backup -eq $stage) { throw 'O diário de atualização aponta para caminhos fora da pasta controlada.' }
        if (-not (Test-Path -LiteralPath $installFull) -and (Test-Path -LiteralPath $backup -PathType Container)) { [IO.Directory]::Move($backup, $installFull) }
        if (-not (Test-Path -LiteralPath $installFull) -and $journal.hadInstall) { throw "A atualização foi interrompida; o backup antigo não está disponível. Preserve '$journalPath'." }
        if (Test-Path -LiteralPath $stage -PathType Container) { Remove-Item -LiteralPath $stage -Recurse -Force }
        if (Test-Path -LiteralPath $backup -PathType Container) { Remove-Item -LiteralPath $backup -Recurse -Force }
        [IO.File]::Delete($journalPath)
    }

    $id = [guid]::NewGuid().ToString('N')
    $stage = Join-Path $parent (".$leaf.stage-$id")
    $backup = Join-Path $parent (".$leaf.backup-$id")
    $hadInstall = Test-Path -LiteralPath $installFull -PathType Container
    $committed = $false
    $journal = [pscustomobject]@{ version = 1; installRoot = $installFull; stage = $stage; backup = $backup; hadInstall = [bool]$hadInstall; files = @($relativeFiles) }
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    try {
        foreach ($relative in $relativeFiles) {
            $source = Join-Path $SourceRoot $relative; $destination = Join-Path $stage $relative
            New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
            [IO.File]::Copy($source, $destination, $false)
            if ((Get-CodexFileSha256 -Path $source) -ne (Get-CodexFileSha256 -Path $destination)) { throw "O arquivo preparado não passou na verificação: $relative" }
        }
        [IO.File]::WriteAllText($journalPath, (ConvertTo-Json -InputObject $journal -Depth 5), (New-Object Text.UTF8Encoding($false)))
        if ($hadInstall) { [IO.Directory]::Move($installFull, $backup) }
        try { [IO.Directory]::Move($stage, $installFull) }
        catch {
            if ($hadInstall -and (Test-Path -LiteralPath $backup -PathType Container) -and -not (Test-Path -LiteralPath $installFull)) { [IO.Directory]::Move($backup, $installFull) }
            throw
        }
        foreach ($relative in $relativeFiles) {
            if ((Get-CodexFileSha256 -Path (Join-Path $SourceRoot $relative)) -ne (Get-CodexFileSha256 -Path (Join-Path $installFull $relative))) { throw "A instalação final não passou na verificação: $relative" }
        }
        $committed = $true
        if (Test-Path -LiteralPath $backup -PathType Container) { try { Remove-Item -LiteralPath $backup -Recurse -Force } catch { } }
        try { [IO.File]::Delete($journalPath) } catch { }
    }
    catch {
        $installError = $_
        if ($committed) { throw $installError }
        if ((Test-Path -LiteralPath $backup -PathType Container) -and (Test-Path -LiteralPath $installFull -PathType Container)) {
            $failed = Join-Path $parent (".$leaf.failed-$id")
            [IO.Directory]::Move($installFull, $failed)
            [IO.Directory]::Move($backup, $installFull)
        }
        elseif ((Test-Path -LiteralPath $backup -PathType Container) -and -not (Test-Path -LiteralPath $installFull)) { [IO.Directory]::Move($backup, $installFull) }
        if ((Test-Path -LiteralPath $stage -PathType Container) -and $stage.StartsWith((Join-Path $parent ".$leaf.stage-"), [StringComparison]::OrdinalIgnoreCase)) { Remove-Item -LiteralPath $stage -Recurse -Force }
        throw $installError
    }
    return Join-Path $installFull 'scripts\windows\Start-CodexAccountSwitcher.ps1'
}

function Resolve-CodexStoreAppId {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][object[]]$Applications)
    $matches = @($Applications | Where-Object { $_.Name -eq 'ChatGPT' -and [string]$_.AppID -match '^OpenAI\.Codex_.*!App$' })
    if ($matches.Count -ne 1) { throw 'Não encontrei uma única instalação oficial do ChatGPT no Menu Iniciar.' }
    return [string]$matches[0].AppID
}

# Portable account bundles use an established encrypt-then-MAC construction.
# Algorithm and KDF parameters are fixed and bounded before key derivation.
function Get-CodexPortableKeys([Security.SecureString]$Password, [byte[]]$Salt) {
    if (-not ('CodexProfiles.NativePbkdf2' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace CodexProfiles {
 public static class NativePbkdf2 {
  [DllImport("bcrypt.dll", CharSet=CharSet.Unicode)] static extern int BCryptOpenAlgorithmProvider(out IntPtr h, string alg, string impl, int flags);
  [DllImport("bcrypt.dll", CharSet=CharSet.Unicode)] static extern int BCryptDeriveKeyPBKDF2(IntPtr h, byte[] password, int passwordLength, byte[] salt, int saltLength, ulong iterations, byte[] key, int keyLength, int flags);
  [DllImport("bcrypt.dll")] static extern int BCryptCloseAlgorithmProvider(IntPtr h, int flags);
  public static byte[] Derive(byte[] password, byte[] salt, int iterations, int length) {
   IntPtr h; int s=BCryptOpenAlgorithmProvider(out h,"SHA256",null,8);
   if(s!=0) throw new Exception("CNG PBKDF2 provider failed: 0x"+s.ToString("X8"));
   try { byte[] key=new byte[length]; s=BCryptDeriveKeyPBKDF2(h,password,password.Length,salt,salt.Length,(ulong)iterations,key,key.Length,0);
    if(s!=0) throw new Exception("CNG PBKDF2 failed: 0x"+s.ToString("X8")); return key;
   } finally { BCryptCloseAlgorithmProvider(h,0); }
  }
 }
}
'@ -ErrorAction Stop
    }
    $characters = New-Object char[] $Password.Length
    $passwordBytes = $null; $pointer = [IntPtr]::Zero
    try {
        $pointer = [Runtime.InteropServices.Marshal]::SecureStringToGlobalAllocUnicode($Password)
        [Runtime.InteropServices.Marshal]::Copy($pointer, $characters, 0, $characters.Length)
        $passwordBytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($characters)
        return [CodexProfiles.NativePbkdf2]::Derive($passwordBytes, $Salt, 600000, 64)
    }
    finally {
        [Array]::Clear($characters, 0, $characters.Length)
        if ($passwordBytes) { [Array]::Clear($passwordBytes, 0, $passwordBytes.Length) }
        if ($pointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeGlobalAllocUnicode($pointer) }
    }
}

function Get-CodexPortableMacInput($Salt, $IV, $Ciphertext) {
    $header = 'CodexAccounts|1|PBKDF2-SHA256|600000|AES-256-CBC|PKCS7|' + [Convert]::ToBase64String($Salt) + '|' + [Convert]::ToBase64String($IV)
    $headerBytes = [Text.Encoding]::UTF8.GetBytes($header)
    $inputBytes = New-Object byte[] ($headerBytes.Length + $Ciphertext.Length)
    [Array]::Copy($headerBytes, 0, $inputBytes, 0, $headerBytes.Length)
    [Array]::Copy($Ciphertext, 0, $inputBytes, $headerBytes.Length, $Ciphertext.Length)
    return ,$inputBytes
}

function ConvertTo-CodexPortableAuthItems($Payload) {
    $items = @($Payload)
    if ($items.Count -lt 1 -or $items.Count -gt 50) { throw 'O pacote precisa conter de 1 a 50 contas.' }
    $seen = @{}
    $validated = @()
    foreach ($item in $items) {
        $name = ([string]$item.name).Trim()
        if (-not $name -or $name.Length -gt 36 -or $seen.ContainsKey($name.ToLowerInvariant())) { throw 'O pacote contém nomes vazios, longos ou duplicados.' }
        $seen[$name.ToLowerInvariant()] = $true
        $authBytes = [Convert]::FromBase64String([string]$item.auth)
        if ($authBytes.Length -lt 2 -or $authBytes.Length -gt 4MB) { throw 'Uma autenticação está vazia ou excede 4 MiB.' }
        $authJson = [Text.Encoding]::UTF8.GetString($authBytes) | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $authJson -or $authJson -isnot [System.Management.Automation.PSCustomObject]) { throw 'O pacote contém um auth.json inválido.' }
        $validated += ,([pscustomobject]@{ Name = $name; Auth = $authBytes })
    }
    return $validated
}

function Get-CodexPortableAuthItems([string]$Path, [Security.SecureString]$Password) {
    $file = [IO.File]::ReadAllBytes($Path)
    if ($file.Length -gt 16MB -or $file.Length -lt 2) { throw 'O pacote está vazio ou excede 16 MiB.' }
    $envelope = [Text.Encoding]::UTF8.GetString($file) | ConvertFrom-Json -ErrorAction Stop
    if ($envelope.Format -ne 'CodexAccounts' -or $envelope.Version -ne 1) { throw 'Formato ou versão do pacote não é compatível.' }
    if ($envelope.Cipher -eq 'NONE') {
        if (-not ($envelope.PSObject.Properties.Name -contains 'Payload') -or $envelope.PSObject.Properties.Name -contains 'Ciphertext' -or $envelope.PSObject.Properties.Name -contains 'Tag') { throw 'A estrutura do pacote sem proteção é inválida.' }
        return @(ConvertTo-CodexPortableAuthItems $envelope.Payload)
    }
    if ($envelope.Cipher -ne 'AES-256-CBC' -or $envelope.Kdf -ne 'PBKDF2-SHA256' -or $envelope.Iterations -ne 600000) { throw 'Formato, versão ou algoritmo do pacote não é compatível.' }
    if ($null -eq $Password) { throw 'Este arquivo está protegido por senha.' }
    if ($Password.Length -lt 12 -or $Password.Length -gt 1024) { throw 'A senha está fora do limite aceito.' }
    $salt = [Convert]::FromBase64String([string]$envelope.Salt)
    $iv = [Convert]::FromBase64String([string]$envelope.IV)
    $ciphertext = [Convert]::FromBase64String([string]$envelope.Ciphertext)
    $tag = [Convert]::FromBase64String([string]$envelope.Tag)
    if ($salt.Length -ne 16 -or $iv.Length -ne 16 -or $ciphertext.Length -lt 16 -or $ciphertext.Length -gt 15MB -or ($ciphertext.Length % 16) -ne 0 -or $tag.Length -ne 32) { throw 'A estrutura criptográfica do pacote está inválida.' }

    $derived = $null; $plain = $null; $macInput = $null
    try {
        $derived = Get-CodexPortableKeys $Password $salt
        $macInput = Get-CodexPortableMacInput $salt $iv $ciphertext
        $mac = New-Object Security.Cryptography.HMACSHA256(,[byte[]]$derived[32..63])
        try { $actualTag = $mac.ComputeHash($macInput) } finally { $mac.Dispose() }
        $difference = 0
        for ($i = 0; $i -lt 32; $i++) { $difference = $difference -bor ($actualTag[$i] -bxor $tag[$i]) }
        if ($difference -ne 0) { throw 'Senha incorreta ou pacote adulterado.' }

        $aes = [Security.Cryptography.Aes]::Create()
        try {
            $aes.KeySize = 256; $aes.Mode = [Security.Cryptography.CipherMode]::CBC; $aes.Padding = [Security.Cryptography.PaddingMode]::PKCS7
            $aes.Key = [byte[]]$derived[0..31]; $aes.IV = $iv
            $decryptor = $aes.CreateDecryptor()
            try { $plain = $decryptor.TransformFinalBlock($ciphertext, 0, $ciphertext.Length) } finally { $decryptor.Dispose() }
        } finally { $aes.Dispose() }

        $payload = [Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json -ErrorAction Stop
        return @(ConvertTo-CodexPortableAuthItems $payload)
    }
    finally {
        if ($derived) { [Array]::Clear($derived, 0, $derived.Length) }
        if ($plain) { [Array]::Clear($plain, 0, $plain.Length) }
        if ($macInput) { [Array]::Clear($macInput, 0, $macInput.Length) }
        if ($file) { [Array]::Clear($file, 0, $file.Length) }
    }
}

function Get-CodexPortableAccountPreview {
    [CmdletBinding()] param([Parameter(Mandatory = $true)][string]$Path, [Security.SecureString]$Password)
    $items = @(Get-CodexPortableAuthItems -Path $Path -Password $Password)
    try { return @($items | ForEach-Object { [pscustomobject]@{ Name = $_.Name } }) }
    finally { foreach ($item in $items) { if ($item.Auth) { [Array]::Clear($item.Auth, 0, $item.Auth.Length) } } }
}

function Get-CodexPortableBundleKind {
    [CmdletBinding()] param([Parameter(Mandatory = $true)][string]$Path)
    $item = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($item.Length -gt 16MB -or $item.Length -lt 2) { throw 'O pacote está vazio ou excede 16 MiB.' }
    $reader = New-Object System.IO.StreamReader($Path, (New-Object System.Text.UTF8Encoding($false, $true)), $true)
    try { $envelope = $reader.ReadToEnd() | ConvertFrom-Json -ErrorAction Stop } finally { $reader.Dispose() }
    if ($envelope.Format -ne 'CodexAccounts' -or $envelope.Version -ne 1) { throw 'Formato ou versão do pacote não é compatível.' }
    if ($envelope.Cipher -eq 'NONE') { return [pscustomobject]@{ Encrypted = $false } }
    if ($envelope.Cipher -eq 'AES-256-CBC' -and $envelope.Kdf -eq 'PBKDF2-SHA256' -and $envelope.Iterations -eq 600000) { return [pscustomobject]@{ Encrypted = $true } }
    throw 'O arquivo não usa um formato de proteção compatível.'
}

function Export-CodexPortableAccounts {
    [CmdletBinding()] param([Parameter(Mandatory = $true)][string]$ProfilesRoot, [Parameter(Mandatory = $true)][string[]]$Keys, [Security.SecureString]$Password, [switch]$Unprotected, [Parameter(Mandatory = $true)][string]$Path)
    $mutex = New-CodexSwitcherMutex
    try {
    if ($Unprotected -and $null -ne $Password) { throw 'Escolha exportação protegida por senha ou exportação sem proteção, não ambas.' }
    if (-not $Unprotected -and $null -eq $Password) { throw 'A exportação sem senha exige a opção explícita -Unprotected.' }
    if ($Password -and ($Password.Length -lt 12 -or $Password.Length -gt 1024)) { throw 'Use uma senha com pelo menos 12 caracteres.' }
    $selectedKeys = @($Keys | Select-Object -Unique)
    if (-not $selectedKeys.Count -or $selectedKeys.Count -gt 50) { throw 'Selecione de 1 a 50 contas.' }
    $accounts = @(Get-CodexAccounts -Path (Join-Path $ProfilesRoot 'accounts.json'))
    $payload = @(); $authBuffers = @()
    foreach ($key in $selectedKeys) {
        $matchingAccounts = @($accounts | Where-Object Key -EQ $key)
        if ($matchingAccounts.Count -ne 1) { throw 'A conta selecionada não existe. Use a chave interna do cadastro.' }
        $account = $matchingAccounts[0]
        $authPath = Join-Path (Join-Path $ProfilesRoot $key) 'auth.json'
        if (-not (Test-Path -LiteralPath $authPath -PathType Leaf)) { throw "A conta '$($account.Name)' não tem autenticação salva." }
        $bytes = [IO.File]::ReadAllBytes($authPath)
        if ($bytes.Length -lt 2 -or $bytes.Length -gt 4MB) { throw 'Uma autenticação está vazia ou excede 4 MiB.' }
        $null = ([Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json -ErrorAction Stop)
        $authBuffers += ,$bytes
        $payload += ,([pscustomobject]@{ name = $account.Name; auth = [Convert]::ToBase64String($bytes) })
    }

    $plain = (New-Object System.Text.UTF8Encoding($false)).GetBytes((ConvertTo-Json -InputObject $payload -Depth 5 -Compress))
    $salt = $null; $iv = $null
    $derived = $null; $aes = $null; $macInput = $null; $temporary = $null; $replacementBackup = $null
    try {
        if ($Unprotected) {
            $envelope = [pscustomobject]@{ Format = 'CodexAccounts'; Version = 1; Cipher = 'NONE'; Payload = @($payload) }
        }
        else {
        $salt = New-Object byte[] 16; $iv = New-Object byte[] 16
        $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
        try { $rng.GetBytes($salt); $rng.GetBytes($iv) } finally { $rng.Dispose() }
        $derived = Get-CodexPortableKeys $Password $salt
        $aes = [Security.Cryptography.Aes]::Create()
        $aes.KeySize = 256; $aes.Mode = [Security.Cryptography.CipherMode]::CBC; $aes.Padding = [Security.Cryptography.PaddingMode]::PKCS7
        $aes.Key = [byte[]]$derived[0..31]; $aes.IV = $iv
        $encryptor = $aes.CreateEncryptor()
        try { $ciphertext = $encryptor.TransformFinalBlock($plain, 0, $plain.Length) } finally { $encryptor.Dispose() }
        $macInput = Get-CodexPortableMacInput $salt $iv $ciphertext
        $mac = New-Object Security.Cryptography.HMACSHA256(,[byte[]]$derived[32..63])
        try { $tag = $mac.ComputeHash($macInput) } finally { $mac.Dispose() }
        $envelope = [pscustomobject]@{ Format = 'CodexAccounts'; Version = 1; Kdf = 'PBKDF2-SHA256'; Iterations = 600000; Cipher = 'AES-256-CBC'; Salt = [Convert]::ToBase64String($salt); IV = [Convert]::ToBase64String($iv); Ciphertext = [Convert]::ToBase64String($ciphertext); Tag = [Convert]::ToBase64String($tag) }
        }
        $destination = [IO.Path]::GetFullPath($Path)
        $parent = Split-Path -Parent $destination
        if (-not (Test-Path -LiteralPath $parent -PathType Container)) { throw 'A pasta escolhida para exportação não existe.' }
        $temporary = Join-Path $parent ('.codexaccounts-' + [guid]::NewGuid().ToString('N') + '.tmp')
        [IO.File]::WriteAllText($temporary, (ConvertTo-Json -InputObject $envelope -Compress), (New-Object Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath $destination -PathType Leaf) { $replacementBackup = "$destination.$([guid]::NewGuid().ToString('N')).bak"; [IO.File]::Replace($temporary, $destination, $replacementBackup) }
        else { [IO.File]::Move($temporary, $destination) }
        if ($replacementBackup -and (Test-Path -LiteralPath $replacementBackup -PathType Leaf)) { [IO.File]::Delete($replacementBackup) }
        return $destination
    }
    finally {
        if ($aes) { $aes.Dispose() }
        if ($derived) { [Array]::Clear($derived, 0, $derived.Length) }
        if ($plain) { [Array]::Clear($plain, 0, $plain.Length) }
        if ($macInput) { [Array]::Clear($macInput, 0, $macInput.Length) }
        foreach ($buffer in $authBuffers) { if ($buffer) { [Array]::Clear($buffer, 0, $buffer.Length) } }
        if ($temporary -and (Test-Path -LiteralPath $temporary -PathType Leaf)) { [IO.File]::Delete($temporary) }
    }
    }
    finally { $mutex.ReleaseMutex(); $mutex.Dispose() }
}

function Restore-CodexPortableImportTransaction {
    [CmdletBinding()] param([Parameter(Mandatory = $true)][string]$ProfilesRoot)
    $transactionRoot = Join-Path $ProfilesRoot '.portable-import'
    $journalPath = Join-Path $transactionRoot 'transaction.json'
    if (-not (Test-Path -LiteralPath $journalPath -PathType Leaf)) { return $false }
    $journal = [IO.File]::ReadAllText($journalPath, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
    $journalProperties = @($journal.PSObject.Properties.Name)
    if ($journal.version -notin @(1,2) -or $journal.phase -notin @('prepared','committed') -or -not $journal.originalPath -or -not $journal.accountsPath -or -not $journal.stage -or 'keys' -notin $journalProperties -or 'authHashes' -notin $journalProperties -or [string]$journal.originalHash -notmatch '^[A-Fa-f0-9]{64}$') { throw 'O diário de importação portátil é inválido; preserve a pasta .portable-import.' }
    if ($journal.version -eq 2 -and ('writeKeys' -notin $journalProperties -or 'originalAuth' -notin $journalProperties -or $null -eq $journal.originalAuth -or $null -eq $journal.authHashes)) { throw 'O diário v2 de importação está incompleto; preserve a pasta .portable-import.' }
    if ($journal.version -eq 2) {
        $writeKeys = @($journal.writeKeys | ForEach-Object { [string]$_ })
        $originalAuthKeys = @($journal.originalAuth.PSObject.Properties | ForEach-Object { [string]$_.Name })
        if (-not $writeKeys.Count -or $writeKeys.Count -gt 50 -or @($writeKeys | Select-Object -Unique).Count -ne $writeKeys.Count -or @($originalAuthKeys | Select-Object -Unique).Count -ne $originalAuthKeys.Count) { throw 'O diário v2 contém destinos vazios, repetidos ou acima do limite; preserve-o.' }
        foreach ($key in $writeKeys) {
            if ($key -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$' -or $key -notin $originalAuthKeys -or $key -notin @($journal.authHashes.PSObject.Properties | ForEach-Object { [string]$_.Name })) { throw 'O diário v2 contém um destino de autenticação inválido; preserve-o.' }
            $meta = $journal.originalAuth.PSObject.Properties[$key].Value
            $expectedHash = [string]$journal.authHashes.PSObject.Properties[$key].Value
            if (-not $meta.PSObject.Properties['existed'] -or $expectedHash -notmatch '^[A-Fa-f0-9]{64}$') { throw 'O diário v2 contém metadados de autenticação incompletos; preserve-o.' }
            if ([bool]$meta.existed -and ([string]$meta.hash -notmatch '^[A-Fa-f0-9]{64}$' -or -not $meta.backup)) { throw 'O diário v2 não tem um backup verificável para uma autenticação anterior; preserve-o.' }
        }
        foreach ($key in @($journal.keys)) { if ([string]$key -notin $writeKeys) { throw 'O diário v2 lista uma conta nova fora dos destinos graváveis; preserve-o.' } }
        foreach ($key in $originalAuthKeys) { if ($key -notin $writeKeys) { throw 'O diário v2 contém metadados fora dos destinos graváveis; preserve-o.' } }
    }
    $rootFull = [IO.Path]::GetFullPath($ProfilesRoot).TrimEnd('\') + '\'
    $expectedAccounts = [IO.Path]::GetFullPath((Join-Path $ProfilesRoot 'accounts.json'))
    $expectedBackup = [IO.Path]::GetFullPath((Join-Path $transactionRoot 'accounts-before.json'))
    $stageFull = [IO.Path]::GetFullPath([string]$journal.stage)
    if ([IO.Path]::GetFullPath([string]$journal.accountsPath) -ne $expectedAccounts -or [IO.Path]::GetFullPath([string]$journal.originalPath) -ne $expectedBackup -or -not $stageFull.StartsWith([IO.Path]::GetFullPath($transactionRoot).TrimEnd('\') + '\stage-', [StringComparison]::OrdinalIgnoreCase)) { throw 'Os caminhos do diário saíram da pasta de importação. Preserve o diário e os arquivos.' }
    foreach ($key in @($journal.keys)) { if ([string]$key -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$') { throw 'O diário contém uma chave inválida; preserve-o.' } }

    if ($journal.phase -eq 'prepared') {
        if (-not (Test-Path -LiteralPath $expectedBackup -PathType Leaf) -or (Get-CodexFileSha256 -Path $expectedBackup) -ne [string]$journal.originalHash) { throw 'A cópia original do cadastro não confere; o diário e os arquivos foram preservados.' }
        $restoreTemp = "$expectedAccounts.portable-restore-$([guid]::NewGuid().ToString('N')).tmp"
        [IO.File]::Copy($expectedBackup, $restoreTemp, $false); Set-CodexSecretAcl -Path $restoreTemp
        $restoreBackup = "$expectedAccounts.portable-discard-$([guid]::NewGuid().ToString('N')).tmp"
        if (Test-Path -LiteralPath $expectedAccounts -PathType Leaf) { [IO.File]::Replace($restoreTemp, $expectedAccounts, $restoreBackup) } else { [IO.File]::Move($restoreTemp, $expectedAccounts) }
        if ((Get-CodexFileSha256 -Path $expectedAccounts) -ne [string]$journal.originalHash) { throw 'A lista de contas não foi restaurada integralmente; preserve o diário e o backup.' }
        if (Test-Path -LiteralPath $restoreBackup -PathType Leaf) { [IO.File]::Delete($restoreBackup) }
        if ($journal.version -eq 2) {
            foreach ($entry in @($journal.originalAuth.PSObject.Properties)) {
                $key = [string]$entry.Name; $meta = $entry.Value
                if ($key -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$') { throw 'O diário contém uma chave de autenticação inválida.' }
                $accountDir = [IO.Path]::GetFullPath((Join-Path $ProfilesRoot $key))
                if (-not $accountDir.StartsWith($rootFull, [StringComparison]::OrdinalIgnoreCase)) { throw 'O diário aponta para fora da pasta de contas.' }
                $authPath = Join-Path $accountDir 'auth.json'
                if ($meta.existed) {
                    $backupPath = [IO.Path]::GetFullPath([string]$meta.backup)
                    if (-not $backupPath.StartsWith([IO.Path]::GetFullPath($transactionRoot).TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $backupPath -PathType Leaf) -or (Get-CodexFileSha256 -Path $backupPath) -ne [string]$meta.hash) { throw 'O backup anterior da autenticação não confere; preserve a transação.' }
                    $expectedImportedHash = [string]$journal.authHashes.PSObject.Properties[[string]$key].Value
                    if ((Test-Path -LiteralPath $authPath -PathType Leaf) -and (Get-CodexFileSha256 -Path $authPath) -ne $expectedImportedHash) { throw 'A autenticação mudou após a interrupção. Ela e o diário foram preservados para evitar sobrescrever alterações externas.' }
                    New-Item -ItemType Directory -Path $accountDir -Force | Out-Null
                    $restoreAuth = "$authPath.restore-$([guid]::NewGuid().ToString('N')).tmp"; [IO.File]::Copy($backupPath,$restoreAuth,$false); Set-CodexSecretAcl -Path $restoreAuth
                    $discardAuth = $null
                    if (Test-Path -LiteralPath $authPath -PathType Leaf) { $discardAuth = "$authPath.rollback-discard-$([guid]::NewGuid().ToString('N')).tmp"; [IO.File]::Replace($restoreAuth,$authPath,$discardAuth) } else { [IO.File]::Move($restoreAuth,$authPath) }
                    if ((Get-CodexFileSha256 -Path $authPath) -ne [string]$meta.hash) { throw 'A autenticação anterior não foi restaurada integralmente.' }
                    if ($discardAuth -and (Test-Path -LiteralPath $discardAuth -PathType Leaf)) { [IO.File]::Delete($discardAuth); $discardAuth = $null }
                } elseif (Test-Path -LiteralPath $authPath -PathType Leaf) {
                    $expected = [string]$journal.authHashes.PSObject.Properties[[string]$key].Value
                    if (-not $expected -or (Get-CodexFileSha256 -Path $authPath) -ne $expected) { throw "A autenticação em '$key' mudou durante a recuperação; preserve-a e o diário." }
                    [IO.File]::Delete($authPath)
                }
            }
        }
        foreach ($key in @($journal.keys)) {
            $accountDir = [IO.Path]::GetFullPath((Join-Path $ProfilesRoot ([string]$key)))
            if (-not $accountDir.StartsWith($rootFull, [StringComparison]::OrdinalIgnoreCase)) { throw 'O diário aponta para fora da pasta de contas.' }
            if (Test-Path -LiteralPath $accountDir -PathType Container) {
                $children = @(Get-ChildItem -LiteralPath $accountDir -Force)
                if ($children.Count -gt 1 -or ($children.Count -eq 1 -and $children[0].Name -ne 'auth.json')) { throw "A pasta '$key' mudou durante a recuperação. Preserve-a e o diário." }
                if ($children.Count -eq 1) {
                    $hashProperty = $journal.authHashes.PSObject.Properties[[string]$key]
                    $expectedHash = if ($hashProperty) { [string]$hashProperty.Value } else { '' }
                    if (-not $expectedHash -or (Get-CodexFileSha256 -Path (Join-Path $accountDir 'auth.json')) -ne $expectedHash) { throw "A autenticação em '$key' não corresponde ao lote pendente. Preserve-a e o diário." }
                    [IO.File]::Delete((Join-Path $accountDir 'auth.json'))
                }
                Remove-Item -LiteralPath $accountDir -Force
            }
        }
    }
    else {
        $currentAccounts = @(Get-CodexAccounts -Path $expectedAccounts)
        foreach ($key in @($journal.keys)) {
            $record = @($currentAccounts | Where-Object Key -EQ ([string]$key))[0]
            $authPath = Join-Path (Join-Path $ProfilesRoot ([string]$key)) 'auth.json'
            $hashProperty = $journal.authHashes.PSObject.Properties[[string]$key]
            if (-not $record -or -not $hashProperty -or -not (Test-Path -LiteralPath $authPath -PathType Leaf) -or (Get-CodexFileSha256 -Path $authPath) -ne [string]$hashProperty.Value) { throw 'O lote marcado como concluído não passou na verificação. Preserve .portable-import e as contas.' }
        }
        if ($journal.version -eq 2) {
            foreach ($key in @($journal.writeKeys)) {
                $authPath = Join-Path (Join-Path $ProfilesRoot ([string]$key)) 'auth.json'; $hashProperty = $journal.authHashes.PSObject.Properties[[string]$key]; $hash = if($hashProperty){[string]$hashProperty.Value}else{''}; $record = @($currentAccounts | Where-Object Key -EQ ([string]$key))[0]
                if (-not $record -or -not $hash -or -not (Test-Path -LiteralPath $authPath -PathType Leaf) -or (Get-CodexFileSha256 -Path $authPath) -ne $hash) { throw 'Uma autenticação importada não passou na verificação final. Preserve a transação.' }
            }
        }
    }
    if (Test-Path -LiteralPath $transactionRoot -PathType Container) { Remove-Item -LiteralPath $transactionRoot -Recurse -Force }
    return $true
}

function Import-CodexPortableAccountsWithChoices {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][string]$ProfilesRoot,[Parameter(Mandatory=$true)][string]$Path,[Security.SecureString]$Password,[Parameter(Mandatory=$true)][object[]]$Choices)
    $mutex=New-CodexSwitcherMutex; $transactionRoot=Join-Path $ProfilesRoot '.portable-import'; $journalPath=Join-Path $transactionRoot 'transaction.json'; $stage=$null; $items=@(); $createdTransactionRoot=$false
    try {
        $null=Restore-CodexPortableImportTransaction -ProfilesRoot $ProfilesRoot
        $items=@(Get-CodexPortableAuthItems -Path $Path -Password $Password)
        $byName=@{}; foreach($item in $items){$byName[[string]$item.Name]=$item}
        $accountsPath=Join-Path $ProfilesRoot 'accounts.json';$accounts=@(Get-CodexAccounts -Path $accountsPath);$records=@($accounts);$reserved=@($accounts|ForEach-Object Key);$operations=@();$newKeys=@();$writeKeys=@();$authHashes=@{};$originalAuth=@{};$usedSources=@{}
        foreach($choice in $Choices){
            $sourceName=[string]$choice.Name;$action=[string]$choice.Action
            if(-not $byName.ContainsKey($sourceName) -or $usedSources.ContainsKey($sourceName)){throw 'A seleção contém uma conta inexistente ou repetida.'};$usedSources[$sourceName]=$true
            if($action -eq 'Ignore'){continue}
            $item=$byName[$sourceName];$targetKey=if($choice.PSObject.Properties['TargetKey']){[string]$choice.TargetKey}else{''};$targetName=if($choice.PSObject.Properties['NewName']){[string]$choice.NewName}else{''}
            if($action -in @('Add','Rename')){
                if(-not $targetName.Trim() -or $targetName.Trim().Length -gt 36){throw 'Use um nome de conta entre 1 e 36 caracteres.'};$targetName=$targetName.Trim()
                if(@($records|Where-Object {$_.Name -ieq $targetName}).Count){throw "Já existe uma conta chamada '$targetName'."}
                $baseKey=Get-CodexAccountKeyFromName -Name $targetName;$targetKey=$baseKey;$suffix=2
                while($reserved -contains $targetKey -or (Test-Path -LiteralPath (Join-Path $ProfilesRoot $targetKey))){$targetKey="$baseKey-$suffix";$suffix++}
                $reserved+=$targetKey;$newKeys+=$targetKey;$records+=,[pscustomobject]@{Key=$targetKey;Name=$targetName}
            } elseif($action -in @('Fill','Replace')){
                $target=@($accounts|Where-Object Key -EQ $targetKey)[0];if(-not $target){throw 'A conta de destino não existe.'}
                $existingAuth=Test-Path -LiteralPath (Join-Path (Join-Path $ProfilesRoot $targetKey) 'auth.json') -PathType Leaf
                if($action -eq 'Fill' -and $existingAuth){throw 'A conta já possui login salvo. Escolha substituir, importar com outro nome ou ignorar.'}
                if($action -eq 'Replace' -and -not $existingAuth){throw 'A conta não possui login salvo. Escolha preencher a conta existente.'}
            } else {throw "Ação de importação inválida: '$action'."}
            if($writeKeys -contains $targetKey){throw 'Duas contas do arquivo não podem gravar na mesma conta de destino.'}
            $writeKeys+=$targetKey;$operations+=,[pscustomobject]@{Key=$targetKey;Action=$action;Item=$item}
        }
        if(-not $writeKeys.Count){return @()}
        if(Test-Path -LiteralPath $transactionRoot -PathType Container){$remaining=@(Get-ChildItem -LiteralPath $transactionRoot -Force);if($remaining.Count){throw 'Há arquivos de uma importação anterior sem diário. Preserve .portable-import e conclua a recuperação antes de importar.'}}
        New-Item -ItemType Directory -Path $transactionRoot -Force|Out-Null;$createdTransactionRoot=$true;Set-CodexSecretAcl -Path $transactionRoot
        $stage=Join-Path $transactionRoot ('stage-'+[guid]::NewGuid().ToString('N'));New-Item -ItemType Directory -Path $stage -Force|Out-Null;Set-CodexSecretAcl -Path $stage
        $originalPath=Join-Path $transactionRoot 'accounts-before.json';[IO.File]::Copy($accountsPath,$originalPath,$true);Set-CodexSecretAcl -Path $originalPath;$originalHash=Get-CodexFileSha256 $originalPath
        foreach($op in $operations){
            $key=$op.Key;$authPath=Join-Path (Join-Path $ProfilesRoot $key) 'auth.json';$hadAuth=Test-Path -LiteralPath $authPath -PathType Leaf;$meta=[pscustomobject]@{existed=[bool]$hadAuth;hash=$null;backup=$null}
            if($hadAuth){$backup=Join-Path $transactionRoot ('auth-before-'+$key+'.bin');[IO.File]::Copy($authPath,$backup,$false);Set-CodexSecretAcl -Path $backup;$meta.hash=Get-CodexFileSha256 $backup;$meta.backup=[IO.Path]::GetFullPath($backup)}
            $originalAuth[$key]=$meta;$stageDir=Join-Path $stage $key;New-Item -ItemType Directory -Path $stageDir -Force|Out-Null;Set-CodexSecretAcl -Path $stageDir;$stagedAuth=Join-Path $stageDir 'auth.json';[IO.File]::WriteAllBytes($stagedAuth,$op.Item.Auth);Set-CodexSecretAcl -Path $stagedAuth
            $hash=[BitConverter]::ToString(([Security.Cryptography.SHA256]::Create()).ComputeHash($op.Item.Auth)).Replace('-','');if((Get-CodexFileSha256 $stagedAuth)-ne $hash){throw 'A autenticação preparada não passou na verificação.'};$authHashes[$key]=$hash
        }
        $journal=[pscustomobject]@{version=2;phase='prepared';accountsPath=[IO.Path]::GetFullPath($accountsPath);originalPath=[IO.Path]::GetFullPath($originalPath);originalHash=$originalHash;stage=[IO.Path]::GetFullPath($stage);keys=@($newKeys);writeKeys=@($writeKeys);authHashes=[pscustomobject]$authHashes;originalAuth=[pscustomobject]$originalAuth}
        Write-CodexAtomicJson -Value $journal -Path $journalPath;Set-CodexSecretAcl -Path $journalPath
        foreach($op in $operations){$discardAuth=$null;$destinationDir=Join-Path $ProfilesRoot $op.Key;New-Item -ItemType Directory -Path $destinationDir -Force|Out-Null;Set-CodexSecretAcl -Path $destinationDir;$destination=Join-Path $destinationDir 'auth.json';$meta=$originalAuth[$op.Key];$currentlyExists=Test-Path -LiteralPath $destination -PathType Leaf;if([bool]$currentlyExists -ne [bool]$meta.existed){throw 'A autenticação de destino mudou após a confirmação. A importação foi cancelada.'};if($meta.existed -and (Get-CodexFileSha256 $destination) -ne [string]$meta.hash){throw 'A autenticação de destino mudou após a confirmação. A importação foi cancelada.'};if(-not $meta.existed -and $op.Key -notin $newKeys -and $currentlyExists){throw 'Uma autenticação apareceu no destino. A importação foi cancelada sem sobrescrevê-la.'};$temporary="$destination.import-$([guid]::NewGuid().ToString('N')).tmp";[IO.File]::Copy((Join-Path (Join-Path $stage $op.Key) 'auth.json'),$temporary,$false);Set-CodexSecretAcl -Path $temporary;if(Test-Path -LiteralPath $destination -PathType Leaf){$discardAuth="$destination.import-discard-$([guid]::NewGuid().ToString('N')).tmp";[IO.File]::Replace($temporary,$destination,$discardAuth)}else{[IO.File]::Move($temporary,$destination)};if((Get-CodexFileSha256 $destination)-ne [string]$authHashes[$op.Key]){throw 'A autenticação importada não passou na verificação final.'};if($discardAuth -and (Test-Path -LiteralPath $discardAuth -PathType Leaf)){[IO.File]::Delete($discardAuth);$discardAuth=$null}}
        Save-CodexAccounts -Path $accountsPath -Accounts $records;$journal.phase='committed';Write-CodexAtomicJson -Value $journal -Path $journalPath;Set-CodexSecretAcl -Path $journalPath;$null=Restore-CodexPortableImportTransaction -ProfilesRoot $ProfilesRoot
        return @($operations|ForEach-Object {$_.Item.Name})
    } catch { $failure=$_;if(Test-Path -LiteralPath $journalPath -PathType Leaf){try{$null=Restore-CodexPortableImportTransaction -ProfilesRoot $ProfilesRoot}catch{throw "A importação falhou e a recuperação precisa de atenção. Preserve '$transactionRoot'. Erro: $($failure.Exception.Message) Recuperação: $($_.Exception.Message)"}}elseif($createdTransactionRoot -and (Test-Path -LiteralPath $transactionRoot -PathType Container)){Remove-Item -LiteralPath $transactionRoot -Recurse -Force};throw $failure }
    finally {foreach($item in $items){if($item.Auth){[Array]::Clear($item.Auth,0,$item.Auth.Length)}};$mutex.ReleaseMutex();$mutex.Dispose()}
}

function Import-CodexPortableAccounts {
    [CmdletBinding()] param([Parameter(Mandatory = $true)][string]$ProfilesRoot, [Parameter(Mandatory = $true)][string]$Path, [Security.SecureString]$Password, [string[]]$Names, [object[]]$Choices)
    if($Choices){return Import-CodexPortableAccountsWithChoices -ProfilesRoot $ProfilesRoot -Path $Path -Password $Password -Choices $Choices}
    $mutex = New-CodexSwitcherMutex
    $transactionRoot = Join-Path $ProfilesRoot '.portable-import'
    $stage = $null; $journalPath = Join-Path $transactionRoot 'transaction.json'
    try {
        $null = Restore-CodexPortableImportTransaction -ProfilesRoot $ProfilesRoot
        $items = @(Get-CodexPortableAuthItems -Path $Path -Password $Password)
        $selected = @($items | Where-Object { $Names -contains $_.Name })
        if (-not $selected.Count -or $selected.Count -ne @($Names | Select-Object -Unique).Count) { throw 'A seleção contém uma conta inexistente ou vazia.' }
        $accountsPath = Join-Path $ProfilesRoot 'accounts.json'
        $accounts = @(Get-CodexAccounts -Path $accountsPath)
        foreach ($item in $selected) {
            if (@($accounts | Where-Object { $_.Name -ieq $item.Name }).Count) { throw "Conflito de nome: '$($item.Name)'. Renomeie a conta existente antes da importação." }
        }
        New-Item -ItemType Directory -Path $transactionRoot -Force | Out-Null
        Set-CodexSecretAcl -Path $transactionRoot
        $stage = Join-Path $transactionRoot ('stage-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $stage -Force | Out-Null; Set-CodexSecretAcl -Path $stage
        $originalPath = Join-Path $transactionRoot 'accounts-before.json'
        [IO.File]::Copy($accountsPath, $originalPath, $true); Set-CodexSecretAcl -Path $originalPath
        $originalHash = Get-CodexFileSha256 -Path $originalPath
        $reserved = @($accounts | ForEach-Object Key)
        $records = @($accounts); $keys = @(); $authHashes = @{}
        $journal = [pscustomobject]@{ version = 1; phase = 'prepared'; accountsPath = [IO.Path]::GetFullPath($accountsPath); originalPath = [IO.Path]::GetFullPath($originalPath); originalHash = $originalHash; stage = [IO.Path]::GetFullPath($stage); keys = @(); authHashes = [pscustomobject]@{} }
        Write-CodexAtomicJson -Value $journal -Path $journalPath; Set-CodexSecretAcl -Path $journalPath
        foreach ($item in $selected) {
            $baseKey = Get-CodexAccountKeyFromName -Name $item.Name
            $key = $baseKey; $suffix = 2
            while ($reserved -contains $key -or (Test-Path -LiteralPath (Join-Path $ProfilesRoot $key))) { $key = "$baseKey-$suffix"; $suffix++ }
            $reserved += $key; $keys += $key
            $accountDir = Join-Path $stage $key; New-Item -ItemType Directory -Path $accountDir -Force | Out-Null; Set-CodexSecretAcl -Path $accountDir
            $authPath = Join-Path $accountDir 'auth.json'; [IO.File]::WriteAllBytes($authPath, $item.Auth); Set-CodexSecretAcl -Path $authPath
            $expectedAuthHash = [BitConverter]::ToString(([Security.Cryptography.SHA256]::Create()).ComputeHash($item.Auth)).Replace('-', '')
            if ((Get-CodexFileSha256 -Path $authPath) -ne $expectedAuthHash) { throw 'A autenticação preparada não passou na verificação.' }
            $authHashes[$key] = $expectedAuthHash
            $records += ,([pscustomobject]@{ Key = $key; Name = $item.Name })
        }
        foreach ($key in $keys) { if (Test-Path -LiteralPath (Join-Path $ProfilesRoot $key)) { throw 'Uma pasta de conta apareceu durante a preparação; tente novamente.' } }
        $journal.keys = @($keys); $journal.authHashes = [pscustomobject]$authHashes
        Write-CodexAtomicJson -Value $journal -Path $journalPath; Set-CodexSecretAcl -Path $journalPath
        foreach ($key in $keys) {
            $destination = Join-Path $ProfilesRoot $key
            if (Test-Path -LiteralPath $destination) { throw 'O destino de uma conta mudou durante a importação; nenhuma autenticação foi sobrescrita.' }
            [IO.Directory]::Move((Join-Path $stage $key), $destination)
        }
        Save-CodexAccounts -Path $accountsPath -Accounts $records
        $journal.phase = 'committed'; Write-CodexAtomicJson -Value $journal -Path $journalPath; Set-CodexSecretAcl -Path $journalPath
        $null = Restore-CodexPortableImportTransaction -ProfilesRoot $ProfilesRoot
        return @($selected | ForEach-Object Name)
    }
    catch {
        $failure = $_
        if (Test-Path -LiteralPath $journalPath -PathType Leaf) {
            try { $null = Restore-CodexPortableImportTransaction -ProfilesRoot $ProfilesRoot }
            catch { throw "A importação falhou e a recuperação automática precisa de atenção. Preserve '$transactionRoot'. Importação: $($failure.Exception.Message) Recuperação: $($_.Exception.Message)" }
        }
        elseif ($stage -and (Test-Path -LiteralPath $stage -PathType Container)) { Remove-Item -LiteralPath $stage -Recurse -Force }
        throw $failure
    }
    finally {
        foreach ($item in $items) { if ($item.Auth) { [Array]::Clear($item.Auth, 0, $item.Auth.Length) } }
        $mutex.ReleaseMutex(); $mutex.Dispose()
    }
}

Export-ModuleMember -Function New-CodexSwitcherMutex,Set-CodexSecretAcl,Get-CodexSwitcherState,Set-CodexAppLaunched,Set-CodexIdentityConfirmed,Set-CodexManualIdentityConfirmed,Get-CodexAccountState,Restore-CodexAuthenticationTransaction,Set-CodexAuthentication,New-CodexAccountStore,Get-CodexAccounts,Add-CodexAccountRecord,Rename-CodexAccountRecord,Remove-CodexAccountRecord,Save-CodexAuthSnapshot,Install-CodexSwitcherFiles,Resolve-CodexStoreAppId,Export-CodexPortableAccounts,Import-CodexPortableAccounts,Get-CodexPortableAccountPreview,Get-CodexPortableBundleKind,Restore-CodexPortableImportTransaction
