# RelaxedIT
[![PSGallery Version](https://img.shields.io/powershellgallery/v/RelaxedIT.svg?style=flat&logo=powershell&label=PSGallery%20Version)](https://www.powershellgallery.com/packages/RelaxedIT) [![PSGallery Downloads](https://img.shields.io/powershellgallery/dt/RelaxedIT.svg?style=flat&logo=powershell&label=PSGallery%20Downloads)](https://www.powershellgallery.com/packages/RelaxedIT) [![PowerShell](https://img.shields.io/badge/PowerShell-5.1-blue?style=flat&logo=powershell)](https://www.powershellgallery.com/packages/RelaxedIT) [![PSGallery Platform](https://img.shields.io/powershellgallery/p/RelaxedIT.svg?style=flat&logo=powershell&label=PSGallery%20Platform)](https://www.powershellgallery.com/packages/RelaxedIT)

This module contain Modules and cmdlets to Inventory Devices and Manage 3rd Party Apps

## Table of Contents

- [Release Notes](#Release-Notes)
- [Install](#Install)
- [Module Management (DEV)](#Module-Management)
- [New-Module](#New-Module)

# Release Notes

[CHANGELOG.md](CHANGELOG.md)

# Install

```powershell
Set-ExecutionPolicy Bypass -Scope Process -Force; [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor 3072; iex ((New-Object System.Net.WebClient).DownloadString('https://raw.githubusercontent.com/josy1024/RelaxedIT/refs/heads/main/install.ps1'))
```

Admin / test PC (ring 0, gets new RelaxedIT releases immediately; default ring 1 waits 48 h):

```powershell
& ([scriptblock]::Create((New-Object System.Net.WebClient).DownloadString('https://raw.githubusercontent.com/josy1024/RelaxedIT/refs/heads/main/install.ps1'))) -Ring 0
```

The installer restarts itself elevated if needed, is safe to run again and ends with a smoke test.
Check a client any time with `Import-Module RelaxedIT.Update; Test-RelaxedITInstallation`.
How it works: [docs/spec-3rdparty-patching.md](docs/spec-3rdparty-patching.md)

## Telemetry (opt-in, off by default)

RelaxedIT sends nothing unless you switch it on. If you do, it sends one small message after each 3rd party patch run:
a random install id (`C:\ProgramData\RelaxedIT\installid`), the module version, ring, PowerShell version, Windows build
and the patch counters (outdated / ok / busy / failed). No computer name, no user name, no app list, no IP is stored.
It only helps to plan releases (how many installs, which versions, how often patching works).

```powershell
Set-RelaxedITClientConfig -Telemetry on    # opt-in ("telemetry": true in relaxedit.json)
Set-RelaxedITClientConfig -Telemetry off   # opt-out
Test-RelaxedITTelemetry                     # live test: sends one event as app "relaxedit-test", shows the answer
```

`RELAXEDIT_TELEMETRY=0` (machine environment variable) always switches it off, whatever the config says.
Sending is fire-and-forget with a 3 s timeout, errors are only logged: telemetry never stops or slows the patching.

### Test telemetry

`Test-RelaxedITTelemetry` sends exactly one `start` event right now, without opt-in, and returns `Ok`, `StatusCode`,
`Answer`, `Ms` and the JSON it sent (`Sent`). `Ok` = the worker answered 204.

```powershell
Test-RelaxedITTelemetry                                            # app "relaxedit-test", version of the loaded module
Test-RelaxedITTelemetry -App relaxedit-test -Version 0.1.6-beta    # pretend another version
Test-RelaxedITTelemetry -App relaxedit-3rdparty -Version 0.1.6     # counts as a real install in the dashboard!
Test-RelaxedITTelemetry -Url "http://localhost:8787/v1/event"      # local worker (wrangler dev)
```

* `-App`: a-z, 0-9 and `-`, 2-40 chars. The worker has a list of allowed apps (variable `ALLOWED_APPS`).
  A name that is not on the list comes back as `400 app not allowed`, that is not a client bug.
* `-Version`: like `1.2.3` or `1.2.3-beta`. Anything else is dropped by the worker, the event still counts, version stays empty.
* Use `relaxedit-test` for experiments, so the real numbers (`relaxedit-3rdparty`) stay clean.
* Result: dashboard `https://api.relaxedit-telemetry.workers.dev/dashboard` (token needed), table "per day and app".

What sends what:

* `RelaxedIT.Update.Task`: after each due patch run one `run` event (`Done`, `DoneWithErrors`, `Error`), only with opt-in.
  Skipped runs (not due, other run active) send nothing.
* `RelaxedIT.Update.All` (self update of the modules) sends **no** event of its own. A new version shows up in the
  dashboard with the next patch run (`appVersion` of the `run` event).
* `Test-RelaxedITTelemetry`: one `start` event, manual only.

## Update RelaxedIT by hand

```powershell
Import-Module RelaxedIT.Update; RelaxedIT.Update.All     # admin shell, installs the newest version, removes old ones
# then close this window and open a NEW pwsh / powershell
Get-Module RelaxedIT* -ListAvailable | Select-Object Name, Version
```

Open a new shell instead of `Import-Module RelaxedIT.Update -Force`: `-Force` in the old session only reloads that one module,
`RelaxedIT` (core) and the other modules it already loaded stay on the old version, plus old and new functions get mixed.
A new process loads everything fresh. The scheduled task does the same: the patching always runs in a new pwsh process.

## Tests

```powershell
Invoke-Pester -Path ./tests                      # unit tests (also run by GitHub Actions in pwsh 7 and Windows PowerShell 5.1)
.\tests\sandbox\Start-RelaxedITSandbox.ps1        # end to end on a fresh Windows (Windows Sandbox), repo code
.\tests\sandbox\Start-RelaxedITSandbox.ps1 -Source Gallery   # same with what is published right now
```

## Release

Only via tag, GitHub Actions publishes all modules (`.github/workflows/release.yml`):

```powershell
git tag v0.1.0; git push origin v0.1.0
```

Needs the repository secret `PSGALLERY_API_KEY` (key scoped to `RelaxedIT*`, short lifetime) in the environment `psgallery`.
Run the sandbox test before tagging. Version = tag, the repo manifests are not bumped.

Build and publish go through one script, `build.ps1` (copies to `./out`, sets the version, regenerates `FunctionsToExport`, publishes core first). The pipeline and the local fallback both use it:

```powershell
./build.ps1 -Version 0.1.0            # build only, look at ./out
./build.ps1 -CheckExports             # manifests in sync with the psm1? (also a Pester test)
.\publish.ps1 -Version 0.1.0          # LOCAL FALLBACK: tests + build + publish with $key from vars.ps1, then tag the same version
```

Published to PowershellGallery: https://www.powershellgallery.com/packages?q=relaxedIT

## Module Management

```powershell

just:
 .\publish.ps1


. .\vars.ps1

Install-Module -Name PowerShellGet
New-ModuleManifest -path ./RelaxedIT/RelaxedIT.psd1 -Author "Josef Lahmer" -Description "relaxed IT client management scripts" -RootModule RelaxedIT -ModuleVersion 0.0.1 -PassThru

Update-ModuleManifest -path ./RelaxedIT/RelaxedIT.psd1 -FunctionsToExport Test-RelaxedIT, Get-ColorText
Update-ModuleManifest -Path ./RelaxedIT/RelaxedIT.psd1 -ModuleVersion "0.0.3"



Test-Modulemanifest -path ./RelaxedIT/RelaxedIT.psd1

$env:DOTNET_CLI_UI_LANGUAGE  = "en-US"
Publish-module -path ./RelaxedIT/ -Repository "PSGallery" -Nugetapikey $key

```

### New Module

```powershell
$module="RelaxedIT"
$submodule="3rdParty"
mkdir ./src/$module.$submodule/
New-ModuleManifest -path ./src/$module.$submodule/$module.$submodule.psd1 -Author "Josef Lahmer" -Description "relaxed IT $submodule" -RootModule RelaxedIT.$submodule.psm1 -ModuleVersion 0.0.1

Write-RelaxedIT -LogText  "# $module.$submodule" | out-file -path  ./src/$module.$submodule/$module.$submodule.psm1 -append
Update-ModuleManifest -path ./src/$module.$submodule/$module.$submodule.psd1 -LicenseUri 'https://github.com/josy1024/RelaxedIT/blob/main/LICENSE'
Update-ModuleManifest -path ./src/$module.$submodule/$module.$submodule.psd1 -ProjectUri 'https://github.com/josy1024/RelaxedIT'
Update-ModuleManifest -path ./src/$module.$submodule/$module.$submodule.psd1 -IconUri 'https://raw.githubusercontent.com/josy1024/RelaxedIT/refs/heads/main/img/logo.png'

Test-Modulemanifest -path ./src/$module.$submodule/$module.$submodule.psd1

# TODO: add new modules in RelaxedIT.Update.All!
```

## TESTING

## Debug
* just use function similary
```powershell
    New-Alias -Name "write-relaxedit" -value "write-host"
```