#Requires -Version 5.1

BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $moduleManifest = Join-Path -Path (Join-Path -Path $repoRoot -ChildPath 'src') -ChildPath 'WingetUpdater.psd1'
    Import-Module -Name $moduleManifest -Force
}

Describe 'Split-WingetLines' {
    It 'strips spinners, progress bars, transfer counters, and overwrites CR redraws' {
        $block = [char]0x2588
        $shade = [char]0x2592
        $braille = [char]0x280B
        $raw = @(
            "   - `r   \ `r   | `rName               Id                    Version   Available  Source"
            "   $braille"
            "  $block$block$block$shade$shade 12.4 MB / 40.0 MB"
            "  45.2 KB / 100 KB"
            '--------------------------------------------------------------------------------'
            '7-Zip 23.01 (x64)  7zip.7zip             23.01     24.08      winget'
            '   '
        )

        $clean = @(Split-WingetLines -InputLines $raw)
        $clean.Count | Should -Be 3
        $clean[0] | Should -Be 'Name               Id                    Version   Available  Source'
        $clean[1] | Should -Match '^-{10,}$'
        $clean[2] | Should -Match '^7-Zip'
    }

    It 'returns empty array for null or empty input' {
        @(Split-WingetLines -InputLines $null).Count | Should -Be 0
        @(Split-WingetLines -InputLines @()).Count | Should -Be 0
    }
}

Describe 'ConvertFrom-WingetTable' {
    It 'parses upgrade table with spaces in names, < version prefix, and footer notes' {
        $lines = @(
            'Name                        Id                        Version     Available  Source'
            '-----------------------------------------------------------------------------------'
            'Git                         Git.Git                   2.44.0      2.47.1     winget'
            'Visual Studio Code          Microsoft.VisualStudioCo  < 1.90.0    1.95.2     winget'
            'Windows Terminal            Microsoft.WindowsTerminal 1.20.11781  1.21.2911  msstore'
            '3 upgrades available.'
            '1 package(s) have version numbers that cannot be determined.'
        )

        $result = ConvertFrom-WingetTable -InputLines $lines
        $result.FoundHeader | Should -BeTrue
        $result.Rows.Count | Should -Be 3
        $result.Rows[0].Name | Should -Be 'Git'
        $result.Rows[0].Id | Should -Be 'Git.Git'
        $result.Rows[0].Version | Should -Be '2.44.0'
        $result.Rows[0].Available | Should -Be '2.47.1'
        $result.Rows[0].Source | Should -Be 'winget'
        $result.Rows[1].Version | Should -Be '< 1.90.0'
        $result.Rows[2].Source | Should -Be 'msstore'
        $result.Notes.Count | Should -Be 2
        $result.UnrecognizedLines.Count | Should -Be 0
    }

    It 'flags truncated package IDs ending in Unicode ellipsis' {
        $ellipsis = [char]0x2026
        $lines = @(
            'Name             Id                       Version   Available  Source'
            '---------------------------------------------------------------------'
            "Some Long App    Vendor.SomeVeryLongPkg$ellipsis  1.0.0     2.0.0      winget"
        )

        $result = ConvertFrom-WingetTable -InputLines $lines
        $result.Rows.Count | Should -Be 1
        $result.Rows[0].IsTruncated | Should -BeTrue
    }

    It 'parses tables without a Source column' {
        $lines = @(
            'Name          Id                Version   Available'
            '---------------------------------------------------'
            '7-Zip         7zip.7zip         23.01     24.08'
        )

        $result = ConvertFrom-WingetTable -InputLines $lines
        $result.Rows.Count | Should -Be 1
        $result.Rows[0].Id | Should -Be '7zip.7zip'
        $result.Rows[0].Available | Should -Be '24.08'
        $result.Rows[0].PSObject.Properties['Source'] | Should -BeNullOrEmpty
    }

    It 'separates Standard, Explicit, and Pinned sections in upgrade output' {
        $lines = @(
            'Name          Id                  Version   Available  Source'
            '-------------------------------------------------------------'
            'Git           Git.Git             2.44.0    2.47.1     winget'
            'The following packages have an upgrade available, but require explicit targeting for upgrade:'
            'Name          Id                  Version   Available  Source'
            '-------------------------------------------------------------'
            'PowerShell    Microsoft.PowerShell 7.4.0    7.4.6      winget'
            'The following packages have pins that prevent upgrade:'
            'Name          Id                  Version   Available  Source'
            '-------------------------------------------------------------'
            'Node.js       OpenJS.NodeJS.LTS   20.11.0   22.12.0    winget'
        )

        $result = ConvertFrom-WingetTable -InputLines $lines
        $result.Rows.Count | Should -Be 3
        $result.Rows[0].Section | Should -Be 'Standard'
        $result.Rows[1].Section | Should -Be 'Explicit'
        $result.Rows[2].Section | Should -Be 'Pinned'
    }

    It 'parses winget pin list table keeping multi-word Pin type header intact' {
        $lines = @(
            'Name          Id                   Version  Source  Pin type   Pinned version'
            '-----------------------------------------------------------------------------'
            'Node.js       OpenJS.NodeJS.LTS    20.11.0  winget  Gating     20.*'
            'PowerToys     Microsoft.PowerToys  0.80.0   winget  Blocking'
        )

        $result = ConvertFrom-WingetTable -InputLines $lines
        $result.Rows.Count | Should -Be 2
        $result.Rows[0].PinType | Should -Be 'Gating'
        $result.Rows[0].PinnedVersion | Should -Be '20.*'
        $result.Rows[1].PinType | Should -Be 'Blocking'
        $result.Rows[1].PinnedVersion | Should -Be ''
    }

    It 'records unrecognized non-empty lines instead of silently dropping them' {
        $lines = @(
            'Name          Id                Version   Available  Source'
            '-----------------------------------------------------------'
            'totally unexpected layout line without valid id'
        )

        $result = ConvertFrom-WingetTable -InputLines $lines
        $result.Rows.Count | Should -Be 0
        $result.UnrecognizedLines.Count | Should -Be 1
    }
}

