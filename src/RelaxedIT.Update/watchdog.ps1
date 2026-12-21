# WatchdogVersion: 1
<#
.SYNOPSIS
    RelaxedIT watchdog - a second, tiny SYSTEM task that checks whether the main task still works and repairs the
    update chain (bootstrap.ps1, modules, task) when it does not.

.DESCRIPTION
    Lesson learned (2026-12-21, old Dell): whoever updates the updater must not depend on what it updates.
    bootstrap v4 needed pwsh 7 to get to v5, pwsh was gone, so the client was cut off for good.

    So this file runs in Windows PowerShell 5.1 only, loads NO RelaxedIT module and needs NO pwsh.
    It updates nothing while the main task works. Once a day (and after startup) it checks:

      1. main task "\RelaxedIT\RelaxedIT Update Task" exists and is enabled
      2. bootstrap.ps1 exists, parses and is not older than the one in the newest installed RelaxedIT.Update
      3. the module task really ran: run.json younger than -StaleHours (default 72 h)
         (written by RelaxedIT.Update.Task on every run in pwsh 7, whatever the patch result was)

    All fine -> nothing happens, nothing is sent. Something wrong ("stuck") -> at most once per -RepairEveryHours:

      a. RelaxedIT + RelaxedIT.Update from the PowerShell Gallery when the gallery has a newer release that the
         client's ring may take (same ring delay as the module). Same source and trust as the normal self update,
         no extra download URL that could be hijacked.
      b. bootstrap.ps1 <- newest bootstrap.ps1 of the installed RelaxedIT.Update (only a higher version that parses)
      c. main task disabled -> enable. Task there -> start it now. Task missing -> run bootstrap.ps1 once directly,
         its module self heal registers the task again.
      d. telemetry (if not switched off): app "relaxedit-watchdog", action "Error" with the reasons as counters.
         When a stuck client works again, one "Done" with counter "recovered".

    Patch errors (exit 1/2) are NOT the watchdog's business, the normal run telemetry reports them.

    Keep this file small, boring and ASCII. It is copied to C:\ProgramData\RelaxedIT\watchdog.ps1 by the module
    (Install-RelaxedITWatchdog) and only replaced by a higher "WatchdogVersion" that parses cleanly.

.NOTES
    Log: C:\ProgramData\RelaxedIT\logs\watchdog_yyyy-MM.log, state: C:\ProgramData\RelaxedIT\watchdog.json
    Exit codes: 0 = healthy (or too early to judge), 1 = stuck, repair done, 2 = stuck, repair skipped
    (done less than -RepairEveryHours ago, or -CheckOnly), 4 = watchdog crashed
#>
[CmdletBinding()]
param (
    [string]$Root = (Join-Path $env:ProgramData "RelaxedIT"),
    [int]$StaleHours = 72,
    # after a boot the main task needs a moment (startup trigger + 10 min delay), do not judge before
    [int]$MinUptimeHours = 2,
    [int]$RepairEveryHours = 20,
    # check and log only, repair nothing, send nothing (manual test)
    [switch]$CheckOnly,
    # load the functions only (tests: . .\watchdog.ps1 -LoadOnly)
    [switch]$LoadOnly
)

$ErrorActionPreference = "Continue"
$script:TaskPath = "\RelaxedIT\"
$script:TaskName = "RelaxedIT Update Task"
$script:TelemetryUrl = "https://api.relaxedit-telemetry.workers.dev/v1/event"
$script:LogFile = $null

function Write-WatchdogLog
{
    param ([string]$Text)
    $line = ([datetime]::UtcNow).ToString("yyyy-MM-dd  HH:mm:ss U\tc") + " " + $Text
    # Write-Host on purpose: no module loaded here (Write-RelaxedIT is not available)
    Write-Host $line
    if ($script:LogFile) { try { Add-Content -Path $script:LogFile -Value $line -ErrorAction Stop } catch { } }
}

function Get-ScriptVersion
{
    # "# BootstrapVersion: 5" / "# WatchdogVersion: 1" in the first lines, 0 = missing
    param ([string]$Path, [string]$Tag = "BootstrapVersion")
    if (-not $Path -or -not (Test-Path -Path $Path)) { return 0 }
    foreach ($line in @(Get-Content -Path $Path -TotalCount 5 -ErrorAction SilentlyContinue))
    {
        if ($line -match ('^#\s*' + $Tag + ':\s*(\d+)')) { return [int]$Matches[1] }
    }
    return 0
}

