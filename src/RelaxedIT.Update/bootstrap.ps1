# BootstrapVersion: 6
<#
.SYNOPSIS
    RelaxedIT bootstrap - the scheduled task runs THIS file, never a module directly.

.DESCRIPTION
    Runs in Windows PowerShell 5.1 (always present on Windows 10/11) and has no module dependencies.
    Its only job is to get a working RelaxedIT.Update module running in pwsh 7, so a broken release,
    a missing pwsh or a damaged module folder can heal itself without anybody visiting the PC.

      1. pwsh 7 missing          -> install via choco, fallback winget
         still missing           -> fallback in Windows PowerShell 5.1: Invoke-RelaxedITFallback of the module
                                    (self update, self heal, pwsh MSI). The client stays reachable for new releases.
      2. newest RelaxedIT.Update -> test import in a separate pwsh process
         broken                  -> fall back to the next older installed version (N-1), also for the RelaxedIT core module
      3. no version works        -> reinstall RelaxedIT + RelaxedIT.Update from the PowerShell Gallery
      4. hand over               -> pwsh: Import-Module RelaxedIT.Update -RequiredVersion X; RelaxedIT.Update.Task

    Keep this file small and boring. It is copied to C:\ProgramData\RelaxedIT\bootstrap.ps1 by the installer
    and only replaced when the module ships a higher "BootstrapVersion" that parses cleanly.

.NOTES
    Exit codes (= "Last Run Result" in the Task Scheduler):
      0 = ok, 1 = task finished with errors (failed apps / broken step), 2 = no working module or patching failed,
      3 = no pwsh, 4 = task crashed (exception), -1 = task did not finish within -TaskTimeoutMinutes (killed)
#>
[CmdletBinding()]
param (
    [string]$Root = (Join-Path $env:ProgramData "RelaxedIT"),
    [int]$ImportTimeoutSeconds = 300,
    # below the scheduled task limit (4 h), so the bootstrap can still log and kill the whole process tree itself
    [int]$TaskTimeoutMinutes = 225
)

