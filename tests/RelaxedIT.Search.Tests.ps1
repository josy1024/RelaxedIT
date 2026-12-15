#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
    $repo = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $repo "src/RelaxedIT.Search/RelaxedIT.Search.psd1") -Force
    $script:brain = Join-Path ([System.IO.Path]::GetTempPath()) ("relaxedit-search-" + [guid]::NewGuid())
    $env:RelaxedIT_ContextFile = Join-Path $script:brain "ctx/context.jsonl"
    # tests may run in an agent shell (CLAUDECODE=1): write the context anyway
    $env:RelaxedIT_NoSave = "0"
    $utf8 = New-Object System.Text.UTF8Encoding($false)   # files without BOM, like most editors write them

    function New-BrainFile([string]$rel, [string[]]$lines)
    {
        $p = Join-Path $script:brain $rel
        New-Item -ItemType Directory -Path (Split-Path -Parent $p) -Force | Out-Null
        [System.IO.File]::WriteAllLines($p, $lines, $utf8)
    }

    New-BrainFile "brain.md" @(
        "# Brain",
        "* [3D Druck](3d/drucker.md)",
        "* [Haus](<haus/heizung info.md>)",
        "* [[werkstatt]]",
        "* [Web](https://example.com/prusa.md)",
        "* prusa steht auch hier"
    )
    New-BrainFile "3d/drucker.md" @("eins", "zwei", "drei", "Prusa Core One im Keller", "vier", "fünf", "sechs", "[tiefer](tief/ebene2.md)")
    New-BrainFile "3d/tief/ebene2.md" @("[noch tiefer](ebene3.md)", "prusa ebene2")
    New-BrainFile "3d/tief/ebene3.md" @("prusa ebene3")
    New-BrainFile "haus/heizung info.md" @("Heizung Wartung", "Größe: 12 kW, Prüfung im März")
    New-BrainFile "notizen/werkstatt.md" @("Werkbank", "prusa ersatzteile")
    New-BrainFile "lose/nicht-verlinkt.md" @("prusa nur im Ordner")
}

AfterAll {
    Remove-Item -Path $script:brain -Recurse -Force -ErrorAction SilentlyContinue
    $env:RelaxedIT_ContextFile = $null
    $env:RelaxedIT_NoSave = $null
    $env:RelaxedIT_Brain = $null
    $env:RelaxedIT_Brain_test = $null
    $env:RelaxedIT_Kontext = $null
    $global:RelaxedITContext = $null
}

Describe "Search-RelaxedText, link mode (start file)" {
    It "follows markdown and wiki links but not unlinked files or web links" {
        $hits = @(Search-RelaxedText prusa -Path (Join-Path $script:brain "brain.md") -NoSave)
        $files = @($hits | ForEach-Object { $_.RelativePath -replace '\\', '/' } | Sort-Object -Unique)
        $files | Should -Contain "brain.md"
        $files | Should -Contain "3d/drucker.md"
        $files | Should -Contain "3d/tief/ebene2.md"
        $files | Should -Contain "notizen/werkstatt.md"
        $files | Should -Not -Contain "lose/nicht-verlinkt.md"
    }

    It "stops at -Depth (default 2)" {
        $files = @(Search-RelaxedText prusa -Path (Join-Path $script:brain "brain.md") -NoSave | ForEach-Object { $_.RelativePath -replace '\\', '/' })
        $files | Should -Not -Contain "3d/tief/ebene3.md"
        $files = @(Search-RelaxedText prusa -Path (Join-Path $script:brain "brain.md") -Depth 3 -NoSave | ForEach-Object { $_.RelativePath -replace '\\', '/' })
        $files | Should -Contain "3d/tief/ebene3.md"
        $files = @(Search-RelaxedText prusa -Path (Join-Path $script:brain "brain.md") -Depth 0 -NoSave | ForEach-Object { $_.RelativePath -replace '\\', '/' } | Sort-Object -Unique)
        $files | Should -Be @("brain.md")
    }

    It "finds a linked file with spaces in the name and reads umlauts (UTF-8 without BOM)" {
        $hit = @(Search-RelaxedText "prüfung" -Path (Join-Path $script:brain "brain.md") -NoSave)
        $hit.Count | Should -Be 1
        $hit[0].Text | Should -Be "Größe: 12 kW, Prüfung im März"
        $hit[0].Line | Should -Be 2
    }

    It "returns context lines before and after the hit" {
        $hit = @(Search-RelaxedText "core one" -Path (Join-Path $script:brain "brain.md") -Context 2 -NoSave)
        $hit.Count | Should -Be 1
        $hit[0].Before | Should -Be @("zwei", "drei")
        $hit[0].After | Should -Be @("vier", "fünf")
        $hit[0].LinkDepth | Should -Be 1
    }

    It "searches literal text by default and regex with -Regex" {
        @(Search-RelaxedText "prusa.*ebene" -Path (Join-Path $script:brain "brain.md") -NoSave).Count | Should -Be 0
        @(Search-RelaxedText "prusa.*ebene" -Path (Join-Path $script:brain "brain.md") -Regex -NoSave).Count | Should -Be 1
    }
}

