<#
.SYNOPSIS
    Comprehensive PowerShell wrapper for managing Windows packages via winget.

.DESCRIPTION
    Provides an interactive menu (upgrades with multi-select/ranges/filtering,
    search & install, list & uninstall, show details, pin/unpin management,
    settings toggles, and Task Scheduler setup) as well as non-interactive
    CLI switches for automation.

    By default, the script self-elevates to Administrator immediately on launch
    on Windows. Pass -NoElevate to skip elevation (for example, when running
    dry-runs, tests, or from an already elevated Scheduled Task).

.PARAMETER UpgradeAll
    Non-interactively upgrade all available packages.

.PARAMETER Id
    One or more exact package IDs to upgrade non-interactively. Supports
    comma-separated values when invoked via powershell.exe -File.

.PARAMETER DryRun
    Preview winget commands and Scheduled Task specifications without executing changes.

.PARAMETER IncludeUnknown
    Include packages with unknown installed versions (--include-unknown).

.PARAMETER Source
    Restrict winget commands to a specific source (for example, 'winget' or 'msstore').
    Defaults to empty (all configured sources).

.PARAMETER NoSilent
    Do not pass --silent to winget upgrade/install/uninstall commands.

.PARAMETER PromptAgreements
    Do not auto-pass --accept-source-agreements / --accept-package-agreements.

.PARAMETER NoElevate
    Skip automatic Administrator self-elevation on launch.

.PARAMETER RegisterScheduledTask
    Register or update a Windows Scheduled Task running this script with -UpgradeAll.

.PARAMETER UnregisterScheduledTask
    Remove the configured Windows Scheduled Task.

.PARAMETER Schedule
    Trigger cadence for -RegisterScheduledTask: Daily, Weekly, or AtLogon.

.PARAMETER ScheduleTime
    24-hour HH:mm time for Daily or Weekly scheduled tasks. Defaults to 09:00.

.PARAMETER TaskName
    Scheduled Task name. Defaults to WingetAutoUpdater.

.EXAMPLE
    .\winget-updater.ps1
    Launches the interactive menu (self-elevates on Windows).

.EXAMPLE
    .\winget-updater.ps1 -UpgradeAll -IncludeUnknown -DryRun -NoElevate
    Previews the upgrade-all command without elevating or making changes.

.EXAMPLE
    .\winget-updater.ps1 -Id Git.Git,7zip.7zip -Source winget
    Upgrades specific packages non-interactively.

.EXAMPLE
    .\winget-updater.ps1 -RegisterScheduledTask -Schedule Weekly -ScheduleTime 10:30
    Registers a weekly scheduled auto-upgrade task under the current user.
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$UpgradeAll,
    [string[]]$Id,
    [switch]$DryRun,
    [switch]$IncludeUnknown,
    [string]$Source = '',
    [switch]$NoSilent,
    [switch]$PromptAgreements,
    [switch]$NoElevate,
    [switch]$RegisterScheduledTask,
    [switch]$UnregisterScheduledTask,
    [ValidateSet('Daily', 'Weekly', 'AtLogon')]
    [string]$Schedule = 'Daily',
    [string]$ScheduleTime = '09:00',
    [string]$TaskName = 'WingetAutoUpdater'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptPath = $PSCommandPath
$scriptDir = Split-Path -Parent $scriptPath
$srcDir = Join-Path -Path $scriptDir -ChildPath 'src'
$modulePath = Join-Path -Path $srcDir -ChildPath 'WingetUpdater.psd1'

if (-not (Test-Path -LiteralPath $modulePath)) {
    Write-Host "Required module not found at: $modulePath" -ForegroundColor Red
    exit 1
}

Import-Module -Name $modulePath -Force

# Normalize comma-separated -Id values (needed when invoked via powershell.exe -File).
$packageIds = @()
if ($null -ne $Id -and $Id.Count -gt 0) {
    $packageIds = @(
        $Id |
            ForEach-Object { $_ -split ',' } |
            ForEach-Object { $_.Trim() } |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    )
}

if ($RegisterScheduledTask -and $UnregisterScheduledTask) {
    Write-Host 'Specify either -RegisterScheduledTask or -UnregisterScheduledTask, not both.' -ForegroundColor Red
    exit 2
}