function Test-ScriptParses
{
    param ([string]$Path)
    if (-not (Test-Path -Path $Path)) { return $false }
    $errors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$errors)
    return (-not ($errors -and $errors.Count -gt 0))
}

function Get-ModuleFolder
{
    # every installed version of a module in both machine wide roots (5.1 and pwsh 7), newest first
    param ([string]$Name)
    $found = @()
    foreach ($r in @((Join-Path $env:ProgramFiles "WindowsPowerShell\Modules"), (Join-Path $env:ProgramFiles "PowerShell\Modules")))
    {
        foreach ($d in @(Get-ChildItem -Path (Join-Path $r $Name) -Directory -ErrorAction SilentlyContinue))
        {
            $v = $null
            if ([version]::TryParse($d.Name, [ref]$v) -and (Test-Path -Path (Join-Path $d.FullName "$Name.psd1")))
            {
                $found += [pscustomobject]@{ Version = $v; Path = $d.FullName }
            }
        }
    }
    return @($found | Sort-Object -Property Version -Descending)
}

function Get-NewestModuleBootstrap
{
    # highest bootstrap.ps1 that ships with an installed RelaxedIT.Update and parses
    $best = $null
    foreach ($m in (Get-ModuleFolder -Name "RelaxedIT.Update"))
    {
        $p = Join-Path $m.Path "bootstrap.ps1"
        $v = Get-ScriptVersion -Path $p
        if ($v -gt 0 -and ($null -eq $best -or $v -gt $best.Version) -and (Test-ScriptParses -Path $p))
        {
            $best = [pscustomobject]@{ Version = $v; Path = $p; Module = $m.Version }
        }
    }
    return $best
}

function Get-ClientConfig
{
    # the few keys of relaxedit.json the watchdog needs, with the module's defaults
    $cfg = [ordered]@{ ring = 1; ringDelayHours = 48; telemetry = $true; telemetryUrl = $script:TelemetryUrl }
    $path = Join-Path $Root "relaxedit.json"
    if (Test-Path -Path $path)
    {
        try
        {
            $j = Get-Content -Path $path -Raw | ConvertFrom-Json
            if ($null -ne $j.ring) { $cfg.ring = [int]$j.ring }
            if ($null -ne $j.ringDelayHours) { $cfg.ringDelayHours = [int]$j.ringDelayHours }
            if ($null -ne $j.telemetry -and "$($j.telemetry)" -ne "") { $cfg.telemetry = ("$($j.telemetry)".ToLower() -notin @("false", "0", "off", "no")) }
            if ($j.telemetryUrl) { $cfg.telemetryUrl = [string]$j.telemetryUrl }
        }
        catch { Write-WatchdogLog "[WRN] relaxedit.json unreadable, using defaults: $($_.Exception.Message)" }
    }
    if ("$env:RELAXEDIT_TELEMETRY".ToLower() -in @("0", "false", "off", "no")) { $cfg.telemetry = $false }
    return [pscustomobject]$cfg
}

function Get-State
{
    $path = Join-Path $Root "watchdog.json"
    if (Test-Path -Path $path)
    {
        try { return (Get-Content -Path $path -Raw | ConvertFrom-Json) } catch { }
    }
    return $null
}

function Save-State
{
    param ($State)
    try
    {
        $path = Join-Path $Root "watchdog.json"
        ([pscustomobject]$State) | ConvertTo-Json -Depth 3 | Set-Content -Path "$path.tmp" -Encoding UTF8
        Move-Item -Path "$path.tmp" -Destination $path -Force
    }
    catch { Write-WatchdogLog "[WRN] watchdog.json not written: $($_.Exception.Message)" }
}

function Get-HoursSince
{
    # hours since an ISO timestamp, $null when missing/unreadable
    param ($Value, [datetime]$Now = (Get-Date))
    if (-not $Value) { return $null }
    # pwsh's ConvertFrom-Json already turns ISO strings into [datetime], 5.1 leaves them as text
    if ($Value -is [datetime]) { return [math]::Round(($Now - $Value.ToLocalTime()).TotalHours, 1) }
    try
    {
        $d = [datetime]::Parse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
        return [math]::Round(($Now - $d.ToLocalTime()).TotalHours, 1)
    }
    catch { return $null }
}

function ConvertTo-IsoText
{
    param ($Value)
    if ($Value -is [datetime]) { return $Value.ToString("o") }
    return [string]$Value
}

