#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
    $repo = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $repo "RelaxedIT/RelaxedIT.psd1") -Force
    Import-Module (Join-Path $repo "src/RelaxedIT.3rdParty/RelaxedIT.3rdParty.psd1") -Force
    $script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("relaxedit-3p-" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $script:tmp -Force | Out-Null
    $env:relaxedlog = "nolog"
}

AfterAll {
    Remove-Item -Path $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
    $env:relaxedlog = $null
}

Describe "ConvertFrom-RelaxedITWingetTable" {
    It "parses an English 'winget upgrade' table incl. progress garbage" {
        $lines = @(
            "   - `r   \ `r",
            "Name                      Id                       Version      Available    Source",
            "-----------------------------------------------------------------------------------",
            "Mozilla Firefox (x64 de)  Mozilla.Firefox.de       132.0        133.0.3      winget",
            "Notepad++ (64-bit x64)    Notepad++.Notepad++      8.7          8.7.4        winget",
            "2 upgrades available."
        )
        $rows = @(ConvertFrom-RelaxedITWingetTable -Lines $lines)
        $rows.Count | Should -Be 2
        $rows[0].Id | Should -Be "Mozilla.Firefox.de"
        $rows[0].Name | Should -Be "Mozilla Firefox (x64 de)"
        $rows[0].Version | Should -Be "132.0"
        $rows[0].Available | Should -Be "133.0.3"
        $rows[1].Source | Should -Be "winget"
    }

    It "parses a German table (header language does not matter)" {
        $lines = @(
            "Name            ID                Version  Verfügbar  Quelle",
            "-------------------------------------------------------------",
            "VLC media player VideoLAN.VLC     3.0.20   3.0.21     winget"
        )
        # column starts come from the header, so a name that runs into the next column still splits at the header position
        # @(): in Windows PowerShell 5.1 a single PSCustomObject has no .Count
        $rows = @(ConvertFrom-RelaxedITWingetTable -Lines $lines)
        $rows.Count | Should -Be 1
        $rows[0].Available | Should -Be "3.0.21"
    }

    It "parses 'winget list' rows without source (non winget apps)" {
        $lines = @(
            "Name               Id                           Version    Available Source",
            "---------------------------------------------------------------------------",
            "7-Zip 24.08 (x64)  7zip.7zip                    24.08      24.09     winget",
            "Steuer 2025        ARP\Machine\X64\Steuer2025   1.0"
        )
        $rows = @(ConvertFrom-RelaxedITWingetTable -Lines $lines)
        $rows.Count | Should -Be 2
        $rows[1].Id | Should -Be "ARP\Machine\X64\Steuer2025"
        $rows[1].Source | Should -Be ""
    }

    It "returns nothing for output without a table" {
        @(ConvertFrom-RelaxedITWingetTable -Lines @("No installed package found matching input criteria.")).Count | Should -Be 0
    }
}

Describe "ConvertFrom-RelaxedITChocoOutdated" {
    It "reads name|current|available|pinned" {
        $rows = @(ConvertFrom-RelaxedITChocoOutdated -Lines @("vlc|3.0.20|3.0.21|false", "7zip|23.1|24.8|true", "garbage"))
        $rows.Count | Should -Be 2
        $rows[0].Id | Should -Be "vlc"
        $rows[0].Pinned | Should -BeFalse
        $rows[1].Pinned | Should -BeTrue
    }
}

Describe "Get-RelaxedITUpgradeResult" {
    It "<Engine> exit <Code> -> <Expected>" -TestCases @(
        @{ Engine = "winget"; Code = 0; Expected = "ok" }
        @{ Engine = "winget"; Code = -1978334975; Expected = "busy" }
        @{ Engine = "winget"; Code = -1978334973; Expected = "busy" }
        @{ Engine = "winget"; Code = -1978334967; Expected = "reboot" }
        @{ Engine = "winget"; Code = -1978335189; Expected = "nothing" }
        @{ Engine = "winget"; Code = -1978335128; Expected = "pinned" }
        @{ Engine = "winget"; Code = 1; Expected = "failed" }
        @{ Engine = "choco"; Code = 0; Expected = "ok" }
        @{ Engine = "choco"; Code = 3010; Expected = "reboot" }
        @{ Engine = "choco"; Code = 1; Expected = "failed" }
    ) {
        Get-RelaxedITUpgradeResult -Engine $Engine -ExitCode $Code | Should -Be $Expected
    }
}

