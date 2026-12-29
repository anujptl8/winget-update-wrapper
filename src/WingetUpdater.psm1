#Requires -Version 5.1
Set-StrictMode -Version Latest

# ---------------------------------------------------------------------------
# Environment & Elevation Helpers
# ---------------------------------------------------------------------------

function Test-IsWindowsPlatform {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if ($env:OS -eq 'Windows_NT') {
        return $true
    }
    if ($PSVersionTable.PSEdition -eq 'Desktop') {
        return $true
    }
    $isWinVar = Get-Variable -Name 'IsWindows' -ErrorAction SilentlyContinue
    if ($null -ne $isWinVar -and [bool]$isWinVar.Value) {
        return $true
    }
    return $false
}

function Test-IsAdministrator {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if (-not (Test-IsWindowsPlatform)) {
        return $false
    }

    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    catch {
        return $false
    }
}

function Test-WingetAvailable {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return ($null -ne (Get-Command -Name 'winget' -ErrorAction SilentlyContinue))
}

function Initialize-ConsoleEncoding {
    [CmdletBinding()]
    param()

    try {
        $utf8 = New-Object System.Text.UTF8Encoding($false)
        [Console]::OutputEncoding = $utf8
        [Console]::InputEncoding = $utf8
    }
    catch {
        # Non-interactive or redirected hosts may disallow changing console encoding.
    }
}

function Get-PowerShellExecutablePath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    try {
        $mainModule = [System.Diagnostics.Process]::GetCurrentProcess().MainModule
        if ($null -ne $mainModule -and -not [string]::IsNullOrWhiteSpace($mainModule.FileName)) {
            $leaf = [System.IO.Path]::GetFileName($mainModule.FileName).ToLowerInvariant()
            if ($leaf -eq 'pwsh.exe' -or $leaf -eq 'powershell.exe' -or $leaf -eq 'pwsh') {
                return $mainModule.FileName
            }
        }
    }
    catch {
        # Fall back to PATH lookup below.
    }

    if ($PSVersionTable.PSEdition -eq 'Core') {
        $cmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue
        if ($null -ne $cmd) { return $cmd.Source }
        return 'pwsh.exe'
    }

    $psCmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
    if ($null -ne $psCmd) { return $psCmd.Source }
    return 'powershell.exe'
}

function ConvertTo-WindowsQuotedArg {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Value
    )

    if ($Value.Length -gt 0 -and $Value -notmatch '[\s"]') {
        return $Value
    }

    # Windows CommandLineToArgvW quoting: double backslashes before quotes and trailing backslashes.
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $backslashCount = 0

    for ($i = 0; $i -lt $Value.Length; $i++) {
        $ch = $Value[$i]
        if ($ch -eq '\') {
            $backslashCount++
        }
        elseif ($ch -eq '"') {
            [void]$sb.Append('\', ($backslashCount * 2) + 1)
            [void]$sb.Append('"')
            $backslashCount = 0
        }
        else {
            if ($backslashCount -gt 0) {
                [void]$sb.Append('\', $backslashCount)
                $backslashCount = 0
            }
            [void]$sb.Append($ch)
        }
    }

    if ($backslashCount -gt 0) {
        [void]$sb.Append('\', $backslashCount * 2)
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function ConvertTo-ElevationArgumentString {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,

        [hashtable]$BoundParameters = @{},

        [switch]$NoExit
    )

    $tokens = New-Object System.Collections.Generic.List[string]
    if ($NoExit) {
        $tokens.Add('-NoExit')
    }
    $tokens.Add('-ExecutionPolicy')
    $tokens.Add('Bypass')
    $tokens.Add('-File')
    $tokens.Add((ConvertTo-WindowsQuotedArg -Value $ScriptPath))

    foreach ($key in ($BoundParameters.Keys | Sort-Object)) {
        $val = $BoundParameters[$key]
        if ($val -is [System.Management.Automation.SwitchParameter]) {
            if ($val.IsPresent) {
                $tokens.Add("-$key")
            }
        }
        elseif ($val -is [bool]) {
            if ($val) {
                $tokens.Add("-$key")
            }
        }
        elseif ($val -is [System.Array]) {
            $items = @($val | Where-Object { $null -ne $_ -and -not [string]::IsNullOrWhiteSpace([string]$_) })
            if ($items.Count -gt 0) {
                $joined = ($items | ForEach-Object { ([string]$_).Trim() }) -join ','
                $tokens.Add("-$key")
                $tokens.Add((ConvertTo-WindowsQuotedArg -Value $joined))
            }
        }
        elseif ($null -ne $val -and -not [string]::IsNullOrWhiteSpace([string]$val)) {
            $tokens.Add("-$key")
            $tokens.Add((ConvertTo-WindowsQuotedArg -Value ([string]$val)))
        }
    }

    return ($tokens -join ' ')
}

function Invoke-SelfElevation {
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,

        [hashtable]$BoundParameters = @{},

        [switch]$NoExit,

        [switch]$WaitForExit
    )

    $exePath = Get-PowerShellExecutablePath
    $argString = ConvertTo-ElevationArgumentString -ScriptPath $ScriptPath -BoundParameters $BoundParameters -NoExit:$NoExit

    $startParams = @{
        FilePath     = $exePath
        ArgumentList = $argString
        Verb         = 'RunAs'
        ErrorAction  = 'Stop'
    }

    if ($WaitForExit) {
        $startParams['PassThru'] = $true
        $startParams['Wait'] = $true
        $proc = Start-Process @startParams
        if ($null -ne $proc) {
            return [int]$proc.ExitCode
        }
        return 0
    }

    Start-Process @startParams | Out-Null
    return 0
}

# ---------------------------------------------------------------------------
# Winget Exit Codes & Invocation
# ---------------------------------------------------------------------------

$script:WingetExitCodes = @{
    0           = @{ Category = 'Succeeded';      Description = 'Success' }
    1602        = @{ Category = 'Cancelled';      Description = 'Cancelled by user (MSI)' }
    1603        = @{ Category = 'Failed';         Description = 'Fatal error during installation (MSI)' }
    1618        = @{ Category = 'Failed';         Description = 'Another installation is already in progress (MSI)' }
    1641        = @{ Category = 'RebootRequired'; Description = 'Success - restart initiated to finish installation (MSI)' }
    3010        = @{ Category = 'RebootRequired'; Description = 'Success - restart required to finish installation (MSI)' }
    -1978335230 = @{ Category = 'Failed';         Description = 'Invalid command line arguments' }
    -1978335227 = @{ Category = 'Cancelled';      Description = 'Cancellation signal received' }
    -1978335224 = @{ Category = 'Failed';         Description = 'Downloading installer failed' }
    -1978335216 = @{ Category = 'Failed';         Description = 'None of the installers are applicable for this system' }
    -1978335215 = @{ Category = 'Failed';         Description = 'Installer file hash does not match the manifest' }
    -1978335212 = @{ Category = 'Skipped';        Description = 'No packages found matching criteria' }
    -1978335210 = @{ Category = 'Failed';         Description = 'Multiple packages found matching criteria' }
    -1978335207 = @{ Category = 'Failed';         Description = 'Command requires administrator privileges' }
    -1978335189 = @{ Category = 'Skipped';        Description = 'No applicable update found' }
    -1978335188 = @{ Category = 'Failed';         Description = 'winget upgrade --all completed with failures' }
    -1978335187 = @{ Category = 'Failed';         Description = 'Installer failed security check' }
    -1978335185 = @{ Category = 'Failed';         Description = 'Uninstall command not found' }
    -1978335184 = @{ Category = 'Failed';         Description = 'Running uninstall command failed' }
    -1978335167 = @{ Category = 'Failed';         Description = 'Package agreements were not accepted' }
    -1978335163 = @{ Category = 'Failed';         Description = 'Failed to open source' }
    -1978335162 = @{ Category = 'Failed';         Description = 'Source agreements were not accepted' }
    -1978335157 = @{ Category = 'Failed';         Description = 'Failed to open one or more sources' }
    -1978335153 = @{ Category = 'Skipped';        Description = 'Upgrade version is not newer than installed version' }
    -1978335152 = @{ Category = 'Failed';         Description = 'Upgrade version is unknown and override is not specified' }
    -1978335146 = @{ Category = 'Failed';         Description = 'Installer cannot be run from an administrator context' }
    -1978335135 = @{ Category = 'Skipped';        Description = 'Package is already installed' }
    -1978335134 = @{ Category = 'Skipped';        Description = 'A pin already exists for this package' }
    -1978335133 = @{ Category = 'Skipped';        Description = 'No pin exists for this package' }
    -1978335128 = @{ Category = 'Skipped';        Description = 'Package has a pin that prevents upgrade' }
    -1978335107 = @{ Category = 'Failed';         Description = 'Action not permitted from administrator context on user-scope package' }
    -1978335090 = @{ Category = 'Failed';         Description = 'Upgrade uses a different install technology' }
    -1978334975 = @{ Category = 'Failed';         Description = 'Application is currently running - close it and retry' }
    -1978334974 = @{ Category = 'Failed';         Description = 'Another installation is already in progress' }
    -1978334973 = @{ Category = 'Failed';         Description = 'One or more files are in use - close the app and retry' }
    -1978334971 = @{ Category = 'Failed';         Description = 'Not enough disk space' }
    -1978334969 = @{ Category = 'Failed';         Description = 'No internet connectivity' }
    -1978334967 = @{ Category = 'RebootRequired'; Description = 'Success - restart required to finish installation' }
    -1978334966 = @{ Category = 'Failed';         Description = 'Restart required before installation' }
    -1978334965 = @{ Category = 'RebootRequired'; Description = 'Success - restart initiated to finish installation' }
    -1978334964 = @{ Category = 'Cancelled';      Description = 'Cancelled by user' }
    -1978334963 = @{ Category = 'Skipped';        Description = 'Another version of this application is already installed' }
    -1978334962 = @{ Category = 'Skipped';        Description = 'A higher version of this application is already installed' }
    -1978334961 = @{ Category = 'Failed';         Description = 'Blocked by organization policy' }
    -1978334956 = @{ Category = 'Failed';         Description = 'Installer does not support upgrading an existing package' }
}

function Get-WingetExitCodeInfo {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [int]$ExitCode
    )

    $uintVal = [BitConverter]::ToUInt32([BitConverter]::GetBytes($ExitCode), 0)
    $hex = '0x{0:X8}' -f $uintVal

    if ($script:WingetExitCodes.ContainsKey($ExitCode)) {
        $entry = $script:WingetExitCodes[$ExitCode]
        return [PSCustomObject]@{
            ExitCode    = $ExitCode
            Hex         = $hex
            Category    = $entry.Category
            Description = $entry.Description
        }
    }

    return [PSCustomObject]@{
        ExitCode    = $ExitCode
        Hex         = $hex
        Category    = 'Failed'
        Description = "Unknown exit code ($ExitCode / $hex)"
    }
}

function Invoke-WingetCommand {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments,

        [switch]$StreamOutput
    )

    if (-not (Test-WingetAvailable)) {
        return [PSCustomObject]@{
            Arguments = $Arguments
            ExitCode  = -1
            Output    = @('winget executable was not found on PATH. Install "App Installer" from the Microsoft Store.')
            Success   = $false
        }
    }

    $previousEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if ($StreamOutput) {
            & winget @Arguments
            $exitCode = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 }
            return [PSCustomObject]@{
                Arguments = $Arguments
                ExitCode  = $exitCode
                Output    = @()
                Success   = ($exitCode -eq 0)
            }
        }

        $raw = & winget @Arguments 2>&1
        $exitCode = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 }
        $lines = @($raw | ForEach-Object { [string]$_ })
        return [PSCustomObject]@{
            Arguments = $Arguments
            ExitCode  = $exitCode
            Output    = $lines
            Success   = ($exitCode -eq 0)
        }
    }
    finally {
        $ErrorActionPreference = $previousEap
    }
}

