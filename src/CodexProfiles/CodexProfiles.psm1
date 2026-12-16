Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:CodexSharedProjectMetadataKeys = @(
    'project-appearances',
    'sidebar-project-thread-orders',
    'thread-project-assignments',
    'thread-project-membership-host-ids',
    'thread-projectless-output-directories',
    'thread-workspace-root-hints',
    'projectless-thread-ids',
    'selected-project',
    'app-server-project-id-by-legacy-project-id-by-host',
    'app-server-projects-migration-by-host'
)
$script:CodexSharedOwnerProjectMetadataKeys = @(
    'selected-project',
    'app-server-projects-migration-by-host',
    'thread-workspace-root-hints',
    'thread-projectless-output-directories'
)

function ConvertTo-CodexProfileKey {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfileName
    )

    $key = $ProfileName.Trim().ToLowerInvariant()
    if (-not $key) {
        throw 'Informe um nome de perfil.'
    }

    $key = [regex]::Replace($key, '[^a-z0-9]+', '-')
    $key = $key.Trim('-')

    if (-not $key) {
        throw "ProfileName '$ProfileName' does not contain any usable characters."
    }

    return $key
}

function Expand-CodexProfileNames {
    [CmdletBinding()]
    param(
        [string[]]$ProfileName
    )

    $expanded = foreach ($value in $ProfileName) {
        if ($null -eq $value) {
            continue
        }

        foreach ($segment in ($value -split ',')) {
            $trimmed = $segment.Trim()
            if ($trimmed) {
                $trimmed
            }
        }
    }

    if (-not $expanded) {
        throw 'Informe pelo menos um perfil para instalar.'
    }

    return $expanded
}

function Get-CodexDesktopPackage {
    [CmdletBinding()]
    param()

    $package = Get-AppxPackage OpenAI.Codex | Sort-Object Version -Descending | Select-Object -First 1
    if (-not $package) {
        throw 'Não encontrei o app ChatGPT da Microsoft Store. Instale-o pela loja e tente novamente.'
    }

    $appDirectory = Join-Path $package.InstallLocation 'app'
    $exePath = Join-Path $appDirectory 'ChatGPT.exe'
    if (-not (Test-Path $exePath)) {
        throw "Codex desktop executable not found: $exePath"
    }

    [pscustomobject]@{
        Package = $package
        Version = $package.Version.ToString()
        AppDirectory = $appDirectory
        ExePath = $exePath
        IconPngPath = Join-Path (Join-Path $package.InstallLocation 'Assets') 'Square44x44Logo.targetsize-256_altform-unplated.png'
    }
}

function Resolve-NpxCommand {
    [CmdletBinding()]
    param()

    $command = Get-Command npx.cmd -ErrorAction SilentlyContinue
    if (-not $command) {
        $command = Get-Command npx -ErrorAction SilentlyContinue
    }

    if (-not $command) {
        throw 'Não encontrei o npx. Instale o Node.js para habilitar os servidores MCP comuns ou instale os perfis sem essa opção.'
    }

    return $command.Source
}

function Get-CodexProfilePaths {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [string]$ProfilesRoot = (Join-Path $env:LOCALAPPDATA 'CodexProfiles'),

        [string]$ParallelRoot = (Join-Path $env:LOCALAPPDATA 'CodexParallelDesktop')
    )

    $profileKey = ConvertTo-CodexProfileKey -ProfileName $ProfileName

    [pscustomobject]@{
        ProfileName = $ProfileName
        ProfileKey = $profileKey
        Home = Join-Path $ProfilesRoot $profileKey
        UiData = Join-Path (Join-Path $ParallelRoot 'ui') $profileKey
        ParallelRoot = $ParallelRoot
    }
}

function Ensure-CodexDesktopClone {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        $PackageInfo,

        [string]$ParallelRoot = (Join-Path $env:LOCALAPPDATA 'CodexParallelDesktop'),

        [switch]$ForceRefresh
    )

    $versionsRoot = Join-Path $ParallelRoot 'versions'
    $cloneRoot = Join-Path $versionsRoot $PackageInfo.Version
    $cloneAppDirectory = Join-Path $cloneRoot 'app'
    $cloneExe = Join-Path $cloneAppDirectory 'ChatGPT.exe'

    if ((-not $ForceRefresh) -and (Test-Path $cloneExe)) {
        return $cloneExe
    }

    if ($PSCmdlet.ShouldProcess($cloneAppDirectory, 'Clone Codex desktop binaries')) {
        New-Item -ItemType Directory -Force -Path $cloneAppDirectory | Out-Null
        & robocopy.exe $PackageInfo.AppDirectory $cloneAppDirectory /E /NFL /NDL /NJH /NJS /NC /NS | Out-Null
        $robocopyExit = $LASTEXITCODE
        if ($robocopyExit -gt 7) {
            throw "Failed to clone Codex desktop app (robocopy exit code $robocopyExit)."
        }
    }

    if (-not (Test-Path $cloneExe)) {
        throw "Cloned Codex executable not found: $cloneExe"
    }

    return $cloneExe
}

function Update-CodexDesktopShortcutIcons {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$IconPath
    )

    if (-not (Test-Path -LiteralPath $IconPath -PathType Leaf)) {
        return
    }

    $shortcutDirectories = @(
        [Environment]::GetFolderPath('Desktop'),
        (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Codex Profiles')
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Container) }

    $shell = New-Object -ComObject WScript.Shell
    foreach ($directory in $shortcutDirectories) {
        foreach ($file in Get-ChildItem -LiteralPath $directory -Filter '*.lnk' -File -ErrorAction SilentlyContinue) {
            $shortcut = $shell.CreateShortcut($file.FullName)
            if ($shortcut.Arguments -notmatch '(Start-CodexDesktopProfile|Switch-CodexDesktopAccount)\.ps1') {
                continue
            }

            $newIconLocation = "$IconPath,0"
            if ($shortcut.IconLocation -ne $newIconLocation -and $PSCmdlet.ShouldProcess($file.FullName, 'Update Codex profile shortcut icon')) {
                $shortcut.IconLocation = $newIconLocation
                $shortcut.Save()
            }
        }
    }
}