Describe 'Resolve-SelectionIndices' {
    It 'parses single index, comma list, ranges, reversed ranges, and deduplicates' {
        $r = Resolve-SelectionIndices -InputText '1, 5-3, 3, 7' -MaxIndex 8
        $r.IsValid | Should -BeTrue
        ($r.Indices -join ',') | Should -Be '1,3,4,5,7'
        $r.InvalidTokens.Count | Should -Be 0
    }

    It 'handles all / a / * keywords' {
        foreach ($kw in @('all', 'ALL', 'a', '*')) {
            $r = Resolve-SelectionIndices -InputText $kw -MaxIndex 4
            $r.IsValid | Should -BeTrue
            ($r.Indices -join ',') | Should -Be '1,2,3,4'
        }
    }

    It 'rejects out-of-range and non-numeric tokens' {
        $r1 = Resolve-SelectionIndices -InputText '0,9,abc' -MaxIndex 5
        $r1.IsValid | Should -BeFalse
        $r1.InvalidTokens.Count | Should -Be 3

        $r2 = Resolve-SelectionIndices -InputText '2-6' -MaxIndex 5
        $r2.IsValid | Should -BeFalse
    }
}

Describe 'Select-WingetPackages' {
    It 'filters case-insensitively across Name, Id, Source, and versions' {
        $pkgs = @(
            [PSCustomObject]@{ Name = 'Git'; Id = 'Git.Git'; Version = '2.44'; Available = '2.47'; Source = 'winget' }
            [PSCustomObject]@{ Name = 'Windows Terminal'; Id = 'Microsoft.WindowsTerminal'; Version = '1.20'; Available = '1.21'; Source = 'msstore' }
        )

        @(Select-WingetPackages -Packages $pkgs -Filter 'MSSTORE').Count | Should -Be 1
        @(Select-WingetPackages -Packages $pkgs -Filter 'git').Count | Should -Be 1
        @(Select-WingetPackages -Packages $pkgs -Filter '').Count | Should -Be 2
        @(Select-WingetPackages -Packages $pkgs -Filter 'nonexistent').Count | Should -Be 0
    }
}

