<#
.SYNOPSIS
    RelaxedIT one click install. Safe to run again (idempotent).

.DESCRIPTION
    1. needs admin: restarts itself elevated (UAC) if necessary, aborts cleanly if UAC is declined
    2. TLS 1.2, NuGet provider, current PowerShellGet (fresh Windows PowerShell 5.1 would otherwise prompt and hang)
    3. installs RelaxedIT + RelaxedIT.Update for AllUsers (the SYSTEM task cannot see CurrentUser modules)
    4. optional: -Ring 0 for admin/test PCs (get new RelaxedIT releases immediately), default ring 1 = 48 h delay
    5. RelaxedIT.Resources.OneclickInstall: choco, pwsh 7, all modules, folder ACL, bootstrap, scheduled task
    6. smoke test, summary, exit code (0 = ok, 1 = failed)
    Telemetry is on by default (anonymous: random install id, version, ring, PowerShell/Windows build, patch counters).
    -NoTelemetry switches it off on this PC, later: Set-RelaxedITClientConfig -Telemetry off

.EXAMPLE
    # one liner (default ring 1)
    Set-ExecutionPolicy Bypass -Scope Process -Force; [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor 3072; iex ((New-Object System.Net.WebClient).DownloadString('https://raw.githubusercontent.com/josy1024/RelaxedIT/refs/heads/main/install.ps1'))

.EXAMPLE
    # admin / test PC (ring 0)
    & ([scriptblock]::Create((New-Object System.Net.WebClient).DownloadString('https://raw.githubusercontent.com/josy1024/RelaxedIT/refs/heads/main/install.ps1'))) -Ring 0

.EXAMPLE
    # local file, e.g. Windows Sandbox or software deployment
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Ring 1

.EXAMPLE
    # without telemetry
    & ([scriptblock]::Create((New-Object System.Net.WebClient).DownloadString('https://raw.githubusercontent.com/josy1024/RelaxedIT/refs/heads/main/install.ps1'))) -NoTelemetry
#>
[CmdletBinding()]
param (
    [ValidateSet(-1, 0, 1)]
    [int]$Ring = -1,
    [switch]$NoElevate,
    [switch]$NoTelemetry,
    [switch]$Pause
)

$InstallUrl = "https://raw.githubusercontent.com/josy1024/RelaxedIT/refs/heads/main/install.ps1"

function Write-Step
{
    # modules are not loaded yet, so Write-Host instead of Write-RelaxedIT
    param ([string]$Text, [string]$Color = "Cyan")
    Write-Host ("[RelaxedIT] " + $Text) -ForegroundColor $Color
}

function Invoke-WithRetry
{
    param ([scriptblock]$Script, [string]$Name, [int]$Attempts = 3)
    for ($i = 1; $i -le $Attempts; $i++)
    {
        try
        {
            & $Script
            return
        }
        catch
        {
            if ($i -ge $Attempts) { throw }
            Write-Step "$Name failed (try $i/$Attempts): $($_.Exception.Message) - retry in $($i * 10) s" "Yellow"
            Start-Sleep -Seconds ($i * 10)
        }
    }
}

function Invoke-RelaxedITInstall
{
    Set-ExecutionPolicy Bypass -Scope Process -Force
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor 3072

    # --- 1. admin
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin)
    {
        if ($NoElevate)
        {
            Write-Step "Administrator rights required. Install aborted." "Red"
            return 1
        }
        Write-Step "Administrator rights required -> restarting elevated (UAC) ..."
        $tmp = Join-Path $env:TEMP "RelaxedIT-install.ps1"
        if ($PSCommandPath)
        {
            Copy-Item -Path $PSCommandPath -Destination $tmp -Force
        }
        else
        {
            (New-Object System.Net.WebClient).DownloadFile($InstallUrl, $tmp)
        }
        $argList = "-NoProfile -ExecutionPolicy Bypass -File `"$tmp`" -NoElevate -Pause"
        if ($Ring -ge 0) { $argList += " -Ring $Ring" }
        if ($NoTelemetry) { $argList += " -NoTelemetry" }
        try
        {
            $p = Start-Process -FilePath (Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe") -Verb RunAs -ArgumentList $argList -Wait -PassThru -ErrorAction Stop
            return $p.ExitCode
        }
        catch
        {
            Write-Step "UAC declined or elevation failed. Nothing was installed." "Red"
            return 1
        }
    }

    # --- 2. package management prerequisites
    Write-Step "PowerShell $($PSVersionTable.PSVersion) on $env:COMPUTERNAME - checking prerequisites"
    $nuget = Get-PackageProvider -ListAvailable -Name NuGet -ErrorAction SilentlyContinue | Where-Object { $_.Version -ge [version]"2.8.5.201" }
    if (-not $nuget)
    {
        Write-Step "installing NuGet package provider"
        Invoke-WithRetry -Name "NuGet provider" { Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope AllUsers -ErrorAction Stop | Out-Null }
    }
    $psget = Get-Module -ListAvailable -Name PowerShellGet | Where-Object { $_.Version -ge [version]"2.2.5" }
    if (-not $psget)
    {
        Write-Step "installing current PowerShellGet (used from the next session on)"
        try
        {
            Invoke-WithRetry -Name "PowerShellGet" { Install-Module -Name PowerShellGet -MinimumVersion 2.2.5 -Force -AllowClobber -Scope AllUsers -ErrorAction Stop }
        }
        catch
        {
            Write-Step "PowerShellGet update failed, continuing with the built in one: $($_.Exception.Message)" "Yellow"
        }
    }

    # --- 3. RelaxedIT modules (AllUsers only)
    foreach ($m in @("RelaxedIT", "RelaxedIT.Update"))
    {
        Write-Step "installing $m"
        Invoke-WithRetry -Name $m { Install-Module -Name $m -Scope AllUsers -Force -AllowClobber -ErrorAction Stop }
    }
    Import-Module RelaxedIT -Force -ErrorAction Stop
    Import-Module RelaxedIT.Update -Force -ErrorAction Stop

    # --- 4. ring
    if ($Ring -ge 0)
    {
        Set-RelaxedITClientConfig -Ring $Ring
    }

    # --- 4b. telemetry (on by default, a setting already in relaxedit.json stays as it is)
    $setCfg = Get-Command Set-RelaxedITClientConfig -ErrorAction SilentlyContinue
    $canTelemetry = $setCfg -and $setCfg.Parameters.ContainsKey("Telemetry")
    if ($NoTelemetry -and $canTelemetry)
    {
        Set-RelaxedITClientConfig -Telemetry off
    }
    if ($canTelemetry)
    {
        $on = Test-RelaxedITTelemetryEnabled -Config (Get-RelaxedITClientConfig)
        if ($on)
        {
            Write-Step "Telemetry ON (anonymous: random install id, version, patch counters, no computer/user name). Off: Set-RelaxedITClientConfig -Telemetry off"
        }
        else
        {
            Write-Step "Telemetry off."
        }
    }

    # --- 5. everything else + smoke test
    $ok = RelaxedIT.Resources.OneclickInstall -Scope AllUsers

    $azlog = Join-Path $env:ProgramData "RelaxedIT\azlog.json"
    Write-Step "Azure logging: edit ""$azlog"" or run RelaxedIT.AzLog.AddToken"
    if ($ok)
    {
        Write-Step "Install finished successfully." "Green"
        return 0
    }
    Write-Step "Install finished WITH ERRORS - see the red lines above and C:\ProgramData\RelaxedIT\logs" "Red"
    return 1
}

$exitCode = 1
try
{
    $exitCode = Invoke-RelaxedITInstall
}
catch
{
    Write-Step "Install failed: $($_.Exception.Message)" "Red"
    $exitCode = 1
}

if ($Pause)
{
    Read-Host "Press Enter to close"
}

if ($PSCommandPath)
{
    exit $exitCode
}
# started via iex: never "exit", that would close the user's console
$global:LASTEXITCODE = $exitCode
