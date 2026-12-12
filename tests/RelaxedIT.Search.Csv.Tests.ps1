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
}

AfterAll {
    Remove-Item -Path $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
    $env:RelaxedIT_ContextFile = $null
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

    It "answers with header + raw line (-AsText)" {
        $t = Search-RelaxedCsv -Id 42 -Path $script:people -AsText -NoSave
        $t | Should -Match '# Search-RelaxedCsv "id=42" \| 1 Zeilen in 1 Dateien'
        $t | Should -Match '(?m)^id,first_name,last_name,email,gender,ip_address\r?$'
        $t | Should -Match '(?m)^42,Lacey,Barracks,lbarracks15@spiegel.de,Female,254.145.36.209\r?$'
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
        ($t -split "`n" | Where-Object { $_ -match '^\d+,' }).Count | Should -Be 3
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