# ---------------------------------------------------------------------------
# Output Cleaning & Fixed-Column Table Parsing
# ---------------------------------------------------------------------------

function Split-WingetLines {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $false)]
        [AllowEmptyString()]
        [AllowNull()]
        [string[]]$InputLines
    )

    if ($null -eq $InputLines -or $InputLines.Count -eq 0) {
        return @()
    }

    $result = New-Object System.Collections.Generic.List[string]
    $spinnerPattern = '^\s*[-\\|/\u2800-\u28FF]\s*$'
    $progressBarPattern = '[\u2588\u2592]'
    $transferPattern = '\d+(\.\d+)?\s*(B|KB|MB|GB)\s*/\s*\d+(\.\d+)?\s*(B|KB|MB|GB)'

    foreach ($chunk in $InputLines) {
        if ($null -eq $chunk) { continue }
        # Split on CRLF/LF first, then handle inline CR progress redraws by keeping the final segment.
        $splitOnNewline = $chunk -split "`r?`n"
        foreach ($rawLine in $splitOnNewline) {
            $effective = $rawLine
            if ($rawLine.Contains("`r")) {
                $segments = $rawLine -split "`r" | Where-Object { $_ -match '\S' }
                if (@($segments).Count -eq 0) { continue }
                $effective = @($segments)[-1]
            }

            if ($effective -notmatch '\S') { continue }
            if ($effective -match $spinnerPattern) { continue }
            if ($effective -match $progressBarPattern) { continue }
            if ($effective -match $transferPattern) { continue }

            $result.Add($effective)
        }
    }

    return $result.ToArray()
}

function Get-ColumnSpecsFromHeader {
    param(
        [Parameter(Mandatory = $true)]
        [string]$HeaderLine
    )

    # Split on runs of 2+ spaces so multi-word headers like "Pin type" remain one column.
    $specs = New-Object System.Collections.Generic.List[object]
    $colMatches = [regex]::Matches($HeaderLine, '\S+(?: \S+)*')

    for ($i = 0; $i -lt $colMatches.Count; $i++) {
        $m = $colMatches[$i]
        $start = $m.Index
        $end = if ($i -lt ($colMatches.Count - 1)) { $colMatches[$i + 1].Index } else { -1 }
        $specs.Add([PSCustomObject]@{
            RawName = $m.Value.Trim()
            Start   = $start
            End     = $end
        })
    }

    return $specs.ToArray()
}

function Normalize-WingetColumnName {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RawName
    )

    $key = $RawName.Trim().ToLowerInvariant()
    switch ($key) {
        'name'           { return 'Name' }
        'id'             { return 'Id' }
        'version'        { return 'Version' }
        'available'      { return 'Available' }
        'source'         { return 'Source' }
        'match'          { return 'Match' }
        'pin type'       { return 'PinType' }
        'pinned version' { return 'PinnedVersion' }
        default          { return ($RawName -replace '\s+', '') }
    }
}

function Test-WingetNoticeLine {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Line
    )

    $trimmed = $Line.Trim()
    if ($trimmed -match '^\d+\s+upgrades?\s+available\.?$') { return $true }
    if ($trimmed -match '^\d+\s+package\(s\)\s+have\b') { return $true }
    if ($trimmed -match '^The following packages\b') { return $true }
    if ($trimmed -match '^No (installed|applicable|matching|configured) (package|source)') { return $true }
    if ($trimmed -match '^There are no pins configured') { return $true }
    if ($trimmed -match '^Use .+ for more information') { return $true }
    if ($trimmed -match '^Use --(include-unknown|include-pinned)\b') { return $true }
    if ($trimmed -match '^Failed in attempting to update the source') { return $true }
    if ($trimmed -match '^Failed when searching source') { return $true }
    if ($trimmed -match '^Do you agree to all the source agreements terms') { return $true }
    if ($trimmed -match '^The .+ source requires that you view the following agreements') { return $true }
    if ($trimmed -match '^Terms of Transaction:') { return $true }
    if ($trimmed -match '^Privacy Statement:') { return $true }
    if ($trimmed -match '^Agreements:') { return $true }
    return $false
}

function Get-SectionNameFromNotice {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Line
    )

    if ($Line -match 'require explicit targeting') { return 'Explicit' }
    if ($Line -match 'have pins that prevent upgrade') { return 'Pinned' }
    return 'Standard'
}

function ConvertFrom-WingetTable {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $false)]
        [AllowEmptyString()]
        [AllowNull()]
        [string[]]$InputLines
    )

    $cleanLines = @(Split-WingetLines -InputLines $InputLines)
    $rows = New-Object System.Collections.Generic.List[object]
    $notes = New-Object System.Collections.Generic.List[string]
    $unrecognized = New-Object System.Collections.Generic.List[string]
    $foundHeader = $false

    $currentSection = 'Standard'
    $columnSpecs = @()
    $inTable = $false

    for ($i = 0; $i -lt $cleanLines.Count; $i++) {
        $line = $cleanLines[$i]

        # Detect a header followed immediately by a dashed separator line (language-independent).
        if (($i + 1) -lt $cleanLines.Count -and $cleanLines[$i + 1] -match '^-{5,}\s*$') {
            $candidateSpecs = @(Get-ColumnSpecsFromHeader -HeaderLine $line)
            if ($candidateSpecs.Count -ge 2) {
                $columnSpecs = $candidateSpecs
                $foundHeader = $true
                $inTable = $true
                $i++ # Skip separator line.
                continue
            }
        }

        if ($line -match '^-{5,}\s*$') {
            continue
        }

        if (Test-WingetNoticeLine -Line $line) {
            $notes.Add($line.Trim())
            $nextSection = Get-SectionNameFromNotice -Line $line
            if ($line -match '^The following packages\b') {
                $currentSection = $nextSection
                $inTable = $false
            }
            else {
                $inTable = $false
            }
            continue
        }

        if (-not $inTable) {
            if ($foundHeader) {
                $unrecognized.Add($line.Trim())
            }
            continue
        }

        $rowMap = [ordered]@{}
        $validRow = $true

        for ($c = 0; $c -lt $columnSpecs.Count; $c++) {
            $spec = $columnSpecs[$c]
            $normName = Normalize-WingetColumnName -RawName $spec.RawName
            $value = ''

            if ($spec.Start -lt $line.Length) {
                if ($spec.End -gt $spec.Start) {
                    $length = [Math]::Min($spec.End, $line.Length) - $spec.Start
                    $value = $line.Substring($spec.Start, $length).Trim()
                }
                else {
                    $value = $line.Substring($spec.Start).Trim()
                }
            }

            $rowMap[$normName] = $value
        }

        $idValue = if ($rowMap.Contains('Id')) { [string]$rowMap['Id'] } else { '' }
        if ([string]::IsNullOrWhiteSpace($idValue) -or $idValue -match '\s' -or $idValue -match '^-{3,}$') {
            $validRow = $false
        }

        if ($validRow) {
            $rowMap['Section'] = $currentSection
            $rowMap['IsTruncated'] = ($idValue.EndsWith([char]0x2026) -or $idValue.EndsWith('...'))
            $rows.Add([PSCustomObject]$rowMap)
        }
        else {
            $unrecognized.Add($line.Trim())
        }
    }

    return [PSCustomObject]@{
        FoundHeader       = $foundHeader
        Rows              = $rows.ToArray()
        Notes             = $notes.ToArray()
        UnrecognizedLines = $unrecognized.ToArray()
    }
}