function Export-CodexDesktopIcon {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        $PackageInfo,

        [string]$ParallelRoot = (Join-Path $env:LOCALAPPDATA 'CodexParallelDesktop')
    )

    $sourcePng = $PackageInfo.IconPngPath
    if (-not (Test-Path -LiteralPath $sourcePng -PathType Leaf)) {
        $sourcePng = Join-Path (Split-Path -Path $PackageInfo.AppDirectory -Parent) 'Assets\Square44x44Logo.png'
    }
    if (-not (Test-Path -LiteralPath $sourcePng -PathType Leaf)) {
        return $null
    }

    $iconDirectory = Join-Path $ParallelRoot 'icons'
    $iconPath = Join-Path $iconDirectory 'ChatGPT.ico'
    if ($PSCmdlet.ShouldProcess($iconPath, 'Create official ChatGPT shortcut icon')) {
        New-Item -ItemType Directory -Path $iconDirectory -Force | Out-Null
        $pngBytes = [IO.File]::ReadAllBytes($sourcePng)
        $stream = New-Object IO.MemoryStream
        $writer = New-Object IO.BinaryWriter($stream)
        try {
            # ICO directory with one 256x256 PNG-backed icon image.
            $writer.Write([UInt16]0)
            $writer.Write([UInt16]1)
            $writer.Write([UInt16]1)
            $writer.Write([byte]0)
            $writer.Write([byte]0)
            $writer.Write([byte]0)
            $writer.Write([byte]0)
            $writer.Write([UInt16]1)
            $writer.Write([UInt16]32)
            $writer.Write([UInt32]$pngBytes.Length)
            $writer.Write([UInt32]22)
            $writer.Write($pngBytes)
            [IO.File]::WriteAllBytes($iconPath, $stream.ToArray())
        }
        finally {
            $writer.Dispose()
            $stream.Dispose()
        }
    }

    return $iconPath
}

function Remove-StaleCodexDesktopClones {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ParallelRoot,

        [Parameter(Mandatory = $true)]
        [string]$KeepVersion
    )

    $versionsRoot = Join-Path $ParallelRoot 'versions'
    if (-not (Test-Path -LiteralPath $versionsRoot -PathType Container)) {
        return
    }

    $versionsRootPath = (Resolve-Path -LiteralPath $versionsRoot).Path.TrimEnd('\')
    $versionsRootPrefix = $versionsRootPath + [IO.Path]::DirectorySeparatorChar
    $versionsToKeep = @{}
    $versionsToKeep[$KeepVersion] = $true

    try {
        $runningProcesses = @(Get-CimInstance Win32_Process -ErrorAction Stop)
    }
    catch {
        return
    }
    foreach ($runningProcess in $runningProcesses) {
        if (-not $runningProcess.ExecutablePath) {
            continue
        }

        $executablePath = [IO.Path]::GetFullPath($runningProcess.ExecutablePath)
        if (-not $executablePath.StartsWith($versionsRootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
            continue
        }

        $relativePath = $executablePath.Substring($versionsRootPrefix.Length)
        $runningVersion = $relativePath.Split([IO.Path]::DirectorySeparatorChar)[0]
        if ($runningVersion) {
            $versionsToKeep[$runningVersion] = $true
        }
    }

    foreach ($versionDirectory in Get-ChildItem -LiteralPath $versionsRootPath -Directory -Force) {
        if ($versionDirectory.Name -notmatch '^\d+(\.\d+)+$' -or ($versionDirectory.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            continue
        }

        $targetPath = [IO.Path]::GetFullPath($versionDirectory.FullName)
        if (-not [StringComparer]::OrdinalIgnoreCase.Equals((Split-Path -Path $targetPath -Parent), $versionsRootPath)) {
            continue
        }
        if ($versionsToKeep.ContainsKey($versionDirectory.Name)) {
            continue
        }

        $targetPrefix = $targetPath.TrimEnd('\') + [IO.Path]::DirectorySeparatorChar
        try {
            $activeProcess = Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
                $_.ExecutablePath -and [IO.Path]::GetFullPath($_.ExecutablePath).StartsWith($targetPrefix, [StringComparison]::OrdinalIgnoreCase)
            } | Select-Object -First 1
        }
        catch {
            continue
        }
        if ($activeProcess) {
            continue
        }

        if ($PSCmdlet.ShouldProcess($targetPath, 'Remove unused Codex desktop version')) {
            Remove-Item -LiteralPath $targetPath -Recurse -Force
        }
    }
}

function Clear-CodexDesktopInheritedEnv {
    [CmdletBinding()]
    param()

    $varsToRemove = @(
        'OPENAI_BASE_URL',
        'OPENAI_API_KEY',
        'OPENAI_ORG_ID',
        'OPENAI_PROJECT_ID',
        'ANTHROPIC_BASE_URL',
        'ANTHROPIC_API_KEY',
        'ANTHROPIC_AUTH_TOKEN',
        'CODEX_THREAD_ID'
    )

    foreach ($name in $varsToRemove) {
        Remove-Item -Path ("Env:$name") -ErrorAction SilentlyContinue
    }
}

function Get-CodexProfileConfigContent {
    [CmdletBinding()]
    param(
        [switch]$EnableCommonMcp
    )

    $lines = @(
        "forced_login_method = 'chatgpt'",
        "model_provider = 'openai'",
        '',
        '[windows]',
        'sandbox = "elevated"'
    )

    if ($EnableCommonMcp) {
        $npxPath = Resolve-NpxCommand
        $programFiles = [Environment]::GetFolderPath('ProgramFiles')
        $systemRoot = $env:SystemRoot

        $lines += @(
            '',
            '[mcp_servers.playwright]',
            "command = '$npxPath'",
            'args = ["-y", "@playwright/mcp@latest"]',
            '',
            '[mcp_servers.chrome-devtools]',
            "command = '$npxPath'",
            'args = ["-y", "chrome-devtools-mcp@latest"]',
            '',
            '[mcp_servers.chrome-devtools.env]',
            "CI = '1'",
            "CHROME_DEVTOOLS_MCP_NO_USAGE_STATISTICS = '1'",
            "PROGRAMFILES = '$programFiles'",
            "SystemRoot = '$systemRoot'",
            '',
            '[mcp_servers.context7]',
            "command = '$npxPath'",
            'args = ["-y", "@upstash/context7-mcp"]'
        )
    }

    return ($lines -join [Environment]::NewLine) + [Environment]::NewLine
}

function Write-CodexProfileConfig {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ConfigPath,

        [switch]$EnableCommonMcp,

        [switch]$OverwriteConfig
    )

    if ((Test-Path $ConfigPath) -and (-not $OverwriteConfig)) {
        return
    }

    $content = Get-CodexProfileConfigContent -EnableCommonMcp:$EnableCommonMcp
    if ($PSCmdlet.ShouldProcess($ConfigPath, 'Write profile config')) {
        $parent = Split-Path -Path $ConfigPath -Parent
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
        Set-Content -Path $ConfigPath -Value $content -Encoding UTF8
    }
}

function Get-CodexStateProperty {
    param(
        [Parameter(Mandatory = $true)][AllowNull()]$Object,
        [Parameter(Mandatory = $true)][string]$Name
    )

    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        return $Object[$Name]
    }
    $property = $Object.PSObject.Properties[$Name]
    if ($property) { return $property.Value }
    return $null
}