function Get-WatchdogVerdict
{
    <#
        Pure logic (tested in Pester): returns the reasons why the update chain is stuck, empty = healthy.
        TaskState: "Missing", "Disabled" or anything else (Ready, Running, ...)
        RunAgeHours: age of run.json, $null = no run.json
        WatchAgeHours: how long the watchdog knows this client (first run), grace for fresh installs
    #>
    param (
        [string]$TaskState,
        [int]$BootstrapVersion,
        [bool]$BootstrapParses = $true,
        [int]$ModuleBootstrapVersion = 0,
        $RunAgeHours,
        [double]$WatchAgeHours = 0,
        [int]$StaleHours = 72
    )
    $reasons = @()
    if ($TaskState -eq "Missing") { $reasons += "noTask" }
    elseif ($TaskState -eq "Disabled") { $reasons += "taskDisabled" }
    if ($BootstrapVersion -le 0) { $reasons += "noBootstrap" }
    elseif (-not $BootstrapParses) { $reasons += "badBootstrap" }
    elseif ($ModuleBootstrapVersion -gt $BootstrapVersion) { $reasons += "oldBootstrap" }
    if ($null -eq $RunAgeHours)
    {
        # no run.json: fresh install (give it StaleHours) or the module task never got to run in pwsh
        if ($WatchAgeHours -ge $StaleHours) { $reasons += "noRun" }
    }
    elseif ([double]$RunAgeHours -ge $StaleHours) { $reasons += "staleRun" }
    return $reasons
}

function Get-RingVersion
{
    # newest gallery release the ring may take (same rule as Select-RelaxedITModuleVersion / bootstrap)
    param ([string]$Name, $Config)
    $minAge = if ([int]$Config.ring -le 0) { 0 } else { [int]$Config.ringDelayHours }
    $best = $null
    foreach ($c in @(Find-Module -Name $Name -AllVersions -Repository PSGallery -ErrorAction Stop))
    {
        $v = $null
        if (-not [version]::TryParse([string]$c.Version, [ref]$v)) { continue }
        if ($minAge -gt 0 -and (-not $c.PublishedDate -or ((Get-Date) - [datetime]$c.PublishedDate).TotalHours -lt $minAge)) { continue }
        if ($null -eq $best -or $v -gt $best) { $best = $v }
    }
    return $best
}

function Update-CoreModule
{
    # a. RelaxedIT + RelaxedIT.Update from the gallery, only when the ring allows a newer one. $true = installed something
    param ($Config)
    $installed = $false
    try
    {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $nuget = Get-PackageProvider -ListAvailable -Name NuGet -ErrorAction SilentlyContinue | Where-Object { $_.Version -ge [version]"2.8.5.201" }
        if (-not $nuget) { Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope AllUsers | Out-Null }
        foreach ($name in @("RelaxedIT", "RelaxedIT.Update"))
        {
            $want = Get-RingVersion -Name $name -Config $Config
            $have = (Get-ModuleFolder -Name $name | Select-Object -First 1).Version
            if (-not $want) { Write-WatchdogLog "[INF] $name : no gallery release for ring $($Config.ring)"; continue }
            if ($have -and $have -ge $want) { Write-WatchdogLog "[INF] $name $have is current (ring $($Config.ring))"; continue }
            Write-WatchdogLog "[REPAIR] $name $have -> $want from PowerShell Gallery"
            Install-Module -Name $name -RequiredVersion $want.ToString() -Scope AllUsers -Force -AllowClobber -ErrorAction Stop
            $installed = $true
        }
    }
    catch { Write-WatchdogLog "[WRN] gallery update failed: $($_.Exception.Message)" }
    return $installed
}

function Update-Bootstrap
{
    # b. replace bootstrap.ps1 with the newest one of the installed modules. $true = replaced
    param ([string]$Destination)
    $src = Get-NewestModuleBootstrap
    if (-not $src) { Write-WatchdogLog "[WRN] no installed RelaxedIT.Update ships a usable bootstrap.ps1"; return $false }
    $cur = Get-ScriptVersion -Path $Destination
    if ($cur -ge $src.Version -and (Test-ScriptParses -Path $Destination)) { return $false }
    Copy-Item -Path $src.Path -Destination "$Destination.new" -Force
    Move-Item -Path "$Destination.new" -Destination $Destination -Force
    Write-WatchdogLog "[REPAIR] bootstrap.ps1 v$cur -> v$($src.Version) (from RelaxedIT.Update $($src.Module))"
    return $true
}