# ---------------------------------------------------------------------------
# Argument Builders (pure functions for testability)
# ---------------------------------------------------------------------------

function New-WingetUpgradeArguments {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [string]$Id,
        [switch]$All,
        [string]$Source,
        [switch]$Silent,
        [switch]$IncludeUnknown,
        [bool]$AcceptAgreements = $true,
        [switch]$ListOnly
    )

    $argList = New-Object System.Collections.Generic.List[string]
    $argList.Add('upgrade')

    if ($ListOnly) {
        if (-not [string]::IsNullOrWhiteSpace($Source)) {
            $argList.Add('--source')
            $argList.Add($Source.Trim())
        }
        if ($IncludeUnknown) {
            $argList.Add('--include-unknown')
        }
        if ($AcceptAgreements) {
            $argList.Add('--accept-source-agreements')
        }
        return $argList.ToArray()
    }

    if ($All) {
        $argList.Add('--all')
    }
    elseif (-not [string]::IsNullOrWhiteSpace($Id)) {
        $argList.Add('--id')
        $argList.Add($Id.Trim())
        $argList.Add('--exact')
    }
    else {
        throw 'Specify either -Id or -All (or -ListOnly) for New-WingetUpgradeArguments.'
    }

    if (-not [string]::IsNullOrWhiteSpace($Source)) {
        $argList.Add('--source')
        $argList.Add($Source.Trim())
    }
    if ($Silent) {
        $argList.Add('--silent')
    }
    if ($IncludeUnknown) {
        $argList.Add('--include-unknown')
    }
    if ($AcceptAgreements) {
        $argList.Add('--accept-source-agreements')
        $argList.Add('--accept-package-agreements')
    }

    return $argList.ToArray()
}

function New-WingetInstallArguments {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Id,
        [string]$Source,
        [switch]$Silent,
        [bool]$AcceptAgreements = $true
    )

    $argList = New-Object System.Collections.Generic.List[string]
    $argList.Add('install')
    $argList.Add('--id')
    $argList.Add($Id.Trim())
    $argList.Add('--exact')

    if (-not [string]::IsNullOrWhiteSpace($Source)) {
        $argList.Add('--source')
        $argList.Add($Source.Trim())
    }
    if ($Silent) {
        $argList.Add('--silent')
    }
    if ($AcceptAgreements) {
        $argList.Add('--accept-source-agreements')
        $argList.Add('--accept-package-agreements')
    }

    return $argList.ToArray()
}

function New-WingetUninstallArguments {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Id,
        [string]$Source,
        [switch]$Silent,
        [bool]$AcceptAgreements = $true
    )

    $argList = New-Object System.Collections.Generic.List[string]
    $argList.Add('uninstall')
    $argList.Add('--id')
    $argList.Add($Id.Trim())
    $argList.Add('--exact')

    if (-not [string]::IsNullOrWhiteSpace($Source)) {
        $argList.Add('--source')
        $argList.Add($Source.Trim())
    }
    if ($Silent) {
        $argList.Add('--silent')
    }
    if ($AcceptAgreements) {
        $argList.Add('--accept-source-agreements')
    }

    return $argList.ToArray()
}

function New-WingetShowArguments {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Id,
        [string]$Source,
        [bool]$AcceptAgreements = $true
    )

    $argList = New-Object System.Collections.Generic.List[string]
    $argList.Add('show')
    $argList.Add('--id')
    $argList.Add($Id.Trim())
    $argList.Add('--exact')

    if (-not [string]::IsNullOrWhiteSpace($Source)) {
        $argList.Add('--source')
        $argList.Add($Source.Trim())
    }
    if ($AcceptAgreements) {
        $argList.Add('--accept-source-agreements')
    }

    return $argList.ToArray()
}

function New-WingetSearchArguments {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Query,
        [string]$Source,
        [bool]$AcceptAgreements = $true
    )

    $argList = New-Object System.Collections.Generic.List[string]
    $argList.Add('search')
    $argList.Add($Query.Trim())

    if (-not [string]::IsNullOrWhiteSpace($Source)) {
        $argList.Add('--source')
        $argList.Add($Source.Trim())
    }
    if ($AcceptAgreements) {
        $argList.Add('--accept-source-agreements')
    }

    return $argList.ToArray()
}

function New-WingetListArguments {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [string]$Query,
        [string]$Source,
        [bool]$AcceptAgreements = $true
    )

    $argList = New-Object System.Collections.Generic.List[string]
    $argList.Add('list')

    if (-not [string]::IsNullOrWhiteSpace($Query)) {
        $argList.Add($Query.Trim())
    }
    if (-not [string]::IsNullOrWhiteSpace($Source)) {
        $argList.Add('--source')
        $argList.Add($Source.Trim())
    }
    if ($AcceptAgreements) {
        $argList.Add('--accept-source-agreements')
    }

    return $argList.ToArray()
}

function New-WingetPinArguments {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('List', 'Add', 'Remove', 'Reset')]
        [string]$SubCommand,

        [string]$Id,
        [string]$Source,
        [switch]$Blocking,
        [string]$Version,
        [switch]$Force,
        [bool]$AcceptAgreements = $true
    )

    if ($Blocking -and -not [string]::IsNullOrWhiteSpace($Version)) {
        throw 'Cannot specify both -Blocking and -Version for winget pin add.'
    }

    $argList = New-Object System.Collections.Generic.List[string]
    $argList.Add('pin')
    $argList.Add($SubCommand.ToLowerInvariant())

    switch ($SubCommand) {
        'List' {
            if (-not [string]::IsNullOrWhiteSpace($Source)) {
                $argList.Add('--source')
                $argList.Add($Source.Trim())
            }
            if ($AcceptAgreements) {
                $argList.Add('--accept-source-agreements')
            }
        }
        'Add' {
            if ([string]::IsNullOrWhiteSpace($Id)) {
                throw 'Id is required for winget pin add.'
            }
            $argList.Add('--id')
            $argList.Add($Id.Trim())
            $argList.Add('--exact')
            if (-not [string]::IsNullOrWhiteSpace($Source)) {
                $argList.Add('--source')
                $argList.Add($Source.Trim())
            }
            if ($Blocking) {
                $argList.Add('--blocking')
            }
            elseif (-not [string]::IsNullOrWhiteSpace($Version)) {
                $argList.Add('--version')
                $argList.Add($Version.Trim())
            }
            if ($AcceptAgreements) {
                $argList.Add('--accept-source-agreements')
            }
        }
        'Remove' {
            if ([string]::IsNullOrWhiteSpace($Id)) {
                throw 'Id is required for winget pin remove.'
            }
            $argList.Add('--id')
            $argList.Add($Id.Trim())
            $argList.Add('--exact')
            if (-not [string]::IsNullOrWhiteSpace($Source)) {
                $argList.Add('--source')
                $argList.Add($Source.Trim())
            }
            if ($AcceptAgreements) {
                $argList.Add('--accept-source-agreements')
            }
        }
        'Reset' {
            if (-not [string]::IsNullOrWhiteSpace($Source)) {
                $argList.Add('--source')
                $argList.Add($Source.Trim())
            }
            if ($Force) {
                $argList.Add('--force')
            }
            if ($AcceptAgreements) {
                $argList.Add('--accept-source-agreements')
            }
        }
    }

    return $argList.ToArray()
}

# ---------------------------------------------------------------------------
# Query, Filtering & Selection Helpers
# ---------------------------------------------------------------------------

