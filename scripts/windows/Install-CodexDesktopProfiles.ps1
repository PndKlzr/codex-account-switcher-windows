[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string[]]$ProfileName = @('trabalho', 'pessoal'),

    [switch]$EnableCommonMcp,

    [switch]$OverwriteConfig,

    [switch]$CreateDesktopShortcuts,

    [switch]$CreateStartMenuShortcuts,

    [switch]$ForceRefreshClone
)

$ErrorActionPreference = 'Stop'
$modulePath = Join-Path $PSScriptRoot '..\..\src\CodexProfiles\CodexProfiles.psd1'
Import-Module (Resolve-Path $modulePath) -Force

$launcherScriptPath = Join-Path $PSScriptRoot 'Switch-CodexDesktopAccount.ps1'
$installParameters = @{}
foreach ($parameterName in $PSBoundParameters.Keys) {
    $installParameters[$parameterName] = $PSBoundParameters[$parameterName]
}
if (-not $installParameters.ContainsKey('ProfileName')) {
    $installParameters['ProfileName'] = @('trabalho', 'pessoal')
}
Install-CodexDesktopProfiles @installParameters -LauncherScriptPath $launcherScriptPath -AuthOnly
