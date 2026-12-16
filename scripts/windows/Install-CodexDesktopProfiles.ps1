[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [switch]$CreateDesktopShortcuts,
    [switch]$CreateStartMenuShortcuts,
    [switch]$NoShortcuts,
    [string]$ShortcutRoot,
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'CodexProfiles\app')
)

$ErrorActionPreference = 'Stop'
$sourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$corePath = Join-Path $sourceRoot 'src\CodexProfiles\CodexSwitcherCore.psm1'
Import-Module $corePath -Force -DisableNameChecking

if (-not $NoShortcuts -and -not $CreateDesktopShortcuts -and -not $CreateStartMenuShortcuts) {
    $CreateDesktopShortcuts = $true
    $CreateStartMenuShortcuts = $true
}

if (-not $PSCmdlet.ShouldProcess($InstallRoot, 'Instalar ou atualizar Codex Account Switcher')) { return }
$installMutex = New-CodexSwitcherMutex
try { $launcherPath = Install-CodexSwitcherFiles -SourceRoot $sourceRoot -InstallRoot $InstallRoot }
finally { $installMutex.ReleaseMutex(); $installMutex.Dispose() }
if (-not $NoShortcuts) {
    $shell = New-Object -ComObject WScript.Shell
    $arguments = '"{0}"' -f (Join-Path $InstallRoot 'scripts\windows\Start-CodexAccountSwitcher.vbs')
    $iconPath = (Join-Path $env:SystemRoot 'System32\shell32.dll') + ',0'
    $package = Get-AppxPackage -Name 'OpenAI.Codex' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($package) {
        $candidateIcon = Join-Path $package.InstallLocation 'app\ChatGPT.exe'
        if (Test-Path -LiteralPath $candidateIcon -PathType Leaf) { $iconPath = $candidateIcon + ',0' }
    }

    function New-AccountSwitcherShortcut([string]$ShortcutPath) {
        New-Item -ItemType Directory -Path (Split-Path -Parent $ShortcutPath) -Force | Out-Null
        $shortcut = $shell.CreateShortcut($ShortcutPath)
        $shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\wscript.exe'
        $shortcut.Arguments = $arguments
        $shortcut.WorkingDirectory = $InstallRoot
        $shortcut.Description = 'Escolher a conta do ChatGPT e abrir o aplicativo oficial'
        $shortcut.IconLocation = $iconPath
        $shortcut.Save()
    }

    if ($CreateDesktopShortcuts) {
        $desktop = if ($ShortcutRoot) { Join-Path $ShortcutRoot 'Desktop' } else { [Environment]::GetFolderPath('DesktopDirectory') }
        New-AccountSwitcherShortcut -ShortcutPath (Join-Path $desktop 'Codex Alternar Conta.lnk')
    }
    if ($CreateStartMenuShortcuts) {
        $programs = if ($ShortcutRoot) { Join-Path $ShortcutRoot 'Programs' } else { [Environment]::GetFolderPath('Programs') }
        New-AccountSwitcherShortcut -ShortcutPath (Join-Path (Join-Path $programs 'Codex Profiles') 'Codex Alternar Conta.lnk')
    }
}

Write-Output "Instalado em: $InstallRoot"
Write-Output "Atalho do alternador: $launcherPath"
