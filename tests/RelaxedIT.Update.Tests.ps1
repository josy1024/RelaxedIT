#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Pure logic tests: run on any OS (pwsh 7) and in CI. Windows only parts (task, ACL, choco) are covered by the
# Windows Sandbox end to end test.
#   Invoke-Pester -Path ./tests

BeforeAll {
    $repo = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $repo "RelaxedIT/RelaxedIT.psd1") -Force
    Import-Module (Join-Path $repo "src/RelaxedIT.Update/RelaxedIT.Update.psd1") -Force
    $script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("relaxedit-tests-" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $script:tmp -Force | Out-Null
    $env:relaxedlog = Join-Path $script:tmp "test.log"
    # telemetry is on by default: tests (and CI) must never send real events
    $env:RELAXEDIT_TELEMETRY = "0"
}

AfterAll {
    Remove-Item -Path $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
    $env:relaxedlog = $null
    $env:RELAXEDIT_TELEMETRY = $null
}

Describe "Select-RelaxedITModuleVersion (ring delay)" {
    BeforeAll {
        $now = [datetime]"2026-12-06 12:00"
        $candidates = @(
            [pscustomobject]@{ Version = "0.0.99"; PublishedDate = $now.AddDays(-10) }
            [pscustomobject]@{ Version = "0.0.100"; PublishedDate = $now.AddHours(-50) }
            [pscustomobject]@{ Version = "0.0.101"; PublishedDate = $now.AddHours(-2) }
            [pscustomobject]@{ Version = "0.0.102-beta"; PublishedDate = $now.AddHours(-100) }
        )
    }

    It "ring 0 takes the newest release immediately" {
        (Select-RelaxedITModuleVersion -Candidates $candidates -Ring 0 -DelayHours 48 -Now $now).Version | Should -Be ([version]"0.0.101")
    }

    It "ring 1 skips releases younger than the delay" {
        (Select-RelaxedITModuleVersion -Candidates $candidates -Ring 1 -DelayHours 48 -Now $now).Version | Should -Be ([version]"0.0.100")
    }

    It "compares versions numerically, not as text (0.0.100 > 0.0.99)" {
        (Select-RelaxedITModuleVersion -Candidates $candidates[0..1] -Ring 0 -Now $now).Version | Should -Be ([version]"0.0.100")
    }

    It "ignores prerelease versions" {
        (Select-RelaxedITModuleVersion -Candidates $candidates[3] -Ring 0 -Now $now) | Should -BeNullOrEmpty
    }

    It "returns nothing when no release is old enough" {
        (Select-RelaxedITModuleVersion -Candidates $candidates[2] -Ring 1 -DelayHours 48 -Now $now) | Should -BeNullOrEmpty
    }
}

Describe "Client config" {
    It "defaults to ring 1 / 48 h / 72 h / 8 h without a file" {
        $cfg = Get-RelaxedITClientConfig -Path (Join-Path $script:tmp "missing.json")
        $cfg.ring | Should -Be 1
        $cfg.ringDelayHours | Should -Be 48
        $cfg.moduleUpdateHours | Should -Be 72
        $cfg.patchIntervalHours | Should -Be 8
    }

    It "Set-RelaxedITClientConfig -Ring 0 is read back and keeps the other defaults" {
        $p = Join-Path $script:tmp "relaxedit.json"
        Set-RelaxedITClientConfig -Ring 0 -Path $p
        $cfg = Get-RelaxedITClientConfig -Path $p
        $cfg.ring | Should -Be 0
        $cfg.ringDelayHours | Should -Be 48
    }

    It "falls back to defaults on a broken file" {
        $p = Join-Path $script:tmp "broken.json"
        "{ not json" | Set-Content -Path $p
        (Get-RelaxedITClientConfig -Path $p).ring | Should -Be 1
    }
}

Describe "Compare-LastRun" {
    It "runs when the timestamp file is missing" {
        Compare-LastRun -LastrunTime (Join-Path $script:tmp "none.json") -maxHours 8 | Should -BeTrue
    }

    It "skips when the last run is younger than maxHours" {
        $p = Join-Path $script:tmp "recent.json"
        @{ LastRun = (Get-Date).AddHours(-1).ToString("o") } | ConvertTo-Json | Set-Content -Path $p
        Compare-LastRun -LastrunTime $p -maxHours 8 | Should -BeFalse
    }

    It "runs when the last run is older than maxHours" {
        $p = Join-Path $script:tmp "old.json"
        @{ LastRun = (Get-Date).AddHours(-9).ToString("o") } | ConvertTo-Json | Set-Content -Path $p
        Compare-LastRun -LastrunTime $p -maxHours 8 | Should -BeTrue
    }

    It "runs on a broken timestamp file" {
        $p = Join-Path $script:tmp "malformed.json"
        "{ nope" | Set-Content -Path $p
        Compare-LastRun -LastrunTime $p -maxHours 8 | Should -BeTrue
    }

    It "Update-LastRunTime creates the folder and returns nothing to the pipeline" {
        $p = Join-Path $script:tmp "sub/dir/stamp.json"
        $out = Update-LastRunTime -LastrunTime $p
        $out | Should -BeNullOrEmpty
        Test-Path $p | Should -BeTrue
    }
}

