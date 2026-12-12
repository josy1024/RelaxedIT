<#
.SYNOPSIS
    Runs INSIDE Windows Sandbox (started by Start-RelaxedITSandbox.ps1). Fresh Windows -> one click install ->
    smoke test -> first task run -> summary. Everything is logged to the sandbox desktop.
#>
param (
    [ValidateSet("Local", "Gallery")]
    [string]$Source = "Local",
    [int]$TaskWaitMinutes = 45
)

$repo = "C:\RelaxedIT"
$desktop = [Environment]::GetFolderPath("Desktop")
Start-Transcript -Path (Join-Path $desktop "relaxedit-sandbox.log") -Force | Out-Null
$steps = New-Object System.Collections.Generic.List[object]
function Add-Result([string]$Name, [bool]$Ok, [string]$Detail = "")
{
    $steps.Add([pscustomobject]@{ Step = $Name; Ok = $Ok; Detail = $Detail })
    $color = if ($Ok) { "Green" } else { "Red" }
    Write-Host ("[{0}] {1} {2}" -f $(if ($Ok) { "OK" } else { "FAIL" }), $Name, $Detail) -ForegroundColor $color
}

Write-Host "RelaxedIT sandbox test - source: $Source - $(Get-Date)" -ForegroundColor Cyan

if ($Source -eq "Local")
{
    # repo code as module version 99.0.0 for all users: always newer than anything in the gallery,
    # so install.ps1 / self update keep using it (no downgrade)
    $target = Join-Path $env:ProgramFiles "WindowsPowerShell\Modules"
    $modules = @(Get-Item (Join-Path $repo "RelaxedIT")) + @(Get-ChildItem -Path (Join-Path $repo "src") -Directory)
    foreach ($m in $modules)
    {
        $dst = Join-Path $target "$($m.Name)\99.0.0"
        New-Item -ItemType Directory -Path $dst -Force | Out-Null
        Copy-Item -Path (Join-Path $m.FullName "*") -Destination $dst -Recurse -Force
        $psd1 = Join-Path $dst "$($m.Name).psd1"
        (Get-Content -Path $psd1 -Raw) -replace "ModuleVersion\s*=\s*'[^']+'", "ModuleVersion = '99.0.0'" | Set-Content -Path $psd1 -Encoding UTF8
    }
    Add-Result "local modules copied as 99.0.0" $true "$($modules.Count) modules"
}

# --- one click install (as a file, ring 0)
$install = Start-Process -FilePath powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$repo\install.ps1`" -Ring 0 -NoTelemetry" -Wait -PassThru -NoNewWindow
Add-Result "install.ps1 exit code" ($install.ExitCode -eq 0) "rc $($install.ExitCode)"

# --- installer must be idempotent
$again = Start-Process -FilePath powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$repo\install.ps1`"" -Wait -PassThru -NoNewWindow
Add-Result "install.ps1 second run (idempotent)" ($again.ExitCode -eq 0) "rc $($again.ExitCode)"
# sandbox runs must not show up as real installs; the second run without -NoTelemetry keeps the explicit off
$cfgFile = Join-Path $env:ProgramData "RelaxedIT\relaxedit.json"
$tele = if (Test-Path $cfgFile) { (Get-Content $cfgFile -Raw | ConvertFrom-Json).telemetry } else { $null }
Add-Result "install.ps1 -NoTelemetry kept" ($tele -eq $false) "telemetry=$tele"

# --- smoke test
Import-Module RelaxedIT -Force
Import-Module RelaxedIT.Update -Force
$checks = Test-RelaxedITInstallation -PassThru
foreach ($c in $checks) { if ($c.Level -eq "ERR") { Add-Result "smoke: $($c.Check)" $false $c.Detail } }
Add-Result "smoke test" (@($checks | Where-Object { $_.Level -eq "ERR" }).Count -eq 0)

# --- first task run: started by the installer, wait for it
$taskPath = "\RelaxedIT\"
$taskName = "RelaxedIT Update Task"
$deadline = (Get-Date).AddMinutes($TaskWaitMinutes)
Start-Sleep -Seconds 20
while ((Get-Date) -lt $deadline -and (Get-ScheduledTask -TaskPath $taskPath -TaskName $taskName).State -eq "Running")
{
    Write-Host "  task running ... $(Get-Date -Format HH:mm:ss)"
    Start-Sleep -Seconds 30
}
$info = Get-ScheduledTaskInfo -TaskPath $taskPath -TaskName $taskName
Add-Result "first task run" ($info.LastTaskResult -eq 0) "LastTaskResult $($info.LastTaskResult), $($info.LastRunTime)"

$state = Join-Path $env:ProgramData "RelaxedIT\3rdParty\state.json"
if (Test-Path -Path $state)
{
    $s = Get-Content -Path $state -Raw | ConvertFrom-Json
    Add-Result "3rd party run" ($s.lastRun -ne $null) ("outdated {0}, ok {1}, busy {2}, failed {3}, engines {4}" -f $s.lastRun.outdated, $s.lastRun.ok, $s.lastRun.busy, $s.lastRun.failed, $s.lastRun.engines)
}
else
{
    Add-Result "3rd party run" $false "no state.json"
}
Add-Result "inventory" (Test-Path (Join-Path $env:ProgramData "RelaxedIT\3rdParty\inventory.csv"))

# --- self heal: delete the task, run bootstrap, task must be back
Unregister-ScheduledTask -TaskPath $taskPath -TaskName $taskName -Confirm:$false
$boot = Start-Process -FilePath powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$env:ProgramData\RelaxedIT\bootstrap.ps1`"" -Wait -PassThru -NoNewWindow
Add-Result "self heal re-registers deleted task" ([bool](Get-ScheduledTask -TaskPath $taskPath -TaskName $taskName -ErrorAction SilentlyContinue)) "bootstrap rc $($boot.ExitCode)"

# --- summary
$failed = @($steps | Where-Object { -not $_.Ok })
Write-Host ""
$steps | Format-Table -AutoSize | Out-String | Write-Host
if ($failed.Count -eq 0) { Write-Host "SANDBOX TEST PASSED" -ForegroundColor Green } else { Write-Host "SANDBOX TEST FAILED ($($failed.Count))" -ForegroundColor Red }
Write-Host "Logs: $desktop\relaxedit-sandbox.log, C:\ProgramData\RelaxedIT\logs"
Stop-Transcript | Out-Null
