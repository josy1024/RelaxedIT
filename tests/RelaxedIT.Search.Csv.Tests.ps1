#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Search-RelaxedCsv against the mock data in traindata/ (MOCK_DATA.csv = people, MOCK_DATA_SW.csv = software).
# Both files are UTF-8 with BOM and CRLF, like Excel / mockaroo write them.

BeforeAll {
    $repo = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $repo "src/RelaxedIT.Search/RelaxedIT.Search.psd1") -Force
    $script:data = Join-Path $repo "traindata"
    $script:people = Join-Path $script:data "MOCK_DATA.csv"
    $script:sw = Join-Path $script:data "MOCK_DATA_SW.csv"
    $script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("relaxedit-csv-" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $script:tmp -Force | Out-Null
    $env:RelaxedIT_ContextFile = Join-Path $script:tmp "context.jsonl"
    # tests may run in an agent shell (CLAUDECODE=1): write the context anyway
    $env:RelaxedIT_NoSave = "0"
    # hints as warnings (not agent shell), the agent case is tested on its own
    $env:RelaxedIT_Agent = "0"
}

AfterAll {
    Remove-Item -Path $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
    $env:RelaxedIT_ContextFile = $null
    $env:RelaxedIT_NoSave = $null
    $env:RelaxedIT_Agent = $null
    $env:RelaxedIT_Csv = $null
    $env:RelaxedIT_Kontext = $null
    $global:RelaxedITContext = $null
}

Describe "Search-RelaxedCsv -Id" {
    It "finds exactly one row by id" {
        $r = @(Search-RelaxedCsv -Id 42 -Path $script:people -NoSave)
        $r.Count | Should -Be 1
        $r[0].first_name | Should -Be "Lacey"
        $r[0].last_name | Should -Be "Barracks"
        $r[0].email | Should -Be "lbarracks15@spiegel.de"
    }

    It "is exact: id 4 does not return 14, 40 or 42" {
        $r = @(Search-RelaxedCsv -Id 4 -Path $script:people -NoSave)
        $r.Count | Should -Be 1
        $r[0].first_name | Should -Be "Kimmie"
    }

    It "takes several ids" {
        $r = @(Search-RelaxedCsv -Id 1, 2, 3 -Path $script:people -NoSave)
        @($r | ForEach-Object { $_.id }) | Should -Be @("1", "2", "3")
    }

    It "searches every CSV of a folder" {
        $r = @(Search-RelaxedCsv -Id 42 -Path $script:data -NoSave)
        $r.Count | Should -Be 2
        @($r | ForEach-Object { $_.email }) | Should -Contain "iocklin15@wordpress.org"
    }

    It "returns nothing for an unknown id" {
        @(Search-RelaxedCsv -Id 99999 -Path $script:people -NoSave -WarningAction SilentlyContinue).Count | Should -Be 0
    }

    It "answers as TSV with line number (-AsText)" {
        $t = Search-RelaxedCsv -Id 42 -Path $script:people -AsText -NoSave
        $t | Should -Match '# Search-RelaxedCsv "id=42" \| 1 Zeilen in 1 Datei \| MOCK_DATA.csv \(Id\)'
        $t | Should -Not -Match 'traindata'      # file name only, no full path in the head line
        $t | Should -Match "(?m)^Zeile\tid\tfirst_name\tlast_name\temail\tgender\tip_address\r?$"
        $t | Should -Match "(?m)^43\t42\tLacey\tBarracks\tlbarracks15@spiegel.de\tFemale\t254.145.36.209\r?$"
    }
}