function Get-WingetUpgradeReport {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [string]$Source,
        [switch]$IncludeUnknown,
        [bool]$AcceptAgreements = $true
    )

    $wgArgs = New-WingetUpgradeArguments -ListOnly -Source $Source -IncludeUnknown:$IncludeUnknown -AcceptAgreements $AcceptAgreements
    $resp = Invoke-WingetCommand -Arguments $wgArgs
    $parsed = ConvertFrom-WingetTable -InputLines $resp.Output

    $standard = @($parsed.Rows | Where-Object { $_.Section -eq 'Standard' })
    $explicit = @($parsed.Rows | Where-Object { $_.Section -eq 'Explicit' })
    $pinned = @($parsed.Rows | Where-Object { $_.Section -eq 'Pinned' })

    $unknownCount = 0
    foreach ($note in $parsed.Notes) {
        if ($note -match '^(\d+)\s+package\(s\)\s+have version numbers that cannot be determined') {
            $unknownCount = [int]$matches[1]
        }
    }

    $status = 'HasUpgrades'
    if ($resp.ExitCode -eq -1978335157 -or $resp.ExitCode -eq -1978335163) {
        $status = 'SourceFailed'
    }
    elseif ($standard.Count -eq 0 -and $explicit.Count -eq 0 -and $pinned.Count -eq 0) {
        $cleanLines = @(Split-WingetLines -InputLines $resp.Output)
        if ($resp.ExitCode -eq -1978335212 -or $resp.ExitCode -eq -1978335189) {
            $status = 'CleanEmpty'
        }
        elseif ($resp.ExitCode -ne 0) {
            $status = 'Failed'
        }
        elseif ($parsed.FoundHeader -and $parsed.UnrecognizedLines.Count -eq 0) {
            $status = 'CleanEmpty'
        }
        elseif (@($cleanLines | Where-Object { Test-WingetNoticeLine -Line $_ }).Count -gt 0 -and $parsed.UnrecognizedLines.Count -eq 0) {
            $status = 'CleanEmpty'
        }
        elseif ($cleanLines.Count -eq 0) {
            $status = 'CleanEmpty'
        }
        else {
            $status = 'Unparsed'
        }
    }
    elseif ($resp.ExitCode -ne 0 -and $resp.ExitCode -ne -1978335212 -and $resp.ExitCode -ne -1978335189) {
        $status = 'PartialError'
    }

    return [PSCustomObject]@{
        Status              = $status
        Packages            = $standard
        ExplicitPackages    = $explicit
        PinnedPackages      = $pinned
        Notes               = $parsed.Notes
        UnrecognizedLines   = $parsed.UnrecognizedLines
        UnknownVersionCount = $unknownCount
        ExitCode            = $resp.ExitCode
        ExitCodeInfo        = (Get-WingetExitCodeInfo -ExitCode $resp.ExitCode)
        RawOutput           = $resp.Output
    }
}

function Get-WingetInstalledPackages {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [string]$Query,
        [string]$Source,
        [bool]$AcceptAgreements = $true
    )

    $wgArgs = New-WingetListArguments -Query $Query -Source $Source -AcceptAgreements $AcceptAgreements
    $resp = Invoke-WingetCommand -Arguments $wgArgs
    $parsed = ConvertFrom-WingetTable -InputLines $resp.Output

    return [PSCustomObject]@{
        Packages          = $parsed.Rows
        Notes             = $parsed.Notes
        UnrecognizedLines = $parsed.UnrecognizedLines
        ExitCode          = $resp.ExitCode
        ExitCodeInfo      = (Get-WingetExitCodeInfo -ExitCode $resp.ExitCode)
        RawOutput         = $resp.Output
    }
}

function Search-WingetPackages {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Query,
        [string]$Source,
        [bool]$AcceptAgreements = $true
    )

    $wgArgs = New-WingetSearchArguments -Query $Query -Source $Source -AcceptAgreements $AcceptAgreements
    $resp = Invoke-WingetCommand -Arguments $wgArgs
    $parsed = ConvertFrom-WingetTable -InputLines $resp.Output

    return [PSCustomObject]@{
        Packages          = $parsed.Rows
        Notes             = $parsed.Notes
        UnrecognizedLines = $parsed.UnrecognizedLines
        ExitCode          = $resp.ExitCode
        ExitCodeInfo      = (Get-WingetExitCodeInfo -ExitCode $resp.ExitCode)
        RawOutput         = $resp.Output
    }
}

function Get-WingetPackageDetails {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Id,
        [string]$Source,
        [bool]$AcceptAgreements = $true
    )

    $wgArgs = New-WingetShowArguments -Id $Id -Source $Source -AcceptAgreements $AcceptAgreements
    $resp = Invoke-WingetCommand -Arguments $wgArgs

    return [PSCustomObject]@{
        Id           = $Id
        Lines        = $resp.Output
        ExitCode     = $resp.ExitCode
        ExitCodeInfo = (Get-WingetExitCodeInfo -ExitCode $resp.ExitCode)
        Success      = $resp.Success
    }
}

function Get-WingetPins {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [string]$Source,
        [bool]$AcceptAgreements = $true
    )

    $wgArgs = New-WingetPinArguments -SubCommand 'List' -Source $Source -AcceptAgreements $AcceptAgreements
    $resp = Invoke-WingetCommand -Arguments $wgArgs
    $parsed = ConvertFrom-WingetTable -InputLines $resp.Output

    return [PSCustomObject]@{
        Pins              = $parsed.Rows
        Notes             = $parsed.Notes
        UnrecognizedLines = $parsed.UnrecognizedLines
        ExitCode          = $resp.ExitCode
        ExitCodeInfo      = (Get-WingetExitCodeInfo -ExitCode $resp.ExitCode)
        RawOutput         = $resp.Output
    }
}

function Select-WingetPackages {
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $false)]
        [AllowEmptyCollection()]
        [object[]]$Packages = @(),

        [Parameter(Mandatory = $false)]
        [AllowEmptyString()]
        [string]$Filter
    )

    if ([string]::IsNullOrWhiteSpace($Filter)) {
        return @($Packages)
    }

    $needle = $Filter.Trim().ToLowerInvariant()
    $matched = New-Object System.Collections.Generic.List[object]

    foreach ($pkg in $Packages) {
        $fields = @('Name', 'Id', 'Version', 'Available', 'Source', 'PinType')
        $isMatch = $false
        foreach ($field in $fields) {
            $prop = $pkg.PSObject.Properties[$field]
            if ($null -ne $prop -and $null -ne $prop.Value) {
                if (([string]$prop.Value).ToLowerInvariant().Contains($needle)) {
                    $isMatch = $true
                    break
                }
            }
        }
        if ($isMatch) {
            $matched.Add($pkg)
        }
    }

    return $matched.ToArray()
}

function Resolve-SelectionIndices {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$InputText,

        [Parameter(Mandatory = $true)]
        [int]$MaxIndex
    )

    $invalid = New-Object System.Collections.Generic.List[string]
    $selectedSet = New-Object 'System.Collections.Generic.HashSet[int]'
    $trimmed = $InputText.Trim()

    if ($MaxIndex -lt 1 -or [string]::IsNullOrWhiteSpace($trimmed)) {
        return [PSCustomObject]@{
            Indices       = @()
            InvalidTokens = @($trimmed)
            IsValid       = $false
        }
    }

    if ($trimmed -match '^(?i)(all|a|\*)$') {
        return [PSCustomObject]@{
            Indices       = @(1..$MaxIndex)
            InvalidTokens = @()
            IsValid       = $true
        }
    }

    $tokens = $trimmed -split ','
    foreach ($rawToken in $tokens) {
        $token = $rawToken.Trim()
        if ([string]::IsNullOrWhiteSpace($token)) {
            $invalid.Add('(empty)')
            continue
        }

        if ($token -match '^(\d+)\s*-\s*(\d+)$') {
            $start = [int]$matches[1]
            $end = [int]$matches[2]
            if ($start -gt $end) {
                $tmp = $start
                $start = $end
                $end = $tmp
            }
            if ($start -lt 1 -or $end -gt $MaxIndex) {
                $invalid.Add($token)
                continue
            }
            for ($n = $start; $n -le $end; $n++) {
                [void]$selectedSet.Add($n)
            }
        }
        elseif ($token -match '^(\d+)$') {
            $num = [int]$matches[1]
            if ($num -lt 1 -or $num -gt $MaxIndex) {
                $invalid.Add($token)
                continue
            }
            [void]$selectedSet.Add($num)
        }
        else {
            $invalid.Add($token)
        }
    }

    $indices = @($selectedSet | Sort-Object)
    return [PSCustomObject]@{
        Indices       = $indices
        InvalidTokens = $invalid.ToArray()
        IsValid       = ($invalid.Count -eq 0 -and $indices.Count -gt 0)
    }
}

# ---------------------------------------------------------------------------
# Package Action Execution & Summary Formatting
# ---------------------------------------------------------------------------