Describe 'Argument builders' {
    It 'builds exact upgrade args with source, silent, unknown, and agreements' {
        $a = New-WingetUpgradeArguments -Id 'Git.Git' -Source 'winget' -Silent -IncludeUnknown -AcceptAgreements $true
        ($a -join ' ') | Should -Be 'upgrade --id Git.Git --exact --source winget --silent --include-unknown --accept-source-agreements --accept-package-agreements'
    }

    It 'omits agreements when AcceptAgreements is false' {
        $a = New-WingetUpgradeArguments -All -AcceptAgreements $false
        ($a -join ' ') | Should -Be 'upgrade --all'
    }

    It 'builds list-only upgrade args without --exact or --accept-package-agreements' {
        $a = New-WingetUpgradeArguments -ListOnly -IncludeUnknown
        ($a -join ' ') | Should -Be 'upgrade --include-unknown --accept-source-agreements'
    }

    It 'builds uninstall args without --accept-package-agreements' {
        $a = New-WingetUninstallArguments -Id '7zip.7zip' -Silent -AcceptAgreements $true
        ($a -join ' ') | Should -Be 'uninstall --id 7zip.7zip --exact --silent --accept-source-agreements'
    }

    It 'builds install, show, search, list, and pin args correctly' {
        ((New-WingetInstallArguments -Id 'Git.Git' -Silent) -join ' ') |
            Should -Be 'install --id Git.Git --exact --silent --accept-source-agreements --accept-package-agreements'
        ((New-WingetShowArguments -Id 'Git.Git' -Source 'winget') -join ' ') |
            Should -Be 'show --id Git.Git --exact --source winget --accept-source-agreements'
        ((New-WingetSearchArguments -Query 'vscode' -Source 'winget') -join ' ') |
            Should -Be 'search vscode --source winget --accept-source-agreements'
        ((New-WingetListArguments -Query 'python') -join ' ') |
            Should -Be 'list python --accept-source-agreements'
        ((New-WingetPinArguments -SubCommand 'Add' -Id 'OpenJS.NodeJS.LTS' -Version '20.*') -join ' ') |
            Should -Be 'pin add --id OpenJS.NodeJS.LTS --exact --version 20.* --accept-source-agreements'
        ((New-WingetPinArguments -SubCommand 'Add' -Id 'Microsoft.PowerToys' -Blocking) -join ' ') |
            Should -Be 'pin add --id Microsoft.PowerToys --exact --blocking --accept-source-agreements'
        ((New-WingetPinArguments -SubCommand 'Remove' -Id 'Microsoft.PowerToys') -join ' ') |
            Should -Be 'pin remove --id Microsoft.PowerToys --exact --accept-source-agreements'
        ((New-WingetPinArguments -SubCommand 'Reset' -Force) -join ' ') |
            Should -Be 'pin reset --force --accept-source-agreements'
    }

    It 'throws when both -Blocking and -Version are passed to pin add' {
        { New-WingetPinArguments -SubCommand 'Add' -Id 'Foo.Bar' -Blocking -Version '1.*' } | Should -Throw
    }
}

Describe 'Get-WingetExitCodeInfo' {
    It 'maps known HRESULT and MSI codes accurately' {
        $ok = Get-WingetExitCodeInfo -ExitCode 0
        $ok.Category | Should -Be 'Succeeded'
        $ok.Hex | Should -Be '0x00000000'

        $reboot = Get-WingetExitCodeInfo -ExitCode 3010
        $reboot.Category | Should -Be 'RebootRequired'

        $noUpdate = Get-WingetExitCodeInfo -ExitCode -1978335189
        $noUpdate.Category | Should -Be 'Skipped'
        $noUpdate.Hex | Should -Be '0x8A15002B'

        $pinned = Get-WingetExitCodeInfo -ExitCode -1978335128
        $pinned.Category | Should -Be 'Skipped'
        $pinned.Hex | Should -Be '0x8A150068'

        $upgradeAllFail = Get-WingetExitCodeInfo -ExitCode -1978335188
        $upgradeAllFail.Category | Should -Be 'Failed'
        $upgradeAllFail.Hex | Should -Be '0x8A15002C'

        $sourceFail = Get-WingetExitCodeInfo -ExitCode -1978335157
        $sourceFail.Category | Should -Be 'Failed'
        $sourceFail.Hex | Should -Be '0x8A15004B'
    }
}

Describe 'Get-WingetUpgradeReport (mocked Invoke-WingetCommand)' {
    It 'distinguishes CleanEmpty, SourceFailed, Unparsed, and HasUpgrades' {
        Mock -ModuleName WingetUpdater Invoke-WingetCommand {
            return [PSCustomObject]@{
                Arguments = $Arguments
                ExitCode  = -1978335212
                Output    = @('No installed package found matching input criteria.')
                Success   = $false
            }
        }
        (Get-WingetUpgradeReport).Status | Should -Be 'CleanEmpty'

        Mock -ModuleName WingetUpdater Invoke-WingetCommand {
            return [PSCustomObject]@{
                Arguments = $Arguments
                ExitCode  = -1978335157
                Output    = @('Failed when searching source: winget')
                Success   = $false
            }
        }
        (Get-WingetUpgradeReport).Status | Should -Be 'SourceFailed'

        Mock -ModuleName WingetUpdater Invoke-WingetCommand {
            return [PSCustomObject]@{
                Arguments = $Arguments
                ExitCode  = 0
                Output    = @('Unexpected format change from future winget version')
                Success   = $true
            }
        }
        (Get-WingetUpgradeReport).Status | Should -Be 'Unparsed'

        Mock -ModuleName WingetUpdater Invoke-WingetCommand {
            return [PSCustomObject]@{
                Arguments = $Arguments
                ExitCode  = 0
                Output    = @(
                    'Name   Id       Version  Available  Source'
                    '------------------------------------------'
                    'Git    Git.Git  2.44.0   2.47.1     winget'
                    '1 upgrades available.'
                    '2 package(s) have version numbers that cannot be determined.'
                )
                Success   = $true
            }
        }
        $rep = Get-WingetUpgradeReport
        $rep.Status | Should -Be 'HasUpgrades'
        $rep.Packages.Count | Should -Be 1
        $rep.UnknownVersionCount | Should -Be 2
    }
}