Describe "Search-RelaxedCsv -Column (first_name, first column)" {
    It "finds a name in first_name" {
        $r = @(Search-RelaxedCsv iorgos -Column first_name -Path $script:people -NoSave)
        $r.Count | Should -Be 1
        $r[0].id | Should -Be "1"
        $r[0].last_name | Should -Be "de Cullip"
    }

    It "only looks into that column (O'Hearn is a last_name)" {
        @(Search-RelaxedCsv "O'Hearn" -Column first_name -Path $script:people -NoSave).Count | Should -Be 0
        @(Search-RelaxedCsv "O'Hearn" -Column last_name -Path $script:people -NoSave)[0].id | Should -Be "7"
    }

    It "first column of MOCK_DATA_SW is id, company is the second: Zoombox only by company" {
        $r = @(Search-RelaxedCsv zoombox -Column company -Path $script:sw -NoSave)
        @($r | ForEach-Object { $_.id }) | Should -Be @("2", "443", "711")
    }

    It "-Exact compares the whole cell" {
        $all = @(Search-RelaxedCsv male -Column gender -Path $script:people -NoSave)       # Male + Female
        $exact = @(Search-RelaxedCsv male -Column gender -Exact -Path $script:people -NoSave)
        $exact.Count | Should -BeLessThan $all.Count
        @($exact | Where-Object { $_.gender -ne "Male" }).Count | Should -Be 0
    }

    It "skips a file without that column" {
        @(Search-RelaxedCsv zoombox -Column company -Path $script:data -NoSave).Count | Should -Be 3
    }
}

Describe "Search-RelaxedCsv full text" {
    It "searches every column, case insensitive" {
        $r = @(Search-RelaxedCsv ZOOMBOX -Path $script:sw -NoSave)
        $r.Count | Should -Be 3
    }

    It "finds a part of an email" {
        $r = @(Search-RelaxedCsv "spiegel.de" -Path $script:people -NoSave)
        @($r | ForEach-Object { $_.id }) | Should -Contain "42"
    }

    It "takes several patterns (or)" {
        $r = @(Search-RelaxedCsv iorgos, jacklin -Path $script:people -NoSave)
        @($r | ForEach-Object { $_.id }) | Should -Be @("1", "7")
    }

    It "caps the text at -MaxRows and says how many are left" {
        $t = Search-RelaxedCsv Female -Column gender -Exact -Path $script:people -MaxRows 3 -AsText -NoSave
        ($t -split "`n" | Where-Object { $_ -match '^\d+\t' }).Count | Should -Be 3
        $t | Should -Match '\(\+\d+ weitere Zeilen, -MaxRows\)'
    }

    It "caps the text at -MaxChars" {
        $t = Search-RelaxedCsv a -Path $script:sw -MaxRows 1000 -MaxChars 500 -AsText -NoSave
        $t | Should -Match 'gekürzt bei 500 Zeichen'
    }

    It "reads semicolon CSV (German Excel)" {
        $f = Join-Path $script:tmp "semi.csv"
        [System.IO.File]::WriteAllLines($f, [string[]]@("id;name;ort", "1;Josy;Wien", "2;Max;Graz"), (New-Object System.Text.UTF8Encoding($true)))
        $r = @(Search-RelaxedCsv graz -Path $f -NoSave)
        $r.Count | Should -Be 1
        $r[0].name | Should -Be "Max"
    }

    It "uses `$env:RelaxedIT_Csv without -Path" {
        $env:RelaxedIT_Csv = $script:people
        @(Search-RelaxedCsv -Id 42 -NoSave)[0].first_name | Should -Be "Lacey"
        $env:RelaxedIT_Csv = $null
    }

    It "throws without pattern and without -Id" {
        { Search-RelaxedCsv -Path $script:people -NoSave } | Should -Throw "*Nothing to search*"
    }
}