function Invoke-WingetPackageAction {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Upgrade', 'UpgradeAll', 'Install', 'Uninstall', 'PinAdd', 'PinRemove', 'PinReset')]
        [string]$Action,

        [string]$Id,
        [string]$Name,
        [string]$Source,
        [switch]$Silent,
        [switch]$IncludeUnknown,
        [bool]$AcceptAgreements = $true,
        [switch]$Blocking,
        [string]$Version,
        [switch]$Force,
        [switch]$DryRun,
        [switch]$StreamOutput
    )

    $wgArgs = switch ($Action) {
        'Upgrade'    { New-WingetUpgradeArguments -Id $Id -Source $Source -Silent:$Silent -IncludeUnknown:$IncludeUnknown -AcceptAgreements $AcceptAgreements }
        'UpgradeAll' { New-WingetUpgradeArguments -All -Source $Source -Silent:$Silent -IncludeUnknown:$IncludeUnknown -AcceptAgreements $AcceptAgreements }
        'Install'    { New-WingetInstallArguments -Id $Id -Source $Source -Silent:$Silent -AcceptAgreements $AcceptAgreements }
        'Uninstall'  { New-WingetUninstallArguments -Id $Id -Source $Source -Silent:$Silent -AcceptAgreements $AcceptAgreements }
        'PinAdd'     { New-WingetPinArguments -SubCommand 'Add' -Id $Id -Source $Source -Blocking:$Blocking -Version $Version -AcceptAgreements $AcceptAgreements }
        'PinRemove'  { New-WingetPinArguments -SubCommand 'Remove' -Id $Id -Source $Source -AcceptAgreements $AcceptAgreements }
        'PinReset'   { New-WingetPinArguments -SubCommand 'Reset' -Source $Source -Force:$Force -AcceptAgreements $AcceptAgreements }
    }

    $displayArgs = $wgArgs | ForEach-Object { ConvertTo-WindowsQuotedArg -Value $_ }
    $commandText = "winget $($displayArgs -join ' ')"
    $targetId = if ($Action -eq 'UpgradeAll') { '--all' } elseif ($Action -eq 'PinReset') { '(all pins)' } else { $Id }
    $targetName = if (-not [string]::IsNullOrWhiteSpace($Name)) { $Name } else { $targetId }

    if ($DryRun) {
        return [PSCustomObject]@{
            Action   = $Action
            Id       = $targetId
            Name     = $targetName
            Command  = $commandText
            Status   = 'DryRun'
            ExitCode = 0
            Hex      = '0x00000000'
            Message  = "Preview only: $commandText"
        }
    }

    $resp = Invoke-WingetCommand -Arguments $wgArgs -StreamOutput:$StreamOutput
    $info = Get-WingetExitCodeInfo -ExitCode $resp.ExitCode

    return [PSCustomObject]@{
        Action   = $Action
        Id       = $targetId
        Name     = $targetName
        Command  = $commandText
        Status   = $info.Category
        ExitCode = $info.ExitCode
        Hex      = $info.Hex
        Message  = $info.Description
    }
}

function Format-ActionSummary {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [object[]]$Results
    )

    $succeeded = @($Results | Where-Object { $_.Status -eq 'Succeeded' }).Count
    $reboot = @($Results | Where-Object { $_.Status -eq 'RebootRequired' }).Count
    $skipped = @($Results | Where-Object { $_.Status -eq 'Skipped' }).Count
    $cancelled = @($Results | Where-Object { $_.Status -eq 'Cancelled' }).Count
    $failed = @($Results | Where-Object { $_.Status -eq 'Failed' }).Count
    $dryRun = @($Results | Where-Object { $_.Status -eq 'DryRun' }).Count

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('Summary:')
    $lines.Add("  Succeeded: $succeeded | Reboot Required: $reboot | Skipped: $skipped | Cancelled: $cancelled | Failed: $failed | Dry-Run: $dryRun")

    foreach ($item in $Results) {
        $lines.Add(('  [{0}] {1} ({2}) - {3} [code: {4} / {5}]' -f $item.Status, $item.Name, $item.Id, $item.Message, $item.ExitCode, $item.Hex))
    }

    return [PSCustomObject]@{
        Succeeded      = $succeeded
        RebootRequired = $reboot
        Skipped        = $skipped
        Cancelled      = $cancelled
        Failed         = $failed
        DryRun         = $dryRun
        Lines          = $lines.ToArray()
    }
}

function Get-OverallExitCode {
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory = $false)]
        [object[]]$Results = @()
    )

    if (@($Results | Where-Object { $_.Status -eq 'Failed' }).Count -gt 0) {
        return 1
    }
    return 0
}

# ---------------------------------------------------------------------------
# Windows Task Scheduler Helpers
# ---------------------------------------------------------------------------

function New-ScheduledTaskSpec {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,

        [ValidateSet('Daily', 'Weekly', 'AtLogon')]
        [string]$Schedule = 'Daily',

        [string]$Time = '09:00',

        [string]$TaskName = 'WingetAutoUpdater',

        [string]$Source,

        [switch]$IncludeUnknown,

        [bool]$Silent = $true,

        [bool]$AcceptAgreements = $true,

        [string]$ExecutablePath
    )

    if ($Schedule -ne 'AtLogon') {
        if ($Time -notmatch '^([01]\d|2[0-3]):([0-5]\d)$') {
            throw "Invalid schedule time '$Time'. Use 24-hour HH:mm format (for example, 09:00)."
        }
    }

    $exe = if (-not [string]::IsNullOrWhiteSpace($ExecutablePath)) { $ExecutablePath } else { Get-PowerShellExecutablePath }

    $scriptParams = @{
        UpgradeAll = $true
        NoElevate  = $true
    }
    if ($IncludeUnknown) {
        $scriptParams['IncludeUnknown'] = $true
    }
    if (-not [string]::IsNullOrWhiteSpace($Source)) {
        $scriptParams['Source'] = $Source.Trim()
    }
    if (-not $Silent) {
        $scriptParams['NoSilent'] = $true
    }
    if (-not $AcceptAgreements) {
        $scriptParams['PromptAgreements'] = $true
    }

    $argString = ConvertTo-ElevationArgumentString -ScriptPath $ScriptPath -BoundParameters $scriptParams
    # Run as the current user (not SYSTEM), because winget CLI is unsupported under LocalSystem.
    $userId = if (-not [string]::IsNullOrWhiteSpace($env:USERDOMAIN) -and -not [string]::IsNullOrWhiteSpace($env:USERNAME)) {
        "$($env:USERDOMAIN)\$($env:USERNAME)"
    }
    elseif (-not [string]::IsNullOrWhiteSpace($env:USERNAME)) {
        $env:USERNAME
    }
    else {
        [Environment]::UserName
    }

    return [PSCustomObject]@{
        TaskName  = $TaskName
        Execute   = $exe
        Arguments = $argString
        Schedule  = $Schedule
        Time      = if ($Schedule -eq 'AtLogon') { '' } else { $Time }
        UserId    = $userId
        RunLevel  = 'Highest'
    }
}

function Register-WingetScheduledTask {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,

        [ValidateSet('Daily', 'Weekly', 'AtLogon')]
        [string]$Schedule = 'Daily',

        [string]$Time = '09:00',

        [string]$TaskName = 'WingetAutoUpdater',

        [string]$Source,

        [switch]$IncludeUnknown,

        [bool]$Silent = $true,

        [bool]$AcceptAgreements = $true,

        [switch]$DryRun
    )

    $spec = New-ScheduledTaskSpec `
        -ScriptPath $ScriptPath `
        -Schedule $Schedule `
        -Time $Time `
        -TaskName $TaskName `
        -Source $Source `
        -IncludeUnknown:$IncludeUnknown `
        -Silent $Silent `
        -AcceptAgreements $AcceptAgreements

    if ($DryRun) {
        return [PSCustomObject]@{
            Status  = 'DryRun'
            Spec    = $spec
            Message = "Preview only: would register task '$($spec.TaskName)' ($($spec.Schedule) $($spec.Time)) as '$($spec.UserId)'."
        }
    }

    if (-not (Test-IsWindowsPlatform)) {
        throw 'Task Scheduler registration is only supported on Windows.'
    }

    $action = New-ScheduledTaskAction -Execute $spec.Execute -Argument $spec.Arguments
    $trigger = switch ($spec.Schedule) {
        'Daily'   { New-ScheduledTaskTrigger -Daily -At $spec.Time }
        'Weekly'  { New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At $spec.Time }
        'AtLogon' { New-ScheduledTaskTrigger -AtLogOn -User $spec.UserId }
    }
    $principal = New-ScheduledTaskPrincipal -UserId $spec.UserId -LogonType Interactive -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries

    Register-ScheduledTask -TaskName $spec.TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null

    return [PSCustomObject]@{
        Status  = 'Succeeded'
        Spec    = $spec
        Message = "Registered scheduled task '$($spec.TaskName)' ($($spec.Schedule) $($spec.Time)) as '$($spec.UserId)'."
    }
}

function Unregister-WingetScheduledTask {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [string]$TaskName = 'WingetAutoUpdater',
        [switch]$DryRun
    )

    if ($DryRun) {
        return [PSCustomObject]@{
            Status   = 'DryRun'
            TaskName = $TaskName
            Message  = "Preview only: would remove scheduled task '$TaskName'."
        }
    }

    if (-not (Test-IsWindowsPlatform)) {
        throw 'Task Scheduler management is only supported on Windows.'
    }

    $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -eq $existing) {
        return [PSCustomObject]@{
            Status   = 'Skipped'
            TaskName = $TaskName
            Message  = "Scheduled task '$TaskName' was not found."
        }
    }

    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    return [PSCustomObject]@{
        Status   = 'Succeeded'
        TaskName = $TaskName
        Message  = "Removed scheduled task '$TaskName'."
    }
}

# ---------------------------------------------------------------------------
# Interactive Console UI
# ---------------------------------------------------------------------------

function Write-PackageTable {
    param(
        [Parameter(Mandatory = $true)]
        [object[]]$Packages,
        [string[]]$Columns = @('Name', 'Id', 'Version', 'Available', 'Source')
    )

    $display = for ($i = 0; $i -lt $Packages.Count; $i++) {
        $pkg = $Packages[$i]
        $obj = [ordered]@{ '#' = $i + 1 }
        foreach ($col in $Columns) {
            $prop = $pkg.PSObject.Properties[$col]
            $val = if ($null -ne $prop -and $null -ne $prop.Value) { [string]$prop.Value } else { '' }
            if ($col -eq 'Id' -and $pkg.PSObject.Properties['IsTruncated'] -and $pkg.IsTruncated) {
                $val = "$val [TRUNCATED]"
            }
            $obj[$col] = $val
        }
        [PSCustomObject]$obj
    }

    $display | Format-Table -AutoSize | Out-String | ForEach-Object { Write-Host $_.TrimEnd() }
}

