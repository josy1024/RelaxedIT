# RelaxedIT.3rdParty
# Must stay compatible with Windows PowerShell 5.1: the user notify task runs in powershell.exe (System.Speech, WinForms).
# No ternary, no ??, no -Parallel, no `e.

# ---------------------------------------------------------------------------------------------
# paths + constants
# ---------------------------------------------------------------------------------------------
$script:RelaxedITRoot = if ($env:ProgramData) { Join-Path $env:ProgramData "RelaxedIT" } else { Join-Path ([System.IO.Path]::GetTempPath()) "RelaxedIT" }
$script:DataDir = Join-Path $script:RelaxedITRoot "3rdParty"
$script:NotifyTaskName = "RelaxedIT Notify"
$script:NotifyTaskPath = "\RelaxedIT\"
# bump when the notify task definition changes: Repair-RelaxedIT3rdParty re-registers tasks with an older tag
$script:NotifyTaskTag = "[notify-v2]"
# failed upgrades: after this many failures in a row only one try per -FailRetryHours (broken package, not a busy app)
$script:FailDeferAfter = 5
$script:FailRetryHours = 24
# one package upgrade (choco or winget) may take this long, then its process tree is killed and the run goes on.
# Without it one hanging installer used up the whole task timeout every run and nothing after it got patched.
$script:PackageTimeoutMinutes = 30
# a package that hit the timeout this many times in a row is only tried again after -TimeoutRetryHours,
# or right away when a newer version shows up (a hang costs 30 min each time, a normal failure only seconds)
$script:TimeoutDeferAfter = 2
$script:TimeoutRetryHours = 168

# winget return codes, see https://github.com/microsoft/winget-cli/blob/master/doc/windows/package-manager/winget/returnCodes.md
$script:WingetBusyCodes = @(-1978334975, -1978334973, -1978334959)      # INSTALL_PACKAGE_IN_USE, INSTALL_FILE_IN_USE, INSTALL_PACKAGE_IN_USE_BY_APPLICATION
$script:WingetRebootCodes = @(-1978334967, -1978334966, -1978334965)    # REBOOT_REQUIRED_TO_FINISH, REBOOT_REQUIRED_FOR_INSTALL, REBOOT_INITIATED
$script:WingetNoUpdateCodes = @(-1978335189, -1978335212)               # UPDATE_NOT_APPLICABLE, NO_APPLICATIONS_FOUND
$script:WingetPinnedCodes = @(-1978335128)                              # PACKAGE_IS_PINNED
# choco: 0 ok, 1641/3010 ok + reboot, 350 reboot pending (nothing done)
$script:ChocoRebootCodes = @(1641, 3010, 350)

# ---------------------------------------------------------------------------------------------
# small helpers
# ---------------------------------------------------------------------------------------------
function ConvertTo-RelaxedITDate
{
    param ($Value)
    if ($null -eq $Value -or "$Value" -eq "") { return $null }
    if ($Value -is [datetime]) { return $Value }
    try
    {
        return [datetime]::Parse([string]$Value, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind)
    }
    catch
    {
        return $null
    }
}