Describe "Search-RelaxedCsv for big exports (agents)" {
    BeforeAll {
        # small "Auftrag" export: semicolon, Windows-1252 without BOM, German decimal comma, a cell with line breaks
        $script:auf = Join-Path $script:tmp "auftraege.csv"
        $lines = @(
            'Auftragsnummer;Kunde;Auftragsbezeichnung;Kalk_Auflage;DB1;PKZ_Prz;Notiz'
            '100;Müller GmbH;Broschüre A4;5000;1.234,50;35,5;ok'
            '101;Müller GmbH;Flyer A5;10000;800,00;12,0;"zwei' 
            'Zeilen; mit Semikolon"'
            '102;Huber KG;Broschüre A5;2000;2.500,00;41,25;"sagt ""dringend"""'
            '1010;Huber KG;Plakat;100;99,90;8;'
        )
        [System.IO.File]::WriteAllText($script:auf, (($lines -join "`r`n") + "`r`n"), [System.Text.Encoding]::GetEncoding(1252))
    }

    It "reads Windows-1252 without BOM (umlauts ok)" {
        $r = @(Search-RelaxedCsv "müller" -Path $script:auf -NoSave)
        $r.Count | Should -Be 2
        $r[0].Auftragsbezeichnung | Should -Be "Broschüre A4"
    }

    It "-Encoding UTF8 forces UTF-8 (then the umlaut is broken)" {
        @(Search-RelaxedCsv "müller" -Path $script:auf -Encoding UTF8 -NoSave).Count | Should -Be 0
    }

    It "keeps a quoted cell with line breaks as one record and counts the start line" {
        $r = @(Search-RelaxedCsv "Semikolon" -Path $script:auf -NoSave)
        $r.Count | Should -Be 1
        $r[0].Auftragsnummer | Should -Be "101"
        $r[0].Notiz | Should -Be "zwei`nZeilen; mit Semikolon"
        $t = Search-RelaxedCsv "Semikolon" -Path $script:auf -AsText -NoSave
        $t | Should -Match "(?m)^3\t101\t"
        $t | Should -Match 'zwei\\nZeilen'
        @(Search-RelaxedCsv -Line 5 -Path $script:auf -NoSave)[0].Auftragsnummer | Should -Be "102"
    }

    It "unescapes double quotes" {
        @(Search-RelaxedCsv -Id 102 -IdColumn Auftragsnummer -Path $script:auf -NoSave)[0].Notiz | Should -Be 'sagt "dringend"'
    }

    It "-IdColumn: exact, 101 is not 1010; first existing name wins" {
        $r = @(Search-RelaxedCsv -Id 101 -IdColumn P_Nummern, Auftragsnummer -Path $script:auf -NoSave)
        $r.Count | Should -Be 1
        $r[0].Auftragsbezeichnung | Should -Be "Flyer A5"
    }

    It "takes the id column from `$env:RelaxedIT_CsvIdColumn" {
        $env:RelaxedIT_CsvIdColumn = "P_Nummern,Auftragsnummer"
        try { @(Search-RelaxedCsv -Id 1010 -Path $script:auf -NoSave)[0].Kunde | Should -Be "Huber KG" }
        finally { $env:RelaxedIT_CsvIdColumn = $null }
    }

    It "-All needs every pattern (and), default is or" {
        @(Search-RelaxedCsv "huber", "broschüre" -Path $script:auf -NoSave).Count | Should -Be 3
        $r = @(Search-RelaxedCsv "huber", "broschüre" -All -Path $script:auf -NoSave)
        $r.Count | Should -Be 1
        $r[0].Auftragsnummer | Should -Be "102"
    }

    It "-Count gives one line with the number, also without -AsText" {
        $c = Search-RelaxedCsv "broschüre" -Count -Path $script:auf -NoSave
        "$c" | Should -Match '^2 Treffer in 1 Datei \('
        "$c" | Should -Not -Match "`n"
        $c.Hits | Should -Be 2
        $c.Files | Should -Be 1
        @($c.PerFile)[0].Count | Should -Be 2
        Search-RelaxedCsv "gmbh" -Count -Path $script:auf -AsText -NoSave | Should -Match "^2 Treffer in 1 Datei"
    }

    It "-Select gives only these columns, wildcards ok" {
        $r = @(Search-RelaxedCsv -Id 100 -IdColumn Auftragsnummer -Select Auftragsnummer, Kalk_* -Path $script:auf -NoSave)
        @($r[0].PSObject.Properties.Name) | Should -Be @("Auftragsnummer", "Kalk_Auflage")
        $t = Search-RelaxedCsv -Id 100 -IdColumn Auftragsnummer -Select Auftragsnummer, DB1 -Path $script:auf -AsText -NoSave
        $t | Should -Match "(?m)^Zeile\tAuftragsnummer\tDB1\r?$"
        $t | Should -Match "(?m)^2\t100\t1.234,50\r?$"
    }

    It "-Where with ConvertTo-RelaxedNumber (decimal comma)" {
        $r = @(Search-RelaxedCsv -Where { (ConvertTo-RelaxedNumber $_.PKZ_Prz) -gt 30 } -Path $script:auf -NoSave)
        @($r | ForEach-Object { $_.Auftragsnummer }) | Should -Be @("100", "102")
    }

    It "-SortBy sorts numbers as numbers (1.234,50 > 800,00), -Top cuts" {
        $r = @(Search-RelaxedCsv -Where { $true } -SortBy DB1 -Descending -Top 2 -Path $script:auf -NoSave)
        @($r | ForEach-Object { $_.Auftragsnummer }) | Should -Be @("102", "100")
    }

    It "-Where as string: numbers converted, empty cells are no hit" {
        $r = @(Search-RelaxedCsv -Where 'PKZ_Prz -gt 30' -Path $script:auf -NoSave)
        @($r | ForEach-Object { $_.Auftragsnummer }) | Should -Be @("100", "102")
        $r = @(Search-RelaxedCsv -Where 'DB1 -ge 1000 -and Kunde -like *Huber*' -Path $script:auf -NoSave)
        @($r | ForEach-Object { $_.Auftragsnummer }) | Should -Be @("102")
        $r = @(Search-RelaxedCsv -Where 'Kalk_Auflage -le 2000 -or Notiz -eq ok' -Path $script:auf -NoSave)
        @($r | ForEach-Object { $_.Auftragsnummer }) | Should -Be @("100", "102", "1010")
        @(Search-RelaxedCsv -Where 'Notiz -lt 5' -Path $script:auf -NoSave).Count | Should -Be 0
        @(Search-RelaxedCsv -Where '$_.Kunde -eq "Huber KG"' -Path $script:auf -NoSave).Count | Should -Be 2
    }

    It "-Line gets one full row" {
        $t = Search-RelaxedCsv -Line 6 -Path $script:auf -AsText -NoSave
        $t | Should -Match "(?m)^6\t1010\tHuber KG\tPlakat"
    }
}