Describe "Escalation" {
    BeforeAll { $now = [datetime]"2026-12-06 12:00" }

    It "tries 1-2 are silent, 3rd try popup, after 3 days voice" {
        Get-RelaxedIT3rdPartyEscalationLevel -BusyCount 2 -FirstBusy $now.AddDays(-5) -Now $now | Should -Be 0
        Get-RelaxedIT3rdPartyEscalationLevel -BusyCount 3 -FirstBusy $now.AddHours(-16) -Now $now | Should -Be 1
        Get-RelaxedIT3rdPartyEscalationLevel -BusyCount 9 -FirstBusy $now.AddDays(-3) -Now $now | Should -Be 2
    }

    It "accepts ISO strings (state.json read by Windows PowerShell 5.1)" {
        Get-RelaxedIT3rdPartyEscalationLevel -BusyCount 9 -FirstBusy $now.AddDays(-4).ToString("o") -Now $now | Should -Be 2
    }

    It "reboot: silent < 3 days, popup from day 3, voice from day 5" {
        Get-RelaxedITRebootEscalationLevel -Since $null -Now $now | Should -Be 0
        Get-RelaxedITRebootEscalationLevel -Since $now.AddDays(-2) -Now $now | Should -Be 0
        Get-RelaxedITRebootEscalationLevel -Since $now.AddDays(-3) -Now $now | Should -Be 1
        Get-RelaxedITRebootEscalationLevel -Since $now.AddDays(-5).ToString("o") -Now $now | Should -Be 2
    }

    It "voice only 08-20 h and once per day" {
        Test-RelaxedITVoiceAllowed -Now ([datetime]"2026-12-06 07:59") | Should -BeFalse
        Test-RelaxedITVoiceAllowed -Now ([datetime]"2026-12-06 20:00") | Should -BeFalse
        Test-RelaxedITVoiceAllowed -Now ([datetime]"2026-12-06 10:00") | Should -BeTrue
        Test-RelaxedITVoiceAllowed -Now ([datetime]"2026-12-06 10:00") -LastSpoken "2026-12-06T08:30:00" | Should -BeFalse
        Test-RelaxedITVoiceAllowed -Now ([datetime]"2026-12-06 10:00") -LastSpoken "2026-12-05T18:00:00" | Should -BeTrue
    }
}