function Write-ActionSummary {
    param(
        [Parameter(Mandatory = $true)]
        [object[]]$Results
    )

    $summary = Format-ActionSummary -Results $Results
    Write-Host ''
    Write-Host $summary.Lines[0] -ForegroundColor Cyan
    Write-Host $summary.Lines[1] -ForegroundColor White
    for ($i = 2; $i -lt $summary.Lines.Count; $i++) {
        $line = $summary.Lines[$i]
        $color = 'Gray'
        if ($line -match '^\s*\[Succeeded\]') { $color = 'Green' }
        elseif ($line -match '^\s*\[RebootRequired\]') { $color = 'Yellow' }
        elseif ($line -match '^\s*\[DryRun\]') { $color = 'Cyan' }
        elseif ($line -match '^\s*\[Failed\]') { $color = 'Red' }
        elseif ($line -match '^\s*\[(Skipped|Cancelled)\]') { $color = 'DarkYellow' }
        Write-Host $line -ForegroundColor $color
    }
}

function Wait-ForEnter {
    Write-Host ''
    Read-Host 'Press Enter to continue' | Out-Null
}

function Read-YesNo {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Prompt,
        [bool]$DefaultYes = $false
    )

    $suffix = if ($DefaultYes) { '[Y/n]' } else { '[y/N]' }
    $reply = (Read-Host "$Prompt $suffix").Trim()
    if ([string]::IsNullOrWhiteSpace($reply)) {
        return $DefaultYes
    }
    return ($reply -match '^(?i)y(es)?$')
}

function Invoke-InteractiveUpgradeView {
    param([hashtable]$State)

    $filter = ''
    while ($true) {
        Write-Host ''
        Write-Host 'Fetching upgradeable packages...' -ForegroundColor Cyan
        $report = Get-WingetUpgradeReport -Source $State.Source -IncludeUnknown:$State.IncludeUnknown -AcceptAgreements $State.AcceptAgreements

        if ($report.Status -eq 'SourceFailed') {
            Write-Host "Failed to open one or more winget sources ($($report.ExitCodeInfo.Hex): $($report.ExitCodeInfo.Description))." -ForegroundColor Red
            Wait-ForEnter
            return
        }
        if ($report.Status -eq 'Unparsed') {
            Write-Host 'Warning: winget returned output that could not be parsed cleanly.' -ForegroundColor Yellow
            foreach ($u in $report.UnrecognizedLines) {
                Write-Host "  $u" -ForegroundColor DarkYellow
            }
            Wait-ForEnter
            return
        }
        if ($report.Status -eq 'Failed') {
            Write-Host "winget upgrade check failed: $($report.ExitCodeInfo.Description) ($($report.ExitCodeInfo.Hex))" -ForegroundColor Red
            Wait-ForEnter
            return
        }

        if ($report.Packages.Count -eq 0 -and $report.ExplicitPackages.Count -eq 0 -and $report.PinnedPackages.Count -eq 0) {
            Write-Host 'No upgrades available.' -ForegroundColor Green
            if ($report.UnknownVersionCount -gt 0 -and -not $State.IncludeUnknown) {
                Write-Host "Note: $($report.UnknownVersionCount) package(s) have unknown versions. Enable IncludeUnknown in Settings to inspect them." -ForegroundColor Yellow
            }
            Wait-ForEnter
            return
        }

        while ($true) {
            $visible = @(Select-WingetPackages -Packages $report.Packages -Filter $filter)
            Write-Host ''
            $header = if ([string]::IsNullOrWhiteSpace($filter)) {
                "Upgradeable packages ($($visible.Count)):"
            }
            else {
                "Upgradeable packages matching '$filter' ($($visible.Count) of $($report.Packages.Count)):"
            }
            Write-Host $header -ForegroundColor Cyan

            if ($visible.Count -gt 0) {
                Write-PackageTable -Packages $visible -Columns @('Name', 'Id', 'Version', 'Available', 'Source')
            }
            else {
                Write-Host '  (No packages match the current filter.)' -ForegroundColor Yellow
            }

            if ($report.ExplicitPackages.Count -gt 0) {
                Write-Host ''
                Write-Host "Requires explicit targeting ($($report.ExplicitPackages.Count)):" -ForegroundColor DarkYellow
                Write-PackageTable -Packages $report.ExplicitPackages -Columns @('Name', 'Id', 'Version', 'Available', 'Source')
            }
            if ($report.PinnedPackages.Count -gt 0) {
                Write-Host ''
                Write-Host "Pinned packages ($($report.PinnedPackages.Count)):" -ForegroundColor DarkCyan
                Write-PackageTable -Packages $report.PinnedPackages -Columns @('Name', 'Id', 'Version', 'Available', 'Source')
            }
            if ($report.UnknownVersionCount -gt 0 -and -not $State.IncludeUnknown) {
                Write-Host "Tip: $($report.UnknownVersionCount) package(s) have unknown versions (enter 'u' to toggle --include-unknown)." -ForegroundColor Yellow
            }

            Write-Host ''
            Write-Host "Commands: <selection> (e.g. 1, 1,3-5, all) | f <term> filter | c clear | s <#> show | p <#> pin | u unknown | r refresh | b back" -ForegroundColor DarkGray
            $inputLine = (Read-Host 'Choice').Trim()

            if ([string]::IsNullOrWhiteSpace($inputLine) -or $inputLine -match '^(?i)(b|back|q|quit)$') {
                return
            }
            if ($inputLine -match '^(?i)r$') {
                break # Outer loop re-queries winget.
            }
            if ($inputLine -match '^(?i)u$') {
                $State.IncludeUnknown = -not $State.IncludeUnknown
                break
            }
            if ($inputLine -match '^(?i)c$') {
                $filter = ''
                continue
            }
            if ($inputLine -match '^(?i)f\s+(.+)$') {
                $filter = $matches[1].Trim()
                continue
            }
            if ($inputLine -match '^(?i)s\s+(\d+)$') {
                $idx = [int]$matches[1]
                if ($idx -lt 1 -or $idx -gt $visible.Count) {
                    Write-Host "Invalid package index: $idx" -ForegroundColor Red
                    continue
                }
                $pkg = $visible[$idx - 1]
                if ($pkg.IsTruncated) {
                    Write-Host "Warning: Id '$($pkg.Id)' appears truncated by winget console width." -ForegroundColor Yellow
                }
                $details = Get-WingetPackageDetails -Id $pkg.Id -Source $State.Source -AcceptAgreements $State.AcceptAgreements
                Write-Host ''
                foreach ($line in $details.Lines) { Write-Host $line }
                Wait-ForEnter
                continue
            }
            if ($inputLine -match '^(?i)p\s+(\d+)$') {
                $idx = [int]$matches[1]
                if ($idx -lt 1 -or $idx -gt $visible.Count) {
                    Write-Host "Invalid package index: $idx" -ForegroundColor Red
                    continue
                }
                $pkg = $visible[$idx - 1]
                $blocking = Read-YesNo -Prompt "Use blocking pin for '$($pkg.Id)' (also blocks explicit upgrades)?" -DefaultYes $false
                $res = Invoke-WingetPackageAction -Action 'PinAdd' -Id $pkg.Id -Name $pkg.Name -Source $State.Source -Blocking:$blocking -AcceptAgreements $State.AcceptAgreements -DryRun:$State.DryRun -StreamOutput
                Write-ActionSummary -Results @($res)
                Wait-ForEnter
                break
            }

            $selection = Resolve-SelectionIndices -InputText $inputLine -MaxIndex $visible.Count
            if (-not $selection.IsValid) {
                Write-Host "Invalid selection: $($selection.InvalidTokens -join ', ')" -ForegroundColor Red
                continue
            }

            $targets = @($selection.Indices | ForEach-Object { $visible[$_ - 1] })
            $truncated = @($targets | Where-Object { $_.IsTruncated })
            if ($truncated.Count -gt 0) {
                Write-Host "Warning: One or more selected package IDs appear truncated: $(($truncated | ForEach-Object { $_.Id }) -join ', ')" -ForegroundColor Yellow
            }

            Write-Host ''
            $modeLabel = if ($State.DryRun) { 'Preview (DRY-RUN)' } else { 'Upgrade' }
            Write-Host "$modeLabel $($targets.Count) package(s): $(($targets | ForEach-Object { $_.Id }) -join ', ')" -ForegroundColor Cyan
            if (-not (Read-YesNo -Prompt 'Proceed?' -DefaultYes $true)) {
                Write-Host 'Cancelled.' -ForegroundColor Gray
                continue
            }

            $results = New-Object System.Collections.Generic.List[object]
            foreach ($pkg in $targets) {
                Write-Host ''
                Write-Host "---> Processing $($pkg.Name) ($($pkg.Id))..." -ForegroundColor Green
                $pkgSource = if (-not [string]::IsNullOrWhiteSpace($State.Source)) { $State.Source } elseif ($pkg.PSObject.Properties['Source']) { [string]$pkg.Source } else { '' }
                $res = Invoke-WingetPackageAction -Action 'Upgrade' -Id $pkg.Id -Name $pkg.Name -Source $pkgSource -Silent:$State.Silent -IncludeUnknown:$State.IncludeUnknown -AcceptAgreements $State.AcceptAgreements -DryRun:$State.DryRun -StreamOutput
                $results.Add($res)
            }

            Write-ActionSummary -Results $results.ToArray()
            Wait-ForEnter
            break # Refresh list after upgrades.
        }
    }
}