Describe "ConvertTo-RelaxedNumber" {
    It "<In> -> <Out>" -ForEach @(
        @{ In = "30,5"; Out = 30.5 }
        @{ In = "30.5"; Out = 30.5 }
        @{ In = "1.234,56"; Out = 1234.56 }
        @{ In = "1,234.56"; Out = 1234.56 }
        @{ In = "1.234.567"; Out = 1234567 }
        @{ In = "12 %"; Out = 12 }
        @{ In = "-3,25"; Out = -3.25 }
    ) {
        ConvertTo-RelaxedNumber $In | Should -Be $Out
    }

    It "returns `$null for text and empty cells" {
        ConvertTo-RelaxedNumber "abc" | Should -BeNullOrEmpty
        ConvertTo-RelaxedNumber "" | Should -BeNullOrEmpty
    }
}

Describe "Context store: RelaxedIT_NoSave" {
    It "writes nothing with `$env:RelaxedIT_NoSave=1, even without -NoSave" {
        Show-RelaxedContext -Clear | Out-Null
        $env:RelaxedIT_NoSave = "1"
        try { Search-RelaxedCsv -Id 42 -Path $script:people | Out-Null }
        finally { $env:RelaxedIT_NoSave = "0" }
        $env:RelaxedIT_Kontext | Should -BeNullOrEmpty
        Test-Path $env:RelaxedIT_ContextFile | Should -BeFalse
    }

    It "writes nothing in an agent shell (CLAUDECODE=1) unless RelaxedIT_NoSave=0" {
        Show-RelaxedContext -Clear | Out-Null
        $oldCc = $env:CLAUDECODE
        $env:CLAUDECODE = "1"; $env:RelaxedIT_NoSave = $null
        try
        {
            Search-RelaxedCsv -Id 42 -Path $script:people | Out-Null
            $env:RelaxedIT_Kontext | Should -BeNullOrEmpty
            $env:RelaxedIT_NoSave = "0"
            Search-RelaxedCsv -Id 42 -Path $script:people | Out-Null
            $env:RelaxedIT_Kontext | Should -Match "Lacey"
        }
        finally { $env:CLAUDECODE = $oldCc; $env:RelaxedIT_NoSave = "0" }
    }
}

