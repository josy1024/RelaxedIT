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

Describe 'Invoke-CursorMenu: Tasten' {
    BeforeAll {
        # Tasten einspielen; sind sie aus, bricht der Test ab statt zu haengen
        function Invoke-MenuWithKeys($Items, [object[]]$Keys, [string]$Name = 'T', [hashtable]$More = @{}) {
            & (Get-Module RelaxedIT.ConsoleMenu) {
                param($Items, $Keys, $Name, $More)
                $script:NoColor = $false
                $script:InputRedirected = $false
                $script:TestKeys = New-Object System.Collections.Queue (, $Keys)
                $script:ReadKey = {
                    if ($script:TestKeys.Count -eq 0) { throw 'keine Taste mehr' }
                    $k = $script:TestKeys.Dequeue()
                    if ($k -is [char]) { New-Object ConsoleKeyInfo $k, ([ConsoleKey]::NoName), $false, $false, $false }
                    else { New-Object ConsoleKeyInfo ([char]0), ([ConsoleKey]$k), $false, $false, $false }
                }
                Invoke-CursorMenu $Name $Items @More 6>$null
            } $Items $Keys $Name $More
        }
        $script:items = @((New-MenuItem '1' 'Updates'), (New-MenuItem 'j' 'Jobs'), (New-MenuItem 'q' 'Beenden'))
    }
    BeforeEach {
        Import-Module (Join-Path $PSScriptRoot '..\src\RelaxedIT.ConsoleMenu\RelaxedIT.ConsoleMenu.psd1') -Force
        Mock -ModuleName RelaxedIT.ConsoleMenu Read-Host { throw 'Texteingabe statt Cursor-Menue' }
    }
    It 'Pfeile + Enter' { Invoke-MenuWithKeys $items 'DownArrow', 'DownArrow', 'Enter' | Should -Be 'q' }
    It 'Hotkey j gewinnt gegen j = runter' { Invoke-MenuWithKeys $items ([char]'j') | Should -Be 'j' }
    It 'k ohne Eintrag geht hoch' { Invoke-MenuWithKeys $items ([char]'k'), 'Enter' | Should -Be 'q' }
    It 'unbekannte Taste macht nichts' { Invoke-MenuWithKeys $items ([char]'x'), 'Enter' | Should -Be '1' }
    It 'Esc = z, mit -escapeKey was anderes' {
        Invoke-MenuWithKeys $items 'Escape' | Should -Be 'z'
        Invoke-MenuWithKeys $items 'Escape' -More @{ escapeKey = 'back' } | Should -Be 'back'
    }
    It 'Menue war leer: danach ist der erste Eintrag gewaehlt, nicht der letzte' {
        $null = Invoke-MenuWithKeys @() 'Escape'
        $null = Invoke-MenuWithKeys @() 'Escape'
        Invoke-MenuWithKeys $items 'Enter' | Should -Be '1'
    }
}

