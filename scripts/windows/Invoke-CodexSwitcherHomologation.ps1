#requires -Version 5.1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$sourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$coreModule = Join-Path $sourceRoot 'src\CodexProfiles\CodexSwitcherCore.psm1'
$profilesRoot = Join-Path $env:LOCALAPPDATA 'CodexProfiles'
$sharedHome = Join-Path $env:USERPROFILE '.codex'
$accountsPath = Join-Path $profilesRoot 'accounts.json'
$installer = Join-Path $sourceRoot 'scripts\windows\Install-CodexDesktopProfiles.ps1'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$backupRoot = Join-Path (Join-Path $env:LOCALAPPDATA 'CodexSwitcher-Homologation') $stamp
$logPath = Join-Path $backupRoot 'homologation.log'
$reserveBytes = 1GB
$phase = 'preparação'
$runSucceeded = $false
$runCancelled = $false
$runError = $null
$backupMutex = $null

Import-Module $coreModule -Force -DisableNameChecking

function Write-RunLog([string]$Message) {
    $line = '{0}  {1}{2}' -f [DateTime]::UtcNow.ToString('o'), $Message, [Environment]::NewLine
    [IO.File]::AppendAllText($logPath, $line, (New-Object System.Text.UTF8Encoding($false)))
}

function Assert-ApplicationsClosed {
    $running = @(Get-Process -Name ChatGPT,Codex -ErrorAction SilentlyContinue)
    if ($running.Count -gt 0) {
        $counts = ($running | Group-Object ProcessName | ForEach-Object { '{0}={1}' -f $_.Name,$_.Count }) -join ', '
        throw "ChatGPT/Codex ainda está em execução ($counts). Feche os aplicativos normalmente e rode este script novamente. Nada foi encerrado pelo script."
    }
}

function Add-SelectedFile([string]$Path, [string]$Bucket) {
    $exists = Test-Path -LiteralPath $Path -PathType Leaf
    $script:selected.Add([pscustomobject]@{ Path=$Path; Bucket=$Bucket; Directory=$false; Exists=[bool]$exists })
}

function Add-SelectedDirectory([string]$Path, [string]$Bucket) {
    $exists = Test-Path -LiteralPath $Path -PathType Container
    $script:selected.Add([pscustomobject]@{ Path=$Path; Bucket=$Bucket; Directory=$true; Exists=[bool]$exists })
}