function Write-RelaxedITJsonFile
{
    <#
    .SYNOPSIS
        Atomic JSON write (tmp + move), so a reader never sees half a file.
    #>
    param (
        [Parameter(Mandatory = $true)]$InputObject,
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$Depth = 6
    )
    $dir = Split-Path -Path $Path
    if ($dir -and -not (Test-Path -Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $tmp = "$Path.tmp"
    $InputObject | ConvertTo-Json -Depth $Depth | Set-Content -Path $tmp -Encoding UTF8
    Move-Item -Path $tmp -Destination $Path -Force
}

function Get-RelaxedIT3rdPartyConfig
{
    <#
    .SYNOPSIS
        Module default 3rdParty.json merged with the optional local C:\ProgramData\RelaxedIT\3rdParty.json.
    .DESCRIPTION
        The local file used to be a copy of the default that never got updated. Now the module default is always the
        base and the local file only adds/overrides apps (matched by choco or winget id) and excludeWinget entries.
        The old format ("programs": [{id, params}]) is still read: params are taken over.
    #>
    param (
        [string]$LocalPath = (Join-Path $script:RelaxedITRoot "3rdParty.json"),
        [string]$DefaultPath = (Join-Path $PSScriptRoot "3rdParty.json")
    )

    $apps = New-Object System.Collections.Generic.List[object]
    $exclude = New-Object System.Collections.Generic.List[string]

    foreach ($path in @($DefaultPath, $LocalPath))
    {
        if (-not $path -or -not (Test-Path -Path $path)) { continue }
        try
        {
            $json = Get-Content -Path $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        }
        catch
        {
            Write-RelaxedIT -logtext "[WRN] 3rdParty config ""$path"" unreadable: $($_.Exception.Message)"
            continue
        }

        $entries = @()
        if ($json.apps) { $entries += @($json.apps) }
        if ($json.programs)
        {
            # legacy format
            foreach ($p in @($json.programs)) { $entries += [pscustomobject]@{ choco = $p.id; params = $p.params } }
        }

        foreach ($e in $entries)
        {
            $existing = $null
            foreach ($a in $apps)
            {
                if (($e.choco -and $a.choco -eq $e.choco) -or ($e.winget -and $a.winget -eq $e.winget)) { $existing = $a; break }
            }
            if ($existing)
            {
                foreach ($prop in @("choco", "winget", "process", "params"))
                {
                    if ($e.PSObject.Properties[$prop] -and $e.$prop) { $existing.$prop = $e.$prop }
                }
            }
            else
            {
                $apps.Add([pscustomobject]@{
                        choco   = [string]$e.choco
                        winget  = [string]$e.winget
                        process = @($e.process | Where-Object { $_ })
                        params  = [string]$e.params
                    })
            }
        }
        foreach ($x in @($json.excludeWinget)) { if ($x) { $exclude.Add([string]$x) } }
    }

    return [pscustomobject]@{ apps = $apps.ToArray(); excludeWinget = $exclude.ToArray() }
}

function Find-RelaxedIT3rdPartyApp
{
    <#
    .SYNOPSIS
        Config entry for a package: choco exact id, winget id equal or "<configured>.<suffix>" (Mozilla.Firefox.de).
    #>
    param (
        [object[]]$Apps,
        [string]$Engine,
        [string]$Id
    )
    foreach ($a in @($Apps))
    {
        if ($Engine -eq "choco" -and $a.choco -and $a.choco -eq $Id) { return $a }
        if ($Engine -eq "winget" -and $a.winget -and ($Id -eq $a.winget -or $Id -like ($a.winget + ".*"))) { return $a }
    }
    return $null
}

# ---------------------------------------------------------------------------------------------
# choco
# ---------------------------------------------------------------------------------------------
function Get-RelaxedIT3rdPartyChocoPath
{
    $p = Join-Path $env:ProgramData "chocolatey\bin\choco.exe"
    if (Test-Path -Path $p) { return $p }
    $legacy = Join-Path $env:ProgramData "chocolatey\choco.exe"
    if (Test-Path -Path $legacy) { return $legacy }
    return $null
}

function ConvertFrom-RelaxedITChocoOutdated
{
    param ([string[]]$Lines)
    foreach ($line in @($Lines))
    {
        $parts = "$line".Split("|")
        if ($parts.Count -lt 3 -or -not $parts[0].Trim()) { continue }
        [pscustomobject]@{
            Engine    = "choco"
            Id        = $parts[0].Trim()
            Name      = $parts[0].Trim()
            Current   = $parts[1].Trim()
            Available = $parts[2].Trim()
            Pinned    = ($parts.Count -gt 3 -and $parts[3].Trim() -eq "true")
        }
    }
}

function Get-RelaxedITChocoOutdated
{
    $choco = Get-RelaxedIT3rdPartyChocoPath
    if (-not $choco) { throw "choco not installed" }
    $out = & $choco outdated --limit-output 2>$null
    if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne 2)
    {
        # choco outdated: 0 = nothing outdated (with enhanced exit codes 2 = outdated found)
        throw "choco outdated exit code $LASTEXITCODE"
    }
    return @(ConvertFrom-RelaxedITChocoOutdated -Lines $out)
}

function Get-RelaxedITChocoInstalled
{
    $choco = Get-RelaxedIT3rdPartyChocoPath
    if (-not $choco) { return @() }
    $out = & $choco list --limit-output 2>$null
    $result = foreach ($line in @($out))
    {
        $parts = "$line".Split("|")
        if ($parts.Count -ge 2 -and $parts[0].Trim()) { [pscustomobject]@{ Id = $parts[0].Trim(); Version = $parts[1].Trim() } }
    }
    return @($result)
}

# ---------------------------------------------------------------------------------------------
# winget
# ---------------------------------------------------------------------------------------------
function Get-RelaxedITWingetPath
{
    <#
    .SYNOPSIS
        winget.exe also for SYSTEM (not on PATH there): newest DesktopAppInstaller folder in WindowsApps.
    #>
    $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    if (-not $env:ProgramFiles) { return $null }
    $pattern = Join-Path $env:ProgramFiles "WindowsApps\Microsoft.DesktopAppInstaller_*__8wekyb3d8bbwe\winget.exe"
    $found = @(Resolve-Path -Path $pattern -ErrorAction SilentlyContinue | ForEach-Object {
            $folder = Split-Path -Leaf (Split-Path -Parent $_.Path)
            $ver = $null
            $null = [version]::TryParse(($folder -split "_")[1], [ref]$ver)
            [pscustomobject]@{ Path = $_.Path; Version = $ver }
        } | Sort-Object -Property Version -Descending)
    if ($found.Count -gt 0) { return $found[0].Path }
    return $null
}

function ConvertFrom-RelaxedITWingetTable
{
    <#
    .SYNOPSIS
        Parses the text table of "winget upgrade" / "winget list". Language independent: uses the dash line and the
        column start positions of the header line (Name, Id, Version, [Available], [Source]).
    #>
    param ([string[]]$Lines)

    # winget writes progress with carriage returns: keep only what is after the last `r
    $clean = @($Lines | ForEach-Object { ("$_" -split "`r")[-1] })
    $result = New-Object System.Collections.Generic.List[object]

    for ($i = 1; $i -lt $clean.Count; $i++)
    {
        if ($clean[$i] -notmatch '^-{10,}\s*$') { continue }
        $header = $clean[$i - 1]
        $starts = @(0)
        for ($c = 1; $c -lt $header.Length; $c++)
        {
            if ($header[$c] -ne ' ' -and $header[$c - 1] -eq ' ') { $starts += $c }
        }
        if ($starts.Count -lt 3) { continue }

        $names = switch ($starts.Count)
        {
            3 { @("Name", "Id", "Version") }
            4 { @("Name", "Id", "Version", "Source") }
            default { @("Name", "Id", "Version", "Available", "Source") }
        }

        for ($r = $i + 1; $r -lt $clean.Count; $r++)
        {
            $row = $clean[$r]
            if ([string]::IsNullOrWhiteSpace($row) -or $row.Length -le $starts[1]) { break }
            $obj = [ordered]@{ Name = ""; Id = ""; Version = ""; Available = ""; Source = "" }
            for ($k = 0; $k -lt $names.Count -and $k -lt $starts.Count; $k++)
            {
                $from = $starts[$k]
                if ($from -ge $row.Length) { continue }
                $to = if ($k + 1 -lt $starts.Count) { [Math]::Min($starts[$k + 1], $row.Length) } else { $row.Length }
                $obj[$names[$k]] = $row.Substring($from, $to - $from).Trim()
            }
            if ($obj.Id) { $result.Add([pscustomobject]$obj) }
        }
    }
    return $result.ToArray()
}

function Invoke-RelaxedITTool
{
    <#
    .SYNOPSIS
        Runs an exe with arguments, collects stdout+stderr, waits at most -TimeoutMinutes.
        On timeout the whole process tree (the installer winget/choco started too) is killed.
        Returns ExitCode, Lines, TimedOut. Never waits forever.
    #>
    param (
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [int]$TimeoutMinutes = 30
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    # one string (ArgumentList does not exist in Windows PowerShell 5.1): quote args with spaces or quotes
    $psi.Arguments = (@($Arguments) | ForEach-Object {
            $v = [string]$_
            if ($v -eq "" -or $v -match '[\s"]') { '"' + ($v -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"' } else { $v }
        }) -join " "
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $p = [System.Diagnostics.Process]::Start($psi)
    try
    {
        $outTask = $p.StandardOutput.ReadToEndAsync()
        $errTask = $p.StandardError.ReadToEndAsync()
        $timedOut = -not $p.WaitForExit([int]($TimeoutMinutes * 60 * 1000))
        if ($timedOut)
        {
            try { $p.Kill($true) } catch { try { $p.Kill() } catch { } }
            $null = $p.WaitForExit(30000)
        }
        # a grandchild that still holds the pipe must not block us: wait for the output only a short time
        $null = [System.Threading.Tasks.Task]::WaitAll(@($outTask, $errTask), 10000)
        $text = ""
        if ($outTask.IsCompleted) { $text += $outTask.Result }
        if ($errTask.IsCompleted) { $text += "`n" + $errTask.Result }
        $lines = @($text -split "`r?`n" | Where-Object { $_ -ne "" })
        $code = if ($timedOut) { -1 } else { $p.ExitCode }
        return [pscustomobject]@{ ExitCode = $code; Lines = $lines; TimedOut = $timedOut }
    }
    finally
    {
        $p.Dispose()
    }
}

function Invoke-RelaxedITWinget
{
    <#
    .SYNOPSIS
        Runs winget. With -TimeoutMinutes (upgrades) via Invoke-RelaxedITTool, so a hanging installer is killed.
    #>
    param ([string[]]$Arguments, [int]$TimeoutMinutes = 0)
    $exe = Get-RelaxedITWingetPath
    if (-not $exe) { throw "winget not available" }
    if ($TimeoutMinutes -gt 0)
    {
        return (Invoke-RelaxedITTool -FilePath $exe -Arguments $Arguments -TimeoutMinutes $TimeoutMinutes)
    }
    $prevEncoding = [Console]::OutputEncoding
    try
    {
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        $out = & $exe @Arguments 2>&1 | ForEach-Object { "$_" }
        return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Lines = @($out); TimedOut = $false }
    }
    finally
    {
        [Console]::OutputEncoding = $prevEncoding
    }
}

function Get-RelaxedITTailText
{
    <#
    .SYNOPSIS
        Last -Count non empty output lines as one string, for the log when a tool failed.
    #>
    param ([string[]]$Lines, [int]$Count = 15)
    $clean = @($Lines | ForEach-Object { ("$_" -split "`r")[-1].TrimEnd() } | Where-Object { $_ -and $_ -notmatch '^[\s\-\\|/]+$' })
    return (($clean | Select-Object -Last $Count) -join " | ")
}

function ConvertFrom-RelaxedITWingetInfo
{
    <#
    .SYNOPSIS
        Settings file and log folder from the output of "winget --info". Language independent: looks at the paths only.
    .DESCRIPTION
        Asked instead of guessed: without package identity (SYSTEM) winget uses other folders than for a normal user.
    #>
    param ([string[]]$Lines)
    $paths = [pscustomobject]@{ Settings = ""; LogDir = "" }
    foreach ($line in @($Lines))
    {
        if ("$line" -notmatch '(?<path>(%\w+%|[A-Za-z]:)[\\/].*?)\s*$') { continue }
        $path = [Environment]::ExpandEnvironmentVariables($Matches["path"]).Replace("/", "\")
        if ($path -like "*\settings.json") { $paths.Settings = $path }
        elseif ($path -match '\\(DiagOutputDir|WinGet\\defaultState)$') { $paths.LogDir = $path }
    }
    return $paths
}

function Get-RelaxedITWingetDataPath
{
    <#
    .SYNOPSIS
        Settings file and log folder winget uses for the current account. Empty values when winget does not tell, never throws.
    #>
    $lines = @()
    try { $lines = (Invoke-RelaxedITWinget -Arguments @("--info") -TimeoutMinutes 2).Lines }
    catch { Write-RelaxedIT -logtext "[WRN] winget --info: $($_.Exception.Message)" }
    return (ConvertFrom-RelaxedITWingetInfo -Lines $lines)
}

function Test-RelaxedITSystemAccount
{
    return [Security.Principal.WindowsIdentity]::GetCurrent().IsSystem
}

function Set-RelaxedITWingetTarExtraction
{
    <#
    .SYNOPSIS
        winget setting installBehavior.archiveExtractionMethod = tar, only for the system account, never throws.
    .DESCRIPTION
        By default winget extracts zip packages with the Windows Shell API, that fails in the SYSTEM task
        (exit -1978335140). Other values stay. A file with comments or broken JSON is left alone (warning).
    #>
    param ([string]$Path)
    if (-not (Test-RelaxedITSystemAccount)) { return }
    if (-not $Path) { Write-RelaxedIT -logtext "[WRN] winget settings: file location unknown, tar extraction not set"; return }
    $tmp = "$Path.tmp"
    try
    {
        $settings = [pscustomobject]@{}
        $raw = ""
        if (Test-Path -LiteralPath $Path) { $raw = [System.IO.File]::ReadAllText($Path) }
        if ($raw.Trim())
        {
            # look for comments outside of strings: ConvertTo-Json would drop them
            if (($raw -replace '"(\\.|[^"\\])*"', '""') -match '//|/\*') { throw "file has comments" }
            if (-not $raw.TrimStart().StartsWith("{")) { throw "no JSON object" }
            $settings = $raw | ConvertFrom-Json -ErrorAction Stop
        }

        $behavior = $settings.installBehavior
        if ($null -eq $behavior)
        {
            $behavior = [pscustomobject]@{}
            $settings | Add-Member -NotePropertyName installBehavior -NotePropertyValue $behavior -Force
        }
        if ($behavior -isnot [System.Management.Automation.PSCustomObject]) { throw "installBehavior is not an object" }
        if ($behavior.archiveExtractionMethod -eq "tar") { return }
        $behavior | Add-Member -NotePropertyName archiveExtractionMethod -NotePropertyValue "tar" -Force

        $dir = Split-Path -Path $Path
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        # not Write-RelaxedITJsonFile: Windows PowerShell 5.1 would write a BOM into a file that belongs to winget
        [System.IO.File]::WriteAllText($tmp, ($settings | ConvertTo-Json -Depth 20))
        Move-Item -LiteralPath $tmp -Destination $Path -Force -ErrorAction Stop
        Write-RelaxedIT -logtext "[INF] winget settings: archiveExtractionMethod = tar in ""$Path"""
    }
    catch
    {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        Write-RelaxedIT -logtext "[WRN] winget settings ""$Path"" not changed, tar extraction not set: $($_.Exception.Message)"
    }
}

function Get-RelaxedITWingetLogDetail
{
    <#
    .SYNOPSIS
        winget's own log of the call for -Id since -Since: Path and Text (last error lines). Nothing when there is none.
    .DESCRIPTION
        winget always writes this log and deletes old ones itself (default: 7 days, 128 MB).
        "winget --log" is something else: the log of the installer, which never starts when extracting fails.
    #>
    param ([string]$LogDir, [string]$Id, [datetime]$Since, [int]$Count = 5)
    if (-not $LogDir) { return }
    $files = @(Get-ChildItem -LiteralPath $LogDir -Filter "WinGet-*.log" -File -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -ge $Since } | Sort-Object -Property LastWriteTime -Descending)
    foreach ($f in $files)
    {
        $lines = @(Get-Content -LiteralPath $f.FullName -Encoding UTF8 -ErrorAction SilentlyContinue)
        if (-not ($lines -like "*invoked with arguments:*'$Id'*")) { continue }
        # the extract error is only level <I> in winget
        $relevant = @($lines | Where-Object { $_ -match '<[EC]>|Failed to extract' } | ForEach-Object { $_ -replace '^[\d\-]+ [\d:.]+ ', '' })
        return [pscustomobject]@{ Path = $f.FullName; Text = (Get-RelaxedITTailText -Lines $relevant -Count $Count) }
    }
}

function Test-RelaxedITWingetTruncated
{
    <#
    .SYNOPSIS
        $true when winget cut a table value to fit the console (ends with the ellipsis character U+2026).
    #>
    param ([string]$Text)
    return ("$Text".IndexOf([char]0x2026) -ge 0)
}

function Test-RelaxedITWingetListExitCode
{
    <#
    .SYNOPSIS
        $true when the exit code of "winget upgrade" / "winget list" (listing, not installing) means the list is complete.
    #>
    param ([int]$ExitCode)
    return ($ExitCode -eq 0 -or $script:WingetNoUpdateCodes -contains $ExitCode)
}

function Get-RelaxedITWingetOutdated
{
    $r = Invoke-RelaxedITWinget -Arguments @("upgrade", "--accept-source-agreements", "--disable-interactivity")
    if (-not (Test-RelaxedITWingetListExitCode -ExitCode $r.ExitCode))
    {
        # e.g. offline or broken source: an empty table here must NOT mean "everything up to date"
        throw ("winget upgrade (list) exit code $($r.ExitCode): " + (Get-RelaxedITTailText -Lines $r.Lines -Count 5))
    }
    $rows = ConvertFrom-RelaxedITWingetTable -Lines $r.Lines
    $result = foreach ($row in $rows)
    {
        if (-not $row.Available) { continue }
        if (Test-RelaxedITWingetTruncated -Text $row.Id)
        {
            # winget shortens long columns to the console width: "winget upgrade --id <cut id>" can only fail
            Write-RelaxedIT "[WRN] winget id cut off by winget (""$($row.Id)"", $($row.Name)) - skipped. Add the app with its full id to 3rdParty.json or excludeWinget."
            continue
        }
        [pscustomobject]@{ Engine = "winget"; Id = $row.Id; Name = $row.Name; Current = $row.Version; Available = $row.Available; Pinned = $false }
    }
    return @($result)
}

# ---------------------------------------------------------------------------------------------
# decisions (pure functions, covered by Pester)
# ---------------------------------------------------------------------------------------------
function Get-RelaxedITUpgradeResult
{
    <#
    .SYNOPSIS
        Maps an exit code to ok | reboot | busy | nothing | pinned | failed.
    #>
    param (
        [string]$Engine,
        [int]$ExitCode
    )
    if ($ExitCode -eq 0) { return "ok" }
    if ($Engine -eq "winget")
    {
        if ($script:WingetBusyCodes -contains $ExitCode) { return "busy" }
        if ($script:WingetRebootCodes -contains $ExitCode) { return "reboot" }
        if ($script:WingetNoUpdateCodes -contains $ExitCode) { return "nothing" }
        if ($script:WingetPinnedCodes -contains $ExitCode) { return "pinned" }
        return "failed"
    }
    if ($script:ChocoRebootCodes -contains $ExitCode) { return "reboot" }
    return "failed"
}

function Get-RelaxedIT3rdPartyEscalationLevel
{
    <#
    .SYNOPSIS
        0 = silent, 1 = popup, 2 = popup + voice.
        Missed tries 1-2 silent, from the 3rd popup, after 3 days voice as well.
    #>
    param (
        [int]$BusyCount,
        $FirstBusy,
        [datetime]$Now = (Get-Date),
        [int]$PopupAfterTries = 3,
        [int]$VoiceAfterDays = 3
    )
    if ($BusyCount -lt $PopupAfterTries) { return 0 }
    $first = ConvertTo-RelaxedITDate $FirstBusy
    if ($first -and ($Now - $first).TotalDays -ge $VoiceAfterDays) { return 2 }
    return 1
}

function Get-RelaxedITRebootEscalationLevel
{
    <#
    .SYNOPSIS
        Pending reboot: silent for 3 days, then popup, from day 5 popup + voice. Never reboots by itself.
    #>
    param (
        $Since,
        [datetime]$Now = (Get-Date)
    )
    $s = ConvertTo-RelaxedITDate $Since
    if (-not $s) { return 0 }
    $days = ($Now - $s).TotalDays
    if ($days -ge 5) { return 2 }
    if ($days -ge 3) { return 1 }
    return 0
}

function Update-RelaxedIT3rdPartyPending
{
    <#
    .SYNOPSIS
        Updates the pending list (apps waiting for an update) with the result of one try.
    .DESCRIPTION
        busy   = app was open -> busyCount, escalates to popup/voice (the user can fix it by closing the app)
        failed = installer failed -> failCount only, never escalates to the user (closing apps would not help),
                 shows up in state.warnings / the Azure ping instead
    #>
    param (
        [System.Collections.IList]$Pending,
        [Parameter(Mandatory = $true)]$Item,
        [string]$Result,
        [string[]]$Process = @(),
        [datetime]$Now = (Get-Date)
    )
    $entry = $null
    foreach ($p in $Pending) { if ($p.engine -eq $Item.Engine -and $p.id -eq $Item.Id) { $entry = $p; break } }

    if ($Result -in @("ok", "reboot", "nothing"))
    {
        if ($entry) { $Pending.Remove($entry) | Out-Null }
        return
    }
    if ($Result -in @("pinned", "deferred")) { return }

    if (-not $entry)
    {
        $entry = [pscustomobject]@{
            engine = $Item.Engine; id = $Item.Id; name = $Item.Name
            current = $Item.Current; available = $Item.Available
            busyCount = 0; firstBusy = $null; failCount = 0; lastTry = $null; lastResult = $null
            process = @(); level = 0
        }
        $Pending.Add($entry) | Out-Null
    }
    # entries from state.json written by older versions have no failCount, and counted failures as busy:
    # on the first failure after the update start that entry clean, so a broken package stops nagging the user
    if (-not $entry.PSObject.Properties["failCount"])
    {
        $entry | Add-Member -NotePropertyName failCount -NotePropertyValue 0 -Force
        if ($Result -ne "busy") { $entry.busyCount = 0; $entry.firstBusy = $null }
    }

    if ($Result -eq "busy")
    {
        $entry.busyCount = [int]$entry.busyCount + 1
        if (-not $entry.firstBusy) { $entry.firstBusy = $Now.ToString("o") }
        $entry.failCount = 0
    }
    else
    {
        $entry.failCount = [int]$entry.failCount + 1
    }
    $entry.lastTry = $Now.ToString("o")
    $entry.lastResult = $Result
    $entry.available = $Item.Available
    $entry.process = @($Process)
    if ($Result -eq "busy")
    {
        $entry.level = Get-RelaxedIT3rdPartyEscalationLevel -BusyCount $entry.busyCount -FirstBusy $entry.firstBusy -Now $Now
    }
    else
    {
        # the app was closed this time and the installer still failed: asking the user to close it would not help
        $entry.level = 0
    }
}

function Test-RelaxedIT3rdPartyDeferred
{
    <#
    .SYNOPSIS
        $true when a pending entry failed -After times in a row and was tried less than -RetryHours ago:
        a broken package is then only tried once a day instead of every run.
        A package whose installer hung (lastResult "timeout") is deferred sooner and longer
        (-TimeoutAfter / -TimeoutRetryHours), unless -Available is a newer version than the one that hung.
    #>
    param (
        $Entry,
        [datetime]$Now = (Get-Date),
        [int]$After = $script:FailDeferAfter,
        [int]$RetryHours = $script:FailRetryHours,
        [string]$Available,
        [int]$TimeoutAfter = $script:TimeoutDeferAfter,
        [int]$TimeoutRetryHours = $script:TimeoutRetryHours
    )
    if (-not $Entry -or -not $Entry.PSObject.Properties["failCount"]) { return $false }
    if ($Entry.lastResult -eq "timeout")
    {
        if ($Available -and $Entry.available -and "$Available" -ne "$($Entry.available)") { return $false }
        $After = $TimeoutAfter
        $RetryHours = $TimeoutRetryHours
    }
    if ([int]$Entry.failCount -lt $After) { return $false }
    $last = ConvertTo-RelaxedITDate $Entry.lastTry
    return ($last -and ($Now - $last).TotalHours -lt $RetryHours)
}

function Get-RelaxedIT3rdPartyPingPong
{
    <#
    .SYNOPSIS
        Ids that were "successfully" updated 3+ times within -Days: usually two engines fighting over one app.
    #>
    param (
        [object[]]$History,
        [int]$Days = 3,
        [int]$Threshold = 3,
        [datetime]$Now = (Get-Date)
    )
    $limit = $Now.AddDays(-$Days)
    $recent = @($History | Where-Object { $_.Result -eq "ok" -and (ConvertTo-RelaxedITDate $_.Time) -ge $limit })
    return @($recent | Group-Object -Property Id | Where-Object { $_.Count -ge $Threshold } | ForEach-Object { $_.Name })
}

function Select-RelaxedIT3rdPartyRequests
{
    <#
    .SYNOPSIS
        Only ids that are already on SYSTEM's own pending list are accepted from user written request files.
    #>
    param (
        [string[]]$RequestedIds,
        [object[]]$Pending
    )
    $known = @($Pending | ForEach-Object { $_.id })
    return @($RequestedIds | Where-Object { $_ -and ($known -contains $_) } | Select-Object -Unique)
}

function Test-RelaxedITVoiceAllowed
{
    <#
    .SYNOPSIS
        Voice only 08:00-19:59 and at most once per day.
    #>
    param (
        [datetime]$Now = (Get-Date),
        $LastSpoken,
        [int]$FromHour = 8,
        [int]$ToHour = 20
    )
    if ($Now.Hour -lt $FromHour -or $Now.Hour -ge $ToHour) { return $false }
    $last = ConvertTo-RelaxedITDate $LastSpoken
    if ($last -and $last.Date -eq $Now.Date) { return $false }
    return $true
}

# ---------------------------------------------------------------------------------------------
# state, history, inventory
# ---------------------------------------------------------------------------------------------
function Get-RelaxedIT3rdPartyState
{
    param ([string]$Path = (Join-Path $script:DataDir "state.json"))
    $state = [pscustomobject]@{ updated = $null; pending = @(); rebootPendingSince = $null; rebootLevel = 0; warnings = @(); lastRun = $null }
    if (Test-Path -Path $Path)
    {
        try
        {
            $json = Get-Content -Path $Path -Raw | ConvertFrom-Json
            foreach ($p in $json.PSObject.Properties) { $state | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value -Force }
        }
        catch
        {
            Write-RelaxedIT -logtext "[WRN] state.json unreadable, starting fresh: $($_.Exception.Message)"
        }
    }
    $state.pending = @($state.pending | Where-Object { $_ })
    return $state
}

function Add-RelaxedIT3rdPartyHistory
{
    param (
        [object[]]$Rows,
        [string]$Path = (Join-Path $script:DataDir "history.csv"),
        [int]$KeepDays = 90
    )
    $all = New-Object System.Collections.Generic.List[object]
    if (Test-Path -Path $Path)
    {
        try { foreach ($r in @(Import-Csv -Path $Path)) { $all.Add($r) } } catch { }
    }
    foreach ($r in @($Rows)) { if ($r) { $all.Add($r) } }
    $limit = (Get-Date).AddDays(-$KeepDays)
    $keep = @($all | Where-Object { (ConvertTo-RelaxedITDate $_.Time) -ge $limit })
    $dir = Split-Path -Path $Path
    if (-not (Test-Path -Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    if ($keep.Count -gt 0)
    {
        $keep | Select-Object Time, Engine, Id, Name, From, To, Result, ExitCode | Export-Csv -Path "$Path.tmp" -NoTypeInformation -Encoding UTF8
        Move-Item -Path "$Path.tmp" -Destination $Path -Force
    }
    return $keep
}

function Export-RelaxedIT3rdPartyInventory
{
    <#
    .SYNOPSIS
        Local software inventory: inventory.json + inventory.csv (choco packages + everything winget sees, incl. non winget apps).
    #>
    param ([string]$Dir = $script:DataDir)

    $items = New-Object System.Collections.Generic.List[object]
    foreach ($c in (Get-RelaxedITChocoInstalled))
    {
        $items.Add([pscustomobject]@{ Name = $c.Id; Id = $c.Id; Version = $c.Version; Available = ""; Source = "choco" })
    }
    $wingetOk = $false
    try
    {
        $r = Invoke-RelaxedITWinget -Arguments @("list", "--accept-source-agreements", "--disable-interactivity")
        if (-not (Test-RelaxedITWingetListExitCode -ExitCode $r.ExitCode))
        {
            throw ("winget list exit code $($r.ExitCode): " + (Get-RelaxedITTailText -Lines $r.Lines -Count 5))
        }
        $wingetOk = $true
        foreach ($row in (ConvertFrom-RelaxedITWingetTable -Lines $r.Lines))
        {
            $source = if ($row.Source) { $row.Source } else { "local" }
            $items.Add([pscustomobject]@{ Name = $row.Name; Id = $row.Id; Version = $row.Version; Available = $row.Available; Source = $source })
        }
    }
    catch
    {
        Write-RelaxedIT -logtext "[WRN] inventory: winget list failed: $($_.Exception.Message)"
    }

    # complete = $false: winget part missing, the list only shows choco packages
    # scope: the SYSTEM task only sees machine wide installs. Per user installs (AppData: e.g. Zoom, Spotify, user Chrome)
    # are neither listed nor patched - said here so nobody reads the inventory as "everything".
    $inventory = [pscustomobject]@{
        computer = $env:COMPUTERNAME; updated = (Get-Date).ToString("o"); complete = $wingetOk
        scope = "machine wide installs as seen by $([Environment]::UserName); per user installs (AppData) are not included"
        count = $items.Count; software = $items.ToArray()
    }
    Write-RelaxedITJsonFile -InputObject $inventory -Path (Join-Path $Dir "inventory.json") -Depth 4
    $items | Export-Csv -Path (Join-Path $Dir "inventory.csv") -NoTypeInformation -Encoding UTF8
    return $items.Count
}

function Test-RelaxedITPendingReboot
{
    $keys = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending",
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired"
    )
    foreach ($k in $keys) { if (Test-Path -Path $k) { return $true } }
    return $false
}

function Set-RelaxedIT3rdPartyDataAcl
{
    <#
    .SYNOPSIS
        3rdParty data folder inherits "Users read" from C:\ProgramData\RelaxedIT. Only request\ is user writable.
    #>
    $req = Join-Path $script:DataDir "request"
    if (-not (Test-Path -Path $req)) { New-Item -ItemType Directory -Path $req -Force | Out-Null }
    $out = & icacls.exe $req /grant "*S-1-5-32-545:(OI)(CI)M" /C /Q 2>&1
    if ($LASTEXITCODE -ne 0)
    {
        Write-RelaxedIT -logtext "[WRN] icacls request folder rc $LASTEXITCODE : $out"
        return $false
    }
    return $true
}

function Read-RelaxedIT3rdPartyRequests
{
    <#
    .SYNOPSIS
        Reads (and deletes) the user request files. Returns the raw ids; filtering happens against the pending list.
    #>
    param ([string]$Dir = (Join-Path $script:DataDir "request"))
    $ids = New-Object System.Collections.Generic.List[string]
    if (-not (Test-Path -Path $Dir)) { return @() }
    foreach ($f in @(Get-ChildItem -Path $Dir -Filter "*.json" -File -ErrorAction SilentlyContinue | Select-Object -First 50))
    {
        try
        {
            if ($f.Length -lt 4096)
            {
                $r = Get-Content -Path $f.FullName -Raw | ConvertFrom-Json
                if ($r.id) { $ids.Add([string]$r.id) }
            }
        }
        catch { }
        Remove-Item -Path $f.FullName -Force -ErrorAction SilentlyContinue
    }
    return $ids.ToArray()
}

function Test-RelaxedIT3rdPartyRequestPending
{
    $dir = Join-Path $script:DataDir "request"
    return [bool](Get-ChildItem -Path $dir -Filter "*.json" -File -ErrorAction SilentlyContinue | Select-Object -First 1)
}

function Set-RelaxedITWindowsUpdateOptions
{
    # unchanged from before: optional content + driver updates via Windows Update
    try
    {
        if (-not (Test-Path "HKLM:\Software\Policies\Microsoft\Windows\WindowsUpdate"))
        {
            New-Item -Path "HKLM:\Software\Policies\Microsoft\Windows\WindowsUpdate" -Force | Out-Null
        }
        Set-ItemProperty -Path "HKLM:\Software\Policies\Microsoft\Windows\WindowsUpdate" -Name "AllowOptionalContent" -Value 2 -Type DWord
        Set-ItemProperty -Path "HKLM:\Software\Policies\Microsoft\Windows\WindowsUpdate" -Name "SetAllowOptionalContent" -Value 2 -Type DWord
        Remove-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate" -Name "ExcludeWUDriversInQualityUpdate" -ErrorAction SilentlyContinue
        New-Item -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching" -Force | Out-Null
        Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching" -Name "SearchOrderConfig" -Value 1 -Type DWord
        New-Item -Path "HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UpdatePolicy\PolicyState" -Force | Out-Null
        Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UpdatePolicy\PolicyState" -Name "ExcludeWUDrivers" -Value 0 -Type DWord
    }
    catch
    {
        Write-RelaxedIT "An error occurred while applying registry settings: $_"
    }
}

function Invoke-RelaxedIT3rdPartyUninstall
{
    param ([string]$UninstallConfig)
    if (-not (Test-Path -Path $UninstallConfig)) { return }
    $choco = Get-RelaxedIT3rdPartyChocoPath
    $list = @()
    try { $list = @((Get-Content -Path $UninstallConfig -Raw | ConvertFrom-Json).programs) } catch { }
    if ($list.Count -eq 0)
    {
        # bugfix: this used to "return" and skipped the whole update
        Write-RelaxedIT "[WRN] No programs defined in the uninstall configuration file ""$UninstallConfig"" - skipping uninstall."
        return
    }
    foreach ($program in $list)
    {
        if ($program.id -and $choco)
        {
            Write-RelaxedIT "[Uninstalling]: ""$($program.id)"""
            $out = & $choco uninstall -y $program.id --no-progress 2>&1
            $rc = $LASTEXITCODE
            if ($rc -eq 0) { Write-RelaxedIT "[OK] uninstalled ""$($program.id)""" }
            else { Write-RelaxedIT "[WRN] choco uninstall ""$($program.id)"" exit $rc : $(Get-RelaxedITTailText -Lines $out -Count 10)" }
        }
    }
}

# ---------------------------------------------------------------------------------------------
# main (SYSTEM)
# ---------------------------------------------------------------------------------------------
function RelaxedIT.3rdParty.Update
{
    <#
    .SYNOPSIS
        Patches everything installed: choco first, then winget (without the apps choco manages).
        Open apps are skipped and escalated (state.json -> user notify task). Writes state, status, inventory, history.
    .PARAMETER OnlyRequested
        Only the apps the user asked for via the popup ("Ja"). Used by the hourly task between the 8 h runs.
    #>
    param (
        [string]$config = (Join-Path $script:RelaxedITRoot "3rdParty.json"),
        [string]$uninstallConfig = (Join-Path $script:RelaxedITRoot "3rdPartyUninstallPrograms.json"),
        [switch]$OnlyRequested,
        [string]$DataDir = $script:DataDir,
        [int]$PackageTimeoutMinutes = $script:PackageTimeoutMinutes
    )

    $now = Get-Date
    $statePath = Join-Path $DataDir "state.json"
    $state = Get-RelaxedIT3rdPartyState -Path $statePath
    $pending = New-Object System.Collections.ArrayList
    foreach ($p in @($state.pending)) { $null = $pending.Add($p) }

    $requested = @(Select-RelaxedIT3rdPartyRequests -RequestedIds (Read-RelaxedIT3rdPartyRequests -Dir (Join-Path $DataDir "request")) -Pending $pending)
    if ($OnlyRequested -and $requested.Count -eq 0)
    {
        Write-RelaxedIT "[SKIP] no valid user requests."
        return
    }
    if ($requested.Count -gt 0) { Write-RelaxedIT "[INF] user requested now: $($requested -join ', ')" }

    if (-not $OnlyRequested)
    {
        Set-RelaxedITWindowsUpdateOptions
        Invoke-RelaxedIT3rdPartyUninstall -UninstallConfig $uninstallConfig
    }

    $cfg = Get-RelaxedIT3rdPartyConfig -LocalPath $config
    $publicDesktop = Join-Path $env:PUBLIC "Desktop"
    $linksBefore = @(Get-ChildItem -Path $publicDesktop -Filter "*.lnk" -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })

    # --- discover
    $outdated = New-Object System.Collections.Generic.List[object]
    $enginesOk = 0
    $enginesTried = 0

    $enginesTried++
    try
    {
        foreach ($o in (Get-RelaxedITChocoOutdated)) { $outdated.Add($o) }
        $enginesOk++
    }
    catch { Write-RelaxedIT "[WRN] choco: $($_.Exception.Message)" }

    $wingetPaths = $null
    if (Get-RelaxedITWingetPath)
    {
        $wingetPaths = Get-RelaxedITWingetDataPath
        Set-RelaxedITWingetTarExtraction -Path $wingetPaths.Settings
        $enginesTried++
        try
        {
            $chocoInstalled = @(Get-RelaxedITChocoInstalled | ForEach-Object { $_.Id })
            foreach ($o in (Get-RelaxedITWingetOutdated))
            {
                $app = Find-RelaxedIT3rdPartyApp -Apps $cfg.apps -Engine "winget" -Id $o.Id
                if ($app -and $app.choco -and ($chocoInstalled -contains $app.choco))
                {
                    Write-RelaxedIT "[SKIP] winget ""$($o.Id)"": managed by choco ""$($app.choco)"""
                    continue
                }
                $excluded = $false
                foreach ($x in $cfg.excludeWinget) { if ($o.Id -eq $x -or $o.Id -like "$x.*") { $excluded = $true } }
                if ($excluded) { Write-RelaxedIT "[SKIP] winget ""$($o.Id)"": excludeWinget"; continue }
                $outdated.Add($o)
            }
            $enginesOk++
        }
        catch { Write-RelaxedIT "[WRN] winget: $($_.Exception.Message)" }
    }
    else
    {
        Write-RelaxedIT "[INF] winget not available, choco only."
    }

    if ($OnlyRequested)
    {
        $filtered = @($outdated | Where-Object { $requested -contains $_.Id })
        $outdated = New-Object System.Collections.Generic.List[object]
        foreach ($f in $filtered) { $outdated.Add($f) }
    }

    # --- upgrade one by one (= "upgrade all", but with busy check + history per app)
    $history = New-Object System.Collections.Generic.List[object]
    $rebootNeeded = $false
    $choco = Get-RelaxedIT3rdPartyChocoPath

    foreach ($item in $outdated)
    {
        $app = Find-RelaxedIT3rdPartyApp -Apps $cfg.apps -Engine $item.Engine -Id $item.Id
        $processes = @()
        if ($app) { $processes = @($app.process) }
        $exitCode = ""
        $known = $null
        foreach ($p in $pending) { if ($p.engine -eq $item.Engine -and $p.id -eq $item.Id) { $known = $p; break } }

        if ($item.Pinned)
        {
            $result = "pinned"
        }
        elseif (-not ($OnlyRequested -and $requested -contains $item.Id) -and (Test-RelaxedIT3rdPartyDeferred -Entry $known -Now $now -Available $item.Available))
        {
            $result = "deferred"
            if ($known.lastResult -eq "timeout")
            {
                Write-RelaxedIT "[DEFER] ""$($item.Id)"" $($item.Available): installer hung $($known.failCount)x in a row - next try $($script:TimeoutRetryHours) h after the last one or with a newer version"
            }
            else
            {
                Write-RelaxedIT "[DEFER] ""$($item.Id)"" failed $($known.failCount)x in a row - next try $($script:FailRetryHours) h after the last one"
            }
        }
        elseif ($processes.Count -gt 0 -and (Get-Process -Name $processes -ErrorAction SilentlyContinue))
        {
            $result = "busy"
            Write-RelaxedIT "[BUSY] ""$($item.Id)"" is running ($($processes -join ', ')) - next try at next run"
        }
        else
        {
            Write-RelaxedIT "[Upgrading] $($item.Engine) ""$($item.Id)"" $($item.Current) -> $($item.Available)"
            $started = Get-Date
            if ($item.Engine -eq "choco")
            {
                $chocoArgs = @("upgrade", $item.Id, "-y", "--no-progress")
                if ($app -and $app.params) { $chocoArgs += @("--params", $app.params) }
                $r = Invoke-RelaxedITTool -FilePath $choco -Arguments $chocoArgs -TimeoutMinutes $PackageTimeoutMinutes
            }
            else
            {
                $r = Invoke-RelaxedITWinget -TimeoutMinutes $PackageTimeoutMinutes -Arguments @("upgrade", "--id", $item.Id, "--exact", "--silent",
                    "--accept-source-agreements", "--accept-package-agreements", "--disable-interactivity")
            }
            $exitCode = $r.ExitCode
            $toolOut = $r.Lines
            if ($r.TimedOut)
            {
                $result = "timeout"
                Write-RelaxedIT "[TIMEOUT] ""$($item.Id)"" $($item.Available): installer did not finish within $PackageTimeoutMinutes min -> killed, next package"
            }
            else
            {
                $result = Get-RelaxedITUpgradeResult -Engine $item.Engine -ExitCode $exitCode
                Write-RelaxedIT "[$($result.ToUpper())] ""$($item.Id)"" (exit $exitCode)"
            }
            if ($result -in @("failed", "timeout"))
            {
                # why it failed, right in our log (choco keeps the full story in its own log)
                Write-RelaxedIT "[ERR] $($item.Engine) output ""$($item.Id)"": $(Get-RelaxedITTailText -Lines $toolOut -Count 15)"
                if ($item.Engine -eq "choco") { Write-RelaxedIT "[INF] full choco log: ""$(Join-Path $env:ProgramData 'chocolatey\logs\chocolatey.log')""" }
                else
                {
                    $detail = Get-RelaxedITWingetLogDetail -LogDir $wingetPaths.LogDir -Id $item.Id -Since $started
                    if ($detail)
                    {
                        if ($detail.Text) { Write-RelaxedIT "[ERR] winget log ""$($item.Id)"": $($detail.Text)" }
                        Write-RelaxedIT "[INF] full winget log: ""$($detail.Path)"""
                    }
                    else { Write-RelaxedIT "[INF] no winget log found for ""$($item.Id)"" in ""$($wingetPaths.LogDir)""" }
                }
            }
        }

        if ($result -eq "reboot") { $rebootNeeded = $true }
        Update-RelaxedIT3rdPartyPending -Pending $pending -Item $item -Result $result -Process $processes -Now $now
        $history.Add([pscustomobject]@{
                Time = $now.ToString("o"); Engine = $item.Engine; Id = $item.Id; Name = $item.Name
                From = $item.Current; To = $item.Available; Result = $result; ExitCode = $exitCode
            })
        # keep the pending list on disk after every package: if the task still kills this process,
        # the next run knows what hung (failCount) and can skip it
        $state.pending = @($pending)
        try { Write-RelaxedITJsonFile -InputObject $state -Path $statePath } catch { Write-RelaxedIT "[WRN] state.json not written: $($_.Exception.Message)" }
    }

    # apps that are no longer outdated (updated elsewhere / uninstalled) leave the pending list
    if (-not $OnlyRequested -and $enginesOk -eq $enginesTried)
    {
        $stillOutdated = @($outdated | ForEach-Object { "$($_.Engine)|$($_.Id)" })
        foreach ($p in @($pending)) { if ($stillOutdated -notcontains "$($p.engine)|$($p.id)") { $pending.Remove($p) } }
    }

    # --- reboot
    if ($rebootNeeded -or (Test-RelaxedITPendingReboot))
    {
        if (-not $state.rebootPendingSince) { $state.rebootPendingSince = $now.ToString("o") }
    }
    else
    {
        $state.rebootPendingSince = $null
    }

    # --- history + ping pong
    $allHistory = Add-RelaxedIT3rdPartyHistory -Rows $history.ToArray() -Path (Join-Path $DataDir "history.csv")
    $warnings = @()
    foreach ($p in @($pending))
    {
        if ($p.PSObject.Properties["failCount"] -and [int]$p.failCount -ge 3)
        {
            $warnings += "failed: $($p.id) failed $($p.failCount)x in a row (broken package? see log / history.csv)"
        }
    }
    foreach ($id in (Get-RelaxedIT3rdPartyPingPong -History $allHistory -Now $now))
    {
        $warnings += "pingpong: $id updated 3+ times in 3 days (two engines? add it to excludeWinget)"
        Write-RelaxedIT "[WRN] ""$id"" was updated 3+ times in 3 days - two engines fighting? add it to excludeWinget"
    }

    # --- state + status (user notify task reads this)
    $state.updated = $now.ToString("o")
    $state.pending = @($pending)
    $state.rebootLevel = Get-RelaxedITRebootEscalationLevel -Since $state.rebootPendingSince -Now $now
    $state.warnings = $warnings
    $state.lastRun = [pscustomobject]@{
        time = $now.ToString("o"); onlyRequested = [bool]$OnlyRequested
        outdated = $outdated.Count; ok = @($history | Where-Object { $_.Result -eq "ok" }).Count
        busy = @($history | Where-Object { $_.Result -eq "busy" }).Count; failed = @($history | Where-Object { $_.Result -in @("failed", "timeout") }).Count
        timeout = @($history | Where-Object { $_.Result -eq "timeout" }).Count
        deferred = @($history | Where-Object { $_.Result -eq "deferred" }).Count
        engines = "$enginesOk/$enginesTried"
    }
    Write-RelaxedITJsonFile -InputObject $state -Path $statePath
    @($pending) | Select-Object engine, id, name, current, available, busyCount, firstBusy, failCount, lastTry, lastResult, level |
        Export-Csv -Path (Join-Path $DataDir "status.csv") -NoTypeInformation -Encoding UTF8

    # --- inventory (full runs only)
    if (-not $OnlyRequested)
    {
        try { $n = Export-RelaxedIT3rdPartyInventory -Dir $DataDir; Write-RelaxedIT "[INF] inventory: $n entries" } catch { Write-RelaxedIT "[WRN] inventory: $($_.Exception.Message)" }
    }

    # --- desktop: only remove shortcuts created during this run
    foreach ($lnk in @(Get-ChildItem -Path $publicDesktop -Filter "*.lnk" -ErrorAction SilentlyContinue))
    {
        if ($linksBefore -notcontains $lnk.Name)
        {
            Remove-Item -Path $lnk.FullName -Force -ErrorAction SilentlyContinue
            Write-RelaxedIT "[INF] removed new desktop shortcut ""$($lnk.Name)"""
        }
    }

    Write-RelaxedIT ("[DONE] 3rd party: {0} outdated, {1} ok, {2} busy, {3} failed, pending {4}, reboot level {5}" -f `
            $state.lastRun.outdated, $state.lastRun.ok, $state.lastRun.busy, $state.lastRun.failed, $pending.Count, $state.rebootLevel)

    if ($enginesOk -eq 0)
    {
        throw "no package engine worked (choco/winget)"
    }
}

# ---------------------------------------------------------------------------------------------
# user side: notify task (Windows PowerShell 5.1, runs as the logged on user)
# ---------------------------------------------------------------------------------------------
function Test-RelaxedITUserLocked
{
    # LogonUI runs while the workstation is locked
    return [bool](Get-Process -Name LogonUI -ErrorAction SilentlyContinue)
}

function Invoke-RelaxedITSpeech
{
    param ([string]$Text)
    try
    {
        Add-Type -AssemblyName System.Speech -ErrorAction Stop
        $synth = New-Object System.Speech.Synthesis.SpeechSynthesizer
        $german = $synth.GetInstalledVoices() | Where-Object { $_.Enabled -and $_.VoiceInfo.Culture.Name -like "de*" } | Select-Object -First 1
        if ($german) { $synth.SelectVoice($german.VoiceInfo.Name) }
        $synth.Speak($Text)
        $synth.Dispose()
    }
    catch
    {
        Write-RelaxedIT -logtext "[WRN] speech failed: $($_.Exception.Message)"
    }
}

function Show-RelaxedITPopup
{
    param ([string]$Text, [string]$Title = "relaxedIT", [string]$Buttons = "YesNo")
    Add-Type -AssemblyName System.Windows.Forms
    $owner = New-Object System.Windows.Forms.Form
    $owner.TopMost = $true
    try
    {
        return [System.Windows.Forms.MessageBox]::Show($owner, $Text, $Title, [System.Windows.Forms.MessageBoxButtons]::$Buttons, [System.Windows.Forms.MessageBoxIcon]::Information).ToString()
    }
    finally
    {
        $owner.Dispose()
    }
}

function Invoke-RelaxedIT3rdPartyNotifyOnce
{
    <#
    .SYNOPSIS
        One notify pass for the current user. Separated from the loop so it can be tested with -WhatIf style mocks.
    #>
    param (
        [string]$StatePath = (Join-Path $script:DataDir "state.json"),
        [string]$RequestDir = (Join-Path $script:DataDir "request"),
        [string]$UserStatePath = (Join-Path $env:LOCALAPPDATA "RelaxedIT\notify.json"),
        [datetime]$Now = (Get-Date)
    )

    if (-not (Test-Path -Path $StatePath)) { return }
    if (Test-RelaxedITUserLocked) { return }

    $state = Get-RelaxedIT3rdPartyState -Path $StatePath
    $user = [pscustomobject]@{ snooze = [pscustomobject]@{}; lastSpoken = $null }
    if (Test-Path -Path $UserStatePath)
    {
        try { $user = Get-Content -Path $UserStatePath -Raw | ConvertFrom-Json } catch { }
        if (-not $user.snooze) { $user | Add-Member -NotePropertyName snooze -NotePropertyValue ([pscustomobject]@{}) -Force }
    }

    $due = @($state.pending | Where-Object {
            [int]$_.level -ge 1 -and -not ($user.snooze.($_.id) -and (ConvertTo-RelaxedITDate $user.snooze.($_.id)) -gt $Now)
        })
    $rebootDue = ([int]$state.rebootLevel -ge 1) -and -not ($user.snooze.reboot -and (ConvertTo-RelaxedITDate $user.snooze.reboot) -gt $Now)

    if ($due.Count -eq 0 -and -not $rebootDue) { return }

    $voice = (@($due | Where-Object { [int]$_.level -ge 2 }).Count -gt 0) -or ([int]$state.rebootLevel -ge 2 -and $rebootDue)
    if ($voice -and (Test-RelaxedITVoiceAllowed -Now $Now -LastSpoken $user.lastSpoken))
    {
        if ($due.Count -gt 0)
        {
            $names = ($due | ForEach-Object { $_.name }) -join ", "
            Invoke-RelaxedITSpeech -Text "Hinweis von relaxed I T. Bitte $names schließen, damit das Sicherheitsupdate installiert werden kann."
        }
        else
        {
            Invoke-RelaxedITSpeech -Text "Hinweis von relaxed I T. Bitte den Computer bei Gelegenheit neu starten."
        }
        $user.lastSpoken = $Now.ToString("o")
    }

    if ($due.Count -gt 0)
    {
        $list = ($due | ForEach-Object { " - " + $_.name }) -join "`n"
        $text = "Für diese Programme liegt ein Sicherheitsupdate bereit:`n`n$list`n`n" +
                "Bitte die Programme schließen (vorher speichern) und dann 'Ja' klicken.`n" +
                "Das Update startet innerhalb der nächsten Stunde.`n`n'Nein' erinnert in 4 Stunden wieder."
        $answer = Show-RelaxedITPopup -Text $text -Title "relaxedIT - Updates" -Buttons "YesNo"
        foreach ($d in $due)
        {
            if ($answer -eq "Yes")
            {
                $file = Join-Path $RequestDir (("{0}_{1}.json" -f ($d.id -replace '[^\w\.\-]', '_'), [guid]::NewGuid().ToString("N")))
                try
                {
                    [pscustomobject]@{ id = $d.id; user = $env:USERNAME; time = $Now.ToString("o") } | ConvertTo-Json | Set-Content -Path $file -Encoding UTF8
                }
                catch
                {
                    Write-RelaxedIT -logtext "[WRN] cannot write request ""$file"": $($_.Exception.Message)"
                }
                $until = $Now.AddHours(1)
            }
            else
            {
                $until = $Now.AddHours(4)
            }
            $user.snooze | Add-Member -NotePropertyName $d.id -NotePropertyValue $until.ToString("o") -Force
        }
    }

    if ($rebootDue)
    {
        $since = ConvertTo-RelaxedITDate $state.rebootPendingSince
        $days = if ($since) { [int]($Now - $since).TotalDays } else { 0 }
        $null = Show-RelaxedITPopup -Text "Ein Neustart ist seit $days Tagen ausstehend, damit Updates fertig installiert werden.`n`nBitte bei Gelegenheit neu starten. Es wird NICHT automatisch neu gestartet." -Title "relaxedIT - Neustart" -Buttons "OK"
        $user.snooze | Add-Member -NotePropertyName "reboot" -NotePropertyValue $Now.AddHours(8).ToString("o") -Force
    }

    Write-RelaxedITJsonFile -InputObject $user -Path $UserStatePath -Depth 4
}

function RelaxedIT.3rdParty.Notify
{
    <#
    .SYNOPSIS
        Resident user task (starts at logon): every -IntervalMinutes checks state.json and shows popup / voice.
    #>
    param (
        [int]$IntervalMinutes = 30,
        [switch]$Once
    )
    while ($true)
    {
        try { Invoke-RelaxedIT3rdPartyNotifyOnce } catch { Write-RelaxedIT -logtext "[ERR] notify: $($_.Exception.Message)" }
        if ($Once) { break }
        Start-Sleep -Seconds ($IntervalMinutes * 60)
    }
}

function Get-RelaxedIT3rdPartyNotifyCommand
{
    <#
    .SYNOPSIS
        Command the notify task runs in Windows PowerShell 5.1.
    .DESCRIPTION
        5.1 does not search Program Files\PowerShell\Modules, where the pwsh self update installs RelaxedIT.3rdParty
        (and, after the cleanup of old versions, also RelaxedIT). So the newest version of each module is imported by
        path from both machine wide roots. Without any module it writes one line to %TEMP%\RelaxedIT\notify-error.log.
    #>
    return @'
$ErrorActionPreference = 'Stop'
$roots = @((Join-Path $env:ProgramFiles 'WindowsPowerShell\Modules'), (Join-Path $env:ProgramFiles 'PowerShell\Modules'))
function Import-RelaxedITNewest([string]$Name)
{
    $best = $null; $bestVer = $null
    foreach ($r in $roots)
    {
        foreach ($d in @(Get-ChildItem -Path (Join-Path $r $Name) -Directory -ErrorAction SilentlyContinue))
        {
            $v = $null
            if ([version]::TryParse($d.Name, [ref]$v) -and (Test-Path (Join-Path $d.FullName "$Name.psd1")) -and ($null -eq $bestVer -or $v -gt $bestVer))
            {
                $best = Join-Path $d.FullName "$Name.psd1"; $bestVer = $v
            }
        }
    }
    if ($best) { Import-Module $best -Force } else { Import-Module $Name -Force }
}
try
{
    Import-RelaxedITNewest 'RelaxedIT'
    Import-RelaxedITNewest 'RelaxedIT.3rdParty'
}
catch
{
    $dir = Join-Path $env:TEMP 'RelaxedIT'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    Add-Content -Path (Join-Path $dir 'notify-error.log') -Value ((Get-Date).ToString('o') + ' [ERR] notify: modules not loadable: ' + $_.Exception.Message)
    exit 1
}
RelaxedIT.3rdParty.Notify
'@
}

function Register-RelaxedIT3rdPartyNotifyTask
{
    <#
    .SYNOPSIS
        User task for all members of "Users" at logon, Windows PowerShell 5.1, hidden, resident loop.
    #>
    $powershell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes((Get-RelaxedIT3rdPartyNotifyCommand)))
    $action = New-ScheduledTaskAction -Execute $powershell `
        -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand $encoded"
    $trigger = New-ScheduledTaskTrigger -AtLogOn -RandomDelay (New-TimeSpan -Minutes 5)
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew `
        -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 10)
    $principal = New-ScheduledTaskPrincipal -GroupId "S-1-5-32-545" -RunLevel Limited
    try
    {
        Register-ScheduledTask -TaskName $script:NotifyTaskName -TaskPath $script:NotifyTaskPath -Description "RelaxedIT: update reminders for the logged on user $($script:NotifyTaskTag)" `
            -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force -ErrorAction Stop | Out-Null
        Write-RelaxedIT -logtext "[INF] notify task registered."
        return $true
    }
    catch
    {
        Write-RelaxedIT -logtext "[ERR] notify task: $($_.Exception.Message)"
        return $false
    }
}

function Test-RelaxedIT3rdPartyNotifyTask
{
    # the tag in the description says which task definition is installed; an older one (e.g. "Import-Module" by name,
    # which fails in Windows PowerShell 5.1) counts as broken and gets re-registered by Repair-RelaxedIT3rdParty
    $t = Get-ScheduledTask -TaskName $script:NotifyTaskName -TaskPath $script:NotifyTaskPath -ErrorAction SilentlyContinue
    return [bool]($t -and $t.State -ne "Disabled" -and "$($t.Description)".Contains($script:NotifyTaskTag))
}

function Repair-RelaxedIT3rdParty
{
    <#
    .SYNOPSIS
        Self heal for the 3rd party part, called by Repair-RelaxedITInstallation: data folder ACL + notify task.
        Tries both, throws when one of them did not work.
    #>
    $problems = @()
    if (-not (Set-RelaxedIT3rdPartyDataAcl)) { $problems += "request folder permissions not set" }
    if (-not (Test-RelaxedIT3rdPartyNotifyTask) -and -not (Register-RelaxedIT3rdPartyNotifyTask)) { $problems += "notify task not registered" }
    if ($problems.Count -gt 0) { throw ($problems -join ", ") }
}

function RelaxedIT.3rdParty.chocolist {
    param (
        [string]$returnformat = "json"
    )

    # Get the list of outdated programs once
    $choco = Get-RelaxedIT3rdPartyChocoPath
    if (-not $choco) { return $null }
    $outdatedPrograms = & $choco outdated --limit-output 2>$null
    $outdatedData = $outdatedPrograms | ConvertFrom-Csv -Delimiter '|' -Header packagename,currentversion,availableversion,pinned

    if ($returnformat -eq "json")
    {
        $json = $outdatedData | ConvertTo-Json
        return $json
    }
    else {
        return $outdatedData
    }

}

function RelaxedIT.3rdParty.WindowsDrivers {
    param (
        [string]$config = "C:\ProgramData\RelaxedIT\3rdParty.json",
          [string]$category ="Drivers"
    )


    # throws when PSWindowsUpdate is missing -> child exit code 1 -> visible in the task log
    Import-Module PSWindowsUpdate -ErrorAction Stop

    # Stop: a failed search must not look like "nothing available"
    $drivers = @(Get-WindowsUpdate -Category $category -ErrorAction Stop)
    if ($drivers.Count -eq 0)
    {
        Write-RelaxedIT "[INF] driver updates: nothing available"
        return
    }
    Write-RelaxedIT "[INF] driver updates available ($($drivers.Count)): $(($drivers.Title | Sort-Object -Unique) -join '; ')"

    # install, never reboot (reboot is escalated to the user via state.json)
    $results = @(Install-WindowsUpdate -AcceptAll -IgnoreReboot -Category $category)
    foreach ($r in $results)
    {
        Write-RelaxedIT "[DRIVER] $($r.Result) ""$($r.Title)"""
    }
    Write-RelaxedIT "[DONE] driver updates: $($results.Count) result(s)"
    $failed = @($results | Where-Object { "$($_.Result)" -eq "Failed" })
    if ($failed.Count -gt 0) { throw "$($failed.Count) driver update(s) failed: $(($failed.Title | Sort-Object -Unique) -join '; ')" }
}