function Get-CodexAccountOwnerIds {
    param([Parameter(Mandatory = $true)]$State)

    $owners = New-Object 'System.Collections.Generic.List[string]'
    $currentOwner = Get-CodexStateProperty -Object $State -Name 'electron-renderer-content-owner'
    if ($currentOwner -is [string] -and $currentOwner -match '^[0-9a-f]{64}$') {
        $owners.Add($currentOwner)
    }

    foreach ($property in $State.PSObject.Properties) {
        if ($property.Name -match '^electron-owner-value:[^:]+:(?<owner>[0-9a-f]{64})$') {
            if (-not $owners.Contains($Matches.owner)) { $owners.Add($Matches.owner) }
        }
    }
    return @($owners)
}

function Get-CodexOwnerProjectMetadata {
    param(
        [Parameter(Mandatory = $true)]$State,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$OwnerIds
    )

    $metadata = [ordered]@{}
    if ($OwnerIds.Count -eq 0) { return [pscustomobject]$metadata }

    $currentOwner = Get-CodexStateProperty -Object $State -Name 'electron-renderer-content-owner'
    $orderedOwners = @($OwnerIds | Where-Object { $_ -eq $currentOwner }) + @($OwnerIds | Where-Object { $_ -ne $currentOwner })

    foreach ($key in $script:CodexSharedOwnerProjectMetadataKeys) {
        $values = New-Object System.Collections.ArrayList
        foreach ($owner in $orderedOwners) {
            $ownerKey = "electron-owner-value:${key}:$owner"
            $ownerProperty = $State.PSObject.Properties[$ownerKey]
            if ($ownerProperty -and $null -ne $ownerProperty.Value) {
                [void]$values.Add($ownerProperty.Value)
            }
        }
        if ($values.Count -eq 0) { continue }

        if ($key -eq 'selected-project') {
            $metadata[$key] = $values[0]
            continue
        }

        $merged = [ordered]@{}
        foreach ($value in $values) {
            $entries = if ($value -is [System.Collections.IDictionary]) {
                @($value.Keys | ForEach-Object { [pscustomobject]@{ Name = [string]$_; Value = $value[$_] } })
            }
            else {
                @($value.PSObject.Properties | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Value = $_.Value } })
            }

            foreach ($entry in $entries) {
                if ($key -eq 'app-server-projects-migration-by-host' -and $entry.Value) {
                    if (-not $merged.Contains($entry.Name)) { $merged[$entry.Name] = [ordered]@{} }
                    $hostState = $merged[$entry.Name]
                    $hostEntries = if ($entry.Value -is [System.Collections.IDictionary]) {
                        @($entry.Value.Keys | ForEach-Object { [pscustomobject]@{ Name = [string]$_; Value = $entry.Value[$_] } })
                    }
                    else {
                        @($entry.Value.PSObject.Properties | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Value = $_.Value } })
                    }
                    foreach ($hostEntry in $hostEntries) {
                        if ($hostEntry.Name -eq 'pendingThreadAssignmentIds') {
                            $pending = @($hostState[$hostEntry.Name]) + @($hostEntry.Value)
                            $hostState[$hostEntry.Name] = @($pending | Where-Object { $_ -is [string] } | Select-Object -Unique)
                        }
                        elseif (-not $hostState.Contains($hostEntry.Name)) {
                            $hostState[$hostEntry.Name] = $hostEntry.Value
                        }
                    }
                }
                elseif ($key -ne 'app-server-projects-migration-by-host') {
                    if (-not $merged.Contains($entry.Name)) { $merged[$entry.Name] = $entry.Value }
                }
            }
        }
        $metadata[$key] = [pscustomobject]$merged
    }
    return [pscustomobject]$metadata
}

function Set-CodexStateProperty {
    param(
        [Parameter(Mandatory = $true)]$Object,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)]$Value
    )

    if ($Object -is [System.Collections.IDictionary]) {
        $Object[$Name] = $Value
        return
    }
    $property = $Object.PSObject.Properties[$Name]
    if ($property) {
        $property.Value = $Value
    }
    else {
        $Object | Add-Member -MemberType NoteProperty -Name $Name -Value $Value
    }
}

function Get-CodexProjectMetadata {
    param([Parameter(Mandatory = $true)]$Scope)

    $metadata = [ordered]@{}
    foreach ($key in $script:CodexSharedProjectMetadataKeys) {
        $exists = if ($Scope -is [System.Collections.IDictionary]) {
            $Scope.Contains($key)
        }
        else {
            $null -ne $Scope.PSObject.Properties[$key]
        }

        if ($exists) {
            $metadata[$key] = Get-CodexStateProperty -Object $Scope -Name $key
        }
    }
    return [pscustomobject]$metadata
}