function Invoke-InteractiveSearchAndInstall {
    param([hashtable]$State)

    $query = (Read-Host 'Enter search query (or blank to go back)').Trim()
    if ([string]::IsNullOrWhiteSpace($query)) { return }

    Write-Host "Searching for '$query'..." -ForegroundColor Cyan
    $search = Search-WingetPackages -Query $query -Source $State.Source -AcceptAgreements $State.AcceptAgreements
    if ($search.Packages.Count -eq 0) {
        Write-Host "No packages found ($($search.ExitCodeInfo.Description))." -ForegroundColor Yellow
        Wait-ForEnter
        return
    }

    Write-PackageTable -Packages $search.Packages -Columns @('Name', 'Id', 'Version', 'Match', 'Source')
    Write-Host "Enter serial number(s) to install, 's <#>' to inspect details, or 'b' to go back." -ForegroundColor DarkGray
    $choice = (Read-Host 'Choice').Trim()
    if ([string]::IsNullOrWhiteSpace($choice) -or $choice -match '^(?i)(b|back)$') { return }

    if ($choice -match '^(?i)s\s+(\d+)$') {
        $idx = [int]$matches[1]
        if ($idx -lt 1 -or $idx -gt $search.Packages.Count) {
            Write-Host "Invalid index: $idx" -ForegroundColor Red
            Wait-ForEnter
            return
        }
        $pkg = $search.Packages[$idx - 1]
        $details = Get-WingetPackageDetails -Id $pkg.Id -Source $State.Source -AcceptAgreements $State.AcceptAgreements
        foreach ($line in $details.Lines) { Write-Host $line }
        if (-not (Read-YesNo -Prompt "Install '$($pkg.Id)'?" -DefaultYes $false)) { return }
        $res = Invoke-WingetPackageAction -Action 'Install' -Id $pkg.Id -Name $pkg.Name -Source $State.Source -Silent:$State.Silent -AcceptAgreements $State.AcceptAgreements -DryRun:$State.DryRun -StreamOutput
        Write-ActionSummary -Results @($res)
        Wait-ForEnter
        return
    }

    $sel = Resolve-SelectionIndices -InputText $choice -MaxIndex $search.Packages.Count
    if (-not $sel.IsValid) {
        Write-Host "Invalid selection: $($sel.InvalidTokens -join ', ')" -ForegroundColor Red
        Wait-ForEnter
        return
    }

    $targets = @($sel.Indices | ForEach-Object { $search.Packages[$_ - 1] })
    if (-not (Read-YesNo -Prompt "Install $($targets.Count) package(s)?" -DefaultYes $true)) { return }

    $results = New-Object System.Collections.Generic.List[object]
    foreach ($pkg in $targets) {
        $pkgSource = if (-not [string]::IsNullOrWhiteSpace($State.Source)) { $State.Source } elseif ($pkg.PSObject.Properties['Source']) { [string]$pkg.Source } else { '' }
        $res = Invoke-WingetPackageAction -Action 'Install' -Id $pkg.Id -Name $pkg.Name -Source $pkgSource -Silent:$State.Silent -AcceptAgreements $State.AcceptAgreements -DryRun:$State.DryRun -StreamOutput
        $results.Add($res)
    }

    Write-ActionSummary -Results $results.ToArray()
    Wait-ForEnter
}

function Invoke-InteractiveUninstall {
    param([hashtable]$State)

    $query = (Read-Host 'Filter installed packages (optional, Enter for all)').Trim()
    Write-Host 'Listing installed packages...' -ForegroundColor Cyan
    $installed = Get-WingetInstalledPackages -Query $query -Source $State.Source -AcceptAgreements $State.AcceptAgreements

    if ($installed.Packages.Count -eq 0) {
        Write-Host 'No matching installed packages found.' -ForegroundColor Yellow
        Wait-ForEnter
        return
    }

    Write-PackageTable -Packages $installed.Packages -Columns @('Name', 'Id', 'Version', 'Available', 'Source')
    $choice = (Read-Host "Enter selection to uninstall (e.g. 1, 1,3-5), or 'b' to cancel").Trim()
    if ([string]::IsNullOrWhiteSpace($choice) -or $choice -match '^(?i)(b|back)$') { return }

    $sel = Resolve-SelectionIndices -InputText $choice -MaxIndex $installed.Packages.Count
    if (-not $sel.IsValid) {
        Write-Host "Invalid selection: $($sel.InvalidTokens -join ', ')" -ForegroundColor Red
        Wait-ForEnter
        return
    }

    $targets = @($sel.Indices | ForEach-Object { $installed.Packages[$_ - 1] })
    Write-Host "WARNING: About to uninstall: $(($targets | ForEach-Object { $_.Id }) -join ', ')" -ForegroundColor Yellow
    if (-not (Read-YesNo -Prompt 'Confirm uninstall?' -DefaultYes $false)) { return }

    $results = New-Object System.Collections.Generic.List[object]
    foreach ($pkg in $targets) {
        $pkgSource = if (-not [string]::IsNullOrWhiteSpace($State.Source)) { $State.Source } elseif ($pkg.PSObject.Properties['Source']) { [string]$pkg.Source } else { '' }
        $res = Invoke-WingetPackageAction -Action 'Uninstall' -Id $pkg.Id -Name $pkg.Name -Source $pkgSource -Silent:$State.Silent -AcceptAgreements $State.AcceptAgreements -DryRun:$State.DryRun -StreamOutput
        $results.Add($res)
    }

    Write-ActionSummary -Results $results.ToArray()
    Wait-ForEnter
}

function Invoke-InteractivePinsMenu {
    param([hashtable]$State)

    while ($true) {
        Write-Host ''
        Write-Host '=== Pin Management ===' -ForegroundColor Cyan
        Write-Host '  1) List pins'
        Write-Host '  2) Add pin (exclude from upgrade --all)'
        Write-Host '  3) Add blocking pin (block all upgrades)'
        Write-Host '  4) Add version pin (e.g. 1.2.*)'
        Write-Host '  5) Remove pin'
        Write-Host '  6) Reset all pins'
        Write-Host '  B) Back'
        $choice = (Read-Host 'Choice').Trim()

        switch -Regex ($choice) {
            '^(?i)(b|back|)$' { return }
            '^1$' {
                $pins = Get-WingetPins -Source $State.Source -AcceptAgreements $State.AcceptAgreements
                if ($pins.Pins.Count -eq 0) {
                    Write-Host 'No pins configured.' -ForegroundColor Yellow
                }
                else {
                    Write-PackageTable -Packages $pins.Pins -Columns @('Name', 'Id', 'Version', 'Source', 'PinType', 'PinnedVersion')
                }
                Wait-ForEnter
            }
            '^2$' {
                $id = (Read-Host 'Package ID to pin').Trim()
                if (-not [string]::IsNullOrWhiteSpace($id)) {
                    $res = Invoke-WingetPackageAction -Action 'PinAdd' -Id $id -Source $State.Source -AcceptAgreements $State.AcceptAgreements -DryRun:$State.DryRun -StreamOutput
                    Write-ActionSummary -Results @($res)
                    Wait-ForEnter
                }
            }
            '^3$' {
                $id = (Read-Host 'Package ID to block-pin').Trim()
                if (-not [string]::IsNullOrWhiteSpace($id)) {
                    $res = Invoke-WingetPackageAction -Action 'PinAdd' -Id $id -Source $State.Source -Blocking -AcceptAgreements $State.AcceptAgreements -DryRun:$State.DryRun -StreamOutput
                    Write-ActionSummary -Results @($res)
                    Wait-ForEnter
                }
            }
            '^4$' {
                $id = (Read-Host 'Package ID to version-pin').Trim()
                $ver = (Read-Host 'Version or wildcard (e.g. 1.2.*)').Trim()
                if (-not [string]::IsNullOrWhiteSpace($id) -and -not [string]::IsNullOrWhiteSpace($ver)) {
                    $res = Invoke-WingetPackageAction -Action 'PinAdd' -Id $id -Version $ver -Source $State.Source -AcceptAgreements $State.AcceptAgreements -DryRun:$State.DryRun -StreamOutput
                    Write-ActionSummary -Results @($res)
                    Wait-ForEnter
                }
            }
            '^5$' {
                $id = (Read-Host 'Package ID to unpin').Trim()
                if (-not [string]::IsNullOrWhiteSpace($id)) {
                    $res = Invoke-WingetPackageAction -Action 'PinRemove' -Id $id -Source $State.Source -AcceptAgreements $State.AcceptAgreements -DryRun:$State.DryRun -StreamOutput
                    Write-ActionSummary -Results @($res)
                    Wait-ForEnter
                }
            }
            '^6$' {
                if (Read-YesNo -Prompt 'Reset ALL winget pins?' -DefaultYes $false) {
                    $res = Invoke-WingetPackageAction -Action 'PinReset' -Source $State.Source -Force -AcceptAgreements $State.AcceptAgreements -DryRun:$State.DryRun -StreamOutput
                    Write-ActionSummary -Results @($res)
                    Wait-ForEnter
                }
            }
            default {
                Write-Host 'Invalid choice.' -ForegroundColor Red
            }
        }
    }
}