Describe "Update-RelaxedIT3rdPartyPending" {
    BeforeEach {
        $pending = New-Object System.Collections.ArrayList
        $item = [pscustomobject]@{ Engine = "winget"; Id = "Mozilla.Firefox.de"; Name = "Firefox"; Current = "132"; Available = "133" }
        $t0 = [datetime]"2026-12-06 00:00"
    }

    It "counts busy runs and escalates on the 3rd" {
        Update-RelaxedIT3rdPartyPending -Pending $pending -Item $item -Result "busy" -Now $t0
        Update-RelaxedIT3rdPartyPending -Pending $pending -Item $item -Result "busy" -Now $t0.AddHours(8)
        $pending[0].level | Should -Be 0
        Update-RelaxedIT3rdPartyPending -Pending $pending -Item $item -Result "busy" -Now $t0.AddHours(16)
        $pending.Count | Should -Be 1
        $pending[0].busyCount | Should -Be 3
        $pending[0].level | Should -Be 1
    }

    It "never escalates a failing installer to the user (closing apps would not help)" {
        1..4 | ForEach-Object { Update-RelaxedIT3rdPartyPending -Pending $pending -Item $item -Result "failed" -Now $t0.AddHours(8 * $_) }
        $pending.Count | Should -Be 1
        $pending[0].busyCount | Should -Be 0
        $pending[0].failCount | Should -Be 4
        $pending[0].level | Should -Be 0
    }

    It "drops the popup level when a busy app fails after it was closed" {
        1..3 | ForEach-Object { Update-RelaxedIT3rdPartyPending -Pending $pending -Item $item -Result "busy" -Now $t0.AddHours(8 * $_) }
        $pending[0].level | Should -Be 1
        Update-RelaxedIT3rdPartyPending -Pending $pending -Item $item -Result "failed" -Now $t0.AddHours(32)
        $pending[0].level | Should -Be 0
        $pending[0].failCount | Should -Be 1
    }

    It "cleans up legacy entries (no failCount) that counted failures as busy" {
        $legacy = [pscustomobject]@{
            engine = "winget"; id = "Mozilla.Firefox.de"; name = "Firefox"; current = "132"; available = "133"
            busyCount = 7; firstBusy = $t0.ToString("o"); lastTry = $null; lastResult = "failed"; process = @(); level = 2
        }
        $null = $pending.Add($legacy)
        Update-RelaxedIT3rdPartyPending -Pending $pending -Item $item -Result "failed" -Now $t0.AddHours(8)
        $pending[0].busyCount | Should -Be 0
        $pending[0].level | Should -Be 0
        $pending[0].failCount | Should -Be 1
    }

    It "defers an app after 5 failures in a row to one try per day" {
        1..5 | ForEach-Object { Update-RelaxedIT3rdPartyPending -Pending $pending -Item $item -Result "failed" -Now $t0 }
        Test-RelaxedIT3rdPartyDeferred -Entry $pending[0] -Now $t0.AddHours(8) | Should -BeTrue
        Test-RelaxedIT3rdPartyDeferred -Entry $pending[0] -Now $t0.AddHours(25) | Should -BeFalse
        Update-RelaxedIT3rdPartyPending -Pending $pending -Item $item -Result "deferred" -Now $t0.AddHours(8)
        $pending[0].failCount | Should -Be 5
    }

    It "defers a hanging installer after 2 timeouts for 7 days, but not when a newer version shows up" {
        1..2 | ForEach-Object { Update-RelaxedIT3rdPartyPending -Pending $pending -Item $item -Result "timeout" -Now $t0 }
        $pending[0].failCount | Should -Be 2
        $pending[0].lastResult | Should -Be "timeout"
        Test-RelaxedIT3rdPartyDeferred -Entry $pending[0] -Now $t0.AddHours(8) -Available $item.Available | Should -BeTrue
        Test-RelaxedIT3rdPartyDeferred -Entry $pending[0] -Now $t0.AddHours(100) -Available $item.Available | Should -BeTrue
        Test-RelaxedIT3rdPartyDeferred -Entry $pending[0] -Now $t0.AddHours(169) -Available $item.Available | Should -BeFalse
        Test-RelaxedIT3rdPartyDeferred -Entry $pending[0] -Now $t0.AddHours(8) -Available "99.0" | Should -BeFalse
    }

    It "one timeout alone does not defer yet" {
        Update-RelaxedIT3rdPartyPending -Pending $pending -Item $item -Result "timeout" -Now $t0
        Test-RelaxedIT3rdPartyDeferred -Entry $pending[0] -Now $t0.AddHours(1) -Available $item.Available | Should -BeFalse
    }

    It "removes the app once it is updated" {
        Update-RelaxedIT3rdPartyPending -Pending $pending -Item $item -Result "busy" -Now $t0
        Update-RelaxedIT3rdPartyPending -Pending $pending -Item $item -Result "ok" -Now $t0.AddHours(8)
        $pending.Count | Should -Be 0
    }

    It "does not track pinned apps" {
        Update-RelaxedIT3rdPartyPending -Pending $pending -Item $item -Result "pinned" -Now $t0
        $pending.Count | Should -Be 0
    }
}

