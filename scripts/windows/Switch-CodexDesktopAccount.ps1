[CmdletBinding()]
param(
    [string]$ProfileName,

    [switch]$AskProfile,

    [string]$DisplayName
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$profilesRoot = Join-Path $env:LOCALAPPDATA 'CodexProfiles'
$configuredCodexHome = [Environment]::GetEnvironmentVariable('CODEX_HOME', 'Process')
$sharedHome = if ($configuredCodexHome) { [IO.Path]::GetFullPath($configuredCodexHome) } else { Join-Path $env:USERPROFILE '.codex' }
$sharedAuth = Join-Path $sharedHome 'auth.json'
$doctor = Join-Path $env:USERPROFILE 'codex-doctor\codex-doctor.ps1'
$statusPath = Join-Path $profilesRoot 'switch-status.log'
$lastSelectedProfilePath = Join-Path $profilesRoot 'last-selected-profile.txt'
$activeProfilePath = Join-Path $profilesRoot 'active-profile.txt'
$pendingProfilePath = Join-Path $profilesRoot 'pending-profile.txt'
$authSwapRoot = Join-Path $profilesRoot 'auth-swap'
$accountsConfigPath = Join-Path $profilesRoot 'accounts.json'
$startedAt = Get-Date -Format o
New-Item -ItemType Directory -Path $profilesRoot -Force | Out-Null

function Save-AccountList {
    $document = [pscustomobject]@{ Version = 1; Accounts = @($script:Accounts) }
    $temporaryPath = Join-Path $profilesRoot ('.accounts-' + [guid]::NewGuid().ToString('N') + '.tmp')
    $json = ConvertTo-Json -InputObject $document -Depth 5
    try {
        [IO.File]::WriteAllText($temporaryPath, $json, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $temporaryPath -Destination $accountsConfigPath -Force -ErrorAction Stop | Out-Null
    } finally {
        if (Test-Path -LiteralPath $temporaryPath -PathType Leaf) {
            Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function Get-AccountList {
    if (Test-Path -LiteralPath $accountsConfigPath -PathType Leaf) {
        try {
            $document = [IO.File]::ReadAllText($accountsConfigPath, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
        } catch {
            throw "A lista de contas está inválida em $accountsConfigPath. Não alterei nenhuma autenticação."
        }
        if ($document.Version -ne 1 -or -not $document.Accounts) {
            throw "A lista de contas tem um formato não reconhecido: $accountsConfigPath"
        }
        $loaded = @($document.Accounts | ForEach-Object {
            $key = [string]$_.Key
            $name = ([string]$_.Name).Trim()
            if ($key -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$' -or -not $name -or $name.Length -gt 36) {
                throw "A lista de contas contém uma conta inválida: $accountsConfigPath"
            }
            [pscustomobject]@{ Key = $key; Name = $name }
        })
        if (-not $loaded.Count -or (@($loaded.Key | Select-Object -Unique).Count -ne $loaded.Count) -or
            (@($loaded.Name | ForEach-Object { $_.ToLowerInvariant() } | Select-Object -Unique).Count -ne $loaded.Count)) {
            throw "A lista de contas está vazia ou tem identificadores duplicados: $accountsConfigPath"
        }
        return $loaded
    }

    $loaded = @(
        [pscustomobject]@{ Key = 'trabalho'; Name = 'Trabalho' }
        [pscustomobject]@{ Key = 'pessoal'; Name = 'Pessoal' }
    )
    $knownNames = @{ trabalho = 'Trabalho'; pessoal = 'Pessoal'; trabalho2 = 'Trabalho 2' }
    foreach ($directory in Get-ChildItem -LiteralPath $profilesRoot -Directory -ErrorAction SilentlyContinue) {
        $key = $directory.Name.ToLowerInvariant()
        if ($key -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$' -or $key -in @('auth-swap', 'shortcut-backups') -or $loaded.Key -contains $key) { continue }
        $hasSavedAuth = Test-Path -LiteralPath (Join-Path $directory.FullName 'auth.json') -PathType Leaf
        $isLegacyInstalledAccount = $key -eq 'trabalho2'
        if (-not $hasSavedAuth -and -not $isLegacyInstalledAccount) { continue }
        $name = if ($knownNames.ContainsKey($key)) { $knownNames[$key] } else { (Get-Culture).TextInfo.ToTitleCase(($key -replace '-', ' ')) }
        $loaded += [pscustomobject]@{ Key = $key; Name = $name }
    }
    $script:Accounts = $loaded
    Save-AccountList
    return $loaded
}

function Get-AccountKeyFromName([string]$Name) {
    $normalized = $Name.Normalize([Text.NormalizationForm]::FormD)
    $normalized = [regex]::Replace($normalized, '\p{Mn}', '')
    $key = [regex]::Replace($normalized.ToLowerInvariant(), '[^a-z0-9]+', '-').Trim('-')
    if (-not $key) { $key = 'conta-' + [guid]::NewGuid().ToString('N').Substring(0, 8) }
    return $key
}

function Add-Account([string]$Name) {
    $cleanName = $Name.Trim()
    if (-not $cleanName) { throw 'Digite um nome para a conta.' }
    if ($cleanName.Length -gt 36) { throw 'Use um nome com até 36 caracteres.' }
    if (@($script:Accounts | Where-Object { [string]::Equals($_.Name, $cleanName, [StringComparison]::OrdinalIgnoreCase) }).Count -gt 0) {
        throw 'Já existe uma conta com esse nome. Escolha outro nome.'
    }
    $baseKey = Get-AccountKeyFromName -Name $cleanName
    $key = $baseKey
    $suffix = 2
    while (@($script:Accounts | Where-Object Key -EQ $key).Count -gt 0 -or
        $key -in @('auth-swap', 'shortcut-backups') -or
        (Test-Path -LiteralPath (Join-Path $profilesRoot $key) -PathType Container)) {
        $key = "$baseKey-$suffix"
        $suffix++
    }
    $account = [pscustomobject]@{ Key = $key; Name = $cleanName }
    $previousAccounts = @($script:Accounts)
    $script:Accounts = @($script:Accounts) + $account
    try {
        Save-AccountList
    } catch {
        $script:Accounts = $previousAccounts
        throw
    }
    return $account
}

function Prompt-NewAccountName {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Adicionar conta'
    $form.StartPosition = 'CenterParent'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.ShowInTaskbar = $false
    $form.ClientSize = New-Object System.Drawing.Size(390, 145)
    $label = New-Object System.Windows.Forms.Label
    $label.Text = 'Digite um nome fácil de reconhecer (ex.: Trabalho 2).'
    $label.Location = New-Object System.Drawing.Point(16, 15)
    $label.Size = New-Object System.Drawing.Size(358, 25)
    $form.Controls.Add($label)
    $nameTextBox = New-Object System.Windows.Forms.TextBox
    $nameTextBox.Location = New-Object System.Drawing.Point(16, 45)
    $nameTextBox.Size = New-Object System.Drawing.Size(358, 24)
    $form.Controls.Add($nameTextBox)
    $form.ActiveControl = $nameTextBox
    $save = New-Object System.Windows.Forms.Button
    $save.Text = 'Adicionar'
    $save.Location = New-Object System.Drawing.Point(166, 93)
    $save.Size = New-Object System.Drawing.Size(100, 34)
    $save.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $form.Controls.Add($save)
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancelar'
    $cancel.Location = New-Object System.Drawing.Point(274, 93)
    $cancel.Size = New-Object System.Drawing.Size(100, 34)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $form.Controls.Add($cancel)
    $form.AcceptButton = $save
    $form.CancelButton = $cancel
    $result = $form.ShowDialog()
    $name = if ($result -eq [System.Windows.Forms.DialogResult]::OK) { $nameTextBox.Text } else { $null }
    $form.Dispose()
    return $name
}

function Get-AccountButtonState([string]$AccountKey) {
    $authPath = Join-Path (Join-Path $profilesRoot $AccountKey) 'auth.json'
    if (Test-Path -LiteralPath $authPath -PathType Leaf) { return 'Login salvo' }

    $activeKey = $null
    if (Test-Path -LiteralPath $activeProfilePath -PathType Leaf) {
        try { $activeKey = (Get-Content -LiteralPath $activeProfilePath -Raw -ErrorAction Stop).Trim() } catch { $activeKey = $null }
    }
    if ($activeKey -eq $AccountKey -and (Test-Path -LiteralPath $sharedAuth -PathType Leaf)) { return 'Salvar login' }
    return 'Configurar'
}

function Select-Profile([string]$Prompt, [switch]$AllowAdd) {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'ChatGPT — contas'
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.ShowInTaskbar = $true
    $form.ClientSize = New-Object System.Drawing.Size(440, 455)
    $label = New-Object System.Windows.Forms.Label
    $label.Text = $Prompt
    $label.AutoSize = $false
    $label.Location = New-Object System.Drawing.Point(16, 15)
    $label.Size = New-Object System.Drawing.Size(408, 58)
    $form.Controls.Add($label)
    $accountPanel = New-Object System.Windows.Forms.FlowLayoutPanel
    $accountPanel.Location = New-Object System.Drawing.Point(16, 82)
    $accountPanel.Size = New-Object System.Drawing.Size(408, 310)
    $accountPanel.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
    $accountPanel.WrapContents = $false
    $accountPanel.AutoScroll = $true
    $form.Controls.Add($accountPanel)
    foreach ($option in $script:Accounts) {
        $button = New-Object System.Windows.Forms.Button
        $stateLabel = Get-AccountButtonState -AccountKey $option.Key
        $button.Text = "{0}  —  {1}" -f $option.Name, $stateLabel
        $button.Size = New-Object System.Drawing.Size(380, 46)
        $button.Margin = New-Object System.Windows.Forms.Padding(3, 3, 3, 4)
        $profileKey = $option.Key
        $clickHandler = { $form.Tag = $profileKey; $form.DialogResult = [System.Windows.Forms.DialogResult]::OK; $form.Close() }.GetNewClosure()
        $button.Add_Click($clickHandler)
        $accountPanel.Controls.Add($button)
    }
    if ($AllowAdd) {
        $addButton = New-Object System.Windows.Forms.Button
        $addButton.Text = '+ Adicionar conta'
        $addButton.Size = New-Object System.Drawing.Size(380, 42)
        $addButton.Margin = New-Object System.Windows.Forms.Padding(3, 5, 3, 3)
        $addHandler = {
            $newName = Prompt-NewAccountName
            if (-not $newName) { return }
            try {
                $newAccount = Add-Account -Name $newName
                $form.Tag = $newAccount.Key
                $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
                $form.Close()
            } catch {
                [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Não foi possível adicionar a conta', 'OK', 'Warning') | Out-Null
            }
        }.GetNewClosure()
        $addButton.Add_Click($addHandler)
        $accountPanel.Controls.Add($addButton)
    }
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancelar'
    $cancel.Location = New-Object System.Drawing.Point(312, 405)
    $cancel.Size = New-Object System.Drawing.Size(112, 34)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $form.Controls.Add($cancel)
    $form.CancelButton = $cancel
    $null = $form.ShowDialog()
    $selected = $form.Tag
    $form.Dispose()
    if ($selected -and @($script:Accounts | Where-Object Key -EQ $selected).Count -gt 0) { return [string]$selected }
    return $null
}

try {
    $script:Accounts = @(Get-AccountList)
} catch {
    [System.Windows.Forms.MessageBox]::Show(
        "Não foi possível carregar a lista de contas.`n`n$($_.Exception.Message)",
        'Não foi possível abrir o alternador', 'OK', 'Error') | Out-Null
    exit 1
}
if (-not $ProfileName) {
    $ProfileName = Select-Profile -Prompt "Escolha uma conta. Na primeira vez, entre nela pelo ChatGPT normal." -AllowAdd
    if (-not $ProfileName) { exit 0 }
}
if (@($script:Accounts | Where-Object Key -EQ $ProfileName).Count -eq 0) {
    [System.Windows.Forms.MessageBox]::Show(
        "A conta '$ProfileName' não está cadastrada. Abra Codex Alternar Conta e escolha uma conta da lista.",
        'Conta não encontrada', 'OK', 'Warning') | Out-Null
    exit 1
}
$profileLabel = [string](@($script:Accounts | Where-Object Key -EQ $ProfileName)[0].Name)
$profileAuthPath = Join-Path (Join-Path $profilesRoot $ProfileName) 'auth.json'
$profileNeedsFirstLogin = -not (Test-Path -LiteralPath $profileAuthPath -PathType Leaf)
$activeProfileBeforeSwitch = $null
if (Test-Path -LiteralPath $activeProfilePath -PathType Leaf) {
    try { $activeProfileBeforeSwitch = (Get-Content -LiteralPath $activeProfilePath -Raw -ErrorAction Stop).Trim() } catch { $activeProfileBeforeSwitch = $null }
}
$profileHasUnsavedLogin = $profileNeedsFirstLogin -and $activeProfileBeforeSwitch -eq $ProfileName -and (Test-Path -LiteralPath $sharedAuth -PathType Leaf)
$profileNeedsSetup = $profileNeedsFirstLogin -and -not $profileHasUnsavedLogin
Add-Content -LiteralPath $statusPath -Value "$startedAt Begin switch to $ProfileName"
$mutex = [Threading.Mutex]::new($false, 'Local\CodexProfiles.AuthOnlySwitcher')
$mutexHeld = $false
function Show-Info([string]$Message, [string]$Title='ChatGPT — configurar conta') {
    [System.Windows.Forms.MessageBox]::Show($Message, $Title, 'OK', 'Information') | Out-Null
}
function Get-FileSha256([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Não encontrei o arquivo para verificar: $Path" }
    $stream = [IO.File]::OpenRead($Path)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $digest = $sha.ComputeHash($stream)
        return [BitConverter]::ToString($digest).Replace('-', '')
    } finally {
        $sha.Dispose()
        $stream.Dispose()
    }
}
function Copy-AuthFileSafely([string]$SourcePath, [string]$DestinationPath, [string]$ProfileKey) {
    if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) { throw "Não encontrei o arquivo de autenticação da origem: $SourcePath" }
    $destinationDirectory = Split-Path -Parent $DestinationPath
    New-Item -ItemType Directory -Path $destinationDirectory -Force | Out-Null

    $sourceHash = Get-FileSha256 -Path $SourcePath
    if (Test-Path -LiteralPath $DestinationPath -PathType Leaf) {
        $destinationHash = Get-FileSha256 -Path $DestinationPath
        if ($sourceHash -eq $destinationHash) { return }
    }

    $temporaryPath = Join-Path $destinationDirectory ('.auth-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        Copy-Item -LiteralPath $SourcePath -Destination $temporaryPath -ErrorAction Stop
        $temporaryHash = Get-FileSha256 -Path $temporaryPath
        if ($temporaryHash -ne $sourceHash) { throw 'A cópia temporária da autenticação não passou na verificação de integridade.' }

        if (Test-Path -LiteralPath $DestinationPath -PathType Leaf) {
            $backupDirectory = Join-Path $authSwapRoot 'backups'
            New-Item -ItemType Directory -Path $backupDirectory -Force | Out-Null
            $backupPath = Join-Path $backupDirectory ("{0}-auth-{1}.json" -f $ProfileKey, (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
            Copy-Item -LiteralPath $DestinationPath -Destination $backupPath -ErrorAction Stop
            $oldHash = Get-FileSha256 -Path $DestinationPath
            $backupHash = Get-FileSha256 -Path $backupPath
            if ($oldHash -ne $backupHash) { throw 'O backup da autenticação anterior não passou na verificação de integridade.' }
            Remove-Item -LiteralPath $DestinationPath -Force -ErrorAction Stop
        }

        Move-Item -LiteralPath $temporaryPath -Destination $DestinationPath -ErrorAction Stop
        $installedHash = Get-FileSha256 -Path $DestinationPath
        if ($installedHash -ne $sourceHash) { throw 'O arquivo de autenticação instalado não passou na verificação de integridade.' }
    } finally {
        if (Test-Path -LiteralPath $temporaryPath -PathType Leaf) {
            Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
        }
    }
}
function Get-ActiveProfileKey {
    $key = $null
    if (Test-Path -LiteralPath $activeProfilePath -PathType Leaf) {
        $key = (Get-Content -LiteralPath $activeProfilePath -Raw -ErrorAction Stop).Trim()
    }
    if ($key -notin @($script:Accounts | ForEach-Object Key) -and (Test-Path -LiteralPath $sharedAuth -PathType Leaf)) {
        $key = Select-Profile -Prompt 'Qual conta estava aberta antes de fechar o ChatGPT?'
        if (-not $key) { throw 'Não identifiquei a conta de origem; não alterei a autenticação compartilhada.' }
    }
    return $key
}
function Switch-SharedAuthentication([string]$TargetKey) {
    $sourceKey = Get-ActiveProfileKey
    if ((Test-Path -LiteralPath $sharedAuth -PathType Leaf) -and $sourceKey) {
        $sourceSnapshot = Join-Path (Join-Path $profilesRoot $sourceKey) 'auth.json'
        $currentHash = Get-FileSha256 -Path $sharedAuth
        $matchingOtherProfiles = @()
        foreach ($otherKey in @($script:Accounts | ForEach-Object Key)) {
            if ($otherKey -eq $sourceKey) { continue }
            $otherSnapshot = Join-Path (Join-Path $profilesRoot $otherKey) 'auth.json'
            if ((Test-Path -LiteralPath $otherSnapshot -PathType Leaf) -and (Get-FileSha256 -Path $otherSnapshot) -eq $currentHash) {
                $matchingOtherProfiles += $otherKey
            }
        }
        if ($matchingOtherProfiles.Count -gt 0) {
            Add-Content -LiteralPath $statusPath -Value "$(Get-Date -Format o) Skipped auth snapshot for $sourceKey because it matches $($matchingOtherProfiles -join ',')"
        } else {
            Copy-AuthFileSafely -SourcePath $sharedAuth -DestinationPath $sourceSnapshot -ProfileKey $sourceKey
            Add-Content -LiteralPath $statusPath -Value "$(Get-Date -Format o) Saved active auth snapshot for $sourceKey"
        }
    }

    $targetSnapshot = Join-Path (Join-Path $profilesRoot $TargetKey) 'auth.json'
    $targetSnapshotUsable = Test-Path -LiteralPath $targetSnapshot -PathType Leaf
    if ($targetSnapshotUsable) {
        $targetHash = Get-FileSha256 -Path $targetSnapshot
        $matchingOtherProfiles = @()
        foreach ($otherKey in @($script:Accounts | ForEach-Object Key)) {
            if ($otherKey -eq $TargetKey) { continue }
            $otherSnapshot = Join-Path (Join-Path $profilesRoot $otherKey) 'auth.json'
            if ((Test-Path -LiteralPath $otherSnapshot -PathType Leaf) -and (Get-FileSha256 -Path $otherSnapshot) -eq $targetHash) {
                $matchingOtherProfiles += $otherKey
            }
        }
        if ($matchingOtherProfiles.Count -gt 0) {
            $quarantineDirectory = Join-Path $authSwapRoot 'quarantine'
            New-Item -ItemType Directory -Path $quarantineDirectory -Force | Out-Null
            $quarantinedSnapshot = Join-Path $quarantineDirectory ("{0}-auth-matches-{1}-{2}.json" -f $TargetKey, ($matchingOtherProfiles -join '-'), (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
            Move-Item -LiteralPath $targetSnapshot -Destination $quarantinedSnapshot -ErrorAction Stop
            $targetSnapshotUsable = $false
            Add-Content -LiteralPath $statusPath -Value "$(Get-Date -Format o) Quarantined duplicate auth snapshot for $TargetKey matching $($matchingOtherProfiles -join ',')"
        }
    }
    if ($targetSnapshotUsable) {
        Copy-AuthFileSafely -SourcePath $targetSnapshot -DestinationPath $sharedAuth -ProfileKey $TargetKey
        Add-Content -LiteralPath $statusPath -Value "$(Get-Date -Format o) Installed auth snapshot for $TargetKey"
    } elseif (Test-Path -LiteralPath $sharedAuth -PathType Leaf) {
        if (-not $sourceKey) { throw 'Não consegui preservar a autenticação atual; não vou removê-la para iniciar uma conta nova.' }
        $sourceSnapshot = Join-Path (Join-Path $profilesRoot $sourceKey) 'auth.json'
        if (-not (Test-Path -LiteralPath $sourceSnapshot -PathType Leaf)) { throw 'A autenticação atual não está salva no perfil de origem; não vou removê-la.' }
        $sharedHash = Get-FileSha256 -Path $sharedAuth
        $savedHash = Get-FileSha256 -Path $sourceSnapshot
        if ($sharedHash -ne $savedHash) { throw 'A autenticação atual difere do snapshot de origem; não vou removê-la sem uma cópia verificada.' }
        Remove-Item -LiteralPath $sharedAuth -Force -ErrorAction Stop
        Add-Content -LiteralPath $statusPath -Value "$(Get-Date -Format o) Cleared shared auth for first login to $TargetKey after verified source snapshot"
    }
}
function Get-ChatGptDesktopProcesses {
    $rows = @(Get-CimInstance Win32_Process -Filter "Name='ChatGPT.exe' OR Name='Codex.exe'" -ErrorAction Stop)
    $chatGptRows = @($rows | Where-Object Name -EQ 'ChatGPT.exe')
    $appRoots = @($chatGptRows | Where-Object ExecutablePath | ForEach-Object { [IO.Path]::GetDirectoryName($_.ExecutablePath) } | Select-Object -Unique)
    $appRows = @($chatGptRows)
    foreach ($row in @($rows | Where-Object Name -EQ 'Codex.exe')) {
        $isAppHelper = $false
        if ($row.ExecutablePath) {
            foreach ($root in $appRoots) {
                if ($row.ExecutablePath.StartsWith(($root.TrimEnd('\') + '\'), [StringComparison]::OrdinalIgnoreCase)) {
                    $isAppHelper = $true
                    break
                }
            }
            if (-not $appRoots.Count -and $row.ExecutablePath -match '\\app\\resources\\') { $isAppHelper = $true }
        }
        if ($isAppHelper) { $appRows += $row }
    }
    $ids = @($appRows | Select-Object -ExpandProperty ProcessId -Unique)
    @($ids | ForEach-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
}
try {
    if (-not $mutex.WaitOne(0)) { throw 'Já existe uma troca em andamento. Aguarde alguns segundos e tente de novo.' }
    $mutexHeld = $true

    $processes = @(Get-ChatGptDesktopProcesses)
    if ($processes.Count -gt 0) {
        $closePrompt = if ($profileNeedsSetup) {
            "A conta $profileLabel ainda precisa do primeiro login. Para prepará-la, preciso fechar o ChatGPT aberto. Posso fechar agora?"
        } elseif ($profileHasUnsavedLogin) {
            "O login de $profileLabel ainda não foi salvo no alternador. Para salvá-lo, preciso fechar o ChatGPT aberto. Posso fechar agora?"
        } else {
            "Para alternar para $profileLabel, preciso fechar o ChatGPT aberto. Posso fechar agora?"
        }
        $choice = [System.Windows.Forms.MessageBox]::Show($closePrompt, 'Fechar o ChatGPT', 'YesNo', 'Warning', 'Button2')
        if ($choice -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        Add-Content -LiteralPath $statusPath -Value "$(Get-Date -Format o) User approved graceful app close"
        foreach ($process in $processes) {
            if ($process.MainWindowHandle -ne 0) { $null = $process.CloseMainWindow() }
        }
        $deadline = (Get-Date).AddSeconds(30)
        do {
            Start-Sleep -Milliseconds 500
            $processes = @(Get-ChatGptDesktopProcesses)
        } while ($processes.Count -gt 0 -and (Get-Date) -lt $deadline)
        if ($processes.Count -gt 0) {
            $choice = [System.Windows.Forms.MessageBox]::Show(
                'O ChatGPT continua aberto. Encerrar à força pode fazer você perder alterações que ainda não foram salvas. Quer encerrar o app agora?',
                'O ChatGPT não fechou', 'YesNo', 'Warning', 'Button2')
            if ($choice -ne [System.Windows.Forms.DialogResult]::Yes) { return }
            Add-Content -LiteralPath $statusPath -Value "$(Get-Date -Format o) User approved force close"
            $processes | Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 3
            $processes = @(Get-ChatGptDesktopProcesses)
            if ($processes.Count -gt 0) { throw 'O ChatGPT continua aberto. A autenticação não foi trocada; feche o app e tente de novo.' }
        }
    }

    # Read-only health gate: never parse or rewrite this file here.
    $statePath = Join-Path $sharedHome '.codex-global-state.json'
    $state = Get-Item -LiteralPath $statePath -Force -ErrorAction SilentlyContinue
    $stateBackup = Get-Item -LiteralPath "$statePath.bak" -Force -ErrorAction SilentlyContinue
    $stateMB = if ($state) { [math]::Round($state.Length / 1MB, 1) } else { 0 }
    $stateBackupMB = if ($stateBackup) { [math]::Round($stateBackup.Length / 1MB, 1) } else { 0 }
    $tempFiles = @(Get-ChildItem -LiteralPath $sharedHome -Force -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -like '*codex-global-state.json*' -and $_.Name -ne '.codex-global-state.json' -and $_.Name -ne '.codex-global-state.json.bak' })
    if ($stateMB -ge 50 -or $stateBackupMB -ge 50 -or $tempFiles.Count -gt 0) {
        Add-Content -LiteralPath $statusPath -Value "$(Get-Date -Format o) Health gate blocked: stateMB=$stateMB backupMB=$stateBackupMB tempCount=$($tempFiles.Count)"
        $detail = "Estado global: $stateMB MB; backup .bak: $stateBackupMB MB; temporários: $($tempFiles.Count)."
        $choice = [System.Windows.Forms.MessageBox]::Show(
            "$detail`n`nO estado local precisa de revisão antes da troca. O codex-doctor fará uma cópia de segurança e colocará os arquivos identificados em quarentena. Isso pode redefinir a organização de projetos, abas e itens fixados. Ele também fecha o ChatGPT à força. Quer executar a correção agora?",
            'Revisar o estado local', 'YesNo', 'Warning', 'Button2')
        if ($choice -eq [System.Windows.Forms.DialogResult]::Yes) {
            if (-not (Test-Path -LiteralPath $doctor -PathType Leaf)) { throw "Não encontrei o codex-doctor em $doctor" }
            Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',"`"$doctor`"",'-Fix') -WorkingDirectory (Split-Path -Parent $doctor)
        }
        return
    }

    if (-not (Test-Path -LiteralPath $sharedHome -PathType Container)) {
        New-Item -ItemType Directory -Path $sharedHome -Force | Out-Null
    }

    Switch-SharedAuthentication -TargetKey $ProfileName
    Set-Content -LiteralPath $activeProfilePath -Value $ProfileName -Encoding ASCII
    Set-Content -LiteralPath $lastSelectedProfilePath -Value $ProfileName -Encoding ASCII
    if (Test-Path -LiteralPath $pendingProfilePath) {
        Remove-Item -LiteralPath $pendingProfilePath -Force
    }
    Add-Content -LiteralPath $statusPath -Value "$(Get-Date -Format o) Authentication switched for $ProfileName; waiting for normal ChatGPT shortcut"

    $profileAuthSaved = Test-Path -LiteralPath $profileAuthPath -PathType Leaf
    if ($profileNeedsFirstLogin -and $profileAuthSaved) {
        Show-Info "Login de $profileLabel salvo. Agora abra o ChatGPT pelo seu atalho habitual."
    } elseif (-not $profileAuthSaved) {
        Show-Info "O primeiro acesso de $profileLabel está preparado. Abra o ChatGPT pelo seu atalho habitual e entre na conta correspondente a esse nome. Depois, feche o ChatGPT e clique novamente em $profileLabel no alternador para salvar o login."
    } else {
        Show-Info "Autenticação alternada para $profileLabel. Agora abra o ChatGPT pelo seu atalho habitual."
    }
}
catch {
    Add-Content -LiteralPath $statusPath -Value "$(Get-Date -Format o) ERROR: $($_.Exception.Message)"
    $errorMessage = "A troca foi interrompida.`n`n$($_.Exception.Message)`n`nConsulte o log em: $statusPath"
    [System.Windows.Forms.MessageBox]::Show($errorMessage, 'Não foi possível alternar a conta', 'OK', 'Error') | Out-Null
    exit 1
}
finally {
    if ($mutexHeld) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