function ConvertTo-CodexProjectRegistry {
    param(
        [Parameter(Mandatory = $true)][AllowNull()]$LocalProjects,
        [Parameter(Mandatory = $true)][AllowNull()]$ProjectOrder,
        [Parameter()][AllowNull()]$ProjectMetadata,
        [Parameter()][AllowNull()]$OwnerProjectMetadata
    )

    $projects = [ordered]@{}
    if ($LocalProjects -is [System.Collections.IDictionary]) {
        foreach ($key in $LocalProjects.Keys) { $projects[[string]$key] = $LocalProjects[$key] }
    }
    elseif ($LocalProjects) {
        foreach ($property in $LocalProjects.PSObject.Properties) { $projects[$property.Name] = $property.Value }
    }

    $order = @()
    if ($ProjectOrder -is [array]) {
        $order = @($ProjectOrder | Where-Object { $_ -is [string] })
    }

    [pscustomobject]@{
        schemaVersion = 4
        localProjects = [pscustomobject]$projects
        projectOrder = $order
        projectMetadata = if ($ProjectMetadata) { $ProjectMetadata } else { [pscustomobject]@{} }
        ownerProjectMetadata = if ($OwnerProjectMetadata) { $OwnerProjectMetadata } else { [pscustomobject]@{} }
    }
}

function Write-CodexJsonAtomic {
    param(
        [Parameter(Mandatory = $true)]$Value,
        [Parameter(Mandatory = $true)][string]$Path
    )

    $parent = Split-Path -Path $Path -Parent
    New-Item -ItemType Directory -Path $parent -Force | Out-Null
    $temporaryPath = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    $json = ConvertTo-Json -InputObject $Value -Depth 100
    [IO.File]::WriteAllText($temporaryPath, $json, [System.Text.UTF8Encoding]::new($false))
    try {
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            # File.Replace requires a valid backup path on Windows. Use a
            # unique same-directory backup so the replacement stays atomic.
            $replacementBackupPath = "$Path.$([guid]::NewGuid().ToString('N')).bak"
            try {
                [IO.File]::Replace($temporaryPath, $Path, $replacementBackupPath)
            }
            finally {
                if (Test-Path -LiteralPath $replacementBackupPath -PathType Leaf) {
                    [IO.File]::Delete($replacementBackupPath)
                }
            }
        }
        else {
            Move-Item -LiteralPath $temporaryPath -Destination $Path
        }
    }
    finally {
        Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
    }
}