Describe "winget exit codes when listing" {
    It "treats 0 and 'no applications found' as a complete list" {
        Test-RelaxedITWingetListExitCode -ExitCode 0 | Should -BeTrue
        Test-RelaxedITWingetListExitCode -ExitCode -1978335212 | Should -BeTrue
    }

    It "treats everything else (offline, broken source) as failed, not as 'no updates'" {
        Test-RelaxedITWingetListExitCode -ExitCode -1978335217 | Should -BeFalse
        Test-RelaxedITWingetListExitCode -ExitCode 1 | Should -BeFalse
    }

    It "throws in Get-RelaxedITWingetOutdated on a failed listing" {
        Mock -ModuleName RelaxedIT.3rdParty Invoke-RelaxedITWinget { [pscustomobject]@{ ExitCode = -1978335217; Lines = @("Failed when searching source: winget") } }
        { Get-RelaxedITWingetOutdated } | Should -Throw "*exit code -1978335217*"
    }
}

Describe "winget ids cut off by winget" {
    It "detects the ellipsis winget uses for cut columns" {
        Test-RelaxedITWingetTruncated -Text ("Microsoft.VisualStudio.2022.Comm" + [char]0x2026) | Should -BeTrue
        Test-RelaxedITWingetTruncated -Text "Mozilla.Firefox.de" | Should -BeFalse
    }

    It "skips cut ids instead of trying to upgrade them" {
        $cut = "Microsoft.VisualStudio.2022.Comm" + [char]0x2026
        Mock -ModuleName RelaxedIT.3rdParty Invoke-RelaxedITWinget {
            [pscustomobject]@{ ExitCode = 0; Lines = @(
                    "Name                 Id                                 Version  Available  Source",
                    "----------------------------------------------------------------------------------",
                    ("Visual Studio        " + ("Microsoft.VisualStudio.2022.Comm" + [char]0x2026).PadRight(35) + "17.1     17.2       winget"),
                    "VLC media player     VideoLAN.VLC                       3.0.20   3.0.21     winget"
                ) }
        }
        $rows = @(Get-RelaxedITWingetOutdated)
        $rows.Count | Should -Be 1
        $rows[0].Id | Should -Be "VideoLAN.VLC"
        $rows.Id | Should -Not -Contain $cut
    }
}

Describe "Invoke-RelaxedITTool (package upgrades with timeout)" {
    BeforeAll { $script:shell = (Get-Process -Id $PID).Path }

    It "returns exit code and output, arguments with spaces arrive in one piece" {
        $r = Invoke-RelaxedITTool -FilePath $script:shell -Arguments @("-NoProfile", "-Command", "Write-Output 'a b'; exit 3") -TimeoutMinutes 1
        $r.TimedOut | Should -BeFalse
        $r.ExitCode | Should -Be 3
        $r.Lines | Should -Contain "a b"
    }

    It "kills a process that hangs and says so" {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $r = Invoke-RelaxedITTool -FilePath $script:shell -Arguments @("-NoProfile", "-Command", "Start-Sleep -Seconds 60") -TimeoutMinutes 0.05
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 45
        $r.TimedOut | Should -BeTrue
        $r.ExitCode | Should -Be -1
    }
}

