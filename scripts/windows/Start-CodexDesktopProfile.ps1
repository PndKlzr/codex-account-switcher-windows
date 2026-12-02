[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [string]$ProfileName,

    [string]$DisplayName,

    [switch]$EnableCommonMcp,

    [switch]$OverwriteConfig,

    [switch]$ForceRefreshClone,

    [string[]]$AdditionalArguments,

    [switch]$PassThru
)

$ErrorActionPreference = 'Stop'
try {
    $modulePath = Join-Path $PSScriptRoot '..\..\src\CodexProfiles\CodexProfiles.psd1'
    Import-Module (Resolve-Path $modulePath) -Force
    Start-CodexDesktopProfile @PSBoundParameters
}
catch {
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.MessageBox]::Show(
        $_.Exception.Message,
        'Codex Profiles',
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    ) | Out-Null
    exit 1
}
