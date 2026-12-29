@{
    RootModule        = 'WingetUpdater.psm1'
    ModuleVersion     = '2.0.0'
    GUID              = 'b3e7f8c2-4a91-4d5e-9c12-7e6f8a0b1c2d'
    Author            = 'winget-update-wrapper contributors'
    Description       = 'Modular PowerShell wrapper for managing Windows packages with winget.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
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
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