Describe "winget extracts zip packages with tar (system account)" {
    BeforeAll {
        # what "winget --info" prints: SYSTEM has no package identity, a normal user has
        $script:infoSystem = @(
            "WinGet Directories",
            "-----------------------------------------------------------------",
            "Logs                    %TEMP%\WinGet\defaultState",
            "User Settings           %LOCALAPPDATA%\Microsoft/WinGet\Settings\defaultState\settings.json",
            "Portable Links (User)   %LOCALAPPDATA%\Microsoft\WinGet\Links"
        )
    }
    BeforeEach {
        $script:settings = Join-Path $script:tmp ("winget-" + [guid]::NewGuid() + "\settings.json")
        New-Item -ItemType Directory -Path (Split-Path $script:settings) -Force | Out-Null
        $script:log = New-Object System.Collections.Generic.List[string]
        Mock -ModuleName RelaxedIT.3rdParty Write-RelaxedIT { $script:log.Add($logtext) }
        Mock -ModuleName RelaxedIT.3rdParty Test-RelaxedITSystemAccount { $true }
    }

    It "reads settings file and log folder from 'winget --info', any language" {
        $p = ConvertFrom-RelaxedITWingetInfo -Lines $script:infoSystem
        $p.Settings | Should -Be (Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Settings\defaultState\settings.json")
        $p.LogDir | Should -Be ([Environment]::ExpandEnvironmentVariables("%TEMP%\WinGet\defaultState"))

        $p = ConvertFrom-RelaxedITWingetInfo -Lines @(
            "Protokolle              %LOCALAPPDATA%\Packages\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\LocalState\DiagOutputDir",
            "Benutzereinstellungen   C:\Some Dir\LocalState\settings.json  ")
        $p.Settings | Should -Be "C:\Some Dir\LocalState\settings.json"
        $p.LogDir | Should -BeLike "*\LocalState\DiagOutputDir"
    }

    It "gives empty paths when winget prints something else" {
        $p = ConvertFrom-RelaxedITWingetInfo -Lines @("Windows Package Manager", "")
        $p.Settings | Should -BeNullOrEmpty
        $p.LogDir | Should -BeNullOrEmpty
    }

    It "creates the settings file (also the folder), without BOM" {
        Remove-Item -Path (Split-Path $script:settings) -Recurse
        Set-RelaxedITWingetTarExtraction -Path $script:settings
        (Get-Content -Path $script:settings -Raw | ConvertFrom-Json).installBehavior.archiveExtractionMethod | Should -Be "tar"
        [System.IO.File]::ReadAllBytes($script:settings)[0] | Should -Be 0x7B
    }

    It "keeps all other values" {
        '{ "$schema": "https://aka.ms/winget-settings.schema.json", "source": { "autoUpdateIntervalInMinutes": 7 },
           "installBehavior": { "archiveExtractionMethod": "shellApi", "preferences": { "architectures": ["x64"], "scope": "machine" } } }' |
            Set-Content -Path $script:settings
        Set-RelaxedITWingetTarExtraction -Path $script:settings
        $s = Get-Content -Path $script:settings -Raw | ConvertFrom-Json
        $s.installBehavior.archiveExtractionMethod | Should -Be "tar"
        $s.installBehavior.preferences.scope | Should -Be "machine"
        $s.source.autoUpdateIntervalInMinutes | Should -Be 7
        $s.'$schema' | Should -Be "https://aka.ms/winget-settings.schema.json"
        Get-Content -Path $script:settings -Raw | Should -Match '"architectures":\s*\['
    }

    It "does not write when tar is already set" {
        '{"installBehavior":{"archiveExtractionMethod":"tar"}}' | Set-Content -Path $script:settings
        $before = Get-Content -Path $script:settings -Raw
        Set-RelaxedITWingetTarExtraction -Path $script:settings
        Get-Content -Path $script:settings -Raw | Should -BeExactly $before
        $script:log.Count | Should -Be 0
    }

    It "warns and leaves the file alone: <Name>" -TestCases @(
        @{ Name = "line comment"; Text = "{`r`n  // my note`r`n  `"source`": {}`r`n}" }
        @{ Name = "block comment"; Text = '{ /* my note */ "source": {} }' }
        @{ Name = "broken JSON"; Text = '{ "source": { ' }
        @{ Name = "no object"; Text = '[ { "source": {} } ]' }
        @{ Name = "installBehavior is text"; Text = '{ "installBehavior": "x" }' }
    ) {
        param ($Name, $Text)
        [System.IO.File]::WriteAllText($script:settings, $Text)
        { Set-RelaxedITWingetTarExtraction -Path $script:settings } | Should -Not -Throw
        [System.IO.File]::ReadAllText($script:settings) | Should -BeExactly $Text
        ($script:log -join "`n") | Should -Match "^\[WRN\]"
        @(Get-ChildItem -Path (Split-Path $script:settings)).Count | Should -Be 1
    }

    It "never touches the settings of a normal user or admin" {
        Mock -ModuleName RelaxedIT.3rdParty Test-RelaxedITSystemAccount { $false }
        Set-RelaxedITWingetTarExtraction -Path $script:settings
        Test-Path -Path $script:settings | Should -BeFalse
    }

    It "only warns when the path is unknown" {
        { Set-RelaxedITWingetTarExtraction -Path "" } | Should -Not -Throw
        ($script:log -join "`n") | Should -Match "^\[WRN\]"
    }
}

Describe "winget log of a failed upgrade" {
    BeforeAll {
        $script:logDir = Join-Path $script:tmp "WinGet\defaultState"
        New-Item -ItemType Directory -Path $script:logDir -Force | Out-Null
        function script:New-WingetLog([string]$Name, [string]$Id, [datetime]$Written = (Get-Date))
        {
            $file = Join-Path $script:logDir $Name
            @(
                "2026-01-02 03:04:05.100 <I> [CLI ] WinGet invoked with arguments: 'upgrade' '--id' '$Id' '--exact'",
                "2026-01-02 03:04:05.200 <E> [REPO] Failed to update source: winget",
                "2026-01-02 03:04:05.300 <I> [CLI ] Extracting archive to: C:\x",
                "2026-01-02 03:04:05.400 <I> [CLI ] Failed to extract archive with code -2147221164"
            ) | Set-Content -Path $file
            (Get-Item -Path $file).LastWriteTime = $Written
            return $file
        }
    }

    It "finds the log of this package and this run, returns only the relevant lines" {
        $now = Get-Date
        $null = New-WingetLog -Name "WinGet-old.log" -Id "Me.App" -Written $now.AddHours(-1)
        $mine = New-WingetLog -Name "WinGet-mine.log" -Id "Me.App" -Written $now.AddSeconds(1)
        $null = New-WingetLog -Name "WinGet-other.log" -Id "Me.App.Other" -Written $now.AddSeconds(2)
        $d = Get-RelaxedITWingetLogDetail -LogDir $script:logDir -Id "Me.App" -Since $now
        $d.Path | Should -Be $mine
        $d.Text | Should -Be "<E> [REPO] Failed to update source: winget | <I> [CLI ] Failed to extract archive with code -2147221164"
    }

    It "returns nothing without folder or matching log" {
        Get-RelaxedITWingetLogDetail -LogDir "" -Id "Me.App" -Since (Get-Date) | Should -BeNullOrEmpty
        Get-RelaxedITWingetLogDetail -LogDir (Join-Path $script:tmp "none") -Id "Me.App" -Since (Get-Date) | Should -BeNullOrEmpty
        Get-RelaxedITWingetLogDetail -LogDir $script:logDir -Id "Not.There" -Since (Get-Date).AddHours(-2) | Should -BeNullOrEmpty
    }

    It "update run: tar is set before the upgrade, code and log path are in our log" {
        $data = Join-Path $script:tmp "data"
        New-Item -ItemType Directory -Path (Join-Path $data "request") -Force | Out-Null
        @{ pending = @(@{ engine = "winget"; id = "Me.Zip"; name = "Zip"; current = "1"; available = "2"; busyCount = 0; firstBusy = $null
                    failCount = 1; lastTry = $null; lastResult = "failed"; process = @(); level = 0 }) } | ConvertTo-Json -Depth 4 | Set-Content -Path (Join-Path $data "state.json")
        @{ id = "Me.Zip" } | ConvertTo-Json | Set-Content -Path (Join-Path $data "request\a.json")
        $script:settings = Join-Path $script:tmp "run\settings.json"
        $script:log = New-Object System.Collections.Generic.List[string]
        $script:tarAtUpgrade = $null

        Mock -ModuleName RelaxedIT.3rdParty Write-RelaxedIT { $script:log.Add($logtext) }
        Mock -ModuleName RelaxedIT.3rdParty Test-RelaxedITSystemAccount { $true }
        Mock -ModuleName RelaxedIT.3rdParty Test-RelaxedITPendingReboot { $false }
        Mock -ModuleName RelaxedIT.3rdParty Get-RelaxedIT3rdPartyChocoPath { $null }
        Mock -ModuleName RelaxedIT.3rdParty Get-RelaxedITWingetPath { "winget.exe" }
        Mock -ModuleName RelaxedIT.3rdParty Get-RelaxedITWingetOutdated {
            [pscustomobject]@{ Engine = "winget"; Id = "Me.Zip"; Name = "Zip"; Current = "1"; Available = "2"; Pinned = $false }
        }
        Mock -ModuleName RelaxedIT.3rdParty Invoke-RelaxedITWinget {
            if ($Arguments -contains "--info")
            {
                return [pscustomobject]@{ ExitCode = 0; TimedOut = $false; Lines = @("Logs   $($script:logDir)", "User Settings   $($script:settings)") }
            }
            $script:tarAtUpgrade = (Get-Content -Path $script:settings -Raw | ConvertFrom-Json).installBehavior.archiveExtractionMethod
            $script:runLog = New-WingetLog -Name "WinGet-run.log" -Id "Me.Zip"
            return [pscustomobject]@{ ExitCode = -1978335140; TimedOut = $false; Lines = @("Failed to extract the contents of the archive") }
        }

        RelaxedIT.3rdParty.Update -OnlyRequested -DataDir $data -config (Join-Path $script:tmp "none.json")

        $script:tarAtUpgrade | Should -Be "tar"
        ($script:log -join "`n") | Should -Match 'winget log "Me\.Zip".*Failed to extract archive with code -2147221164'
        $script:log | Should -Contain "[INF] full winget log: ""$($script:runLog)"""
    }
}

Describe "Get-RelaxedITTailText" {
    It "keeps the last non empty lines without progress garbage" {
        $t = Get-RelaxedITTailText -Lines @("a", "", "  - ", "b", "x`rc") -Count 2
        $t | Should -Be "b | c"
    }
}

Describe "Notify task command (runs in Windows PowerShell 5.1)" {
    It "parses, imports by path from both module roots and is ASCII" {
        $cmd = Get-RelaxedIT3rdPartyNotifyCommand
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($cmd, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        $cmd | Should -Match "PowerShell\\Modules"
        $cmd | Should -Match "WindowsPowerShell\\Modules"
        $cmd | Should -Match "RelaxedIT.3rdParty.Notify"
        @([Text.Encoding]::UTF8.GetBytes($cmd) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
}

Describe "User requests" {
    It "only accepts ids SYSTEM already has on its pending list" {
        $pending = @([pscustomobject]@{ id = "vlc" }, [pscustomobject]@{ id = "Mozilla.Firefox.de" })
        $ids = Select-RelaxedIT3rdPartyRequests -RequestedIds @("vlc", "evil; rm -rf", "vlc", "Mozilla.Firefox.de") -Pending $pending
        $ids | Should -Be @("vlc", "Mozilla.Firefox.de")
    }

    It "reads and deletes request files, ignores broken and oversized ones" {
        $dir = Join-Path $script:tmp "request"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        @{ id = "vlc" } | ConvertTo-Json | Set-Content -Path (Join-Path $dir "a.json")
        "{ broken" | Set-Content -Path (Join-Path $dir "b.json")
        ("x" * 5000) | Set-Content -Path (Join-Path $dir "c.json")
        $ids = Read-RelaxedIT3rdPartyRequests -Dir $dir
        $ids | Should -Be @("vlc")
        @(Get-ChildItem -Path $dir).Count | Should -Be 0
    }
}

Describe "Config" {
    It "merges module default, local overrides and the legacy 'programs' format" {
        $local = Join-Path $script:tmp "3rdParty.json"
        @{
            programs      = @(@{ id = "vlc"; params = "/Lang:de" })
            apps          = @(@{ choco = "myapp"; winget = "Me.MyApp"; process = @("myapp") })
            excludeWinget = @("Contoso.Tool")
        } | ConvertTo-Json -Depth 4 | Set-Content -Path $local
        $cfg = Get-RelaxedIT3rdPartyConfig -LocalPath $local
        ($cfg.apps | Where-Object { $_.choco -eq "vlc" }).params | Should -Be "/Lang:de"
        ($cfg.apps | Where-Object { $_.choco -eq "vlc" }).process | Should -Contain "vlc"
        ($cfg.apps | Where-Object { $_.choco -eq "myapp" }).winget | Should -Be "Me.MyApp"
        $cfg.excludeWinget | Should -Contain "Contoso.Tool"
    }

    It "matches localized winget ids by prefix (Mozilla.Firefox -> Mozilla.Firefox.de)" {
        $cfg = Get-RelaxedIT3rdPartyConfig -LocalPath (Join-Path $script:tmp "none.json")
        (Find-RelaxedIT3rdPartyApp -Apps $cfg.apps -Engine "winget" -Id "Mozilla.Firefox.de").choco | Should -Be "firefox"
        (Find-RelaxedIT3rdPartyApp -Apps $cfg.apps -Engine "winget" -Id "Mozilla.FirefoxESR") | Should -BeNullOrEmpty
        (Find-RelaxedIT3rdPartyApp -Apps $cfg.apps -Engine "choco" -Id "pdf24").params | Should -Be '"/Basic"'
    }
}

Describe "History" {
    It "keeps 90 days and finds ping-pong apps" {
        $path = Join-Path $script:tmp "history.csv"
        $now = Get-Date
        $rows = @(
            [pscustomobject]@{ Time = $now.AddDays(-100).ToString("o"); Engine = "choco"; Id = "old"; Name = "old"; From = "1"; To = "2"; Result = "ok"; ExitCode = 0 }
            [pscustomobject]@{ Time = $now.AddHours(-30).ToString("o"); Engine = "choco"; Id = "vlc"; Name = "vlc"; From = "1"; To = "2"; Result = "ok"; ExitCode = 0 }
            [pscustomobject]@{ Time = $now.AddHours(-20).ToString("o"); Engine = "choco"; Id = "vlc"; Name = "vlc"; From = "1"; To = "2"; Result = "ok"; ExitCode = 0 }
            [pscustomobject]@{ Time = $now.AddHours(-1).ToString("o"); Engine = "choco"; Id = "vlc"; Name = "vlc"; From = "1"; To = "2"; Result = "ok"; ExitCode = 0 }
        )
        $kept = Add-RelaxedIT3rdPartyHistory -Rows $rows -Path $path
        @($kept).Count | Should -Be 3
        @(Import-Csv -Path $path).Count | Should -Be 3
        Get-RelaxedIT3rdPartyPingPong -History $kept -Now $now | Should -Be @("vlc")
    }
}

Describe "Module source" {
    It "stays parseable for Windows PowerShell 5.1 (no ternary / ?? / backtick-e) and has a BOM for the umlauts" {
        $path = Join-Path (Split-Path -Parent $PSScriptRoot) "src/RelaxedIT.3rdParty/RelaxedIT.3rdParty.psm1"
        $bytes = [System.IO.File]::ReadAllBytes($path)
        ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should -BeTrue
        $tokens = $null; $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        @($tokens | Where-Object { "$($_.Kind)" -in @("QuestionQuestion", "QuestionMark", "QuestionDot", "QuestionLBracket", "QuestionQuestionEquals") }).Count | Should -Be 0
    }
}