Describe 'Invoke-WingetPackageAction & Format-ActionSummary' {
    It 'returns DryRun without calling Invoke-WingetCommand' {
        Mock -ModuleName WingetUpdater Invoke-WingetCommand { throw 'Should not be called in DryRun' }
        $res = Invoke-WingetPackageAction -Action 'Upgrade' -Id 'Git.Git' -Name 'Git' -Silent -DryRun
        $res.Status | Should -Be 'DryRun'
        $res.Command | Should -Be 'winget upgrade --id Git.Git --exact --silent --accept-source-agreements --accept-package-agreements'
        Should -Invoke -ModuleName WingetUpdater -CommandName Invoke-WingetCommand -Times 0
    }

    It 'summarizes mixed results and computes overall exit code' {
        $results = @(
            [PSCustomObject]@{ Status = 'Succeeded'; Name = 'Git'; Id = 'Git.Git'; Message = 'Success'; ExitCode = 0; Hex = '0x00000000' }
            [PSCustomObject]@{ Status = 'RebootRequired'; Name = 'VC++'; Id = 'Microsoft.VCRedist'; Message = 'Restart required'; ExitCode = 3010; Hex = '0x00000BC2' }
            [PSCustomObject]@{ Status = 'Failed'; Name = 'App'; Id = 'Vendor.App'; Message = 'In use'; ExitCode = -1978334975; Hex = '0x8A150101' }
        )

        $summary = Format-ActionSummary -Results $results
        $summary.Succeeded | Should -Be 1
        $summary.RebootRequired | Should -Be 1
        $summary.Failed | Should -Be 1
        (Get-OverallExitCode -Results $results) | Should -Be 1
        (Get-OverallExitCode -Results @($results[0], $results[1])) | Should -Be 0
    }
}

Describe 'ConvertTo-ElevationArgumentString & New-ScheduledTaskSpec' {
    It 'quotes paths with spaces and preserves switches, strings, and arrays' {
        $argStr = ConvertTo-ElevationArgumentString `
            -ScriptPath 'C:\My Tools\winget-updater.ps1' `
            -BoundParameters @{
                IncludeUnknown = $true
                Source         = 'my source'
                Id             = @('Git.Git', '7zip.7zip')
                DryRun         = $false
            } `
            -NoExit

        $argStr | Should -Be '-NoExit -ExecutionPolicy Bypass -File "C:\My Tools\winget-updater.ps1" -Id Git.Git,7zip.7zip -IncludeUnknown -Source "my source"'
    }

    It 'builds a valid Scheduled Task spec running as user with NoElevate and UpgradeAll' {
        $spec = New-ScheduledTaskSpec `
            -ScriptPath 'C:\Tools\winget-updater.ps1' `
            -Schedule 'Weekly' `
            -Time '10:30' `
            -TaskName 'MyWingetTask' `
            -Source 'winget' `
            -IncludeUnknown `
            -ExecutablePath 'C:\Program Files\PowerShell\7\pwsh.exe'

        $spec.TaskName | Should -Be 'MyWingetTask'
        $spec.Schedule | Should -Be 'Weekly'
        $spec.Time | Should -Be '10:30'
        $spec.RunLevel | Should -Be 'Highest'
        $spec.Arguments | Should -Match '-UpgradeAll'
        $spec.Arguments | Should -Match '-NoElevate'
        $spec.Arguments | Should -Match '-IncludeUnknown'
        $spec.Arguments | Should -Match '-Source winget'
    }

    It 'rejects invalid HH:mm schedule times' {
        { New-ScheduledTaskSpec -ScriptPath 'C:\winget-updater.ps1' -Schedule 'Daily' -Time '25:99' } | Should -Throw
    }

    It 'supports DryRun for Register and Unregister scheduled task helpers' {
        $reg = Register-WingetScheduledTask -ScriptPath 'C:\winget-updater.ps1' -Schedule 'AtLogon' -DryRun
        $reg.Status | Should -Be 'DryRun'
        $reg.Spec.Time | Should -Be ''

        $unreg = Unregister-WingetScheduledTask -TaskName 'WingetAutoUpdater' -DryRun
        $unreg.Status | Should -Be 'DryRun'
    }
}