if ($UpgradeAll -and $packageIds.Count -gt 0) {
    Write-Host 'Specify either -UpgradeAll or -Id, not both.' -ForegroundColor Red
    exit 2
}

$isNonInteractive = ($UpgradeAll -or $packageIds.Count -gt 0 -or $RegisterScheduledTask -or $UnregisterScheduledTask)

# Always self-elevate on Windows immediately on launch unless -NoElevate is specified.
if (-not $NoElevate -and (Test-IsWindowsPlatform) -and -not (Test-IsAdministrator)) {
    try {
        $elevExit = Invoke-SelfElevation `
            -ScriptPath $scriptPath `
            -BoundParameters $PSBoundParameters `
            -NoExit:(-not $isNonInteractive) `
            -WaitForExit:$isNonInteractive
        exit $elevExit
    }
    catch {
        Write-Host "Administrator elevation failed or was cancelled: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}

Initialize-ConsoleEncoding

$silent = -not $NoSilent.IsPresent
$acceptAgreements = -not $PromptAgreements.IsPresent

# Scheduled Task operations do not require winget at registration time.
if ($RegisterScheduledTask) {
    try {
        $taskResult = Register-WingetScheduledTask `
            -ScriptPath $scriptPath `
            -Schedule $Schedule `
            -Time $ScheduleTime `
            -TaskName $TaskName `
            -Source $Source `
            -IncludeUnknown:$IncludeUnknown `
            -Silent $silent `
            -AcceptAgreements $acceptAgreements `
            -DryRun:$DryRun
        Write-Host $taskResult.Message -ForegroundColor Green
        if ($DryRun) {
            Write-Host "  Execute:   $($taskResult.Spec.Execute)" -ForegroundColor Gray
            Write-Host "  Arguments: $($taskResult.Spec.Arguments)" -ForegroundColor Gray
        }
        exit 0
    }
    catch {
        Write-Host "Failed to register scheduled task: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}

if ($UnregisterScheduledTask) {
    try {
        $taskResult = Unregister-WingetScheduledTask -TaskName $TaskName -DryRun:$DryRun
        Write-Host $taskResult.Message -ForegroundColor Green
        exit 0
    }
    catch {
        Write-Host "Failed to remove scheduled task: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}

if (-not $DryRun -and -not (Test-WingetAvailable)) {
    Write-Host 'winget was not found on PATH. Install "App Installer" from the Microsoft Store and try again.' -ForegroundColor Red
    exit 1
}

if ($UpgradeAll) {
    $result = Invoke-WingetPackageAction `
        -Action 'UpgradeAll' `
        -Source $Source `
        -Silent:$silent `
        -IncludeUnknown:$IncludeUnknown `
        -AcceptAgreements $acceptAgreements `
        -DryRun:$DryRun `
        -StreamOutput

    $summary = Format-ActionSummary -Results @($result)
    foreach ($line in $summary.Lines) {
        Write-Host $line
    }
    exit (Get-OverallExitCode -Results @($result))
}

if ($packageIds.Count -gt 0) {
    $results = New-Object System.Collections.Generic.List[object]
    foreach ($pkgId in $packageIds) {
        Write-Host "Processing $pkgId..." -ForegroundColor Cyan
        $res = Invoke-WingetPackageAction `
            -Action 'Upgrade' `
            -Id $pkgId `
            -Source $Source `
            -Silent:$silent `
            -IncludeUnknown:$IncludeUnknown `
            -AcceptAgreements $acceptAgreements `
            -DryRun:$DryRun `
            -StreamOutput
        $results.Add($res)
    }

    $summary = Format-ActionSummary -Results $results.ToArray()
    foreach ($line in $summary.Lines) {
        Write-Host $line
    }
    exit (Get-OverallExitCode -Results $results.ToArray())
}

Start-WingetInteractiveMenu `
    -ScriptPath $scriptPath `
    -Source $Source `
    -IncludeUnknown $IncludeUnknown.IsPresent `
    -Silent $silent `
    -DryRun $DryRun.IsPresent `
    -AcceptAgreements $acceptAgreements
exit 0