function Sync-CodexProjectRegistry {
    param(
        [Parameter(Mandatory = $true)][string]$SharedHome,
        [Parameter(Mandatory = $true)][string]$ProfilesRoot,
        [Parameter(Mandatory = $true)][ValidateSet('Import','Export')][string]$Mode
    )

    $globalStatePath = Join-Path $SharedHome '.codex-global-state.json'
    $registryPath = Join-Path $ProfilesRoot 'shared-project-registry.json'
    $backupPath = Join-Path $ProfilesRoot 'project-sync-backups\global-state-before-first-sync.json'
    $logPath = Join-Path $ProfilesRoot 'project-sync.log'
    New-Item -ItemType Directory -Path $ProfilesRoot -Force | Out-Null

    if (-not (Test-Path -LiteralPath $globalStatePath -PathType Leaf)) {
        throw "O arquivo de estado de projetos do Codex não foi encontrado: $globalStatePath"
    }

    $state = Get-Content -LiteralPath $globalStatePath -Raw | ConvertFrom-Json
    $rendererState = Get-CodexStateProperty -Object $state -Name 'electron-account-renderer-state-v1'
    $inactiveAccounts = Get-CodexStateProperty -Object $rendererState -Name 'inactive'
    $inactiveProperties = @()
    if ($inactiveAccounts) {
        if ($inactiveAccounts -is [System.Collections.IDictionary]) {
            $inactiveProperties = @($inactiveAccounts.Keys)
        }
        else {
            $inactiveProperties = @($inactiveAccounts.PSObject.Properties | ForEach-Object { $_.Name })
        }
    }

    $ownerIds = @(Get-CodexAccountOwnerIds -State $state)

    # More than one inactive account is ambiguous. Do not expose project paths
    # to accounts outside the two-profile setup.
    if ($inactiveProperties.Count -gt 1 -or $ownerIds.Count -gt 2) {
        Add-Content -LiteralPath $logPath -Value "$(Get-Date -Format o) Skipped project sync: more than one inactive account is stored."
        return $false
    }

    $scopes = New-Object System.Collections.ArrayList
    [void]$scopes.Add($state)
    foreach ($accountKey in $inactiveProperties) {
        $accountState = Get-CodexStateProperty -Object $inactiveAccounts -Name $accountKey
        $globals = Get-CodexStateProperty -Object $accountState -Name 'globals'
        if ($globals) { [void]$scopes.Add($globals) }
    }

    $registry = $null
    $registryNeedsWrite = $false
    if ($Mode -eq 'Export') {
        $activeProjects = Get-CodexStateProperty -Object $state -Name 'local-projects'
        $activeOrder = Get-CodexStateProperty -Object $state -Name 'project-order'
        $activeMetadata = Get-CodexProjectMetadata -Scope $state
        $ownerMetadata = Get-CodexOwnerProjectMetadata -State $state -OwnerIds $ownerIds
        $registry = ConvertTo-CodexProjectRegistry -LocalProjects $activeProjects -ProjectOrder $activeOrder -ProjectMetadata $activeMetadata -OwnerProjectMetadata $ownerMetadata
        $registryNeedsWrite = $true
    }
    elseif (Test-Path -LiteralPath $registryPath -PathType Leaf) {
        $registry = Get-Content -LiteralPath $registryPath -Raw | ConvertFrom-Json
        $schemaVersion = Get-CodexStateProperty -Object $registry -Name 'schemaVersion'
        if ($schemaVersion -notin @(1, 2, 3, 4)) {
            throw 'A versão do catálogo compartilhado de projetos não é compatível.'
        }
        if ($schemaVersion -lt 4) {
            $activeMetadata = Get-CodexProjectMetadata -Scope $state
            $metadata = [ordered]@{}
            $storedMetadata = Get-CodexStateProperty -Object $registry -Name 'projectMetadata'
            if ($schemaVersion -gt 1 -and $storedMetadata) {
                foreach ($property in $storedMetadata.PSObject.Properties) {
                    if ($script:CodexSharedProjectMetadataKeys -contains $property.Name) {
                        $metadata[$property.Name] = $property.Value
                    }
                }
            }
            foreach ($property in $activeMetadata.PSObject.Properties) {
                if (-not $metadata.Contains($property.Name)) {
                    $metadata[$property.Name] = $property.Value
                }
            }
            $metadata = [pscustomobject]$metadata
            $ownerMetadata = Get-CodexOwnerProjectMetadata -State $state -OwnerIds $ownerIds
            $registry = ConvertTo-CodexProjectRegistry `
                -LocalProjects (Get-CodexStateProperty -Object $registry -Name 'localProjects') `
                -ProjectOrder (Get-CodexStateProperty -Object $registry -Name 'projectOrder') `
                -ProjectMetadata $metadata `
                -OwnerProjectMetadata $ownerMetadata
            $registryNeedsWrite = $true
        }
    }
    else {
        # Bootstrap by union so an existing project in either profile is retained.
        $mergedProjects = [ordered]@{}
        $mergedOrder = New-Object 'System.Collections.Generic.List[string]'
        foreach ($scope in $scopes) {
            $scopeProjects = Get-CodexStateProperty -Object $scope -Name 'local-projects'
            if ($scopeProjects -is [System.Collections.IDictionary]) {
                $projectProperties = @($scopeProjects.Keys | ForEach-Object { [pscustomobject]@{ Name = [string]$_; Value = $scopeProjects[$_] } })
            }
            elseif ($scopeProjects) {
                $projectProperties = @($scopeProjects.PSObject.Properties | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Value = $_.Value } })
            }
            else { $projectProperties = @() }

            foreach ($entry in $projectProperties) {
                if (-not $mergedProjects.Contains($entry.Name)) { $mergedProjects[$entry.Name] = $entry.Value }
            }
            $scopeOrder = Get-CodexStateProperty -Object $scope -Name 'project-order'
            foreach ($projectId in @($scopeOrder)) {
                if ($projectId -is [string] -and $mergedProjects.Contains($projectId) -and -not $mergedOrder.Contains($projectId)) {
                    $mergedOrder.Add($projectId)
                }
            }
        }
        foreach ($projectId in $mergedProjects.Keys) {
            if (-not $mergedOrder.Contains($projectId)) { $mergedOrder.Add([string]$projectId) }
        }
        $activeMetadata = Get-CodexProjectMetadata -Scope $state
        $ownerMetadata = Get-CodexOwnerProjectMetadata -State $state -OwnerIds $ownerIds
        $registry = ConvertTo-CodexProjectRegistry -LocalProjects $mergedProjects -ProjectOrder @($mergedOrder) -ProjectMetadata $activeMetadata -OwnerProjectMetadata $ownerMetadata
        $registryNeedsWrite = $true
    }

    $registryProjects = Get-CodexStateProperty -Object $registry -Name 'localProjects'
    $registryOrder = Get-CodexStateProperty -Object $registry -Name 'projectOrder'
    $registryMetadata = Get-CodexStateProperty -Object $registry -Name 'projectMetadata'
    $registryOwnerMetadata = Get-CodexStateProperty -Object $registry -Name 'ownerProjectMetadata'
    foreach ($scope in $scopes) {
        Set-CodexStateProperty -Object $scope -Name 'local-projects' -Value $registryProjects
        Set-CodexStateProperty -Object $scope -Name 'project-order' -Value @($registryOrder)
        if ($registryMetadata) {
            foreach ($property in $registryMetadata.PSObject.Properties) {
                if ($script:CodexSharedProjectMetadataKeys -contains $property.Name) {
                    Set-CodexStateProperty -Object $scope -Name $property.Name -Value $property.Value
                }
            }
        }
    }
    if ($registryOwnerMetadata) {
        foreach ($property in $registryOwnerMetadata.PSObject.Properties) {
            if ($script:CodexSharedOwnerProjectMetadataKeys -contains $property.Name) {
                foreach ($owner in $ownerIds) {
                    $ownerKey = "electron-owner-value:$($property.Name):$owner"
                    Set-CodexStateProperty -Object $state -Name $ownerKey -Value $property.Value
                }
            }
        }
    }

    if (-not (Test-Path -LiteralPath $backupPath -PathType Leaf)) {
        New-Item -ItemType Directory -Path (Split-Path -Path $backupPath -Parent) -Force | Out-Null
        Copy-Item -LiteralPath $globalStatePath -Destination $backupPath
    }

    if ($registryNeedsWrite) {
        Write-CodexJsonAtomic -Value $registry -Path $registryPath
    }
    Write-CodexJsonAtomic -Value $state -Path $globalStatePath
    Add-Content -LiteralPath $logPath -Value "$(Get-Date -Format o) Synchronized $(@($registryProjects.PSObject.Properties).Count) local projects and shared project metadata ($Mode)."
    return $true
}

function New-CodexDesktopShortcut {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ShortcutPath,

        [Parameter(Mandatory = $true)]
        [string]$LauncherScriptPath,

        [string]$ProfileName,

        [Parameter(Mandatory = $true)]
        [string]$DisplayName,

        [string]$IconPath,

        [switch]$AskProfile
    )

    $targetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if ($AskProfile) {
        $arguments = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -AskProfile -DisplayName "{1}"' -f $LauncherScriptPath, $DisplayName
    }
    else {
        $arguments = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -ProfileName "{1}" -DisplayName "{2}"' -f $LauncherScriptPath, $ProfileName, $DisplayName
    }

    if ($PSCmdlet.ShouldProcess($ShortcutPath, 'Create shortcut')) {
        $shortcutDirectory = Split-Path -Path $ShortcutPath -Parent
        New-Item -ItemType Directory -Force -Path $shortcutDirectory | Out-Null

        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($ShortcutPath)
        $shortcut.TargetPath = $targetPath
        $shortcut.Arguments = $arguments
        $shortcut.WorkingDirectory = Split-Path -Path $LauncherScriptPath -Parent
        $shortcut.WindowStyle = 1
        $shortcut.Description = $DisplayName
        if ($IconPath) {
            $shortcut.IconLocation = $IconPath
        }
        $shortcut.Save()
    }
}