Describe 'Invoke-CursorMenu: Texteingabe' {
    BeforeEach {
        Import-Module (Join-Path $PSScriptRoot '..\src\RelaxedIT.ConsoleMenu\RelaxedIT.ConsoleMenu.psd1') -Force
        & (Get-Module RelaxedIT.ConsoleMenu) { $script:InputRedirected = $true }
    }
    It 'fragt bei unbekannter Eingabe nochmal und sagt den Grund' {
        $global:RelaxedITMenuAnswers = New-Object System.Collections.Queue (, @('x', ' Q '))
        Mock -ModuleName RelaxedIT.ConsoleMenu Read-Host { $global:RelaxedITMenuAnswers.Dequeue() }
        $out = Invoke-CursorMenu 'T' @((New-MenuItem 'q' 'Beenden')) 6>&1
        $out[-1] | Should -Be 'q'
        ($out -join "`n") | Should -Match 'Eingabe ist umgeleitet'
        ($out -join "`n") | Should -Match "'x' gibt es nicht"
    }
    It 'ohne Eingabe: Fehler statt Endlosschleife (<Name>)' -TestCases @(
        @{ Name = 'leerer Input'; Extra = @() }
        @{ Name = 'NonInteractive'; Extra = @('-NonInteractive') }
    ) {
        param($Name, $Extra)
        $file = Join-Path $TestDrive 'eof.ps1'
        $empty = Join-Path $TestDrive 'empty.txt'
        $psd1 = Join-Path (Split-Path -Parent $PSScriptRoot) 'src/RelaxedIT.ConsoleMenu/RelaxedIT.ConsoleMenu.psd1'
        Set-Content -Path $file -Value @"
Import-Module '$psd1'
for (`$n = 1; `$n -le 3; `$n++) { "LAUF `$n"; `$null = Invoke-CursorMenu 'T' @((New-MenuItem 'q' 'Beenden')) }
"@
        [IO.File]::WriteAllText($empty, '')
        $exe = (Get-Process -Id $PID).Path
        $p = Start-Process -FilePath $exe -ArgumentList (@('-NoProfile') + $Extra + @('-File', "`"$file`"")) -PassThru -NoNewWindow `
            -RedirectStandardInput $empty -RedirectStandardOutput (Join-Path $TestDrive 'out.txt')
        $null = $p.Handle   # sonst ist ExitCode in 5.1 leer
        if (-not $p.WaitForExit(60000)) { $p.Kill(); throw 'Menue haengt ohne Eingabe' }
        # der Aufrufer hat kein try: das Skript muss beim ersten Mal stehen bleiben, mit Exitcode
        $out = Get-Content -Raw (Join-Path $TestDrive 'out.txt')
        $p.ExitCode | Should -Be 1 -Because $out
        $out | Should -Not -Match 'LAUF 2'
    }
}

# echte Konsole (conhost) mit Puffer = Fenster, wie im Windows Terminal
Describe 'Invoke-CursorMenu: Bild in der echten Konsole' -Skip:($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
    It 'am unteren Rand bleibt es ein Menue, auch mit zu langen Zeilen' {
        $file = Join-Path $TestDrive 'screen.ps1'
        $result = Join-Path $TestDrive 'screen.txt'
        $psd1 = Join-Path (Split-Path -Parent $PSScriptRoot) 'src/RelaxedIT.ConsoleMenu/RelaxedIT.ConsoleMenu.psd1'
        Set-Content -Path $file -Value @"
`$result = '$result'
try {
    [Console]::SetWindowSize(60, 25)
    [Console]::SetBufferSize(60, 25)
    Import-Module '$psd1'
    1..40 | ForEach-Object { Write-Host "zeile `$_" }
    & (Get-Module RelaxedIT.ConsoleMenu) {
        `$script:TestKeys = New-Object System.Collections.Queue (, @('DownArrow', 'DownArrow', 'DownArrow', 'Enter'))
        `$script:ReadKey = { New-Object ConsoleKeyInfo ([char]0), ([ConsoleKey]`$script:TestKeys.Dequeue()), `$false, `$false, `$false }
    }
    `$r = Invoke-CursorMenu 'T' @((New-MenuItem '1' 'Updates'), (New-MenuItem '2' ('Lang' * 30) ' (3)'), (New-MenuItem '3' 'Jobs'), (New-MenuItem 'q' 'Beenden'))
    `$ui = `$Host.UI.RawUI
    `$rect = New-Object System.Management.Automation.Host.Rectangle 0, 0, 59, 24
    `$cells = `$ui.GetBufferContents(`$rect)
    `$lines = for (`$y = 0; `$y -lt 25; `$y++) { -join (0..59 | ForEach-Object { `$cells[`$y, `$_].Character }) }
    [IO.File]::WriteAllLines(`$result, [string[]](@("RESULT=`$r") + `$lines))
} catch { [IO.File]::WriteAllText(`$result, "FEHLER: `$_") }
"@
        $p = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$file`"" -WindowStyle Hidden -PassThru
        if (-not $p.WaitForExit(90000)) { $p.Kill(); throw 'Menue haengt in der Konsole' }
        $screen = Get-Content -Path $result
        $why = $screen -join "`n"
        $screen[0] | Should -Be 'RESULT=q' -Because $why
        @($screen -match '\[1\] Updates').Count | Should -Be 1 -Because $why
        @($screen -match '^> \[q\] Beenden').Count | Should -Be 1 -Because $why
        @($screen -match '^  \[2\] Lang.*\.\. \(3\)').Count | Should -Be 1 -Because $why
        @($screen -match '^zeile 40').Count | Should -Be 1 -Because $why
    }
}
