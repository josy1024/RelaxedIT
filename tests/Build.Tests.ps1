#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
    $script:repo = Split-Path -Parent $PSScriptRoot
    $script:out = Join-Path ([System.IO.Path]::GetTempPath()) ("relaxedit-build-" + [guid]::NewGuid())
}

AfterAll {
    Remove-Item -Path $script:out -Recurse -Force -ErrorAction SilentlyContinue
}

Describe "build.ps1" {
    It "manifests in the repo export exactly the top level functions of each psm1" {
        $pwsh = (Get-Command pwsh -ErrorAction Stop).Source
        $output = & $pwsh -NoProfile -NonInteractive -File (Join-Path $script:repo "build.ps1") -CheckExports 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($output -join "`n")
    }

    It "builds all modules into an out folder with the given version, repo stays unchanged" {
        $before = (Import-PowerShellDataFile -Path (Join-Path $script:repo "RelaxedIT/RelaxedIT.psd1")).ModuleVersion
        # always in pwsh 7 (build.ps1 #Requires 7: AzLog is a pwsh-only module), also when Pester runs in Windows PowerShell 5.1
        $pwsh = (Get-Command pwsh -ErrorAction Stop).Source
        & $pwsh -NoProfile -NonInteractive -File (Join-Path $script:repo "build.ps1") -Version 9.8.7 -OutDir $script:out | Out-Null
        $LASTEXITCODE | Should -Be 0

        foreach ($name in @("RelaxedIT", "RelaxedIT.Tools", "RelaxedIT.AzLog", "RelaxedIT.3rdParty", "RelaxedIT.EnergySaver", "RelaxedIT.Search", "RelaxedIT.ConsoleMenu", "RelaxedIT.Update"))
        {
            (Import-PowerShellDataFile -Path (Join-Path $script:out "$name/$name.psd1")).ModuleVersion | Should -Be "9.8.7"
        }
        Get-Content -Raw -Path (Join-Path $script:out "RelaxedIT/RelaxedIT.psm1") | Should -Match '\$ver = "9\.8\.7"'
        Test-Path (Join-Path $script:out "RelaxedIT.Update/bootstrap.ps1") | Should -BeTrue
        Test-Path (Join-Path $script:out "RelaxedIT.Update/watchdog.ps1") | Should -BeTrue
        (Import-PowerShellDataFile -Path (Join-Path $script:repo "RelaxedIT/RelaxedIT.psd1")).ModuleVersion | Should -Be $before
    }
}

Describe "Repo scripts" {
    It "<Name> parses without errors" -TestCases @(
        Get-ChildItem -Path (Split-Path -Parent $PSScriptRoot) -Filter *.ps1 -File | ForEach-Object { @{ Name = $_.Name; Path = $_.FullName } }
    ) {
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
    }
}