function New-CodexDesktopProfile {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [string]$DisplayName,

        [string]$ProfilesRoot = (Join-Path $env:LOCALAPPDATA 'CodexProfiles'),

        [string]$ParallelRoot = (Join-Path $env:LOCALAPPDATA 'CodexParallelDesktop'),

        [switch]$EnableCommonMcp,

        [switch]$OverwriteConfig,

        [switch]$CreateDesktopShortcut,

        [switch]$CreateStartMenuShortcut,

        [string]$LauncherScriptPath,

        [switch]$AuthOnly,

        [switch]$ForceRefreshClone
    )

    $paths = Get-CodexProfilePaths -ProfileName $ProfileName -ProfilesRoot $ProfilesRoot -ParallelRoot $ParallelRoot
    if ($AuthOnly) {
        $paths.UiData = Join-Path $paths.Home 'desktop-ui'
    }
    if (-not $DisplayName) {
        $DisplayName = 'Codex ' + (Get-Culture).TextInfo.ToTitleCase($paths.ProfileKey)
    }

    if ($PSCmdlet.ShouldProcess($paths.Home, 'Create isolated profile directories')) {
        New-Item -ItemType Directory -Force -Path $paths.Home | Out-Null
        New-Item -ItemType Directory -Force -Path $paths.UiData | Out-Null
    }

    $configPath = $null
    if (-not $AuthOnly) {
        $configPath = Join-Path $paths.Home 'config.toml'
        Write-CodexProfileConfig -ConfigPath $configPath -EnableCommonMcp:$EnableCommonMcp -OverwriteConfig:$OverwriteConfig -WhatIf:$WhatIfPreference
    }

    $packageInfo = Get-CodexDesktopPackage
    if ($AuthOnly) {
        $cloneExe = $null
    }
    else {
        $cloneExe = Ensure-CodexDesktopClone -PackageInfo $packageInfo -ParallelRoot $ParallelRoot -ForceRefresh:$ForceRefreshClone -WhatIf:$WhatIfPreference
    }
    $iconPath = Export-CodexDesktopIcon -PackageInfo $packageInfo -ParallelRoot $ParallelRoot -WhatIf:$WhatIfPreference
    if (-not $iconPath) {
        $iconPath = if ($cloneExe) { $cloneExe } else { $packageInfo.ExePath }
    }
    Update-CodexDesktopShortcutIcons -IconPath $iconPath -WhatIf:$WhatIfPreference
    if (-not $AuthOnly) {
        Remove-StaleCodexDesktopClones -ParallelRoot $ParallelRoot -KeepVersion $packageInfo.Version -WhatIf:$WhatIfPreference
    }

    if ($LauncherScriptPath) {
        $launcherFullPath = (Resolve-Path $LauncherScriptPath).Path
        if ($CreateDesktopShortcut) {
            $shortcutName = if ($AuthOnly) { 'Codex Alternar Conta' } else { $DisplayName }
            $desktopShortcut = Join-Path ([Environment]::GetFolderPath('Desktop')) ("$shortcutName.lnk")
            New-CodexDesktopShortcut -ShortcutPath $desktopShortcut -LauncherScriptPath $launcherFullPath -ProfileName $ProfileName -DisplayName $shortcutName -IconPath $iconPath -AskProfile:$AuthOnly -WhatIf:$WhatIfPreference
        }

        if ($CreateStartMenuShortcut) {
            $startMenuDirectory = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Codex Profiles'
            $shortcutName = if ($AuthOnly) { 'Codex Alternar Conta' } else { $DisplayName }
            $startMenuShortcut = Join-Path $startMenuDirectory ("$shortcutName.lnk")
            New-CodexDesktopShortcut -ShortcutPath $startMenuShortcut -LauncherScriptPath $launcherFullPath -ProfileName $ProfileName -DisplayName $shortcutName -IconPath $iconPath -AskProfile:$AuthOnly -WhatIf:$WhatIfPreference
        }
    }

    [pscustomobject]@{
        ProfileName = $ProfileName
        DisplayName = $DisplayName
        ProfileKey = $paths.ProfileKey
        Home = $paths.Home
        UiData = $paths.UiData
        ConfigPath = $configPath
        CloneExe = $cloneExe
    }
}

