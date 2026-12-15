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
}

AfterAll {
    Remove-Item -Path $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
    $env:RelaxedIT_ContextFile = $null
    $env:RelaxedIT_NoSave = $null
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
        @(Search-RelaxedCsv -Id 99999 -Path $script:people -NoSave).Count | Should -Be 0
    }

    It "answers as TSV with line number (-AsText)" {
        $t = Search-RelaxedCsv -Id 42 -Path $script:people -AsText -NoSave
        $t | Should -Match '# Search-RelaxedCsv "id=42" \| 1 Zeilen in 1 Dateien'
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

    It "-Count only counts per file" {
        $c = @(Search-RelaxedCsv "broschüre" -Count -Path $script:auf -NoSave)
        $c.Count | Should -Be 1
        $c[0].Count | Should -Be 2
        Search-RelaxedCsv "gmbh" -Count -Path $script:auf -AsText -NoSave | Should -Match "(?m)^2\tauftraege.csv"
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