Describe "Search-RelaxedText, folder mode" {
    It "-DeepIndex searches the whole folder of the start file" {
        $files = @(Search-RelaxedText prusa -Path (Join-Path $script:brain "brain.md") -DeepIndex -NoSave | ForEach-Object { $_.RelativePath -replace '\\', '/' })
        $files | Should -Contain "lose/nicht-verlinkt.md"
        $files | Should -Contain "3d/tief/ebene3.md"
    }

    It "a folder as start point searches the whole folder" {
        $files = @(Search-RelaxedText prusa -Path $script:brain -NoSave | ForEach-Object { $_.RelativePath -replace '\\', '/' })
        $files | Should -Contain "lose/nicht-verlinkt.md"
    }
}

Describe "Search-RelaxedText, start point from environment" {
    It "uses `$env:RelaxedIT_Brain without -Path" {
        $env:RelaxedIT_Brain = Join-Path $script:brain "brain.md"
        @(Search-RelaxedText werkbank -NoSave).Count | Should -Be 1
    }

    It "uses `$env:RelaxedIT_Brain_<Name> for -Brain" {
        $env:RelaxedIT_Brain_test = Join-Path $script:brain "3d/drucker.md"
        $files = @(Search-RelaxedText prusa -Brain test -Depth 0 -NoSave | ForEach-Object { $_.RelativePath -replace '\\', '/' })
        $files | Should -Be @("drucker.md")
    }

    It "explains a missing brain" {
        { Search-RelaxedText prusa -Brain gibtsnicht -NoSave } | Should -Throw "*RelaxedIT_Brain_gibtsnicht*"
    }
}

Describe "Search-RelaxedText -AsText" {
    It "returns one compact block with header, file headings and hit markers" {
        $text = Search-RelaxedText "core one" -Path (Join-Path $script:brain "brain.md") -Context 1 -AsText -NoSave
        $text | Should -BeOfType [string]
        $text | Should -Match '1 Dateien, 1 Treffer'
        $text | Should -Match '## 3d/drucker.md'
        $text | Should -Match '>    4  Prusa Core One im Keller'
        $text | Should -Match '     3  drei'
    }

    It "cuts at -MaxChars" {
        $text = Search-RelaxedText prusa -Path (Join-Path $script:brain "brain.md") -DeepIndex -AsText -MaxChars 150 -NoSave
        $text | Should -Match 'gekürzt bei 150 Zeichen'
        $text.Length | Should -BeLessThan 260
    }
}

Describe "Context (session variable, env variable, file) and Show-RelaxedContext" {
    BeforeAll { Show-RelaxedContext -Clear | Out-Null }

    It "stores every search and RelaxedIT.Explain shows the last one" {
        $null = Search-RelaxedText werkbank -Path (Join-Path $script:brain "brain.md")
        $null = Search-RelaxedText "core one" -Path (Join-Path $script:brain "brain.md")

        $env:RelaxedIT_Kontext | Should -Match 'core one'
        @($global:RelaxedITContext).Count | Should -Be 2
        Test-Path $env:RelaxedIT_ContextFile | Should -BeTrue

        $shown = (RelaxedIT.Explain) -join "`n"
        $shown | Should -Match 'Prusa Core One im Keller'
        $shown | Should -Not -Match 'Werkbank'
        @(Show-RelaxedContext -List).Count | Should -Be 2
    }

    It "-NoSave keeps the context unchanged" {
        $null = Search-RelaxedText prusa -Path (Join-Path $script:brain "brain.md") -NoSave
        @(Show-RelaxedContext -List).Count | Should -Be 2
    }

    It "-Clear empties file, session and env variable" {
        Show-RelaxedContext -Clear | Out-Null
        Test-Path $env:RelaxedIT_ContextFile | Should -BeFalse
        $env:RelaxedIT_Kontext | Should -BeNullOrEmpty
        Show-RelaxedContext | Should -Match 'leer'
    }
}

