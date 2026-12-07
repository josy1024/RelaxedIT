#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
    $repo = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $repo "RelaxedIT/RelaxedIT.psd1") -Force
    $script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("relaxedit-core-" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $script:tmp -Force | Out-Null
}

AfterAll {
    Remove-Item -Path $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
    $env:relaxedlog = $null
}

Describe "Write-RelaxedIT" {
    It "writes every line into the file from `$env:relaxedlog (bugfix: lines 2+ went to c:\temp\ps\default.log)" {
        $log = Join-Path $script:tmp "sub/run.log"
        $env:relaxedlog = $log
        Write-RelaxedIT -logtext "line one" 6>$null
        Write-RelaxedIT -logtext "line two" 6>$null
        $content = Get-Content -Path $log
        $content.Count | Should -Be 2
        $content[1] | Should -Match "line two"
    }

    It "writes no file with relaxedlog = nolog" {
        $env:relaxedlog = "nolog"
        { Write-RelaxedIT -logtext "quiet" 6>$null } | Should -Not -Throw
        Test-Path -Path (Join-Path (Get-Location) "nolog") | Should -BeFalse
    }
}

Describe "Get-ColorText" {
    It "uses [char]27 instead of the pwsh-7-only backtick-e escape" {
        $src = Get-Content -Raw -Path (Join-Path (Split-Path -Parent $PSScriptRoot) "RelaxedIT/RelaxedIT.psm1")
        $src | Should -Not -Match '`e\['
        (Get-ColorText -text "[ERR] 2026-12-06") | Should -Match ([char]27)
    }
}

Describe "Remove-RelaxedITOldLogs" {
    It "removes only *.log files older than the limit" {
        $dir = Join-Path $script:tmp "logs"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $old = New-Item -ItemType File -Path (Join-Path $dir "old.log") -Force
        $old.LastWriteTime = (Get-Date).AddDays(-100)
        New-Item -ItemType File -Path (Join-Path $dir "new.log") -Force | Out-Null
        $keep = New-Item -ItemType File -Path (Join-Path $dir "old.json") -Force
        $keep.LastWriteTime = (Get-Date).AddDays(-100)

        Remove-RelaxedITOldLogs -Days 90 -Path $dir | Should -Be 1
        Test-Path (Join-Path $dir "old.log") | Should -BeFalse
        Test-Path (Join-Path $dir "new.log") | Should -BeTrue
        Test-Path (Join-Path $dir "old.json") | Should -BeTrue
    }

    It "keeps bootstrap_*.log (bootstrap.ps1 keeps them ~400 days itself)" {
        $dir = Join-Path $script:tmp "logs-boot"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $boot = New-Item -ItemType File -Path (Join-Path $dir "bootstrap_2026-01.log") -Force
        $boot.LastWriteTime = (Get-Date).AddDays(-200)
        Remove-RelaxedITOldLogs -Days 90 -Path $dir | Should -Be 0
        Test-Path (Join-Path $dir "bootstrap_2026-01.log") | Should -BeTrue
    }
}

Describe "Start-RelaxedLog -Daily" {
    It "uses one file per day and action" {
        $before = $env:relaxedlog
        try
        {
            Start-RelaxedLog -action "Update.Task" -logfilepath (Join-Path $script:tmp "default.log") -Daily
            $env:relaxedlog | Should -BeLike ("*Update.Task_" + [datetime]::UtcNow.ToString("yyyy-MM-dd") + ".log")
        }
        finally
        {
            $env:relaxedlog = $before
        }
    }
}

Describe "Log date helpers" {
    It "use the -date parameter (it was ignored before)" {
        $d = [datetime]::SpecifyKind([datetime]"2026-01-02 03:04:05", [DateTimeKind]::Utc)
        Get-LogDateString -date $d | Should -Be "2026-01-02  03:04:05 Utc"
        Get-LogDateFileString -date $d | Should -Be "2026-01-02___0304_05_Utc"
    }
}

Describe "Get-RelaxedITConfig" {
    It "returns nothing (no exception) for a missing or broken file" {
        $before = $env:relaxedlog
        $env:relaxedlog = "nolog"
        try
        {
            Get-RelaxedITConfig -config (Join-Path $script:tmp "missing.json") 6>$null | Should -BeNullOrEmpty
            $bad = Join-Path $script:tmp "bad.json"
            "{ broken" | Set-Content -Path $bad
            Get-RelaxedITConfig -config $bad 6>$null | Should -BeNullOrEmpty
        }
        finally
        {
            $env:relaxedlog = $before
        }
    }

    It "reads UTF-8 without BOM correctly and filters by id" {
        $p = Join-Path $script:tmp "cfg.json"
        [System.IO.File]::WriteAllText($p, '[{"id":"a","name":"Gr' + [char]0x00FC + 'n"},{"id":"b","name":"x"}]', (New-Object System.Text.UTF8Encoding($false)))
        (Get-RelaxedITConfig -config $p -match "a").name | Should -Be ("Gr" + [char]0x00FC + "n")
    }
}