function Invoke-InteractiveSettingsMenu {
    param([hashtable]$State)

    while ($true) {
        $srcLabel = if ([string]::IsNullOrWhiteSpace($State.Source)) { '(all sources)' } else { $State.Source }
        Write-Host ''
        Write-Host '=== Settings ===' -ForegroundColor Cyan
        Write-Host "  1) Source filter:     $srcLabel"
        Write-Host "  2) Include unknown:   $($State.IncludeUnknown)"
        Write-Host "  3) Silent mode:       $($State.Silent)"
        Write-Host "  4) Dry-run mode:      $($State.DryRun)"
        Write-Host "  5) Accept agreements: $($State.AcceptAgreements)"
        Write-Host '  B) Back'
        $choice = (Read-Host 'Choice').Trim()

        switch -Regex ($choice) {
            '^(?i)(b|back|)$' { return }
            '^1$' {
                $val = (Read-Host "Enter source name (e.g. winget, msstore) or blank for all sources").Trim()
                $State.Source = $val
            }
            '^2$' { $State.IncludeUnknown = -not $State.IncludeUnknown }
            '^3$' { $State.Silent = -not $State.Silent }
            '^4$' { $State.DryRun = -not $State.DryRun }
            '^5$' { $State.AcceptAgreements = -not $State.AcceptAgreements }
            default { Write-Host 'Invalid choice.' -ForegroundColor Red }
        }
    }
}

function Invoke-InteractiveScheduleMenu {
    param(
        [hashtable]$State,
        [string]$ScriptPath
    )

    Write-Host ''
    Write-Host '=== Task Scheduler Setup ===' -ForegroundColor Cyan
    Write-Host '  1) Register/update scheduled auto-upgrade task'
    Write-Host '  2) Remove scheduled auto-upgrade task'
    Write-Host '  B) Back'
    $choice = (Read-Host 'Choice').Trim()

    switch -Regex ($choice) {
        '^(?i)(b|back|)$' { return }
        '^1$' {
            $taskName = (Read-Host 'Task name [WingetAutoUpdater]').Trim()
            if ([string]::IsNullOrWhiteSpace($taskName)) { $taskName = 'WingetAutoUpdater' }
            $sched = (Read-Host 'Schedule (Daily / Weekly / AtLogon) [Daily]').Trim()
            if ([string]::IsNullOrWhiteSpace($sched)) { $sched = 'Daily' }
            $time = '09:00'
            if ($sched -ne 'AtLogon') {
                $timeInput = (Read-Host 'Time in 24h HH:mm [09:00]').Trim()
                if (-not [string]::IsNullOrWhiteSpace($timeInput)) { $time = $timeInput }
            }
            try {
                $res = Register-WingetScheduledTask `
                    -ScriptPath $ScriptPath `
                    -Schedule $sched `
                    -Time $time `
                    -TaskName $taskName `
                    -Source $State.Source `
                    -IncludeUnknown:$State.IncludeUnknown `
                    -Silent $State.Silent `
                    -AcceptAgreements $State.AcceptAgreements `
                    -DryRun:$State.DryRun
                Write-Host $res.Message -ForegroundColor Green
                if ($State.DryRun) {
                    Write-Host "  Execute:   $($res.Spec.Execute)" -ForegroundColor Gray
                    Write-Host "  Arguments: $($res.Spec.Arguments)" -ForegroundColor Gray
                }
            }
            catch {
                Write-Host "Failed to register task: $($_.Exception.Message)" -ForegroundColor Red
            }
            Wait-ForEnter
        }
        '^2$' {
            $taskName = (Read-Host 'Task name to remove [WingetAutoUpdater]').Trim()
            if ([string]::IsNullOrWhiteSpace($taskName)) { $taskName = 'WingetAutoUpdater' }
            try {
                $res = Unregister-WingetScheduledTask -TaskName $taskName -DryRun:$State.DryRun
                Write-Host $res.Message -ForegroundColor Green
            }
            catch {
                Write-Host "Failed to remove task: $($_.Exception.Message)" -ForegroundColor Red
            }
            Wait-ForEnter
        }
        default {
            Write-Host 'Invalid choice.' -ForegroundColor Red
        }
    }
}

function Start-WingetInteractiveMenu {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,
        [string]$Source = '',
        [bool]$IncludeUnknown = $false,
        [bool]$Silent = $true,
        [bool]$DryRun = $false,
        [bool]$AcceptAgreements = $true
    )

    $state = @{
        Source           = $Source
        IncludeUnknown   = $IncludeUnknown
        Silent           = $Silent
        DryRun           = $DryRun
        AcceptAgreements = $AcceptAgreements
    }

    while ($true) {
        $srcLabel = if ([string]::IsNullOrWhiteSpace($state.Source)) { 'all' } else { $state.Source }
        $adminLabel = if (Test-IsAdministrator) { 'Admin' } else { 'Standard' }
        $dryLabel = if ($state.DryRun) { ' | DRY-RUN' } else { '' }

        Write-Host ''
        Write-Host '==================================================' -ForegroundColor Cyan
        Write-Host "  Winget Updater v2.0  [$adminLabel$dryLabel]" -ForegroundColor Cyan
        Write-Host "  Source: $srcLabel | Unknown: $($state.IncludeUnknown) | Silent: $($state.Silent) | Agreements: $($state.AcceptAgreements)" -ForegroundColor DarkGray
        Write-Host '==================================================' -ForegroundColor Cyan
        Write-Host '  1) List & upgrade packages (multi-select / filter)'
        Write-Host '  2) Upgrade all available packages'
        Write-Host '  3) Search & install a package'
        Write-Host '  4) List & uninstall installed packages'
        Write-Host '  5) Show package details (winget show)'
        Write-Host '  6) Manage pins (list / add / remove / reset)'
        Write-Host '  7) Settings & toggles'
        Write-Host '  8) Scheduled task setup'
        Write-Host '  Q) Quit'
        Write-Host ''

        $choice = (Read-Host 'Select an option').Trim()

        switch -Regex ($choice) {
            '^1$' { Invoke-InteractiveUpgradeView -State $state }
            '^2$' {
                $prompt = if ($state.DryRun) { 'Preview upgrade --all command?' } else { 'Upgrade ALL available packages now?' }
                if (Read-YesNo -Prompt $prompt -DefaultYes $true) {
                    $res = Invoke-WingetPackageAction -Action 'UpgradeAll' -Source $state.Source -Silent:$state.Silent -IncludeUnknown:$state.IncludeUnknown -AcceptAgreements $state.AcceptAgreements -DryRun:$state.DryRun -StreamOutput
                    Write-ActionSummary -Results @($res)
                    Wait-ForEnter
                }
            }
            '^3$' { Invoke-InteractiveSearchAndInstall -State $state }
            '^4$' { Invoke-InteractiveUninstall -State $state }
            '^5$' {
                $id = (Read-Host 'Enter exact package ID').Trim()
                if (-not [string]::IsNullOrWhiteSpace($id)) {
                    $details = Get-WingetPackageDetails -Id $id -Source $state.Source -AcceptAgreements $state.AcceptAgreements
                    Write-Host ''
                    foreach ($line in $details.Lines) { Write-Host $line }
                    Wait-ForEnter
                }
            }
            '^6$' { Invoke-InteractivePinsMenu -State $state }
            '^7$' { Invoke-InteractiveSettingsMenu -State $state }
            '^8$' { Invoke-InteractiveScheduleMenu -State $state -ScriptPath $ScriptPath }
            '^(?i)(q|quit|exit)$' {
                Write-Host 'Goodbye.' -ForegroundColor Gray
                return
            }
            default {
                Write-Host "Invalid option '$choice'. Please try again." -ForegroundColor Red
            }
        }
    }
}

Export-ModuleMember -Function @(
    'Test-IsWindowsPlatform',
    'Test-IsAdministrator',
    'Test-WingetAvailable',
    'Initialize-ConsoleEncoding',
    'Get-PowerShellExecutablePath',
    'ConvertTo-ElevationArgumentString',
    'Invoke-SelfElevation',
    'Get-WingetExitCodeInfo',
    'Invoke-WingetCommand',
    'Split-WingetLines',
    'ConvertFrom-WingetTable',
    'Get-WingetUpgradeReport',
    'Get-WingetInstalledPackages',
    'Search-WingetPackages',
    'Get-WingetPackageDetails',
    'Get-WingetPins',
    'Select-WingetPackages',
    'Resolve-SelectionIndices',
    'New-WingetUpgradeArguments',
    'New-WingetInstallArguments',
    'New-WingetUninstallArguments',
    'New-WingetShowArguments',
    'New-WingetSearchArguments',
    'New-WingetListArguments',
    'New-WingetPinArguments',
    'Invoke-WingetPackageAction',
    'Format-ActionSummary',
    'Get-OverallExitCode',
    'New-ScheduledTaskSpec',
    'Register-WingetScheduledTask',
    'Unregister-WingetScheduledTask',
    'Start-WingetInteractiveMenu'
)