$ErrorActionPreference = "Continue"
$logDir = Join-Path $Root "logs"
if (-not (Test-Path -Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
$logFile = Join-Path $logDir ("bootstrap_" + (Get-Date).ToString("yyyy-MM") + ".log")

function Write-BootstrapLog
{
    param ([string]$Text)
    $line = ([datetime]::UtcNow).ToString("yyyy-MM-dd  HH:mm:ss U\tc") + " " + $Text
    # Write-Host on purpose: no module loaded here, and Write-Output would pollute function return values
    Write-Host $line
    try { Add-Content -Path $logFile -Value $line -ErrorAction Stop } catch { }
}

function Get-PwshPath
{
    $candidates = @(
        (Join-Path $env:ProgramFiles "PowerShell\7\pwsh.exe"),
        (Join-Path $env:ProgramFiles "PowerShell\7-preview\pwsh.exe")
    )
    foreach ($c in $candidates) { if (Test-Path -Path $c) { return $c } }
    $cmd = Get-Command pwsh.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function Get-WingetPath
{
    # winget.exe also for SYSTEM: it is only on the PATH of normal users (per user alias), so look into the newest
    # DesktopAppInstaller folder as well. Same idea as Get-RelaxedITWingetPath in RelaxedIT.3rdParty.
    $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    if (-not $env:ProgramFiles) { return $null }
    $best = $null; $bestVersion = $null
    foreach ($d in @(Get-ChildItem -Path (Join-Path $env:ProgramFiles "WindowsApps") -Directory -Filter "Microsoft.DesktopAppInstaller_*__8wekyb3d8bbwe" -ErrorAction SilentlyContinue))
    {
        $exe = Join-Path $d.FullName "winget.exe"
        $v = $null
        if ([version]::TryParse(($d.Name -split "_")[1], [ref]$v) -and (Test-Path -Path $exe) -and ($null -eq $bestVersion -or $v -gt $bestVersion))
        {
            $best = $exe; $bestVersion = $v
        }
    }
    return $best
}

function Repair-Pwsh
{
    $choco = Join-Path $env:ProgramData "chocolatey\bin\choco.exe"
    if (Test-Path -Path $choco)
    {
        # choco still lists pwsh but pwsh.exe is gone: plain install ends with "already installed" -> --force
        $chocoArgs = @("install", "pwsh", "-y", "--no-progress")
        if (Test-Path -Path (Join-Path $env:ProgramData "chocolatey\lib\pwsh")) { $chocoArgs += "--force" }
        Write-BootstrapLog "[REPAIR] pwsh missing -> choco $($chocoArgs -join ' ')"
        $out = @(& $choco @chocoArgs 2>&1)
        Write-BootstrapLog "[REPAIR] choco rc $LASTEXITCODE : $((@($out | Select-Object -Last 3)) -join ' | ')"
    }
    if (-not (Get-PwshPath))
    {
        $winget = Get-WingetPath
        if ($winget)
        {
            Write-BootstrapLog "[REPAIR] pwsh missing -> winget install Microsoft.PowerShell ($winget)"
            try
            {
                $out = @(& $winget install --id Microsoft.PowerShell --exact --silent --scope machine --accept-source-agreements --accept-package-agreements 2>&1)
                Write-BootstrapLog "[REPAIR] winget rc $LASTEXITCODE : $((@($out | Select-Object -Last 3)) -join ' | ')"
            }
            catch { Write-BootstrapLog "[WRN] winget could not start: $($_.Exception.Message)" }
        }
        else
        {
            Write-BootstrapLog "[REPAIR] winget not found, skipped"
        }
    }
    return (Get-PwshPath)
}

function Invoke-Pwsh
{
    param ([string]$Pwsh, [string]$Command, [int]$TimeoutSeconds = 0)
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Command))
    $p = Start-Process -FilePath $Pwsh -ArgumentList "-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded" -PassThru -WindowStyle Hidden
    $null = $p.Handle # needed so ExitCode is populated
    if ($TimeoutSeconds -gt 0)
    {
        if (-not $p.WaitForExit($TimeoutSeconds * 1000))
        {
            # whole tree: pwsh started choco/winget/installers, Kill() alone would leave them running (and the mutex held)
            & taskkill.exe /PID $p.Id /T /F 2>&1 | Out-Null
            try { if (-not $p.HasExited) { $p.Kill() } } catch { }
            return -1
        }
    }
    else
    {
        $p.WaitForExit()
    }
    return $p.ExitCode
}

function Get-ModuleVersions
{
    # every installed version of a module, newest first
    # PS 5.1 does not see pwsh 7's module folder (Program Files\PowerShell\Modules), where the self update installs.
    # So read both machine wide folders from disk as well.
    param ([string]$Name)
    $versions = @()
    $versions += @(Get-Module -ListAvailable -Name $Name -ErrorAction SilentlyContinue | ForEach-Object { $_.Version })
    foreach ($r in @((Join-Path $env:ProgramFiles "WindowsPowerShell\Modules"), (Join-Path $env:ProgramFiles "PowerShell\Modules")))
    {
        $base = Join-Path $r $Name
        if (-not (Test-Path -Path $base)) { continue }
        foreach ($dir in @(Get-ChildItem -Path $base -Directory -ErrorAction SilentlyContinue))
        {
            $v = $null
            if ([version]::TryParse($dir.Name, [ref]$v) -and (Test-Path -Path (Join-Path $dir.FullName "$Name.psd1")))
            {
                $versions += $v
            }
        }
    }
    return @($versions | Sort-Object -Descending -Unique | ForEach-Object { $_.ToString() })
}

function Find-WorkingVersion
{
    # newest working pair of RelaxedIT.Update + RelaxedIT (core). A broken core release falls back to core N-1/N-2,
    # a broken RelaxedIT.Update release to the older RelaxedIT.Update.
    # $Prefix: code run before the imports (5.1 fallback: add pwsh's module folder to PSModulePath)
    param ([string]$Pwsh, [string]$Prefix = "")
    $coreVersions = @(Get-ModuleVersions -Name "RelaxedIT" | Select-Object -First 3)
    if ($coreVersions.Count -eq 0) { $coreVersions = @("") }
    foreach ($v in (Get-ModuleVersions -Name "RelaxedIT.Update"))
    {
        foreach ($c in $coreVersions)
        {
            $importCore = if ($c) { "Import-Module RelaxedIT -RequiredVersion '$c' -Force -ErrorAction Stop; " } else { "Import-Module RelaxedIT -ErrorAction Stop; " }
            $test = "try { $Prefix$importCore Import-Module RelaxedIT.Update -RequiredVersion '$v' -Force -ErrorAction Stop; " +
                    "if (-not (Get-Command RelaxedIT.Update.Task -ErrorAction Stop)) { exit 1 }; if (-not (Get-Command Write-RelaxedIT -ErrorAction Stop)) { exit 1 }; exit 0 } catch { exit 1 }"
            $rc = Invoke-Pwsh -Pwsh $Pwsh -Command $test -TimeoutSeconds $ImportTimeoutSeconds
            if ($rc -eq 0)
            {
                return [pscustomobject]@{ Update = $v; Core = $c }
            }
            Write-BootstrapLog "[WRN] RelaxedIT.Update $v + RelaxedIT $c does not import (rc $rc) -> trying older version"
        }
    }
    return $null
}

function Select-RingVersion
{
    # same rule as the module (Select-RelaxedITModuleVersion): ring 1 only takes releases older than ringDelayHours
    param ([string]$Name)
    $ring = 1; $delay = 48
    $cfgPath = Join-Path $Root "relaxedit.json"
    if (Test-Path -Path $cfgPath)
    {
        try
        {
            $cfg = Get-Content -Path $cfgPath -Raw | ConvertFrom-Json
            if ($null -ne $cfg.ring) { $ring = [int]$cfg.ring }
            if ($null -ne $cfg.ringDelayHours) { $delay = [int]$cfg.ringDelayHours }
        }
        catch { }
    }
    $minAge = if ($ring -le 0) { 0 } else { $delay }
    $best = $null
    foreach ($c in @(Find-Module -Name $Name -AllVersions -Repository PSGallery -ErrorAction Stop))
    {
        $v = $null
        if (-not [version]::TryParse([string]$c.Version, [ref]$v)) { continue }
        if ($minAge -gt 0 -and (-not $c.PublishedDate -or ((Get-Date) - [datetime]$c.PublishedDate).TotalHours -lt $minAge)) { continue }
        if ($null -eq $best -or $v -gt $best) { $best = $v }
    }
    if ($best) { return $best.ToString() }
    return $null
}

function Repair-Modules
{
    Write-BootstrapLog "[REPAIR] no working RelaxedIT.Update -> reinstall from PowerShell Gallery"
    try
    {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $nuget = Get-PackageProvider -ListAvailable -Name NuGet -ErrorAction SilentlyContinue | Where-Object { $_.Version -ge [version]"2.8.5.201" }
        if (-not $nuget)
        {
            Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope AllUsers | Out-Null
        }
        foreach ($name in @("RelaxedIT", "RelaxedIT.Update"))
        {
            # respect the ring delay here too, a reinstall must not pull a release that ring 1 should not get yet
            $v = Select-RingVersion -Name $name
            if ($v)
            {
                Write-BootstrapLog "[REPAIR] install $name $v"
                Install-Module -Name $name -RequiredVersion $v -Scope AllUsers -Force -AllowClobber -ErrorAction Stop
            }
            else
            {
                Write-BootstrapLog "[REPAIR] no $name release old enough for the ring, installing newest"
                Install-Module -Name $name -Scope AllUsers -Force -AllowClobber -ErrorAction Stop
            }
        }
        return $true
    }
    catch
    {
        Write-BootstrapLog "[ERR] reinstall failed: $($_.Exception.Message)"
        return $false
    }
}

# ---------------------------------------------------------------- main
$bootstrapVersion = 0
$firstLine = Get-Content -Path $PSCommandPath -TotalCount 1 -ErrorAction SilentlyContinue
if ($firstLine -match 'BootstrapVersion:\s*(\d+)') { $bootstrapVersion = [int]$Matches[1] }
Write-BootstrapLog "[START] bootstrap v$bootstrapVersion as $([Environment]::UserName) on $env:COMPUTERNAME"

$pwsh = Get-PwshPath
if (-not $pwsh)
{
    $pwsh = Repair-Pwsh
}
if (-not $pwsh)
{
    # fail-safe: no pwsh -> do what works in Windows PowerShell 5.1 (self update, self heal, pwsh via MSI), so a new
    # release can still reach this client. Before (v4) it just stopped here, every hour, for good.
    $winps = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    # 5.1 does not search pwsh's module folder, where newer versions may live
    $prefix = "`$env:PSModulePath = (Join-Path `$env:ProgramFiles 'PowerShell\Modules') + ';' + `$env:PSModulePath; "
    $fb = Find-WorkingVersion -Pwsh $winps -Prefix $prefix
    if (-not $fb -and (Repair-Modules)) { $fb = Find-WorkingVersion -Pwsh $winps -Prefix $prefix }
    if ($fb)
    {
        Write-BootstrapLog "[FALLBACK] pwsh 7 missing -> RelaxedIT.Update $($fb.Update) in Windows PowerShell 5.1"
        $importCore = if ($fb.Core) { "Import-Module RelaxedIT -RequiredVersion '$($fb.Core)' -Force -ErrorAction Stop; " } else { "" }
        # older module versions do not have Invoke-RelaxedITFallback: plain self update, then they get it
        $run = $prefix + $importCore + "Import-Module RelaxedIT.Update -RequiredVersion '$($fb.Update)' -Force -ErrorAction Stop; " +
               "if (Get-Command Invoke-RelaxedITFallback -ErrorAction SilentlyContinue) { `$r = @(Invoke-RelaxedITFallback) | Where-Object { `$_ -is [int] } | Select-Object -Last 1 } " +
               "else { `$null = RelaxedIT.Update.All -Scope AllUsers; `$r = 3 }; if (`$null -eq `$r) { `$r = 3 }"
        $rc = Invoke-Pwsh -Pwsh $winps -Command ("try { $run; exit `$r } catch { Write-Error `$_; exit 4 }") -TimeoutSeconds 3600
        Write-BootstrapLog "[FALLBACK] done rc $rc"
    }
    else
    {
        Write-BootstrapLog "[ERR] no RelaxedIT.Update version imports in Windows PowerShell 5.1 either"
    }
    $pwsh = Get-PwshPath
}
if (-not $pwsh)
{
    Write-BootstrapLog "[ERR] pwsh 7 not found and could not be installed. Next try at next trigger."
    exit 3
}

$version = Find-WorkingVersion -Pwsh $pwsh
if (-not $version)
{
    if (Repair-Modules)
    {
        $version = Find-WorkingVersion -Pwsh $pwsh
    }
}
if (-not $version)
{
    Write-BootstrapLog "[ERR] no working RelaxedIT.Update version. Next try at next trigger."
    exit 2
}

Write-BootstrapLog "[RUN] RelaxedIT.Update $($version.Update) + RelaxedIT $($version.Core) -> RelaxedIT.Update.Task"
# RelaxedIT.Update.Task returns 0/1/2 (newer versions); older versions return nothing -> 0
$importCore = if ($version.Core) { "Import-Module RelaxedIT -RequiredVersion '$($version.Core)' -Force -ErrorAction Stop; " } else { "" }
$run = $importCore + "Import-Module RelaxedIT.Update -RequiredVersion '$($version.Update)' -Force -ErrorAction Stop; " +
       "`$r = @(RelaxedIT.Update.Task) | Where-Object { `$_ -is [int] } | Select-Object -Last 1; if (`$null -eq `$r) { `$r = 0 }"
$rc = Invoke-Pwsh -Pwsh $pwsh -Command ("try { $run; exit `$r } catch { Write-Error `$_; exit 4 }") -TimeoutSeconds ($TaskTimeoutMinutes * 60)
$meaning = switch ($rc) { 0 { "ok" } 1 { "finished with errors" } 2 { "patching failed" } 4 { "task crashed" } -1 { "timeout after $TaskTimeoutMinutes min, process tree killed" } default { "unexpected" } }
Write-BootstrapLog "[DONE] RelaxedIT.Update.Task rc $rc ($meaning)"

# bootstrap logs are monthly files, keep ~1 year
Get-ChildItem -Path $logDir -Filter "bootstrap_*.log" -File -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-400) } |
    Remove-Item -Force -ErrorAction SilentlyContinue

exit $rc