Describe "Find-RelaxedCommand" {
    BeforeAll {
        Show-RelaxedContext -Clear | Out-Null
        # a second fake RelaxedIT module that only mentions searching in its help, not in its name
        $script:fakeMod = New-Module -Name "RelaxedIT.FakeSearchTest" -ScriptBlock {
            function Get-RelaxedFakeThing
            {
                <#
                .SYNOPSIS
                    Lists fake things.
                .DESCRIPTION
                    Helps to search fake things in a list.
                #>
                param ([string]$Csv)
            }
            function Set-RelaxedFakeOther { param ([string]$Name) }
        } | Import-Module -PassThru
    }
    AfterAll { Remove-Module -Name "RelaxedIT.FakeSearchTest" -ErrorAction SilentlyContinue }

    It "'search' finds commands by name and by help text, name hits first" {
        $r = @(Find-RelaxedCommand search -NoSave)
        $names = @($r | ForEach-Object { $_.Name })
        $names | Should -Contain "Search-RelaxedText"
        $names | Should -Contain "Get-RelaxedFakeThing"
        $names | Should -Not -Contain "Set-RelaxedFakeOther"
        [array]::IndexOf($names, "Search-RelaxedText") | Should -BeLessThan ([array]::IndexOf($names, "Get-RelaxedFakeThing"))
        ($r | Where-Object Name -eq "Get-RelaxedFakeThing").MatchedIn | Should -Contain "Description"
    }

    It "finds parameter names and aliases" {
        @(Find-RelaxedCommand csv -NoSave | ForEach-Object { $_.Name }) | Should -Contain "Get-RelaxedFakeThing"
        $alias = @(Find-RelaxedCommand explain -NoSave | Where-Object Name -eq "RelaxedIT.Explain")
        $alias.Count | Should -Be 1
        $alias[0].AliasOf | Should -Be "Show-RelaxedContext"
    }

    It "without pattern lists every RelaxedIT command" {
        $names = @(Find-RelaxedCommand -First 500 -NoSave | ForEach-Object { $_.Name })
        $names | Should -Contain "Set-RelaxedFakeOther"
        $names | Should -Contain "Find-RelaxedCommand"
    }

    It "-AsText gives a compact list and the result goes into the context" {
        $text = Find-RelaxedCommand search -AsText
        $text | Should -Match '# Find-RelaxedCommand "search"'
        $text | Should -Match '\* Search-RelaxedText \[RelaxedIT.Search\]: Searches'
        $env:RelaxedIT_Kontext | Should -Be $text
        ((RelaxedIT.Explain) -join "`n") | Should -Match 'Search-RelaxedText'
    }
}

Describe "Get-Help of RelaxedIT.Search" {
    BeforeDiscovery {
        Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) "src/RelaxedIT.Search/RelaxedIT.Search.psd1") -Force
        $script:cmds = @(Get-Command -Module RelaxedIT.Search -CommandType Function | ForEach-Object { @{ Name = $_.Name } })
    }

    It "<Name> has a synopsis, an example and help for every parameter" -ForEach $script:cmds {
        $h = Get-Help $Name
        ($h.Synopsis | Out-String).Trim() | Should -Not -Match "^$Name"
        @($h.examples.example).Count | Should -BeGreaterThan 0
        $missing = @($h.parameters.parameter | Where-Object { $_ -and -not (($_.description | Out-String).Trim()) } | ForEach-Object { $_.name })
        $missing | Should -BeNullOrEmpty -Because "every parameter needs a comment line above it"
    }
}
