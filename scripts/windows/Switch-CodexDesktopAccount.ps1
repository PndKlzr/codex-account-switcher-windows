[CmdletBinding()]
param(
    [string]$ProfileName,
    [switch]$AskProfile,
    [string]$DisplayName
)

$ErrorActionPreference = 'Stop'
$launcher = Join-Path $PSScriptRoot 'Start-CodexAccountSwitcher.ps1'
if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) {
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.MessageBox]::Show(
        'O alternador atualizado não está ao lado deste atalho. Execute novamente Install-CodexDesktopProfiles.ps1 para atualizar os atalhos.',
        'Atualize o Codex Account Switcher', 'OK', 'Warning') | Out-Null
    exit 1
}

$arguments = @{ }
if ($ProfileName) { $arguments.ProfileKey = $ProfileName }
& $launcher @arguments