Describe "bootstrap.ps1" {
    BeforeAll {
        $bootstrap = Join-Path (Split-Path -Parent $PSScriptRoot) "src/RelaxedIT.Update/bootstrap.ps1"
    }

    It "parses without errors" {
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($bootstrap, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
    }

    It "is pure ASCII (Windows PowerShell 5.1 reads files without BOM as ANSI)" {
        $bytes = [System.IO.File]::ReadAllBytes($bootstrap)
        @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }

    It "declares a BootstrapVersion" {
        Get-RelaxedITBootstrapVersion -Path $bootstrap | Should -BeGreaterThan 0
    }

    It "Install-RelaxedITBootstrap installs and does not downgrade a newer local copy" {
        $dst = Join-Path $script:tmp "boot/bootstrap.ps1"
        Install-RelaxedITBootstrap -Destination $dst | Should -BeTrue
        Test-Path $dst | Should -BeTrue

        "# BootstrapVersion: 999`n# local newer copy" | Set-Content -Path $dst
        Install-RelaxedITBootstrap -Destination $dst | Should -BeTrue
        Get-RelaxedITBootstrapVersion -Path $dst | Should -Be 999

        Install-RelaxedITBootstrap -Destination $dst -Force | Should -BeTrue
        Get-RelaxedITBootstrapVersion -Path $dst | Should -Be (Get-RelaxedITBootstrapVersion -Path $bootstrap)
    }
}

Describe "watchdog.ps1 (second leg, Windows PowerShell 5.1 only)" {
    BeforeAll {
        $watchdog = Join-Path (Split-Path -Parent $PSScriptRoot) "src/RelaxedIT.Update/watchdog.ps1"
        $wdRoot = Join-Path $script:tmp "wd"
        . $watchdog -LoadOnly -Root $wdRoot
    }

    It "parses, is pure ASCII and declares a WatchdogVersion" {
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($watchdog, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        @([System.IO.File]::ReadAllBytes($watchdog) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
        Get-RelaxedITScriptVersion -Path $watchdog -Tag "WatchdogVersion" | Should -BeGreaterThan 0
    }

    It "loads no RelaxedIT module and needs no pwsh" {
        $text = Get-Content -Path $watchdog -Raw
        $text | Should -Not -Match "Import-Module"
        $text | Should -Not -Match "Write-RelaxedIT -"
        $text | Should -Not -Match "pwsh\.exe -"
    }

    It "healthy chain -> no reasons" {
        @(Get-WatchdogVerdict -TaskState "Ready" -BootstrapVersion 5 -ModuleBootstrapVersion 5 -RunAgeHours 2 -WatchAgeHours 500).Count | Should -Be 0
    }

    It "fresh install without run.json gets StaleHours grace" {
        @(Get-WatchdogVerdict -TaskState "Ready" -BootstrapVersion 5 -ModuleBootstrapVersion 5 -RunAgeHours $null -WatchAgeHours 3).Count | Should -Be 0
        Get-WatchdogVerdict -TaskState "Ready" -BootstrapVersion 5 -ModuleBootstrapVersion 5 -RunAgeHours $null -WatchAgeHours 80 | Should -Be @("noRun")
    }

    It "the old Dell case: bootstrap v4, module ships v5, module task never ran" {
        Get-WatchdogVerdict -TaskState "Ready" -BootstrapVersion 4 -ModuleBootstrapVersion 5 -RunAgeHours 200 | Should -Be @("oldBootstrap", "staleRun")
    }

    It "missing / disabled task and broken bootstrap are reasons" {
        Get-WatchdogVerdict -TaskState "Missing" -BootstrapVersion 0 -RunAgeHours 1 | Should -Be @("noTask", "noBootstrap")
        Get-WatchdogVerdict -TaskState "Disabled" -BootstrapVersion 5 -BootstrapParses $false -RunAgeHours 1 | Should -Be @("taskDisabled", "badBootstrap")
    }

    It "Get-HoursSince reads ISO text and [datetime], garbage is null" {
        $now = Get-Date
        Get-HoursSince -Value $now.AddHours(-5).ToString("o") -Now $now | Should -Be 5
        Get-HoursSince -Value $now.AddHours(-5) -Now $now | Should -Be 5
        Get-HoursSince -Value "garbage" -Now $now | Should -BeNullOrEmpty
    }

    It "respects telemetry opt-out from relaxedit.json and RELAXEDIT_TELEMETRY" {
        New-Item -ItemType Directory -Path $wdRoot -Force | Out-Null
        '{"ring":0,"telemetry":false}' | Set-Content -Path (Join-Path $wdRoot "relaxedit.json")
        $cfg = Get-ClientConfig
        $cfg.ring | Should -Be 0
        $cfg.telemetry | Should -BeFalse
        Remove-Item -Path (Join-Path $wdRoot "relaxedit.json")
        (Get-ClientConfig).telemetry | Should -BeFalse # RELAXEDIT_TELEMETRY=0 from BeforeAll of this file
    }

    It "Install-RelaxedITWatchdog installs and does not downgrade a newer local copy" {
        $dst = Join-Path $script:tmp "wdinst/watchdog.ps1"
        Install-RelaxedITWatchdog -Destination $dst | Should -BeTrue
        Get-RelaxedITScriptVersion -Path $dst -Tag "WatchdogVersion" | Should -Be (Get-RelaxedITScriptVersion -Path $watchdog -Tag "WatchdogVersion")
        "# WatchdogVersion: 999`n# local newer copy" | Set-Content -Path $dst
        Install-RelaxedITWatchdog -Destination $dst | Should -BeTrue
        Get-RelaxedITScriptVersion -Path $dst -Tag "WatchdogVersion" | Should -Be 999
    }

    It "watchdog task command restores a missing watchdog.ps1 and logs into the watchdog log" {
        $cmd = Get-RelaxedITTaskCommand -Script "watchdog.ps1"
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($cmd, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        $cmd | Should -Match "RelaxedIT\\watchdog\.ps1"
        $cmd | Should -Match "'watchdog_'"
        $cmd | Should -Not -Match "bootstrap"
    }
}

Describe "install.ps1" {
    It "parses without errors and is pure ASCII" {
        $installer = Join-Path (Split-Path -Parent $PSScriptRoot) "install.ps1"
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($installer, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        @([System.IO.File]::ReadAllBytes($installer) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }

    It "never calls exit when started via iex (would close the user's console)" {
        $installer = Get-Content -Raw -Path (Join-Path (Split-Path -Parent $PSScriptRoot) "install.ps1")
        $installer | Should -Match 'if \(\$PSCommandPath\)\s*\{\s*exit \$exitCode'
    }
}

Describe "Remove-RelaxedITOldModuleVersion (both module roots, file system)" {
    BeforeEach {
        $script:winps = Join-Path $script:tmp ("winps-" + [guid]::NewGuid())
        $script:core = Join-Path $script:tmp ("core-" + [guid]::NewGuid())
        # layout seen on a real client: old 0.0.x leftovers from Windows PowerShell, newer ones from pwsh
        foreach ($v in "0.0.5", "0.0.6", "0.0.12", "0.0.17", "0.0.26") { New-Item -ItemType Directory -Path (Join-Path $winps "RelaxedIT.Fake/$v") -Force | Out-Null }
        foreach ($v in "0.1.0", "0.1.1") { New-Item -ItemType Directory -Path (Join-Path $core "RelaxedIT.Fake/$v") -Force | Out-Null }
        New-Item -ItemType Directory -Path (Join-Path $winps "RelaxedIT.Fake/notaversion") -Force | Out-Null
    }

    It "lists versions from both roots, newest first, numeric sort" {
        $v = @(Get-RelaxedITInstalledModuleVersion -Name "RelaxedIT.Fake" -Root $winps, $core)
        $v.Count | Should -Be 7
        $v[0].Version | Should -Be ([version]"0.1.1")
        $v[-1].Version | Should -Be ([version]"0.0.5")
    }

    It "keeps the newest 2 across roots and removes the rest" {
        $removed = Remove-RelaxedITOldModuleVersion -Name "RelaxedIT.Fake" -Keep 2 -Root $winps, $core
        $removed | Should -Be 5
        $left = @(Get-RelaxedITInstalledModuleVersion -Name "RelaxedIT.Fake" -Root $winps, $core | ForEach-Object { $_.Version.ToString() })
        $left | Should -Be @("0.1.1", "0.1.0")
        Test-Path (Join-Path $winps "RelaxedIT.Fake/notaversion") | Should -BeTrue
    }

    It "keeps a version present in both roots in both places" {
        New-Item -ItemType Directory -Path (Join-Path $winps "RelaxedIT.Fake/0.1.1") -Force | Out-Null
        $null = Remove-RelaxedITOldModuleVersion -Name "RelaxedIT.Fake" -Keep 2 -Root $winps, $core
        Test-Path (Join-Path $winps "RelaxedIT.Fake/0.1.1") | Should -BeTrue
        Test-Path (Join-Path $core "RelaxedIT.Fake/0.1.0") | Should -BeTrue
        Test-Path (Join-Path $winps "RelaxedIT.Fake/0.0.26") | Should -BeFalse
    }

    It "does nothing when the module is missing" {
        Remove-RelaxedITOldModuleVersion -Name "RelaxedIT.Missing" -Root $winps, $core | Should -Be 0
    }
}

Describe "Get-RelaxedITModuleManifest (Windows PowerShell 5.1 does not see pwsh's module folder)" {
    It "returns the newest psd1 across both roots" {
        $winps = Join-Path $script:tmp ("winps-" + [guid]::NewGuid())
        $core = Join-Path $script:tmp ("core-" + [guid]::NewGuid())
        foreach ($p in @("$winps/RelaxedIT.Fake/0.0.26", "$core/RelaxedIT.Fake/0.1.2", "$core/RelaxedIT.Fake/0.1.3"))
        {
            New-Item -ItemType Directory -Path $p -Force | Out-Null
        }
        # 0.1.3 is a half installed folder without manifest -> skipped
        Set-Content -Path "$winps/RelaxedIT.Fake/0.0.26/RelaxedIT.Fake.psd1" -Value "@{}"
        Set-Content -Path "$core/RelaxedIT.Fake/0.1.2/RelaxedIT.Fake.psd1" -Value "@{}"
        $psd1 = Get-RelaxedITModuleManifest -Name "RelaxedIT.Fake" -Root $winps, $core
        $psd1 | Should -BeLike "*0.1.2*RelaxedIT.Fake.psd1"
        Get-RelaxedITModuleManifest -Name "RelaxedIT.Missing" -Root $winps, $core | Should -BeNullOrEmpty
    }
}

Describe "Get-RelaxedITTaskExitCode (Last Run Result in the Task Scheduler)" {
    It "0 when everything is fine" { Get-RelaxedITTaskExitCode -PatchExitCode 0 | Should -Be 0 }
    It "1 when apps failed or a step broke" {
        Get-RelaxedITTaskExitCode -PatchExitCode 0 -FailedApps 2 | Should -Be 1
        Get-RelaxedITTaskExitCode -StepErrors 1 | Should -Be 1
    }
    It "2 when the patching itself failed or timed out" {
        Get-RelaxedITTaskExitCode -PatchExitCode 1 | Should -Be 2
        Get-RelaxedITTaskExitCode -PatchExitCode -1 | Should -Be 2
    }
}

Describe "Get-RelaxedIT3rdPartyLastRun" {
    It "reads lastRun from state.json and survives a broken file" {
        $p = Join-Path $script:tmp "state.json"
        @{ lastRun = @{ outdated = 3; ok = 1; busy = 1; failed = 1; engines = "2/2" } } | ConvertTo-Json -Depth 4 | Set-Content -Path $p
        (Get-RelaxedIT3rdPartyLastRun -Path $p).failed | Should -Be 1
        "{ broken" | Set-Content -Path $p
        Get-RelaxedIT3rdPartyLastRun -Path $p | Should -BeNullOrEmpty
    }
}

Describe "bad module versions (no install + rollback loop)" {
    It "remembers versions per module and skips them" {
        $p = Join-Path $script:tmp ("bad-" + [guid]::NewGuid() + ".json")
        Get-RelaxedITBadModuleVersion -Name "RelaxedIT" -Path $p | Should -BeNullOrEmpty
        Add-RelaxedITBadModuleVersion -Name "RelaxedIT" -Version "0.1.5" -Path $p
        Add-RelaxedITBadModuleVersion -Name "RelaxedIT" -Version "0.1.5" -Path $p
        Add-RelaxedITBadModuleVersion -Name "RelaxedIT.Update" -Version "0.1.6" -Path $p
        @(Get-RelaxedITBadModuleVersion -Name "RelaxedIT" -Path $p) | Should -Be @("0.1.5")
        @(Get-RelaxedITBadModuleVersion -Name "RelaxedIT.Update" -Path $p) | Should -Be @("0.1.6")
    }
}

Describe "SYSTEM task command (bootstrap with self heal)" {
    It "parses, is ASCII and restores a missing bootstrap.ps1 from the module" {
        $cmd = Get-RelaxedITTaskCommand
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($cmd, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        $cmd | Should -Match "bootstrap\.ps1"
        $cmd | Should -Match "Copy-Item"
        @([Text.Encoding]::UTF8.GetBytes($cmd) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
}


Describe "self first update (update RelaxedIT.Update first, then the new version updates the rest)" {
    BeforeEach {
        $global:RelaxedITUpdateCalls = New-Object System.Collections.ArrayList
        Mock -ModuleName RelaxedIT.Update Update-RelaxedITModuleAndRemoveOld { $null = $global:RelaxedITUpdateCalls.Add(($ModuleNames -join ",")); $true }
        $env:RELAXEDIT_UPDATE_HANDOVER = $null
    }
    AfterAll {
        $env:RELAXEDIT_UPDATE_HANDOVER = $null
    }

    It "module list starts with core + RelaxedIT.Update and contains RelaxedIT.Search + ConsoleMenu" {
        $list = & (Get-Module RelaxedIT.Update) { $script:RelaxedITModules }
        $list[0] | Should -Be "RelaxedIT"
        $list[1] | Should -Be "RelaxedIT.Update"
        $list | Should -Contain "RelaxedIT.Search"
        $list | Should -Contain "RelaxedIT.ConsoleMenu"
        $list | Should -Contain "RelaxedIT.3rdParty"
    }

    It "newer RelaxedIT.Update installed -> the rest is handed over, not updated with the old code" {
        Mock -ModuleName RelaxedIT.Update Get-RelaxedITInstalledModuleVersion { [pscustomobject]@{ Name = "RelaxedIT.Update"; Version = [version]"99.0.0"; Path = "C:\x\99.0.0" } }
        Mock -ModuleName RelaxedIT.Update Invoke-RelaxedITUpdateHandover { $true }
        Invoke-RelaxedITSelfFirstUpdate | Should -BeTrue
        @($global:RelaxedITUpdateCalls) | Should -Be @("RelaxedIT,RelaxedIT.Update")
        Should -Invoke -ModuleName RelaxedIT.Update Invoke-RelaxedITUpdateHandover -Times 1 -Exactly
    }

    It "handover fails -> the rest is updated with the running version (fail-safe)" {
        Mock -ModuleName RelaxedIT.Update Get-RelaxedITInstalledModuleVersion { [pscustomobject]@{ Name = "RelaxedIT.Update"; Version = [version]"99.0.0"; Path = "C:\x\99.0.0" } }
        Mock -ModuleName RelaxedIT.Update Invoke-RelaxedITUpdateHandover { $false }
        Invoke-RelaxedITSelfFirstUpdate | Should -BeTrue
        $global:RelaxedITUpdateCalls.Count | Should -Be 2
        $global:RelaxedITUpdateCalls[1] | Should -Match "RelaxedIT.Search"
        $global:RelaxedITUpdateCalls[1] | Should -Not -Match "RelaxedIT.Update"
    }

    It "no newer version, or already inside a handover -> no second handover" {
        Mock -ModuleName RelaxedIT.Update Invoke-RelaxedITUpdateHandover { $true }
        Mock -ModuleName RelaxedIT.Update Get-RelaxedITInstalledModuleVersion { [pscustomobject]@{ Name = "RelaxedIT.Update"; Version = [version]"0.0.1"; Path = "C:\x\0.0.1" } }
        $null = Invoke-RelaxedITSelfFirstUpdate
        Mock -ModuleName RelaxedIT.Update Get-RelaxedITInstalledModuleVersion { [pscustomobject]@{ Name = "RelaxedIT.Update"; Version = [version]"99.0.0"; Path = "C:\x\99.0.0" } }
        $env:RELAXEDIT_UPDATE_HANDOVER = "1"
        $null = Invoke-RelaxedITSelfFirstUpdate
        Should -Invoke -ModuleName RelaxedIT.Update Invoke-RelaxedITUpdateHandover -Times 0 -Exactly
        $global:RelaxedITUpdateCalls.Count | Should -Be 4
    }

    It "a failed core/self update is reported even when the rest is fine" {
        Mock -ModuleName RelaxedIT.Update Update-RelaxedITModuleAndRemoveOld { ($ModuleNames -notcontains "RelaxedIT.Update") }
        Mock -ModuleName RelaxedIT.Update Get-RelaxedITInstalledModuleVersion { $null }
        Invoke-RelaxedITSelfFirstUpdate | Should -BeFalse
    }
}

Describe "without pwsh 7 (Windows PowerShell 5.1 fallback)" {
    It "Test-RelaxedITManifestDesktop: pwsh-only manifests are not testable in 5.1" {
        $repo = Split-Path -Parent $PSScriptRoot
        Test-RelaxedITManifestDesktop -Path (Join-Path $repo "src/RelaxedIT.AzLog/RelaxedIT.AzLog.psd1") | Should -BeFalse
        Test-RelaxedITManifestDesktop -Path (Join-Path $repo "src/RelaxedIT.EnergySaver/RelaxedIT.EnergySaver.psd1") | Should -BeFalse
        Test-RelaxedITManifestDesktop -Path (Join-Path $repo "src/RelaxedIT.3rdParty/RelaxedIT.3rdParty.psd1") | Should -BeTrue
        Test-RelaxedITManifestDesktop -Path (Join-Path $repo "src/RelaxedIT.Update/RelaxedIT.Update.psd1") | Should -BeTrue
        Test-RelaxedITManifestDesktop -Path (Join-Path $repo "src/RelaxedIT.Search/RelaxedIT.Search.psd1") | Should -BeTrue
        Test-RelaxedITManifestDesktop -Path (Join-Path $repo "src/RelaxedIT.ConsoleMenu/RelaxedIT.ConsoleMenu.psd1") | Should -BeTrue
        Test-RelaxedITManifestDesktop -Path (Join-Path $script:tmp "missing.psd1") | Should -BeFalse
    }

    It "import test returns null (not false) when it cannot test: never marks a good version as bad" {
        Mock -ModuleName RelaxedIT.Update Get-RelaxedITPwshPath { $null }
        Mock -ModuleName RelaxedIT.Update Get-RelaxedITWindowsPowerShellPath { $null }
        Test-RelaxedITModuleImport -Name "RelaxedIT.AzLog" -Version "0.1.10" | Should -BeNullOrEmpty
    }

    It "Install-RelaxedITPwsh does nothing when pwsh is there" {
        Mock -ModuleName RelaxedIT.Update Get-RelaxedITPwshPath { "C:\Program Files\PowerShell\7\pwsh.exe" }
        Mock -ModuleName RelaxedIT.Update Get-RelaxedITChocoPath { throw "must not be called" }
        Install-RelaxedITPwsh | Should -Be "C:\Program Files\PowerShell\7\pwsh.exe"
    }

    It "finds winget without PATH (SYSTEM): newest DesktopAppInstaller folder that has winget.exe" {
        $file = Join-Path (Split-Path -Parent $PSScriptRoot) "src/RelaxedIT.Update/bootstrap.ps1"
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$null)
        $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq "Get-WingetPath" }, $true)
        . ([scriptblock]::Create($fn.Extent.Text))
        Mock Get-Command { $null } -ParameterFilter { $Name -eq "winget.exe" }
        Mock -ModuleName RelaxedIT.Update Get-Command { $null } -ParameterFilter { $Name -eq "winget.exe" }

        $old = $env:ProgramFiles
        try
        {
            $env:ProgramFiles = Join-Path $script:tmp "pf-winget"
            Get-WingetPath | Should -BeNullOrEmpty
            Get-RelaxedITWingetExePath | Should -BeNullOrEmpty

            $apps = Join-Path $env:ProgramFiles "WindowsApps"
            # 1.9 < 1.22 as version (not as text), 1.99 has no winget.exe (resource package)
            foreach ($v in @("1.9.0.0_x64", "1.22.0.0_x64", "1.99.0.0_neutral"))
            {
                $dir = Join-Path $apps "Microsoft.DesktopAppInstaller_$($v)__8wekyb3d8bbwe"
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
                if ($v -notlike "*neutral") { New-Item -ItemType File -Path (Join-Path $dir "winget.exe") | Out-Null }
            }
            $want = Join-Path $apps "Microsoft.DesktopAppInstaller_1.22.0.0_x64__8wekyb3d8bbwe" | Join-Path -ChildPath "winget.exe"
            Get-WingetPath | Should -Be $want
            Get-RelaxedITWingetExePath | Should -Be $want
        }
        finally { $env:ProgramFiles = $old }
    }

    It "bootstrap v5+ falls back to Windows PowerShell 5.1 instead of stopping without pwsh" {
        $repo = Split-Path -Parent $PSScriptRoot
        $b = Get-Content -Path (Join-Path $repo "src/RelaxedIT.Update/bootstrap.ps1") -Raw
        Get-RelaxedITBootstrapVersion -Path (Join-Path $repo "src/RelaxedIT.Update/bootstrap.ps1") | Should -BeGreaterOrEqual 5
        $b | Should -Match "Invoke-RelaxedITFallback"
        $b | Should -Match "PowerShell\\Modules"
        Get-Command Invoke-RelaxedITFallback -Module RelaxedIT.Update | Should -Not -BeNullOrEmpty
    }
}

Describe "task steps as data (Get-RelaxedITTaskStep)" {
    It "self update comes first and self heal + patching cannot be switched off" {
        $steps = @(Get-RelaxedITTaskStep)
        $steps[0].Name | Should -Be "self update"
        @($steps | Where-Object { $_.Required }).Name | Should -Be @("self update", "self heal", "3rd party patching")
        @($steps | Where-Object { $_.When -notin @("always", "notDue", "due", "afterPatch") }) | Should -BeNullOrEmpty
        @($steps | Where-Object { $_.When -eq "due" }).Count | Should -Be 1
        @($steps.Name | Sort-Object -Unique).Count | Should -Be $steps.Count
    }

    It "every step has its own key and code, valid as telemetry counter, listed in the docs" {
        $steps = @(Get-RelaxedITTaskStep)
        $doc = Get-Content -Path (Join-Path $repo "docs/step-error-codes.md") -Raw -Encoding UTF8
        @($steps.Key | Sort-Object -Unique).Count | Should -Be $steps.Count
        @($steps.Code | Sort-Object -Unique).Count | Should -Be $steps.Count
        foreach ($s in $steps)
        {
            "err$($s.Key)" | Should -MatchExactly '^[a-z][A-Za-z0-9]{0,31}$'
            $s.Code % 100 | Should -Be 0
            $doc | Should -Match "err$($s.Key)"
            $doc | Should -Match "\b$($s.Code + 99)\b"
        }
    }
}

Describe "honest steps: a problem is an error with a code, not ok" {
    BeforeAll {
        function Get-StepCode([string]$Key)
        {
            InModuleScope RelaxedIT.Update -Parameters @{ k = $Key } {
                param($k)
                $script:RelaxedITStepCodes = @{}
                $step = Get-RelaxedITTaskStep | Where-Object { $_.Key -eq $k }
                $ctx = [pscustomobject]@{ Config = Get-RelaxedITClientConfig; Root = $TestDrive; PatchTimeoutMinutes = 1; DriverTimeoutMinutes = 1 }
                $null = Invoke-RelaxedITStep -Name $step.Name -Script $step.Script -ArgumentList @(, $ctx) -Key $step.Key -Code $step.Code
                $script:RelaxedITStepCodes[$k]
            }
        }
    }

    It "self update: failed says why, ok is 0" {
        Mock -ModuleName RelaxedIT.Update Test-RelaxedITAdmin { $true }
        Mock -ModuleName RelaxedIT.Update Compare-LastRun { $true }
        Mock -ModuleName RelaxedIT.Update Update-LastRunTime { }
        Mock -ModuleName RelaxedIT.Update Set-RelaxedITSelfUpdateResult { }
        Mock -ModuleName RelaxedIT.Update Find-Module { throw "offline" }
        Mock -ModuleName RelaxedIT.Update Get-RelaxedITInstalledModuleVersion { }
        Get-StepCode "SelfUpdate" | Should -Be 110
        Mock -ModuleName RelaxedIT.Update Test-RelaxedITAdmin { $false }
        Get-StepCode "SelfUpdate" | Should -Be 140
        Mock -ModuleName RelaxedIT.Update RelaxedIT.Update.All { $true }
        Get-StepCode "SelfUpdate" | Should -Be 0
    }

    It "self heal: repairs the rest too, reports the first problem" {
        Mock -ModuleName RelaxedIT.Update Set-RelaxedITRootAcl { $true }
        Mock -ModuleName RelaxedIT.Update Install-RelaxedITBootstrap { $true }
        Mock -ModuleName RelaxedIT.Update Test-RelaxedITTask { $false }
        Mock -ModuleName RelaxedIT.Update Register-RelaxedITTask { $false }
        Mock -ModuleName RelaxedIT.Update Install-RelaxedITWatchdog { $false }
        Mock -ModuleName RelaxedIT.Update Test-RelaxedITWatchdogTask { $true }
        Mock -ModuleName RelaxedIT.Update Import-RelaxedITModuleNewest { }
        Mock -ModuleName RelaxedIT.Update Get-Command { } -ParameterFilter { $Name -eq "Repair-RelaxedIT3rdParty" }
        Get-StepCode "SelfHeal" | Should -Be 230
        Should -Invoke -ModuleName RelaxedIT.Update Install-RelaxedITWatchdog -Times 1 -Exactly
        { Repair-RelaxedITInstallation } | Should -Throw "*update task*watchdog.ps1*"
    }

    It "resources: missing stays an error every hour, but is only installed once a day" {
        Mock -ModuleName RelaxedIT.Update Get-RelaxedITChocoPath { "choco" }
        Mock -ModuleName RelaxedIT.Update Get-RelaxedITPwshPath { "pwsh" }
        Mock -ModuleName RelaxedIT.Update Get-Module { } -ParameterFilter { $ListAvailable }
        Mock -ModuleName RelaxedIT.Update RelaxedIT.Resources.Install { }
        Get-StepCode "Resources" | Should -Be 330
        Get-StepCode "Resources" | Should -Be 330
        Should -Invoke -ModuleName RelaxedIT.Update RelaxedIT.Resources.Install -Times 1 -Exactly
        Mock -ModuleName RelaxedIT.Update Get-Module { "da" } -ParameterFilter { $ListAvailable }
        Get-StepCode "Resources" | Should -Be 0
    }

    It "child processes: timeout and crash have different codes" {
        Mock -ModuleName RelaxedIT.Update Invoke-RelaxedITChildProcess { -1 }
        Get-StepCode "DriverUpdates" | Should -Be 810
        Get-StepCode "Patching" | Should -Be 710
        Mock -ModuleName RelaxedIT.Update Invoke-RelaxedITChildProcess { 1 }
        Get-StepCode "DriverUpdates" | Should -Be 820
        Mock -ModuleName RelaxedIT.Update Invoke-RelaxedITChildProcess { throw "pwsh 7 not found" }
        Get-StepCode "DriverUpdates" | Should -Be 899
        Mock -ModuleName RelaxedIT.Update Invoke-RelaxedITChildProcess { 0 }
        Get-StepCode "DriverUpdates" | Should -Be 0
    }

    It "patching: the exit code still reaches the task although the step is an error" {
        Mock -ModuleName RelaxedIT.Update Invoke-RelaxedITChildProcess { -1 }
        $out = InModuleScope RelaxedIT.Update {
            Invoke-RelaxedITTaskPhase -Steps (Get-RelaxedITTaskStep) -When "due" -Context ([pscustomobject]@{ PatchTimeoutMinutes = 1 })
        }
        $out | Should -Be -1
    }
}

Describe "RelaxedIT.Update.Task orchestrator (mocked steps, run.json, reporters)" {
    BeforeAll {
        # stub, RelaxedIT.AzLog is not loaded in the tests; the mock below records the calls
        function global:RelaxedIT.AzLog.Run.Ping { param($action, $Details) }
        $script:oldRoot = InModuleScope RelaxedIT.Update { $script:RelaxedITRoot }
    }
    AfterAll {
        InModuleScope RelaxedIT.Update -Parameters @{ r = $script:oldRoot } { param($r) $script:RelaxedITRoot = $r }
        Remove-Item -Path function:global:RelaxedIT.AzLog.Run.Ping -ErrorAction SilentlyContinue
    }
    BeforeEach {
        $script:root = Join-Path $script:tmp ("task-" + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $script:root -Force | Out-Null
        InModuleScope RelaxedIT.Update -Parameters @{ r = $script:root } { param($r) $script:RelaxedITRoot = $r }
        $global:RelaxedITTestOrder = New-Object System.Collections.ArrayList
        Mock -ModuleName RelaxedIT.Update Get-RelaxedITTaskStep {
            @(
                [pscustomobject]@{ Name = "a"; When = "always"; Required = $true; Script = { param($ctx) $null = $global:RelaxedITTestOrder.Add("a:$($ctx.PatchTimeoutMinutes)") } }
                [pscustomobject]@{ Name = "boom"; Key = "Boom"; Code = 100; When = "always"; Required = $false; Script = { param($ctx) throw "kaputt" } }
                [pscustomobject]@{ Name = "b"; When = "always"; Required = $false; Script = { param($ctx) $null = $global:RelaxedITTestOrder.Add("b") } }
                [pscustomobject]@{ Name = "nd"; When = "notDue"; Required = $false; Script = { param($ctx) $null = $global:RelaxedITTestOrder.Add("nd") } }
                [pscustomobject]@{ Name = "patch"; When = "due"; Required = $true; Script = { param($ctx) $null = $global:RelaxedITTestOrder.Add("patch"); 0 } }
                [pscustomobject]@{ Name = "drv"; When = "afterPatch"; Required = $false; Script = { param($ctx) $null = $global:RelaxedITTestOrder.Add("drv") } }
            )
        }
        Mock -ModuleName RelaxedIT.Update Get-RelaxedIT3rdPartyLastRun {
            [pscustomobject]@{ outdated = 3; ok = 2; busy = 0; failed = 1; engines = "2/2"; time = "t" }
        }
        Mock -ModuleName RelaxedIT.Update RelaxedIT.AzLog.Run.Ping { }
    }

    It "due run: steps in order, a broken step does not stop the next, run.json + lastpatchrun.json, Start then DoneWithErrors" {
        $code = RelaxedIT.Update.Task -LastrunTime (Join-Path $script:root "lr.json") -PatchTimeoutMinutes 7
        $code | Should -Be 1
        ($global:RelaxedITTestOrder -join ",") | Should -Be "a:7,b,patch,drv"
        $run = Get-RelaxedITRun -Root $script:root
        $run.schemaVersion | Should -Be 1
        $run.due | Should -BeTrue
        $run.action | Should -Be "DoneWithErrors"
        $run.exitCode | Should -Be 1
        $run.end | Should -Not -BeNullOrEmpty
        $run.patch.failed | Should -Be 1
        ($run.steps | Where-Object name -eq "boom").status | Should -Be "error"
        ($run.steps | Where-Object name -eq "boom").error | Should -Be "kaputt"
        ($run.steps | Where-Object name -eq "boom").code | Should -Be 199
        (Get-RelaxedITRun -Root $script:root -LastPatch).action | Should -Be "DoneWithErrors"
        Should -Invoke -ModuleName RelaxedIT.Update RelaxedIT.AzLog.Run.Ping -Times 1 -Exactly -ParameterFilter { $action -eq "Start" -and -not $Details }
        Should -Invoke -ModuleName RelaxedIT.Update RelaxedIT.AzLog.Run.Ping -Times 1 -Exactly -ParameterFilter {
            $action -eq "DoneWithErrors" -and $Details.patchFailed -eq 1 -and $Details.patchExitCode -eq 0 -and $Details.patchEngines -eq "2/2"
        }
    }

    It "not due: only notDue steps, light Skip ping, lastpatchrun.json stays" {
        $lr = Join-Path $script:root "lr.json"
        Update-LastRunTime -LastrunTime $lr
        '{ "due": true, "action": "Done" }' | Set-Content -Path (Join-Path $script:root "lastpatchrun.json")
        $null = RelaxedIT.Update.Task -LastrunTime $lr
        ($global:RelaxedITTestOrder -join ",") | Should -Be "a:120,b,nd"
        (Get-RelaxedITRun -Root $script:root).action | Should -Be "Skip"
        (Get-RelaxedITRun -Root $script:root).due | Should -BeFalse
        (Get-RelaxedITRun -Root $script:root -LastPatch).action | Should -Be "Done"
        Should -Invoke -ModuleName RelaxedIT.Update RelaxedIT.AzLog.Run.Ping -Times 1 -Exactly -ParameterFilter { $action -eq "Skip" -and -not $Details }
    }

    It "disabledSteps skips optional steps only, unknown reporters are ignored" {
        '{ "disabledSteps": ["b", "a", "drv"], "reporters": ["azlog", "nope"] }' | Set-Content -Path (Join-Path $script:root "relaxedit.json")
        $null = RelaxedIT.Update.Task -LastrunTime (Join-Path $script:root "lr.json")
        ($global:RelaxedITTestOrder -join ",") | Should -Be "a:120,patch"
        $run = Get-RelaxedITRun -Root $script:root
        ($run.steps | Where-Object name -eq "b").status | Should -Be "disabled"
        ($run.steps | Where-Object name -eq "drv").status | Should -Be "disabled"
        Should -Invoke -ModuleName RelaxedIT.Update RelaxedIT.AzLog.Run.Ping -Times 2 -Exactly
    }

    It "patching that returns no exit code counts as failed: Error ping, no timestamp, exit 2" {
        Mock -ModuleName RelaxedIT.Update Get-RelaxedITTaskStep {
            @([pscustomobject]@{ Name = "patch"; When = "due"; Required = $true; Script = { param($ctx) throw "child crashed" } })
        }
        Mock -ModuleName RelaxedIT.Update Get-RelaxedIT3rdPartyLastRun { $null }
        $lr = Join-Path $script:root "lr.json"
        RelaxedIT.Update.Task -LastrunTime $lr | Should -Be 2
        Test-Path -Path $lr | Should -BeFalse
        (Get-RelaxedITRun -Root $script:root).action | Should -Be "Error"
        Should -Invoke -ModuleName RelaxedIT.Update RelaxedIT.AzLog.Run.Ping -Times 1 -Exactly -ParameterFilter {
            $action -eq "Error" -and $Details.Count -eq 1 -and $Details.patchExitCode -eq -2
        }
    }

    It "a broken reporter is a step error, the task still finishes" {
        Mock -ModuleName RelaxedIT.Update RelaxedIT.AzLog.Run.Ping { throw "table offline" }
        Mock -ModuleName RelaxedIT.Update Get-RelaxedIT3rdPartyLastRun { [pscustomobject]@{ failed = 0 } }
        $code = RelaxedIT.Update.Task -LastrunTime (Join-Path $script:root "lr.json")
        $code | Should -Be 1
        ($global:RelaxedITTestOrder -join ",") | Should -Be "a:120,b,patch,drv"
        @((Get-RelaxedITRun -Root $script:root).steps | Where-Object { $_.name -like "report azlog*" -and $_.status -eq "error" -and $_.code -eq 999 }).Count | Should -Be 2
    }

    It "telemetry: the hourly run without patching sends the step errors, once a day, without texts" {
        $env:RELAXEDIT_TELEMETRY = "1"
        try
        {
            Mock -ModuleName RelaxedIT.Update Invoke-WebRequest { }
            Mock -ModuleName RelaxedIT.Update RelaxedIT.AzLog.Run.Ping { throw "table offline" }
            $lr = Join-Path $script:root "lr.json"
            Update-LastRunTime -LastrunTime $lr
            $null = RelaxedIT.Update.Task -LastrunTime $lr
            $null = RelaxedIT.Update.Task -LastrunTime $lr
            Should -Invoke -ModuleName RelaxedIT.Update Invoke-WebRequest -Times 1 -Exactly
            Should -Invoke -ModuleName RelaxedIT.Update Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
                $e = $Body | ConvertFrom-Json
                $e.app -eq "relaxedit-update" -and $e.action -eq "DoneWithErrors" -and $e.counters.errBoom -eq 199 -and
                $e.counters.errReportAzlog -eq 999 -and $Body -notmatch "kaputt|offline"
            }
        }
        finally { $env:RELAXEDIT_TELEMETRY = "0" }
    }
}

Describe "Remove-RelaxedITOldModuleVersions (every task run, all RelaxedIT* modules)" {
    It "cleans every RelaxedIT* module in both roots, keeps the newest 2" {
        $winps = Join-Path $script:tmp ("winps-" + [guid]::NewGuid())
        $core = Join-Path $script:tmp ("core-" + [guid]::NewGuid())
        # layout from a real client after v0.1.5: 0.1.1 left in both roots
        foreach ($p in @("$winps/RelaxedIT.FakeA/0.1.1", "$core/RelaxedIT.FakeA/0.1.1", "$core/RelaxedIT.FakeA/0.1.3", "$core/RelaxedIT.FakeA/0.1.5",
                "$core/RelaxedIT.FakeB/0.1.3", "$core/RelaxedIT.FakeB/0.1.5", "$core/Other.Module/1.0.0", "$core/Other.Module/0.9.0"))
        {
            New-Item -ItemType Directory -Path $p -Force | Out-Null
        }
        Remove-RelaxedITOldModuleVersions -Keep 2 -Root $winps, $core | Should -Be 2
        Test-Path "$winps/RelaxedIT.FakeA/0.1.1" | Should -BeFalse
        Test-Path "$core/RelaxedIT.FakeA/0.1.1" | Should -BeFalse
        Test-Path "$core/RelaxedIT.FakeA/0.1.3" | Should -BeTrue
        Test-Path "$core/RelaxedIT.FakeB/0.1.3" | Should -BeTrue
        Test-Path "$core/Other.Module/0.9.0" | Should -BeTrue
    }
}

Describe "CurrentUser scope (reported, removed only by the user himself)" {
    It "finds and removes only RelaxedIT* folders, -WhatIf removes nothing" {
        $docs = Join-Path $script:tmp ("docs-" + [guid]::NewGuid())
        foreach ($p in @("$docs/RelaxedIT/0.0.26", "$docs/RelaxedIT.Update/0.0.17", "$docs/Pester/5.6.1"))
        {
            New-Item -ItemType Directory -Path $p -Force | Out-Null
        }
        @(Get-RelaxedITCurrentUserModule -Root $docs).Count | Should -Be 2
        Remove-RelaxedITCurrentUserModule -Root $docs -WhatIf | Should -Be 0
        Test-Path "$docs/RelaxedIT" | Should -BeTrue
        Remove-RelaxedITCurrentUserModule -Root $docs -Confirm:$false | Should -Be 2
        Test-Path "$docs/RelaxedIT" | Should -BeFalse
        Test-Path "$docs/Pester" | Should -BeTrue
    }

    It "the task has a module cleanup step that runs every time" {
        $step = Get-RelaxedITTaskStep | Where-Object { $_.Name -eq "module cleanup" }
        $step.When | Should -Be "always"
    }
}


Describe "Step errors in the telemetry (state, once a day, all clear)" {
    BeforeEach {
        $script:sroot = Join-Path $script:tmp ("steps-" + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $script:sroot -Force | Out-Null
        $script:t0 = [datetime]"2026-12-23 08:00"
        $global:RelaxedITTestSent = New-Object System.Collections.ArrayList
        Mock -ModuleName RelaxedIT.Update Invoke-WebRequest { $null = $global:RelaxedITTestSent.Add(($Body | ConvertFrom-Json)) }
        function Send-Test([double]$Hours, [hashtable]$Codes)
        {
            $run = [pscustomobject]@{ version = "0.1.15"; ring = 1; action = "Skip" }
            Send-RelaxedITStepTelemetry -Run $run -Codes $Codes -Url "http://x.invalid/v1/event" -Root $script:sroot -Now $script:t0.AddHours($Hours)
        }
    }
    AfterAll { Remove-Variable -Name RelaxedITTestSent -Scope Global -ErrorAction SilentlyContinue }

    It "all fine: sends nothing" {
        Send-Test 0 @{ SelfUpdate = 0; Resources = 0 }
        $global:RelaxedITTestSent.Count | Should -Be 0
    }

    It "same error once in 24 h, a new cause or step right away" {
        0..23 | ForEach-Object { Send-Test $_ @{ SelfUpdate = 110 } }
        $global:RelaxedITTestSent.Count | Should -Be 1
        Send-Test 24 @{ SelfUpdate = 110 }
        $global:RelaxedITTestSent.Count | Should -Be 2
        Send-Test 25 @{ SelfUpdate = 120; Resources = 330 }
        $global:RelaxedITTestSent.Count | Should -Be 3
        $global:RelaxedITTestSent[2].counters.errSelfUpdate | Should -Be 120
        $global:RelaxedITTestSent[2].counters.errResources | Should -Be 330
    }

    It "fixed: one Done without counters, then silence" {
        Send-Test 0 @{ SelfUpdate = 110 }
        1..30 | ForEach-Object { Send-Test $_ @{ SelfUpdate = 0 } }
        $global:RelaxedITTestSent.Count | Should -Be 2
        $global:RelaxedITTestSent[1].action | Should -Be "Done"
        $global:RelaxedITTestSent[1].PSObject.Properties.Name | Should -Not -Contain "counters"
    }

    It "an error that comes and goes every hour: at most 2 events a day" {
        0..23 | ForEach-Object { Send-Test $_ @{ SelfUpdate = $(if ($_ % 2) { 0 } else { 110 }) } }
        $global:RelaxedITTestSent.Count | Should -Be 2
    }

    It "a step that did not run keeps its last result, for 7 days at most" {
        Send-Test 0 @{ DriverUpdates = 820; SelfUpdate = 0 }
        Send-Test 25 @{ SelfUpdate = 0 }
        $global:RelaxedITTestSent[1].counters.errDriverUpdates | Should -Be 820
        Send-Test 169 @{ SelfUpdate = 0 }
        $global:RelaxedITTestSent[2].action | Should -Be "Done"
    }

    It "not sent: next run tries again, never throws, also with a broken state file" {
        Mock -ModuleName RelaxedIT.Update Invoke-WebRequest { throw "offline" }
        { Send-Test 0 @{ SelfUpdate = 110 } } | Should -Not -Throw
        Mock -ModuleName RelaxedIT.Update Invoke-WebRequest { $null = $global:RelaxedITTestSent.Add(($Body | ConvertFrom-Json)) }
        Send-Test 1 @{ SelfUpdate = 110 }
        $global:RelaxedITTestSent.Count | Should -Be 1
        "{ kaputt" | Set-Content -Path (Join-Path $script:sroot "steperrors.json")
        { Send-Test 2 @{ SelfUpdate = 110 } } | Should -Not -Throw
        $global:RelaxedITTestSent.Count | Should -Be 2
    }
}

Describe "Telemetry (opt-in, fire and forget)" {
    BeforeEach {
        $script:troot = Join-Path $script:tmp ("tele-" + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $script:troot -Force | Out-Null
        $env:RELAXEDIT_TELEMETRY = $null
    }
    AfterEach { $env:RELAXEDIT_TELEMETRY = "0" }

    It "install id is a guid and stays the same" {
        $a = Get-RelaxedITInstallId -Root $script:troot
        $a | Should -Match '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        Get-RelaxedITInstallId -Root $script:troot | Should -Be $a
    }

    It "on by default, explicit off stays off, RELAXEDIT_TELEMETRY=0 always wins" {
        $cfg = Get-RelaxedITClientConfig -Path (Join-Path $script:troot "none.json")
        Test-RelaxedITTelemetryEnabled -Config $cfg | Should -BeTrue
        $path = Join-Path $script:troot "relaxedit.json"
        Set-RelaxedITClientConfig -Ring 0 -Path $path
        Test-RelaxedITTelemetryEnabled -Config (Get-RelaxedITClientConfig -Path $path) | Should -BeTrue
        Set-RelaxedITClientConfig -Telemetry off -Path $path
        Test-RelaxedITTelemetryEnabled -Config (Get-RelaxedITClientConfig -Path $path) | Should -BeFalse
        Set-RelaxedITClientConfig -Ring 1 -Path $path
        Test-RelaxedITTelemetryEnabled -Config (Get-RelaxedITClientConfig -Path $path) | Should -BeFalse
        Set-RelaxedITClientConfig -Telemetry on -Path $path
        $cfg = Get-RelaxedITClientConfig -Path $path
        Test-RelaxedITTelemetryEnabled -Config $cfg | Should -BeTrue
        $env:RELAXEDIT_TELEMETRY = "0"
        Test-RelaxedITTelemetryEnabled -Config $cfg | Should -BeFalse
    }

    It "payload: app + event + counters, no computer name" {
        $run = [pscustomobject]@{ version = "0.1.6"; ring = 1; action = "Done"; computer = "PC-SECRET"
            patch = [pscustomobject]@{ outdated = 2; ok = 2; busy = 0; failed = 0; engines = "2/2"; time = "t"; exitCode = 0 } }
        $p = Get-RelaxedITTelemetryPayload -Run $run -Root $script:troot
        $p.app | Should -Be "relaxedit-3rdparty"
        $p.event | Should -Be "run"
        $p.appVersion | Should -Be "0.1.6"
        $p.patch.ok | Should -Be 2
        ($p | ConvertTo-Json -Depth 3) | Should -Not -Match "PC-SECRET"
        $p.PSObject.Properties.Name | Should -Not -Contain "computer"
    }

    It "payload says why a run ended with Error: whole patch killed, crash, or single installers timed out" {
        $run = [pscustomobject]@{ version = "0.1.9"; ring = 0; action = "Error"; patch = [pscustomobject]@{ exitCode = -1 } }
        $c = (Get-RelaxedITTelemetryPayload -Run $run -Root $script:troot).counters
        $c.patchKilled | Should -Be 1
        $c.Contains("patchCrash") | Should -BeFalse
        $run.patch = [pscustomobject]@{ exitCode = 1 }
        (Get-RelaxedITTelemetryPayload -Run $run -Root $script:troot).counters.patchCrash | Should -Be 1
        $run.action = "DoneWithErrors"
        $run.patch = [pscustomobject]@{ exitCode = 0; ok = 3; failed = 1; timeout = 1 }
        $p = Get-RelaxedITTelemetryPayload -Run $run -Root $script:troot
        $p.counters.patchTimeouts | Should -Be 1
        $p.counters.Contains("patchKilled") | Should -BeFalse
        $p.patch.failed | Should -Be 1
    }

    It "sends only finished runs and never throws" {
        Mock -ModuleName RelaxedIT.Update Invoke-WebRequest { throw "offline" }
        $run = [pscustomobject]@{ version = "0.1.6"; ring = 1; action = "Skip" }
        { Send-RelaxedITRunReportTelemetry -Run $run -Url "http://x.invalid/v1/event" -Root $script:troot } | Should -Not -Throw
        Should -Invoke -ModuleName RelaxedIT.Update Invoke-WebRequest -Times 0 -Exactly
        $run.action = "Error"
        { Send-RelaxedITRunReportTelemetry -Run $run -Url "http://x.invalid/v1/event" -Root $script:troot } | Should -Not -Throw
        Should -Invoke -ModuleName RelaxedIT.Update Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { $TimeoutSec -eq 3 }
    }

    It "Test-RelaxedITTelemetry reports the status without throwing" {
        Mock -ModuleName RelaxedIT.Update Invoke-WebRequest { [pscustomobject]@{ StatusCode = 204; Content = "" } }
        $r = Test-RelaxedITTelemetry -Url "http://x.invalid/v1/event" -Root $script:troot
        $r.Ok | Should -BeTrue
        ($r.Sent | ConvertFrom-Json).app | Should -Be "relaxedit-test"
    }

    It "self update result goes out once as counter and is deleted after sending" {
        Set-RelaxedITSelfUpdateResult -Ok $false -Root $script:troot
        $run = [pscustomobject]@{ version = "0.1.6"; ring = 1; action = "Done" }
        (Get-RelaxedITTelemetryPayload -Run $run -Root $script:troot).counters.selfUpdateFailed | Should -Be 1
        Set-RelaxedITSelfUpdateResult -Ok $true -Root $script:troot
        $p = Get-RelaxedITTelemetryPayload -Run $run -Root $script:troot
        $p.counters.selfUpdateOk | Should -Be 1
        $p.counters.Contains("selfUpdateFailed") | Should -BeFalse
        Mock -ModuleName RelaxedIT.Update Invoke-WebRequest { [pscustomobject]@{ StatusCode = 204; Content = "" } }
        Send-RelaxedITRunReportTelemetry -Run $run -Url "http://x.invalid/v1/event" -Root $script:troot
        Join-Path $script:troot "selfupdate.json" | Should -Not -Exist
        (Get-RelaxedITTelemetryPayload -Run $run -Root $script:troot).PSObject.Properties.Name | Should -Not -Contain "counters"
    }

    It "self update result stays when sending fails" {
        Set-RelaxedITSelfUpdateResult -Ok $true -Root $script:troot
        Mock -ModuleName RelaxedIT.Update Invoke-WebRequest { throw "offline" }
        $run = [pscustomobject]@{ version = "0.1.6"; ring = 1; action = "Done" }
        Send-RelaxedITRunReportTelemetry -Run $run -Url "http://x.invalid/v1/event" -Root $script:troot
        Join-Path $script:troot "selfupdate.json" | Should -Exist
    }

    It "Test-RelaxedITTelemetry takes -App and -Version" {
        Mock -ModuleName RelaxedIT.Update Invoke-WebRequest { [pscustomobject]@{ StatusCode = 204; Content = "" } }
        $r = Test-RelaxedITTelemetry -App "RelaxedIT-3rdParty" -Version "0.1.6" -Url "http://x.invalid/v1/event" -Root $script:troot
        $sent = $r.Sent | ConvertFrom-Json
        $sent.app | Should -Be "relaxedit-3rdparty"
        $sent.appVersion | Should -Be "0.1.6"
    }

    It "Test-RelaxedITTelemetry shows the worker version from the answer" {
        Mock -ModuleName RelaxedIT.Update Invoke-WebRequest {
            [pscustomobject]@{ StatusCode = 204; Content = ""; Headers = @{ "x-relaxedit-worker" = "1.1.0" } } }
        (Test-RelaxedITTelemetry -Url "http://x.invalid/v1/event" -Root $script:troot).Worker | Should -Be "1.1.0"
    }
}
