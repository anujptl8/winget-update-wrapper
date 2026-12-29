# Winget Updater Tool

A modular PowerShell wrapper for managing Windows applications with `winget`. Compatible with both **Windows PowerShell 5.1** and **PowerShell 7+ (`pwsh`)**.

## Features

- **Reliable upgrade parsing & execution**
  - Fixed-column header/separator parsing (handles spaces in names, `<` version prefixes, missing/present `Source` columns, and separates standard, explicit-targeting, and pinned sections).
  - Strips spinner frames, progress bars, transfer counters, and `\r` redraws; flags truncated package IDs (`[TRUNCATED]`).
  - UTF-8 console encoding for clean output on Windows PowerShell 5.1.
  - Distinguishes clean empty checks, source failures, and unparsed output instead of silently reporting "no upgrades."
  - Passes `--exact`, `--source`, `--silent`, `--include-unknown`, and `--accept-source-agreements` / `--accept-package-agreements` consistently, with mapped exit-code summaries (winget HRESULT and MSI codes).
- **Interactive menu loop**
  - Multi-select upgrades with single indices, comma lists, ranges, or keywords (`1`, `1,3-5`, `all`).
  - Inline filtering (`f <term>` / `c`), details (`s <#>`), quick pinning (`p <#>`), `--include-unknown` toggle (`u`), and refresh (`r`).
  - Upgrade all, search & install, list & uninstall, `winget show` details, pin management (normal, blocking, version/wildcard, remove, reset), live settings toggles, and dry-run previews.
- **CLI flags & Task Scheduler automation**
  - Non-interactive switches for scripting and CI/dry-runs.
  - Built-in Windows Task Scheduler helper that registers the task under the current user with `Highest` run level (since `winget` CLI is unsupported under `NT AUTHORITY\SYSTEM`).

## Repository Structure

```text
winget-update-wrapper/
├── winget-updater.ps1        # Main CLI entrypoint & self-elevation wrapper
├── winget-update-runner.bat  # Double-click launcher (prefers pwsh.exe, falls back to powershell.exe)
├── src/
│   ├── WingetUpdater.psd1    # Module manifest
│   └── WingetUpdater.psm1    # Core parsing, argument builders, actions, scheduler, & menu UI
└── tests/
    └── WingetUpdater.Tests.ps1  # Pester unit tests (mocked winget)
```

## How to Use

### Interactive Mode

Double-click `winget-update-runner.bat`, **or** run from PowerShell:

```powershell
.\winget-updater.ps1
```

By default, `winget-updater.ps1` immediately self-elevates to Administrator on Windows while preserving all passed arguments and the active PowerShell host (`pwsh.exe` or `powershell.exe`). Pass `-NoElevate` to skip elevation (for example, for dry-runs, tests, or already elevated scheduled tasks).

### CLI Examples

```powershell
# Preview upgrading all packages across all sources (including unknown versions)
.\winget-updater.ps1 -UpgradeAll -IncludeUnknown -DryRun -NoElevate

# Upgrade specific packages non-interactively from the winget source
.\winget-updater.ps1 -Id Git.Git,7zip.7zip -Source winget

# Upgrade without --silent or auto-accepted agreements
.\winget-updater.ps1 -Id Microsoft.PowerToys -NoSilent -PromptAgreements

# Preview or register a weekly scheduled auto-upgrade task (current user, Highest run level)
.\winget-updater.ps1 -RegisterScheduledTask -Schedule Weekly -ScheduleTime 09:00 -IncludeUnknown -DryRun -NoElevate
.\winget-updater.ps1 -RegisterScheduledTask -Schedule Weekly -ScheduleTime 09:00 -IncludeUnknown

# Remove the scheduled task
.\winget-updater.ps1 -UnregisterScheduledTask -TaskName WingetAutoUpdater

# View full PowerShell help
Get-Help .\winget-updater.ps1 -Full
```

### Parameters

| Parameter | Description |
| --- | --- |
| `-UpgradeAll` | Non-interactively upgrade all available packages (`winget upgrade --all`). |
| `-Id <string[]>` | Upgrade specific exact package IDs (supports comma-separated values). |
| `-DryRun` | Preview commands and scheduled task details without making changes. |
| `-IncludeUnknown` | Include packages with unknown installed versions (`--include-unknown`). |
| `-Source <string>` | Restrict operations to a single source (e.g. `winget`, `msstore`). Empty means all sources. |
| `-NoSilent` | Omit `--silent` from upgrade, install, and uninstall commands. |
| `-PromptAgreements` | Omit `--accept-source-agreements` and `--accept-package-agreements`. |
| `-NoElevate` | Skip automatic Administrator self-elevation on launch. |
| `-RegisterScheduledTask` | Register or update a Windows Scheduled Task running `-UpgradeAll -NoElevate`. |
| `-UnregisterScheduledTask` | Remove the configured Windows Scheduled Task. |
| `-Schedule <Daily\|Weekly\|AtLogon>` | Trigger schedule for `-RegisterScheduledTask` (default: `Daily`). |
| `-ScheduleTime <HH:mm>` | 24-hour time for `Daily`/`Weekly` tasks (default: `09:00`). |
| `-TaskName <string>` | Scheduled task name (default: `WingetAutoUpdater`). |

## Running Tests

Unit tests use **Pester 5+** with mocked `winget` calls (no live Windows `winget` installation required):

```powershell
Invoke-Pester -Path ./tests/WingetUpdater.Tests.ps1 -Output Detailed
```