Describe "Search-RelaxedCsv context (answer for the LLM)" {
    It "stores the answer in `$env:RelaxedIT_Kontext and RelaxedIT.Explain shows it again" {
        Show-RelaxedContext -Clear | Out-Null
        $t = Search-RelaxedCsv -Id 42 -Path $script:people -AsText
        $env:RelaxedIT_Kontext | Should -Be $t
        (RelaxedIT.Explain) -join "`n" | Should -Match 'Lacey'
        (Show-RelaxedContext -List) | Should -Match 'Search-RelaxedCsv "id=42"'
    }
}

Describe "Search-RelaxedText on CSV (plain text, no columns)" {
    It "finds CSV lines with -Include *.csv and shows the line number" {
        $hits = @(Search-RelaxedText zoombox -Path $script:data -Include *.csv -Context 0 -NoSave)
        $hits.Count | Should -Be 3
        $hits[0].Line | Should -Be 3
        $hits[0].Text | Should -Be "2,Zoombox,jvanniekerk1@hibu.com,Solarbreeze,4.16"
    }
}

Describe "Search-RelaxedCsv agent feedback (0.1.8)" {
    BeforeAll {
        $script:multi = Join-Path $script:tmp "multi"
        New-Item -ItemType Directory -Path (Join-Path $script:multi "sub") -Force | Out-Null
        $u = New-Object System.Text.UTF8Encoding($true)
        [System.IO.File]::WriteAllLines((Join-Path $script:multi "pp-auftraege-2025-schlank.csv"), [string[]]@("Auftragsnummer;Art;Beschr", "1;Fadenheft;kurz", ("2;Pappband;" + ("x" * 200))), $u)
        [System.IO.File]::WriteAllLines((Join-Path $script:multi "pp-auftraege-2026-schlank.csv"), [string[]]@("Auftragsnummer;Art;Beschr", "3;Fadenheft;kurz", "4;Klebebindung;a|b"), $u)
        [System.IO.File]::WriteAllLines((Join-Path $script:multi "pp-auftraege-2026-voll.csv"), [string[]]@("Auftragsnummer;Art;Beschr;Extra", "3;Fadenheft;kurz;1"), $u)
        [System.IO.File]::WriteAllLines((Join-Path $script:multi "sub/personen.csv"), [string[]]@("Name;Ort", "Josy;Wien"), $u)
    }

    It "warns when the pattern has | (literal, no regex)" {
        $t = Search-RelaxedCsv 'fadenheft|pappband' -Path $script:multi -AsText -NoSave -WarningVariable w -WarningAction SilentlyContinue
        "$w" | Should -Match "'fadenheft','pappband'"
        $t | Should -Match '\(keine Treffer\)'
        $t | Should -Not -Match 'Hinweis'          # only once: warning, not also in the text
    }

    It "agent shell: the hint comes once, as line in the text, no warning" {
        $env:RelaxedIT_Agent = "1"
        try
        {
            $t = Search-RelaxedCsv 'fadenheft|pappband' -Path $script:multi -AsText -NoSave -WarningVariable w
            @($w).Count | Should -Be 0
            ([regex]::Matches($t, 'Hinweis: Pattern ist Text')).Count | Should -Be 1
            $c = Search-RelaxedCsv fadenheft -Select Auftragsnummer, Kalk_X -Path $script:multi -Count -NoSave -WarningVariable w2
            @($w2).Count | Should -Be 0
            $t2 = Search-RelaxedCsv fadenheft -Select Auftragsnummer, Kalk_X -Path $script:multi -AsText -NoSave -WarningVariable w3
            @($w3).Count | Should -Be 0
            $t2 | Should -Match "Hinweis: Spalte fehlt: 'Kalk_X'"
            # objects have no text: warning
            Search-RelaxedCsv 'a|b' -Path $script:multi -NoSave -WarningVariable w4 -WarningAction SilentlyContinue | Out-Null
            @($w4).Count | Should -Be 1
        }
        finally { $env:RelaxedIT_Agent = "0" }
    }

    It "a literal | still finds the text a|b" {
        @(Search-RelaxedCsv 'a|b' -Path $script:multi -NoSave -WarningAction SilentlyContinue)[0].Auftragsnummer | Should -Be "4"
    }

    It "-Regex: alternatives, case insensitive, with -Column and -Exact" {
        (Search-RelaxedCsv 'FADENHEFT|pappband' -Regex -Path $script:multi -Filter *-schlank.csv -Count -NoSave).Hits | Should -Be 3
        @(Search-RelaxedCsv 'heft$' -Regex -Column Art -Path $script:multi -Filter *-schlank.csv -NoSave).Count | Should -Be 2
        @(Search-RelaxedCsv 'heft' -Regex -Exact -Column Art -Path $script:multi -NoSave).Count | Should -Be 0
        @(Search-RelaxedCsv 'faden.*' -Regex -Exact -Column Art -Path $script:multi -Filter *-schlank.csv -NoSave).Count | Should -Be 2
    }

    It "-Query is an alias for -Pattern" {
        @(Search-RelaxedCsv -Query pappband -Path $script:multi -NoSave).Count | Should -Be 1
    }

    It "-Path takes an array and wildcards, no file twice" {
        $p1 = Join-Path $script:multi "pp-auftraege-20*-schlank.csv"
        $p2 = Join-Path $script:multi "pp-auftraege-2026-schlank.csv"
        $c = Search-RelaxedCsv fadenheft -Path $p1, $p2 -Count -NoSave
        $c.Hits | Should -Be 2
        $c.Files | Should -Be 2
        "$c" | Should -Match '2 Dateien durchsucht'
    }

    It "-Path folder with -Filter; -Count lists only files with hits" {
        $c = Search-RelaxedCsv fadenheft -Path $script:multi -Count -NoSave
        $c.Hits | Should -Be 3
        "$c" | Should -Match '^3 Treffer in 3 Dateien'
        "$c" | Should -Not -Match 'personen'
        (Search-RelaxedCsv fadenheft -Path $script:multi -Filter *-schlank.csv -Count -NoSave).Hits | Should -Be 2
        (Search-RelaxedCsv fadenheft -Path $script:multi -Include *-voll.csv, *-2025-* -Count -NoSave).Hits | Should -Be 2
    }

    It "warns for a path that does not exist, throws when nothing is left" {
        $c = Search-RelaxedCsv fadenheft -Path (Join-Path $script:multi "gibtsnicht.csv"), $script:multi -Count -NoSave -WarningVariable w -WarningAction SilentlyContinue
        $c.Hits | Should -Be 3
        "$w" | Should -Match 'Nicht gefunden'
        { Search-RelaxedCsv x -Path (Join-Path $script:multi "nix*.csv") -NoSave } | Should -Throw "*CSV not found*"
    }

    It "-Columns shows the header, files with the same header grouped" {
        $t = Search-RelaxedCsv -Columns -Path $script:multi -Filter pp-*
        ($t.Trim() -split "`n").Count | Should -Be 2
        $t | Should -Match '(?m)^pp-auftraege-2025-schlank.csv, pp-auftraege-2026-schlank.csv \(3 Spalten\): Auftragsnummer, Art, Beschr'
        $t | Should -Match '(?m)^pp-auftraege-2026-voll.csv \(4 Spalten\)'
    }

    It "one warning for all missing columns, not one per file" {
        Search-RelaxedCsv fadenheft -Path $script:multi -Select Auftragsnummer, Extra, Kalk_X -AsText -NoSave -WarningVariable w -WarningAction SilentlyContinue | Out-Null
        @($w).Count | Should -Be 1
        "$w" | Should -Match "'Kalk_X' \(in 3 Datei"
        "$w" | Should -Match "'Extra' \(in 2 Datei"
    }

    It "unknown -Column / -SortBy in every file: warning with similar names" {
        @(Search-RelaxedCsv x -Column Artikel -Path $script:multi -Filter pp-* -NoSave -WarningVariable w -WarningAction SilentlyContinue).Count | Should -Be 0
        "$w" | Should -Match "'Artikel'.*Ähnlich: Artikel -> Art"
        Search-RelaxedCsv fadenheft -SortBy Auflage -Path $script:multi -NoSave -WarningVariable w2 -WarningAction SilentlyContinue | Out-Null
        "$w2" | Should -Match "'Auflage'"
    }

    It "-Quiet leaves out the head line, -MaxCellChars cuts long cells" {
        $t = Search-RelaxedCsv pappband -Path $script:multi -AsText -Quiet -MaxCellChars 10 -NoSave
        $t | Should -Not -Match '# Search-RelaxedCsv'
        $t | Should -Match ("(?m)^3\t2\tPappband\txxxxxxxxx" + [char]0x2026 + "\r?$")
    }

    It "head line: -Where shortened" {
        $t = Search-RelaxedCsv -Where { $_.Art -eq "Fadenheft" -and $_.Beschr -ne "das ist ein sehr langer Text, den keiner im Kopf braucht" } -Path $script:multi -AsText -NoSave
        ($t -split "`n")[0].Length | Should -BeLessThan 160
        $t | Should -Match '\.\.\."'
    }
}