try {
    New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
    $icacls = Join-Path $env:SystemRoot 'System32\icacls.exe'
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    & $icacls $backupRoot '/inheritance:r' '/grant:r' "*${sid}:(OI)(CI)F" '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Não foi possível restringir as permissões da pasta local de homologação.' }
    Write-RunLog 'Início do procedimento; nenhuma autenticação foi lida para exibição.'

    $phase = 'verificação de processos'
    Assert-ApplicationsClosed
    Write-Host 'ChatGPT e Codex estão fechados.' -ForegroundColor Green
    $ready = Read-Host 'Confirme que não há trabalhos ativos e que quer iniciar o backup digitando BACKUP'
    if ($ready -cne 'BACKUP') {
        $runCancelled = $true
        Write-RunLog 'Cancelado pelo usuário antes da cópia; nenhum dado de autenticação foi copiado.'
        Write-Host "Cancelado. Registro local: $logPath"
        return
    }

    $phase = 'bloqueio de alterações do alternador'
    $backupMutex = New-CodexSwitcherMutex
    Write-RunLog 'Mutex do alternador adquirido para manter cadastro e autenticações estáveis durante o backup.'

    $phase = 'validação do cadastro'
    if (-not (Test-Path -LiteralPath $accountsPath -PathType Leaf)) { throw 'accounts.json não existe. O backup foi interrompido para evitar uma migração ambígua.' }
    $accountDocument = [IO.File]::ReadAllText($accountsPath, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
    if ($accountDocument.Version -ne 1 -or -not $accountDocument.Accounts) { throw 'accounts.json não pôde ser validado; backup e instalação cancelados.' }
    if (-not (Test-Path -LiteralPath $installer -PathType Leaf)) { throw 'O instalador não está presente neste checkout.' }

    $script:selected = New-Object 'System.Collections.Generic.List[object]'
    $script:manifest = New-Object 'System.Collections.Generic.List[object]'
    Add-SelectedFile $accountsPath 'profiles'
    Add-SelectedFile (Join-Path $profilesRoot 'switcher-state.json') 'profiles'
    Add-SelectedFile (Join-Path $profilesRoot 'auth-swap\transaction.json') 'profiles'
    Add-SelectedFile (Join-Path $profilesRoot 'auth-swap\base-auth-recovery.json') 'profiles'
    Add-SelectedDirectory (Join-Path $profilesRoot '.portable-import') 'profiles'
    Add-SelectedFile (Join-Path $profilesRoot '.app.update.json') 'profiles'
    Add-SelectedDirectory (Join-Path $profilesRoot 'app') 'profiles'

    foreach ($pattern in @(
        [pscustomobject]@{Path=$profilesRoot;Filter='accounts.json*'},
        [pscustomobject]@{Path=$profilesRoot;Filter='switcher-state.json*'},
        [pscustomobject]@{Path=(Join-Path $profilesRoot 'auth-swap');Filter='transaction.json*'},
        [pscustomobject]@{Path=(Join-Path $profilesRoot 'auth-swap');Filter='base-auth-recovery.json*'},
        [pscustomobject]@{Path=$profilesRoot;Filter='.app.update.json*'}
    )) {
        foreach ($file in @(Get-ChildItem -LiteralPath $pattern.Path -Filter $pattern.Filter -File -Force -ErrorAction SilentlyContinue)) {
            Add-SelectedFile $file.FullName 'profiles'
        }
    }
    $script:manifest.Add([pscustomobject]@{Source=$profilesRoot;Bucket='profiles';Directory=$true;Existed=[bool](Test-Path -LiteralPath $profilesRoot -PathType Container);Backup=$null;Bytes=$null})
    $authSwapRoot = Join-Path $profilesRoot 'auth-swap'
    $script:manifest.Add([pscustomobject]@{Source=$authSwapRoot;Bucket='profiles';Directory=$true;Existed=[bool](Test-Path -LiteralPath $authSwapRoot -PathType Container);Backup=$null;Bytes=$null})

    $accountKeys = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($account in $accountDocument.Accounts) {
        $key = [string]$account.Key
        if ($key -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$') { throw 'accounts.json contém uma chave inválida; backup e instalação cancelados.' }
        $null = $accountKeys.Add($key)
    }
    foreach ($directory in @(Get-ChildItem -LiteralPath $profilesRoot -Directory -Force -ErrorAction SilentlyContinue)) {
        $key = $directory.Name
        if ($key -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$' -or $key -in @('app','auth-swap','shortcut-backups')) { continue }
        $null = $accountKeys.Add($key)
    }
    foreach ($key in $accountKeys) {
        $folder = Join-Path $profilesRoot $key
        $script:manifest.Add([pscustomobject]@{Source=$folder;Bucket='profiles';Directory=$true;Existed=[bool](Test-Path -LiteralPath $folder -PathType Container);Backup=$null;Bytes=$null})
        foreach ($file in @(Get-ChildItem -LiteralPath $folder -Filter 'auth.json*' -File -Force -ErrorAction SilentlyContinue | Where-Object Name -NE 'auth.json.lock')) {
            Add-SelectedFile $file.FullName 'profiles'
        }
    }
    foreach ($file in @(Get-ChildItem -LiteralPath $sharedHome -Filter 'auth.json*' -File -Force -ErrorAction SilentlyContinue | Where-Object Name -NE 'auth.json.lock')) {
        Add-SelectedFile $file.FullName 'codex-home'
    }
    foreach ($folder in @((Join-Path $authSwapRoot 'backups'),(Join-Path $authSwapRoot 'quarantine'))) {
        Add-SelectedDirectory $folder 'profiles'
    }
    foreach ($filter in @('.app.backup-*','.app.stage-*','.app.failed-*')) {
        foreach ($item in @(Get-ChildItem -LiteralPath $profilesRoot -Filter $filter -Force -ErrorAction SilentlyContinue)) {
            if ($item.PSIsContainer) { Add-SelectedDirectory $item.FullName 'profiles' }
            else { Add-SelectedFile $item.FullName 'profiles' }
        }
    }
    Add-SelectedFile (Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'Codex Alternar Conta.lnk') 'shortcut-desktop'
    Add-SelectedFile (Join-Path ([Environment]::GetFolderPath('Programs')) 'Codex Profiles\Codex Alternar Conta.lnk') 'shortcut-start-menu'

    $unique = @{}
    [long]$requiredBytes = 0
    foreach ($entry in $script:selected) {
        $unique[$entry.Path.ToLowerInvariant()] = $entry
        if (-not $entry.Exists) { continue }
        if ($entry.Directory) {
            $measure = Get-ChildItem -LiteralPath $entry.Path -Force -Recurse -File -ErrorAction Stop | Measure-Object Length -Sum
            $requiredBytes += [long]$measure.Sum
        }
        else { $requiredBytes += [long](Get-Item -LiteralPath $entry.Path -Force).Length }
    }
    $drive = New-Object IO.DriveInfo([IO.Path]::GetPathRoot($backupRoot))
    if ($drive.AvailableFreeSpace -lt ($requiredBytes + $reserveBytes)) {
        throw ('Espaço insuficiente: o backup requer cerca de {0:N1} KiB e deve preservar 1 GiB livre.' -f ($requiredBytes / 1KB))
    }
    Write-RunLog ('Escopo calculado: {0} bytes e reserva de 1 GiB; espaço livre suficiente.' -f $requiredBytes)

    $phase = 'prévia do instalador'
    Write-Host 'Conferindo o destino do instalador com -WhatIf...' -ForegroundColor Cyan
    & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoProfile -ExecutionPolicy Bypass -File $installer -WhatIf
    if ($LASTEXITCODE -ne 0) { throw "A prévia do instalador falhou (código $LASTEXITCODE)." }
    Write-RunLog 'Prévia -WhatIf do instalador concluída sem erro.'

    $phase = 'cópia e verificação do backup'
    Write-Host ('Criando backup direcionado (~{0:N1} KiB)...' -f ($requiredBytes / 1KB)) -ForegroundColor Cyan
    foreach ($entry in $unique.Values) {
        $backupPath = $null
        if ($entry.Exists) {
            $relative = if ($entry.Bucket -eq 'codex-home') { $entry.Path.Substring($sharedHome.Length).TrimStart('\') }
                elseif ($entry.Bucket -like 'shortcut-*') { Split-Path -Leaf $entry.Path }
                else { $entry.Path.Substring($profilesRoot.Length).TrimStart('\') }
            $backupPath = Join-Path (Join-Path $backupRoot $entry.Bucket) $relative
            New-Item -ItemType Directory -Path (Split-Path -Parent $backupPath) -Force | Out-Null
            if ($entry.Directory) {
                & (Join-Path $env:SystemRoot 'System32\robocopy.exe') $entry.Path $backupPath /E /COPY:DAT /DCOPY:DAT /R:1 /W:1 /XJ /NFL /NDL /NJH /NJS /NP | Out-Null
                if ($LASTEXITCODE -ge 8) { throw 'Robocopy falhou ao preservar um diretório selecionado; a instalação não será iniciada.' }
                $sourceFiles = @(Get-ChildItem -LiteralPath $entry.Path -Force -Recurse -File -ErrorAction Stop)
                $copiedFiles = @(Get-ChildItem -LiteralPath $backupPath -Force -Recurse -File -ErrorAction Stop)
                if ($sourceFiles.Count -ne $copiedFiles.Count) { throw 'A contagem de arquivos de um diretório não confere; a instalação não será iniciada.' }
                foreach ($file in $sourceFiles) {
                    $relativeFile = $file.FullName.Substring($entry.Path.Length).TrimStart('\')
                    $copyFile = Join-Path $backupPath $relativeFile
                    if (-not (Test-Path -LiteralPath $copyFile -PathType Leaf)) { throw 'Faltou um arquivo no backup; a instalação não será iniciada.' }
                    if ((Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $copyFile -Algorithm SHA256).Hash) {
                        throw 'A verificação SHA-256 de um arquivo do backup falhou; a instalação não será iniciada.'
                    }
                }
            }
            else {
                Copy-Item -LiteralPath $entry.Path -Destination $backupPath
                if ((Get-FileHash -LiteralPath $entry.Path -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $backupPath -Algorithm SHA256).Hash) {
                    throw 'A verificação SHA-256 de um arquivo do backup falhou; a instalação não será iniciada.'
                }
            }
        }
        $bytes = if ($entry.Exists -and -not $entry.Directory) { (Get-Item -LiteralPath $entry.Path -Force).Length } else { $null }
        $script:manifest.Add([pscustomobject]@{Source=$entry.Path;Bucket=$entry.Bucket;Directory=$entry.Directory;Existed=$entry.Exists;Backup=$backupPath;Bytes=$bytes})
    }
    $manifestPath = Join-Path $backupRoot 'manifest.json'
    $script:manifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $manifestPath -Encoding UTF8
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw 'O manifesto do backup não foi gravado; a instalação não será iniciada.' }
    $verifiedManifest = @(Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json -ErrorAction Stop)
    if ($verifiedManifest.Count -ne $script:manifest.Count) { throw 'O manifesto do backup não passou na verificação; a instalação não será iniciada.' }
    Write-RunLog ('Backup copiado e verificado: {0:N1} KiB; SHA-256 validado em todos os arquivos.' -f ($requiredBytes / 1KB))

    $backupMutex.ReleaseMutex()
    $backupMutex.Dispose()
    $backupMutex = $null
    Write-RunLog 'Backup concluído; mutex liberado antes da aprovação da instalação.'

    $phase = 'confirmação antes da instalação'
    Assert-ApplicationsClosed
    Write-Host "Backup verificado: $backupRoot" -ForegroundColor Green
    Write-Host "Manifesto e registro: $backupRoot" -ForegroundColor Green
    Write-Host 'A instalação só começa após você digitar INSTALAR.' -ForegroundColor Yellow
    $approval = Read-Host 'Digite INSTALAR para prosseguir; qualquer outro valor mantém apenas o backup'
    if ($approval -cne 'INSTALAR') {
        $runCancelled = $true
        Write-RunLog 'Instalação não aprovada; backup verificado preservado.'
        Write-Host "Nenhuma instalação foi feita. Backup preservado em: $backupRoot"
        Write-Host "Registro: $logPath"
        return
    }

    $phase = 'instalação'
    Assert-ApplicationsClosed
    Write-RunLog 'Instalação aprovada pelo usuário; iniciando instalador.'
    & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoProfile -ExecutionPolicy Bypass -File $installer
    if ($LASTEXITCODE -ne 0) { throw "O instalador terminou com código $LASTEXITCODE. O backup verificado foi mantido." }
    Write-RunLog 'Instalador concluiu sem erro. A versão anterior e os atalhos estão preservados no backup direcionado.'
    $runSucceeded = $true
    Write-Host 'Homologação instalada. Abra o novo atalho e confirme pessoalmente a conta.' -ForegroundColor Green
    Write-Host "Backup: $backupRoot"
    Write-Host "Registro: $logPath"
    Write-Host "Rollback: consulte a seção 3 de $sourceRoot\docs\Homologacao-Local.md"
}
catch {
    $runError = $_
    try { Write-RunLog ('FALHA na etapa "{0}": {1}' -f $phase,$_.Exception.Message) } catch { }
    Write-Host ('Procedimento interrompido com segurança na etapa: {0}' -f $phase) -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    Write-Host "Não houve encerramento automático. Preserve qualquer backup parcial em: $backupRoot"
    Write-Host "Registro local (se criado): $logPath"
    Write-Host 'Não abra o alternador se a etapa de instalação não tiver concluído. Para recuperação, siga a seção 3 do roteiro docs\Homologacao-Local.md.'
}
finally {
    if ($backupMutex) { try { $backupMutex.ReleaseMutex() } catch { }; $backupMutex.Dispose() }
    if (-not $runSucceeded -and -not $runCancelled -and -not $runError) {
        try { Write-RunLog ('Procedimento interrompido durante a etapa "{0}"; nenhum instalador foi chamado antes de backup verificado e aprovação.' -f $phase) } catch { }
    }
}

if ($runError) { exit 1 }
