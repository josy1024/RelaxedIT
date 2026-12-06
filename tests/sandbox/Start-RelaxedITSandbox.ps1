<#
.SYNOPSIS
    End to end test on a fresh Windows: starts Windows Sandbox with this repo mapped read only and runs the installer.

.DESCRIPTION
    Needs Windows 10/11 Pro or Enterprise with the optional feature "Windows Sandbox" enabled:
        Enable-WindowsOptionalFeature -Online -FeatureName Containers-DisposableClientVM -All
    .wsb files need absolute paths, so the .wsb is generated into %TEMP% from this repo location.

    -Source Local   (default) tests the code in this repo (copied as module version 99.0.0, wins over gallery versions)
    -Source Gallery tests what is published right now (plain one click install)

    Result: window inside the sandbox + C:\Users\WDAGUtilityAccount\Desktop\relaxedit-sandbox.log

.EXAMPLE
    .\tests\sandbox\Start-RelaxedITSandbox.ps1
.EXAMPLE
    .\tests\sandbox\Start-RelaxedITSandbox.ps1 -Source Gallery
#>
param (
    [ValidateSet("Local", "Gallery")]
    [string]$Source = "Local"
)

$repo = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$sandboxExe = Join-Path $env:SystemRoot "System32\WindowsSandbox.exe"
if (-not (Test-Path -Path $sandboxExe))
{
    Write-Host "Windows Sandbox is not enabled. As admin: Enable-WindowsOptionalFeature -Online -FeatureName Containers-DisposableClientVM -All" -ForegroundColor Red
    exit 1
}

$wsb = @"
<Configuration>
  <Networking>Enable</Networking>
  <MemoryInMB>4096</MemoryInMB>
  <MappedFolders>
    <MappedFolder>
      <HostFolder>$repo</HostFolder>
      <SandboxFolder>C:\RelaxedIT</SandboxFolder>
      <ReadOnly>true</ReadOnly>
    </MappedFolder>
  </MappedFolders>
  <LogonCommand>
    <Command>powershell.exe -NoProfile -ExecutionPolicy Bypass -NoExit -File C:\RelaxedIT\tests\sandbox\sandbox-install.ps1 -Source $Source</Command>
  </LogonCommand>
</Configuration>
"@

$path = Join-Path $env:TEMP "RelaxedIT-$Source.wsb"
Set-Content -Path $path -Value $wsb -Encoding UTF8
Write-Host "Starting Windows Sandbox ($Source): $path" -ForegroundColor Cyan
Start-Process -FilePath $path