function Invoke-CodexDesktopLaunch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$CloneExe,

        [Parameter(Mandatory = $true)]
        [string]$ProfileHome,

        [Parameter(Mandatory = $true)]
        [string]$UiData,

        [string[]]$AdditionalArguments,

        [switch]$PassThru
    )

    $saved = @{}
    foreach ($name in @('OPENAI_BASE_URL','OPENAI_API_KEY','OPENAI_ORG_ID','OPENAI_PROJECT_ID','ANTHROPIC_BASE_URL','ANTHROPIC_API_KEY','ANTHROPIC_AUTH_TOKEN','CODEX_THREAD_ID','CODEX_HOME','CODEX_SQLITE_HOME')) {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    }

    $sharedHome = Join-Path $env:USERPROFILE '.codex'
    $profileAuth = Join-Path $ProfileHome 'auth.json'
    $sharedAuth = Join-Path $sharedHome 'auth.json'
    $swapDirectory = Join-Path $env:LOCALAPPDATA 'CodexProfiles\auth-swap'
    $recoveryAuth = Join-Path $swapDirectory 'base-auth-recovery.json'
    # The legacy profile launcher shares the auth file with the account switcher;
    # both flows must hold the same lock while they replace or launch it.
    $mutex = [Threading.Mutex]::new($false, 'Local\CodexProfiles.AccountSwitcher')
    $mutexHeld = $false
    $authStaged = $false
    $sharedStateSafe = $false

    try {
        if (-not $mutex.WaitOne(0)) {
            throw 'Outro perfil está usando o estado compartilhado do Codex. Feche-o antes de alternar de conta.'
        }
        $mutexHeld = $true

        try {
            $processSnapshot = @(Get-CimInstance Win32_Process -ErrorAction Stop)
        }
        catch {
            throw 'Não foi possível verificar se o ChatGPT está aberto. Nenhum perfil foi iniciado; tente novamente.'
        }
        if ($processSnapshot.Count -eq 0) {
            throw 'A lista de processos do Windows veio vazia. Não vou trocar autenticação sem confirmar que o ChatGPT está fechado.'
        }

        $otherChatGpt = @($processSnapshot | Where-Object { $_.Name -eq 'ChatGPT.exe' })
        if ($otherChatGpt.Count -gt 0) {
            throw 'Feche todas as janelas do ChatGPT antes de abrir Trabalho ou Pessoal; os perfis vão usar o mesmo estado local.'
        }
        $sharedStateSafe = $true

        if (-not (Test-Path -LiteralPath $sharedAuth -PathType Leaf)) {
            throw "O perfil Codex compartilhado não tem arquivo de autenticação: $sharedAuth"
        }

        $profilesRoot = Join-Path $env:LOCALAPPDATA 'CodexProfiles'
        $null = Sync-CodexProjectRegistry -SharedHome $sharedHome -ProfilesRoot $profilesRoot -Mode Import

        New-Item -ItemType Directory -Path $swapDirectory -Force | Out-Null

        # Initialize a new profile's private auth snapshot from the current base auth.
        # The app can then update it for this profile during its first sign-in.
        if (-not (Test-Path -LiteralPath $profileAuth -PathType Leaf)) {
            New-Item -ItemType Directory -Path (Split-Path -Parent $profileAuth) -Force | Out-Null
            Copy-Item -LiteralPath $sharedAuth -Destination $profileAuth
        }

        # Recover the base account if a previous launcher was interrupted mid-swap.
        if (Test-Path -LiteralPath $recoveryAuth -PathType Leaf) {
            Copy-Item -LiteralPath $recoveryAuth -Destination $sharedAuth -Force
            Remove-Item -LiteralPath $recoveryAuth -Force
        }

        Copy-Item -LiteralPath $sharedAuth -Destination $recoveryAuth -Force
        $authStaged = $true
        Copy-Item -LiteralPath $profileAuth -Destination $sharedAuth -Force

        Clear-CodexDesktopInheritedEnv
        $env:CODEX_HOME = $sharedHome
        $env:CODEX_SQLITE_HOME = $sharedHome

        $arguments = @("--user-data-dir=$UiData")
        if ($AdditionalArguments) {
            $arguments += $AdditionalArguments
        }

        $launchStartedAt = Get-Date
        $process = Start-Process -FilePath $CloneExe -WorkingDirectory (Split-Path $CloneExe) -ArgumentList $arguments -PassThru
        $sharedStateSafe = $false
        $cloneDirectory = Split-Path -Path $CloneExe -Parent
        $trackedProcessStartTimes = @{}
        $trackedProcessStartTimes[[int]$process.Id] = $null
        $sawWindow = $false
        $windowlessSince = $null
        $closeRequested = $false

        # Electron can leave helper processes behind after its window closes.
        # Track the launched process tree and keep the shared home locked until it exits.
        while ($true) {
            try {
                $processSnapshot = @(Get-CimInstance Win32_Process -ErrorAction Stop)
            }
            catch {
                throw 'Não foi possível confirmar que o ChatGPT foi fechado. A autenticação compartilhada foi preservada para recuperação; tente novamente após fechar o app.'
            }
            if ($processSnapshot.Count -eq 0) {
                throw 'A lista de processos do Windows veio vazia durante o encerramento. A autenticação compartilhada foi preservada para recuperação.'
            }

            $cloneProcesses = @($processSnapshot | Where-Object {
                $_.Name -eq 'ChatGPT.exe' -and $_.ExecutablePath -and [IO.Path]::GetDirectoryName($_.ExecutablePath).Equals($cloneDirectory, [StringComparison]::OrdinalIgnoreCase)
            })

            # Include the app process even if it handed startup to another process,
            # then discover descendants from the full Windows process snapshot.
            foreach ($cloneProcess in $cloneProcesses) {
                $trackedProcessStartTimes[[int]$cloneProcess.ProcessId] = [string]$cloneProcess.CreationDate
            }
            $addedProcess = $true
            while ($addedProcess) {
                $addedProcess = $false
                foreach ($candidate in $processSnapshot) {
                    $candidateId = [int]$candidate.ProcessId
                    if ($trackedProcessStartTimes.ContainsKey($candidateId)) { continue }
                    if (-not $trackedProcessStartTimes.ContainsKey([int]$candidate.ParentProcessId)) { continue }
                    if ([int]$candidate.SessionId -ne [int]$process.SessionId) { continue }
                    try {
                        $candidateStartedAt = [System.Management.ManagementDateTimeConverter]::ToDateTime([string]$candidate.CreationDate)
                    }
                    catch { continue }
                    if ($candidateStartedAt -lt $launchStartedAt.AddSeconds(-2)) { continue }
                    $trackedProcessStartTimes[$candidateId] = [string]$candidate.CreationDate
                    $addedProcess = $true
                }
            }

            # Ignore stale PIDs if Windows has already reused one for another process.
            $trackedProcesses = @($processSnapshot | Where-Object {
                $id = [int]$_.ProcessId
                $trackedProcessStartTimes.ContainsKey($id) -and
                    ($null -eq $trackedProcessStartTimes[$id] -or [string]$_.CreationDate -eq $trackedProcessStartTimes[$id])
            })

            $hasVisibleWindow = $false
            foreach ($cloneProcess in $cloneProcesses) {
                $uiProcess = Get-Process -Id $cloneProcess.ProcessId -ErrorAction SilentlyContinue
                if ($uiProcess -and $uiProcess.MainWindowTitle) {
                    $hasVisibleWindow = $true
                    break
                }
            }

            if ($hasVisibleWindow) {
                $sawWindow = $true
                $windowlessSince = $null
                $closeRequested = $false
            }
            elseif ($sawWindow -and $null -eq $windowlessSince) {
                $windowlessSince = Get-Date
            }

            if ($process.HasExited -and $trackedProcesses.Count -gt 0 -and $null -eq $windowlessSince) {
                $windowlessSince = Get-Date
            }

            if ($null -ne $windowlessSince) {
                $windowlessSeconds = ((Get-Date) - $windowlessSince).TotalSeconds
                if ($windowlessSeconds -ge 2 -and -not $closeRequested) {
                    $process.Refresh()
                    if (-not $process.HasExited) {
                        $null = $process.CloseMainWindow()
                    }
                    $closeRequested = $true
                }

                if ($windowlessSeconds -ge 15 -and $trackedProcesses.Count -gt 0) {
                    $trackedProcesses | ForEach-Object {
                        Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
                    }
                }
            }

            if ($trackedProcesses.Count -eq 0) {
                $sharedStateSafe = $true
                break
            }

            Start-Sleep -Milliseconds 500
        }

        Copy-Item -LiteralPath $sharedAuth -Destination $profileAuth -Force
        Copy-Item -LiteralPath $recoveryAuth -Destination $sharedAuth -Force
        Remove-Item -LiteralPath $recoveryAuth -Force
        $authStaged = $false

        try {
            $postCloseSnapshot = @(Get-CimInstance Win32_Process -ErrorAction Stop)
            if (@($postCloseSnapshot | Where-Object { $_.Name -eq 'ChatGPT.exe' }).Count -gt 0) {
                throw 'Outro ChatGPT abriu durante o encerramento; a exportação dos projetos foi adiada.'
            }
            $null = Sync-CodexProjectRegistry -SharedHome $sharedHome -ProfilesRoot $profilesRoot -Mode Export
        }
        catch {
            $syncLog = Join-Path $profilesRoot 'project-sync.log'
            Add-Content -LiteralPath $syncLog -Value "$(Get-Date -Format o) Project export failed: $($_.Exception.Message)"
        }
        if ($PassThru) {
            return $process
        }
    }
    finally {
        if ($authStaged -and $sharedStateSafe -and (Test-Path -LiteralPath $recoveryAuth -PathType Leaf)) {
            try {
                if (Test-Path -LiteralPath $sharedAuth -PathType Leaf) {
                    Copy-Item -LiteralPath $sharedAuth -Destination $profileAuth -Force
                }
            }
            finally {
                Copy-Item -LiteralPath $recoveryAuth -Destination $sharedAuth -Force
                Remove-Item -LiteralPath $recoveryAuth -Force
            }
        }

        foreach ($entry in $saved.GetEnumerator()) {
            if ($null -eq $entry.Value) {
                Remove-Item -Path ("Env:$($entry.Key)") -ErrorAction SilentlyContinue
            }
            else {
                Set-Item -Path ("Env:$($entry.Key)") -Value $entry.Value
            }
        }

        if ($mutexHeld) {
            $mutex.ReleaseMutex()
        }
        $mutex.Dispose()
    }
}