Describe "Search-RelaxedCsv agent feedback 2 (0.1.9)" {
    BeforeAll {
        $script:k = Join-Path $script:tmp "kalk.csv"
        $lines = @(
            'Auftragsnummer;Kalk_Auflage;Kalk_Auflage_Alt;Kalk_Aufl;Kalk_Staffel;Kalk_Bogen;Kalk_Format;Kalk_Farben;Kalk_Papier;Kalk_Preis;Datum'
            'A137230;400,0;300;1;a;b;c;d;e;5,5600;2026-03-31T00:00:00'
            'A137231;1.000;2;3;a;b;c;d;e;28,850;2026-03-31T14:05:00'
        )
        [System.IO.File]::WriteAllLines($script:k, [string[]]$lines, (New-Object System.Text.UTF8Encoding($true)))
    }

    It "similar columns by edit distance, the nearest first, at most 3" {
        Search-RelaxedCsv -Id A137230 -IdColumn Auftragsnummer -Select Kalk_Auflge -Path $script:k -AsText -NoSave -WarningVariable w -WarningAction SilentlyContinue | Out-Null
        "$w" | Should -Match 'Ähnlich: Kalk_Auflge -> Kalk_Auflage, Kalk_Aufl \(-Columns'
        "$w" | Should -Not -Match 'Kalk_Staffel|Kalk_Farben'     # not "everything with Kalk_"
    }

    It "-Id: ids without a hit are named (text line, warning for objects)" {
        $t = Search-RelaxedCsv -Id 'A137230', 'MA142248' -IdColumn Auftragsnummer -Select Auftragsnummer -Path $script:k -AsText -NoSave
        $t | Should -Match '(?m)^Ohne Treffer \(-Id\): MA142248\r?$'
        (Search-RelaxedCsv -Id 'A137230', 'MA142248' -IdColumn Auftragsnummer -Path $script:k -Count -NoSave) | Out-String | Should -Match 'Ohne Treffer \(-Id\): MA142248'
        $r = @(Search-RelaxedCsv -Id 'A137230', 'MA142248' -IdColumn Auftragsnummer -Path $script:k -NoSave -WarningVariable w -WarningAction SilentlyContinue)
        $r.Count | Should -Be 1
        "$w" | Should -Match 'MA142248'
        Search-RelaxedCsv -Id 'A137230' -IdColumn Auftragsnummer -Path $script:k -AsText -NoSave | Should -Not -Match 'Ohne Treffer'
    }

    It "-AsText is compact by default: 400,0 -> 400, 5,5600 -> 5,56, midnight dropped; 1.000 / 28,850 stay" {
        $t = Search-RelaxedCsv -Id A137230, A137231 -IdColumn Auftragsnummer -Select Auftragsnummer, Kalk_Auflage, Kalk_Preis, Datum -Path $script:k -AsText -NoSave
        $t | Should -Match "(?m)^2\tA137230\t400\t5,56\t2026-03-31\r?$"
        $t | Should -Match "(?m)^3\tA137231\t1.000\t28,850\t2026-03-31T14:05:00\r?$"
    }

    It "-Compact:`$false keeps the cells as they are, objects are never changed" {
        $t = Search-RelaxedCsv -Id A137230 -IdColumn Auftragsnummer -Select Kalk_Auflage, Datum -Path $script:k -AsText -Compact:$false -NoSave
        $t | Should -Match "(?m)^2\t400,0\t2026-03-31T00:00:00\r?$"
        @(Search-RelaxedCsv -Id A137230 -IdColumn Auftragsnummer -Path $script:k -NoSave)[0].Kalk_Auflage | Should -Be "400,0"
    }
}
