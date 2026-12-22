BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\src\RelaxedIT.ConsoleMenu\RelaxedIT.ConsoleMenu.psd1') -Force
}

Describe 'Move-MenuSelection' {
    It 'bewegt und wrapt' {
        Move-MenuSelection 0 7 1 | Should -Be 1
        Move-MenuSelection 6 7 1 | Should -Be 0
        Move-MenuSelection 0 7 -1 | Should -Be 6
    }
    It 'leer bleibt 0' {
        Move-MenuSelection 0 0 1 | Should -Be 0
    }
}

Describe 'New-MenuItem' {
    It 'Defaults: Hotkey Nav, Label Text, Zusatz Muted' {
        $i = New-MenuItem '2' 'Einstellungen' ' >'
        $i.Key | Should -Be '2'
        $i.KeyColor | Should -Be 'Nav'
        $i.LabelColor | Should -Be 'Text'
        $i.SuffixColor | Should -Be 'Muted'
    }
}

Describe 'Get-SemanticColor' {
    It 'RelaxedNight-Palette' {
        Get-SemanticColor 'Nav' | Should -Be 'Cyan'
        Get-SemanticColor 'Action' | Should -Be 'Yellow'
        Get-SemanticColor 'Ok' | Should -Be 'Green'
        Get-SemanticColor 'Error' | Should -Be 'Red'
        Get-SemanticColor 'Muted' | Should -Be 'Gray'
        Get-SemanticColor 'Unbekannt' | Should -Be 'White'
    }
}
