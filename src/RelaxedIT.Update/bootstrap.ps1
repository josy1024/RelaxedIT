# BootstrapVersion: 3
<#
.SYNOPSIS
    RelaxedIT bootstrap - the scheduled task runs THIS file, never a module directly.

.DESCRIPTION
    Runs in Windows PowerShell 5.1 (always present on Windows 10/11) and has no module dependencies.
    Its only job is to get a working RelaxedIT.Update module running in pwsh 7, so a broken release,
    a missing pwsh or a damaged module folder can heal itself without anybody visiting the PC.

      1. pwsh 7 missing          -> install via choco, fallback winget
      2. newest RelaxedIT.Update -> test import in a separate pwsh process
         broken                  -> fall back to the next older installed version (N-1)
      3. no version works        -> reinstall RelaxedIT + RelaxedIT.Update from the PowerShell Gallery
      4. hand over               -> pwsh: Import-Module RelaxedIT.Update -RequiredVersion X; RelaxedIT.Update.Task

    Keep this file small and boring. It is copied to C:\ProgramData\RelaxedIT\bootstrap.ps1 by the installer
    and only replaced when the module ships a higher "BootstrapVersion" that parses cleanly.

.NOTES
    Exit codes (= "Last Run Result" in the Task Scheduler):
      0 = ok, 1 = task finished with errors (failed apps / broken step), 2 = no working module or patching failed,
      3 = no pwsh, 4 = task crashed (exception)
#>
[CmdletBinding()]
param (
    [string]$Root = (Join-Path $env:ProgramData "RelaxedIT"),
    [int]$ImportTimeoutSeconds = 300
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

function Repair-Pwsh
{
    $choco = Join-Path $env:ProgramData "chocolatey\bin\choco.exe"
    if (Test-Path -Path $choco)
    {
        Write-BootstrapLog "[REPAIR] pwsh missing -> choco install pwsh"
        & $choco install pwsh -y --no-progress | Out-Null
    }
    if (-not (Get-PwshPath))
    {
        $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
        if ($winget)
        {
            Write-BootstrapLog "[REPAIR] pwsh missing -> winget install Microsoft.PowerShell"
            & $winget.Source install --id Microsoft.PowerShell --exact --silent --scope machine --accept-source-agreements --accept-package-agreements | Out-Null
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
            try { $p.Kill() } catch { }
            return -1
        }
    }
    else
    {
        $p.WaitForExit()
    }
    return $p.ExitCode
}

function Get-UpdateModuleVersions
{
    # every installed RelaxedIT.Update version, newest first
    # PS 5.1 does not see pwsh 7's module folder (Program Files\PowerShell\Modules), where the self update installs.
    # So read both machine wide folders from disk as well.
    $versions = @()
    $versions += @(Get-Module -ListAvailable -Name "RelaxedIT.Update" -ErrorAction SilentlyContinue | ForEach-Object { $_.Version })
    foreach ($r in @((Join-Path $env:ProgramFiles "WindowsPowerShell\Modules"), (Join-Path $env:ProgramFiles "PowerShell\Modules")))
    {
        $base = Join-Path $r "RelaxedIT.Update"
        if (-not (Test-Path -Path $base)) { continue }
        foreach ($dir in @(Get-ChildItem -Path $base -Directory -ErrorAction SilentlyContinue))
        {
            $v = $null
            if ([version]::TryParse($dir.Name, [ref]$v) -and (Test-Path -Path (Join-Path $dir.FullName "RelaxedIT.Update.psd1")))
            {
                $versions += $v
            }
        }
    }
    return @($versions | Sort-Object -Descending -Unique | ForEach-Object { $_.ToString() })
}

function Find-WorkingVersion
{
    param ([string]$Pwsh)
    foreach ($v in (Get-UpdateModuleVersions))
    {
        $test = "try { Import-Module RelaxedIT -ErrorAction Stop; Import-Module RelaxedIT.Update -RequiredVersion '$v' -Force -ErrorAction Stop; " +
                "if (-not (Get-Command RelaxedIT.Update.Task -ErrorAction Stop)) { exit 1 }; exit 0 } catch { exit 1 }"
        $rc = Invoke-Pwsh -Pwsh $Pwsh -Command $test -TimeoutSeconds $ImportTimeoutSeconds
        if ($rc -eq 0)
        {
            return $v
        }
        Write-BootstrapLog "[WRN] RelaxedIT.Update $v does not import (rc $rc) -> trying older version"
    }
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
        Install-Module -Name RelaxedIT -Scope AllUsers -Force -AllowClobber -ErrorAction Stop
        Install-Module -Name RelaxedIT.Update -Scope AllUsers -Force -AllowClobber -ErrorAction Stop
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

Write-BootstrapLog "[RUN] RelaxedIT.Update $version -> RelaxedIT.Update.Task"
# RelaxedIT.Update.Task returns 0/1/2 (newer versions); older versions return nothing -> 0
$run = "Import-Module RelaxedIT.Update -RequiredVersion '$version' -Force -ErrorAction Stop; " +
       "`$r = @(RelaxedIT.Update.Task) | Where-Object { `$_ -is [int] } | Select-Object -Last 1; if (`$null -eq `$r) { `$r = 0 }"
$rc = Invoke-Pwsh -Pwsh $pwsh -Command ("try { $run; exit `$r } catch { Write-Error `$_; exit 4 }")
$meaning = switch ($rc) { 0 { "ok" } 1 { "finished with errors" } 2 { "patching failed" } 4 { "task crashed" } default { "unexpected" } }
Write-BootstrapLog "[DONE] RelaxedIT.Update.Task rc $rc ($meaning)"

# bootstrap logs are monthly files, keep ~1 year
Get-ChildItem -Path $logDir -Filter "bootstrap_*.log" -File -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-400) } |
    Remove-Item -Force -ErrorAction SilentlyContinue

exit $rc