function Send-Telemetry
{
    # fire and forget, never throws. Same rules as the module: random install id, no hostname, no user.
    param ($Config, [string]$Action, [hashtable]$Counters, [string]$AppVersion)
    if (-not $Config.telemetry -or -not $Config.telemetryUrl) { return }
    try
    {
        $idPath = Join-Path $Root "installid"
        $id = if (Test-Path -Path $idPath) { ("" + (Get-Content -Path $idPath -Raw)).Trim().ToLower() } else { "" }
        if ($id -notmatch '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
        {
            $id = [guid]::NewGuid().ToString()
            Set-Content -Path $idPath -Value $id -Encoding ASCII
        }
        $body = [ordered]@{
            v         = 1
            installId = $id
            app       = "relaxedit-watchdog"
            event     = "run"
            action    = $Action
            ring      = [int]$Config.ring
            ps        = "$($PSVersionTable.PSVersion.Major).$($PSVersionTable.PSVersion.Minor)"
            os        = [int][System.Environment]::OSVersion.Version.Build
            counters  = $Counters
        }
        if ($AppVersion) { $body["appVersion"] = $AppVersion }
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $null = Invoke-WebRequest -Uri $Config.telemetryUrl -Method Post -Body ($body | ConvertTo-Json -Depth 3 -Compress) `
            -ContentType "application/json" -TimeoutSec 5 -UseBasicParsing -ErrorAction Stop
        Write-WatchdogLog "[INF] telemetry sent ($Action)"
    }
    catch { Write-WatchdogLog "[INF] telemetry not sent (ignored): $($_.Exception.Message)" }
}

function Invoke-Watchdog
{
    $logDir = Join-Path $Root "logs"
    if (-not (Test-Path -Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
    $script:LogFile = Join-Path $logDir ("watchdog_" + (Get-Date).ToString("yyyy-MM") + ".log")
    $me = Get-ScriptVersion -Path $PSCommandPath -Tag "WatchdogVersion"
    Write-WatchdogLog "[START] watchdog v$me as $([Environment]::UserName) on $env:COMPUTERNAME"

    $now = Get-Date
    $state = Get-State
    $firstRun = if ($state -and $state.firstRun) { ConvertTo-IsoText $state.firstRun } else { $now.ToString("o") }
    $lastRepair = if ($state -and $state.lastRepair) { ConvertTo-IsoText $state.lastRepair } else { $null }
    $newState = [ordered]@{ firstRun = $firstRun; lastCheck = $now.ToString("o"); lastResult = "ok"; lastRepair = $lastRepair }

    try
    {
        $boot = (Get-Date) - (Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime
        if ($boot.TotalHours -lt $MinUptimeHours)
        {
            Write-WatchdogLog "[SKIP] up for $([math]::Round($boot.TotalMinutes)) min only, the main task gets $MinUptimeHours h first"
            return 0
        }
    }
    catch { }

    $task = Get-ScheduledTask -TaskPath $script:TaskPath -TaskName $script:TaskName -ErrorAction SilentlyContinue
    $taskState = if (-not $task) { "Missing" } else { [string]$task.State }
    $bootstrap = Join-Path $Root "bootstrap.ps1"
    $bootVer = Get-ScriptVersion -Path $bootstrap
    $bootParses = Test-ScriptParses -Path $bootstrap
    $modBoot = Get-NewestModuleBootstrap
    $modBootVer = if ($modBoot) { $modBoot.Version } else { 0 }
    $run = $null
    try { $run = Get-Content -Path (Join-Path $Root "run.json") -Raw -ErrorAction Stop | ConvertFrom-Json } catch { }
    $runAge = if ($run) { Get-HoursSince -Value $(if ($run.end) { $run.end } else { $run.start }) -Now $now } else { $null }
    $watchAge = Get-HoursSince -Value $firstRun -Now $now
    if ($null -eq $watchAge) { $watchAge = 0 }
    $pwshThere = (Test-Path -Path (Join-Path $env:ProgramFiles "PowerShell\7\pwsh.exe"))
    $updateVer = (Get-ModuleFolder -Name "RelaxedIT.Update" | Select-Object -First 1).Version
    $updateVerText = if ($updateVer) { $updateVer.ToString() } else { "" }

    $reasons = @(Get-WatchdogVerdict -TaskState $taskState -BootstrapVersion $bootVer -BootstrapParses $bootParses `
        -ModuleBootstrapVersion $modBootVer -RunAgeHours $runAge -WatchAgeHours $watchAge -StaleHours $StaleHours)
    $runText = if ($null -eq $runAge) { "no run.json" } else { "last run $runAge h ago (exit $($run.exitCode))" }
    Write-WatchdogLog "[CHECK] task $taskState, bootstrap v$bootVer (module ships v$modBootVer), $runText, pwsh 7 $(if ($pwshThere) { 'there' } else { 'MISSING' }), RelaxedIT.Update $updateVerText"

    $cfg = Get-ClientConfig
    if ($reasons.Count -eq 0)
    {
        Write-WatchdogLog "[OK] update chain works"
        if ($state -and $state.lastResult -eq "stuck" -and -not $CheckOnly)
        {
            Send-Telemetry -Config $cfg -Action "Done" -Counters @{ recovered = 1; watchdogVersion = $me; bootstrapVersion = $bootVer } -AppVersion $updateVerText
        }
        if (-not $CheckOnly) { Save-State $newState }
        return 0
    }

    $newState.lastResult = "stuck"
    Write-WatchdogLog "[STUCK] $($reasons -join ', ')"
    if ($CheckOnly) { Write-WatchdogLog "[END] -CheckOnly, nothing repaired"; return 2 }
    $sinceRepair = Get-HoursSince -Value $newState.lastRepair -Now $now
    if ($null -ne $sinceRepair -and $sinceRepair -lt $RepairEveryHours)
    {
        Write-WatchdogLog "[SKIP] last repair $sinceRepair h ago, next one after $RepairEveryHours h"
        Save-State $newState
        return 2
    }
    $newState.lastRepair = $now.ToString("o")
    Save-State $newState

    $counters = @{ watchdogVersion = $me; bootstrapVersion = $bootVer }
    foreach ($r in $reasons) { $counters[$r] = 1 }
    if (-not $pwshThere) { $counters["noPwsh"] = 1 }
    if ($null -ne $runAge) { $counters["hoursSinceRun"] = [int][math]::Min([math]::Max($runAge, 0), 10000) }

    if (Update-CoreModule -Config $cfg) { $counters["modulesUpdated"] = 1 }
    try { if (Update-Bootstrap -Destination $bootstrap) { $counters["bootstrapReplaced"] = 1 } }
    catch { Write-WatchdogLog "[ERR] bootstrap.ps1 not replaced: $($_.Exception.Message)" }

    # send before c.: running the bootstrap directly can take hours
    Send-Telemetry -Config $cfg -Action "Error" -Counters $counters -AppVersion $updateVerText

    if ($taskState -eq "Disabled")
    {
        Write-WatchdogLog "[REPAIR] main task disabled -> enable"
        try { $null = Enable-ScheduledTask -TaskPath $script:TaskPath -TaskName $script:TaskName -ErrorAction Stop; $taskState = "Ready" }
        catch { Write-WatchdogLog "[ERR] enable failed: $($_.Exception.Message)" }
    }
    if ($taskState -notin @("Missing", "Disabled"))
    {
        Write-WatchdogLog "[REPAIR] start main task now"
        try { $null = Start-ScheduledTask -TaskPath $script:TaskPath -TaskName $script:TaskName -ErrorAction Stop }
        catch { Write-WatchdogLog "[ERR] start failed: $($_.Exception.Message)" }
    }
    elseif (Test-Path -Path $bootstrap)
    {
        # no (usable) task: run the bootstrap once, the module's self heal registers the task again
        Write-WatchdogLog "[REPAIR] main task $taskState -> run bootstrap.ps1 once, self heal registers the task"
        $winps = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
        $p = Start-Process -FilePath $winps -ArgumentList "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$bootstrap`"" -PassThru -Wait -WindowStyle Hidden
        Write-WatchdogLog "[REPAIR] bootstrap rc $($p.ExitCode)"
    }
    else
    {
        Write-WatchdogLog "[ERR] no main task and no bootstrap.ps1 -> only install.ps1 helps here"
    }
    Write-WatchdogLog "[END] stuck, repair done"
    return 1
}

if ($LoadOnly) { return }

try
{
    $rc = @(Invoke-Watchdog) | Where-Object { $_ -is [int] } | Select-Object -Last 1
    if ($null -eq $rc) { $rc = 4 }
}
catch
{
    Write-WatchdogLog "[ERR] watchdog crashed: $($_.Exception.Message)"
    $rc = 4
}

# watchdog logs are monthly files, keep ~1 year
Get-ChildItem -Path (Join-Path $Root "logs") -Filter "watchdog_*.log" -File -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-400) } |
    Remove-Item -Force -ErrorAction SilentlyContinue

exit $rc
