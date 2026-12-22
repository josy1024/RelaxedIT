@{
    RootModule        = 'RelaxedIT.ConsoleMenu.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = '27ece3cf-603f-4d6c-ba18-d9555de12175'
    Author            = 'Josef Lahmer'
    CompanyName       = 'RelaxedIT'
    Copyright         = '(c) Josef Lahmer. All rights reserved.'
    Description       = 'Cursor console menu with gray selection line, hotkeys and semantic RelaxedNight colors. Fallback to text prompt when redirected or NO_COLOR.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('Show-SafeColorText', 'Get-SemanticColor', 'Get-PlainText', 'Write-MenuItem', 'Read-MenuChoice', 'New-MenuItem', 'Move-MenuSelection', 'Write-CursorMenuItems', 'Invoke-CursorMenu')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            Tags       = @('Console', 'Menu', 'Cursor', 'Colors', 'RelaxedIT')
            ProjectUri = 'https://github.com/josy1024/RelaxedIT'
        }
    }
}