function Start-CodexDesktopProfile {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [string]$DisplayName,

        [string]$ProfilesRoot = (Join-Path $env:LOCALAPPDATA 'CodexProfiles'),

        [string]$ParallelRoot = (Join-Path $env:LOCALAPPDATA 'CodexParallelDesktop'),

        [switch]$EnableCommonMcp,

        [switch]$OverwriteConfig,

        [switch]$ForceRefreshClone,

        [string[]]$AdditionalArguments,

        [switch]$PassThru
    )

    $profile = New-CodexDesktopProfile -ProfileName $ProfileName -DisplayName $DisplayName -ProfilesRoot $ProfilesRoot -ParallelRoot $ParallelRoot -EnableCommonMcp:$EnableCommonMcp -OverwriteConfig:$OverwriteConfig -ForceRefreshClone:$ForceRefreshClone -WhatIf:$WhatIfPreference

    if ($PSCmdlet.ShouldProcess($profile.DisplayName, 'Launch isolated Codex desktop profile')) {
        $process = Invoke-CodexDesktopLaunch -CloneExe $profile.CloneExe -ProfileHome $profile.Home -UiData $profile.UiData -AdditionalArguments $AdditionalArguments -PassThru:$PassThru
        if ($PassThru) {
            return [pscustomobject]@{
                ProfileName = $profile.ProfileName
                DisplayName = $profile.DisplayName
                Home = $profile.Home
                UiData = $profile.UiData
                CloneExe = $profile.CloneExe
                Process = $process
            }
        }
    }

    return $profile
}

function Install-CodexDesktopProfiles {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string[]]$ProfileName = @('alpha', 'bloom', 'apex', 'prime', 'flow', 'turbo', 'sonic', 'nova'),

        [switch]$EnableCommonMcp,

        [switch]$OverwriteConfig,

        [switch]$CreateDesktopShortcuts,

        [switch]$CreateStartMenuShortcuts,

        [string]$LauncherScriptPath,

        [switch]$AuthOnly,

        [switch]$ForceRefreshClone
    )

    $profileNames = Expand-CodexProfileNames -ProfileName $ProfileName

    $results = foreach ($name in $profileNames) {
        $displayName = if ($AuthOnly) { 'Codex Alternar Conta' } else { 'Codex ' + (Get-Culture).TextInfo.ToTitleCase((ConvertTo-CodexProfileKey -ProfileName $name)) }
        New-CodexDesktopProfile -ProfileName $name -DisplayName $displayName -EnableCommonMcp:$EnableCommonMcp -OverwriteConfig:$OverwriteConfig -CreateDesktopShortcut:$CreateDesktopShortcuts -CreateStartMenuShortcut:$CreateStartMenuShortcuts -LauncherScriptPath $LauncherScriptPath -AuthOnly:$AuthOnly -ForceRefreshClone:$ForceRefreshClone -WhatIf:$WhatIfPreference
    }

    return $results
}

Export-ModuleMember -Function Get-CodexProfilePaths, New-CodexDesktopProfile, Start-CodexDesktopProfile, Install-CodexDesktopProfiles
