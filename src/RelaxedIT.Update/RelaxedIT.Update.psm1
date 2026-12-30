# RelaxedIT.Update

# ---------------------------------------------------------------------------------------------
# constants
# ---------------------------------------------------------------------------------------------
$script:RelaxedITRoot = if ($env:ProgramData) { Join-Path $env:ProgramData "RelaxedIT" } else { Join-Path ([System.IO.Path]::GetTempPath()) "RelaxedIT" }
# order matters: core + RelaxedIT.Update first ("self first"), then the rest. When a newer RelaxedIT.Update was installed,
# RelaxedIT.Update.All hands the rest over to that new version (its module list, its fixes), see Invoke-RelaxedITUpdateHandover
$script:RelaxedITSelfModules = @("RelaxedIT", "RelaxedIT.Update")
$script:RelaxedITModules = @("RelaxedIT", "RelaxedIT.Update", "RelaxedIT.Tools", "RelaxedIT.AzLog", "RelaxedIT.3rdParty", "RelaxedIT.EnergySaver", "RelaxedIT.Search", "RelaxedIT.ConsoleMenu")
$script:RelaxedITTaskName = "RelaxedIT Update Task"
$script:RelaxedITTaskPath = "\RelaxedIT\"
# bump when the task definition changes: self heal re-registers a task with an older tag
$script:RelaxedITTaskTag = "[task-v2]"
# second, tiny SYSTEM task: checks the main task once a day and repairs the update chain (watchdog.ps1, PS 5.1 only)
$script:RelaxedITWatchdogTaskName = "RelaxedIT Watchdog"
$script:RelaxedITWatchdogTaskTag = "[watchdog-v1]"
# must stay above the sum of the step timeouts (self update + resources + patch 120 min + drivers 20 min)
$script:RelaxedITTaskLimitHours = 4

function Test-RelaxedIT.Update
{
    Write-RelaxedIT -logtext "Test-RelaxedIT.Update v0.0.99"
}

# ---------------------------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------------------------
function Get-RelaxedITPwshPath
{
    <#
    .SYNOPSIS
        Full path to pwsh 7. Never rely on PATH: right after "choco install pwsh" the current process still has the old PATH.
    #>
    if ($env:ProgramFiles)
    {
        $default = Join-Path $env:ProgramFiles "PowerShell\7\pwsh.exe"
        if (Test-Path -Path $default)
        {
            return $default
        }
    }
    $cmd = Get-Command pwsh -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd)
    {
        return $cmd.Source
    }
    return $null
}

function Get-RelaxedITChocoPath
{
    if ($env:ProgramData)
    {
        $default = Join-Path $env:ProgramData "chocolatey\bin\choco.exe"
        if (Test-Path -Path $default)
        {
            return $default
        }
    }
    $cmd = Get-Command choco -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd)
    {
        return $cmd.Source
    }
    return $null
}

function Get-RelaxedITWingetExePath
{
    <#
    .SYNOPSIS
        winget.exe also for SYSTEM (only on the PATH of normal users): newest DesktopAppInstaller folder in WindowsApps.
        Own copy on purpose: installing pwsh must not depend on RelaxedIT.3rdParty (Get-RelaxedITWingetPath).
    #>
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

function Get-RelaxedITWindowsPowerShellPath
{
    <#
    .SYNOPSIS
        Full path to Windows PowerShell 5.1 (always there on Windows 10/11), $null elsewhere (Linux CI).
        Fallback shell when pwsh 7 is missing: self update and import tests still work, so a client never gets stuck.
    #>
    if ($env:SystemRoot)
    {
        $p = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
        if (Test-Path -Path $p) { return $p }
    }
    return $null
}

function Test-RelaxedITManifestDesktop
{
    <#
    .SYNOPSIS
        $true when a module manifest allows Windows PowerShell 5.1 (PowerShellVersion below 6, CompatiblePSEditions
        empty or with Desktop). AzLog and EnergySaver need pwsh 7, their import cannot be tested in 5.1.
    #>
    param (
        [Parameter(Mandatory = $true)][string]$Path
    )
    try
    {
        $data = Import-PowerShellDataFile -Path $Path -ErrorAction Stop
    }
    catch
    {
        return $false
    }
    if ($data.PowerShellVersion)
    {
        $v = $null
        if ([version]::TryParse([string]$data.PowerShellVersion, [ref]$v) -and $v.Major -ge 6) { return $false }
    }
    $editions = @($data.CompatiblePSEditions | Where-Object { $_ })
    if ($editions.Count -gt 0 -and ($editions -notcontains "Desktop")) { return $false }
    return $true
}

function Install-RelaxedITPwsh
{
    <#
    .SYNOPSIS
        Installs pwsh 7: choco, then winget, then the MSI straight from the PowerShell GitHub release.
        Every try logs its exit code (before: choco output went to Out-Null, a failed install was invisible).
        Returns the pwsh path or $null.
    .EXAMPLE
        Install-RelaxedITPwsh -Method msi
    #>
    param (
        [ValidateSet("choco", "winget", "msi")]
        [string[]]$Method = @("choco", "winget", "msi")
    )
    $pwsh = Get-RelaxedITPwshPath
    if ($pwsh) { return $pwsh }

    if ($Method -contains "choco")
    {
        $choco = Get-RelaxedITChocoPath
        if ($choco)
        {
            # choco still lists pwsh (old install, pwsh removed later): "install" just says "already installed" and
            # ends after 2 s without pwsh. Then --force.
            $chocoArgs = @("install", "pwsh", "-y", "--no-progress")
            $chocoLib = Join-Path (Split-Path -Path (Split-Path -Path $choco -Parent) -Parent) "lib\pwsh"
            if (Test-Path -Path $chocoLib)
            {
                $chocoArgs += "--force"
                Write-RelaxedIT -logtext "[INF] choco lists pwsh as installed, but pwsh.exe is missing -> reinstall with --force"
            }
            Write-RelaxedIT -logtext "[INF] installing pwsh 7 via choco"
            $out = @(& $choco @chocoArgs 2>&1)
            $rc = $LASTEXITCODE
            $pwsh = Get-RelaxedITPwshPath
            if ($pwsh) { Write-RelaxedIT -logtext "[OK] pwsh 7 installed via choco (rc $rc): ""$pwsh"""; return $pwsh }
            Write-RelaxedIT -logtext "[WRN] choco install pwsh failed (rc $rc), last lines (full log: C:\ProgramData\chocolatey\logs\chocolatey.log):" -ForegroundColor Yellow
            foreach ($line in @($out | Select-Object -Last 8)) { Write-RelaxedIT -logtext ("      " + $line) -ForegroundColor Yellow }
        }
        else
        {
            Write-RelaxedIT -logtext "[WRN] choco missing, skipping choco for pwsh 7" -ForegroundColor Yellow
        }
    }

    if ($Method -contains "winget")
    {
        $winget = Get-RelaxedITWingetExePath
        if ($winget)
        {
            Write-RelaxedIT -logtext "[INF] installing pwsh 7 via winget ($winget)"
            $rc = -1
            try
            {
                $out = @(& $winget install --id Microsoft.PowerShell --exact --silent --scope machine --accept-source-agreements --accept-package-agreements 2>&1)
                $rc = $LASTEXITCODE
            }
            catch { $out = @("could not start: $($_.Exception.Message)") } # the MSI below must still get its chance
            $pwsh = Get-RelaxedITPwshPath
            if ($pwsh) { Write-RelaxedIT -logtext "[OK] pwsh 7 installed via winget (rc $rc): ""$pwsh"""; return $pwsh }
            Write-RelaxedIT -logtext "[WRN] winget install Microsoft.PowerShell failed (rc $rc): $((@($out | Select-Object -Last 3)) -join ' | ')" -ForegroundColor Yellow
        }
        else
        {
            Write-RelaxedIT -logtext "[WRN] winget not found, skipping winget for pwsh 7" -ForegroundColor Yellow
        }
    }

    if ($Method -contains "msi")
    {
        try
        {
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor 3072
            $arch = switch ("$env:PROCESSOR_ARCHITECTURE") { "ARM64" { "arm64" } "x86" { if ($env:PROCESSOR_ARCHITEW6432) { "x64" } else { "x86" } } default { "x64" } }
            $release = Invoke-RestMethod -Uri "https://api.github.com/repos/PowerShell/PowerShell/releases/latest" -UseBasicParsing -ErrorAction Stop
            $asset = @($release.assets | Where-Object { $_.name -match "^PowerShell-[\d\.]+-win-$arch\.msi$" }) | Select-Object -First 1
            if (-not $asset) { throw "no win-$arch MSI in release $($release.tag_name)" }
            $msi = Join-Path ([System.IO.Path]::GetTempPath()) $asset.name
            Write-RelaxedIT -logtext "[INF] installing pwsh 7 via MSI $($asset.name) from GitHub"
            (New-Object System.Net.WebClient).DownloadFile($asset.browser_download_url, $msi)
            $msiLog = Join-Path ([System.IO.Path]::GetTempPath()) "RelaxedIT-pwsh-msi.log"
            $p = Start-Process -FilePath "msiexec.exe" -ArgumentList "/i `"$msi`" /qn /norestart ADD_PATH=1 /l*v `"$msiLog`"" -Wait -PassThru -ErrorAction Stop
            Remove-Item -Path $msi -Force -ErrorAction SilentlyContinue
            $pwsh = Get-RelaxedITPwshPath
            if ($pwsh) { Write-RelaxedIT -logtext "[OK] pwsh 7 installed via MSI (rc $($p.ExitCode)): ""$pwsh"""; return $pwsh }
            Write-RelaxedIT -logtext "[WRN] pwsh MSI install failed (rc $($p.ExitCode)), log: ""$msiLog""" -ForegroundColor Yellow
        }
        catch
        {
            Write-RelaxedIT -logtext "[WRN] pwsh MSI install failed: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
    Write-RelaxedIT -logtext "[ERR] pwsh 7 could not be installed ($($Method -join ', ')). Self update keeps working in Windows PowerShell 5.1, patching needs pwsh." -ForegroundColor Red
    return $null
}

function Get-RelaxedITClientConfig
{
    <#
    .SYNOPSIS
        Local client settings from C:\ProgramData\RelaxedIT\relaxedit.json, merged over safe defaults.
    .DESCRIPTION
        ring               0 = gets new RelaxedIT versions immediately (admin/test PCs), 1 = delayed (default, customers)
        ringDelayHours     minimum age of a PowerShell Gallery release before ring 1 installs it (default 48)
        moduleUpdateHours  how often the RelaxedIT modules update themselves (default 72)
        patchIntervalHours how often 3rd party apps get patched (default 8)
        disabledSteps      task steps to skip by name, e.g. ["driver updates"] (see Get-RelaxedITTaskStep, default none)
        reporters          where a run gets reported, read from run.json (see Send-RelaxedITRunReport, default ["azlog"])
        telemetry          anonymous usage numbers (random install id, version, patch counters), default true (opt-out).
                           Only an explicit false switches it off: Set-RelaxedITClientConfig -Telemetry off,
                           or env RELAXEDIT_TELEMETRY=0 (machine level), which always wins
        telemetryUrl       endpoint for telemetry (default: the RelaxedIT Cloudflare worker)
    #>
    [CmdletBinding()]
    param (
        [string]$Path = (Join-Path $script:RelaxedITRoot "relaxedit.json")
    )

    $cfg = [ordered]@{
        ring               = 1
        ringDelayHours     = 48
        moduleUpdateHours  = 72
        patchIntervalHours = 8
        disabledSteps      = @()
        reporters          = @("azlog")
        telemetry          = $true
        telemetryUrl       = $script:RelaxedITTelemetryUrl
    }

    if (Test-Path -Path $Path)
    {
        try
        {
            $json = Get-Content -Path $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            foreach ($p in $json.PSObject.Properties)
            {
                $cfg[$p.Name] = $p.Value
            }
        }
        catch
        {
            Write-RelaxedIT -logtext "[WRN] Get-RelaxedITClientConfig: ""$Path"" unreadable, using defaults: $($_.Exception.Message)"
        }
    }
    return [pscustomobject]$cfg
}

function Set-RelaxedITClientConfig
{
    <#
    .SYNOPSIS
        Writes single values to relaxedit.json, keeps the rest. Example: Set-RelaxedITClientConfig -Ring 0
        Telemetry (on by default) switch off / on again: Set-RelaxedITClientConfig -Telemetry off|on
    #>
    [CmdletBinding()]
    param (
        [ValidateRange(0, 1)]
        [int]$Ring = -1,
        [int]$RingDelayHours = -1,
        [ValidateSet("on", "off")]
        [string]$Telemetry,
        [string]$Path = (Join-Path $script:RelaxedITRoot "relaxedit.json")
    )

    $current = [ordered]@{}
    if (Test-Path -Path $Path)
    {
        try
        {
            $json = Get-Content -Path $Path -Raw | ConvertFrom-Json
            foreach ($p in $json.PSObject.Properties) { $current[$p.Name] = $p.Value }
        }
        catch { }
    }
    if ($Ring -ge 0) { $current["ring"] = $Ring }
    if ($RingDelayHours -ge 0) { $current["ringDelayHours"] = $RingDelayHours }
    if ($Telemetry) { $current["telemetry"] = ($Telemetry -eq "on") }

    $dir = Split-Path -Path $Path
    if (-not (Test-Path -Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    ([pscustomobject]$current) | ConvertTo-Json | Set-Content -Path $Path -Encoding UTF8
    Write-RelaxedIT -logtext "[INF] client config written: ""$Path"" ring=$($current["ring"]) telemetry=$($current["telemetry"])"
}

function New-RelaxedITStepError
{
    <#
    .SYNOPSIS
        Exception for a failed step with a cause (1-98). Error code = code of the step + cause, see docs/step-error-codes.md.
        Use it as: throw (New-RelaxedITStepError -Cause 10 -Message "...")
    #>
    param (
        [Parameter(Mandatory = $true)][ValidateRange(1, 98)][int]$Cause,
        [Parameter(Mandatory = $true)][string]$Message
    )
    $e = New-Object System.InvalidOperationException($Message)
    $e.Data["RelaxedITCause"] = $Cause
    return $e
}

function Assert-RelaxedITChildExitCode
{
    <#
    .SYNOPSIS
        Throws when a child process of a step failed: cause 10 = killed after the timeout, 20 = any other exit code.
    #>
    param ([string]$Name, [int]$ExitCode)
    if ($ExitCode -eq 0) { return }
    if ($ExitCode -eq -1) { throw (New-RelaxedITStepError -Cause 10 -Message "$Name hit the timeout and was killed") }
    throw (New-RelaxedITStepError -Cause 20 -Message "$Name failed, exit code $ExitCode")
}

function Invoke-RelaxedITStep
{
    <#
    .SYNOPSIS
        Runs one step in its own try/catch so a broken step never stops the next one.
        A step is "ok" only when it did not throw: a step that notices a problem has to throw.
    #>
    param (
        [string]$Name,
        [scriptblock]$Script,
        # passed to the script block, e.g. the task context of RelaxedIT.Update.Task
        [object[]]$ArgumentList = @(),
        # telemetry name (counter "err<Key>") and code of the step (100, 200, ...). Empty = not reported (installer steps)
        [string]$Key,
        [int]$Code = 0
    )
    $errCode = 0
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $status = "ok"
    $errText = $null
    try
    {
        Write-RelaxedIT -logtext "[STEP] $Name"
        & $Script @ArgumentList
    }
    catch
    {
        # counted, so RelaxedIT.Update.Task can report "finished with errors" (exit code) instead of always 0
        $script:RelaxedITStepErrors++
        $status = "error"
        $errText = "" + $_.Exception.Message
        if ($Code -gt 0)
        {
            # 99 = unexpected error, nobody gave it a cause
            $cause = $_.Exception.Data["RelaxedITCause"]
            $errCode = $Code + $(if ($cause) { [int]$cause } else { 99 })
        }
        Write-RelaxedIT -logtext "[ERR] step ""$Name""$(if ($errCode) { " (code $errCode)" }): $($_.Exception.Message)" -ForegroundColor Red
        Write-RelaxedIT -logtext ("" + $_.ScriptStackTrace) -ForegroundColor Red
    }
    finally
    {
        # inside a task run: every step lands in run.json
        Add-RelaxedITRunStep -Name $Name -Status $status -Seconds $watch.Elapsed.TotalSeconds -ErrorText $errText -Code $errCode
        if ($Key) { $script:RelaxedITStepCodes[$Key] = $errCode }
    }
}
$script:RelaxedITStepErrors = 0
# step key -> error code of this run (0 = ok), only steps that really ran. Reset by RelaxedIT.Update.Task
$script:RelaxedITStepCodes = @{}

function Invoke-RelaxedITChildProcess
{
    <#
    .SYNOPSIS
        Runs a command in a fresh pwsh process, waits with timeout, kills the whole tree on timeout.
        Returns the exit code (0 = ok), -1 on timeout.
    #>
    param (
        [Parameter(Mandatory = $true)]
        [string]$Command,
        [int]$TimeoutMinutes = 60,
        [string]$Name = "child",
        # no pwsh 7 -> run in Windows PowerShell 5.1 instead of failing (self update, import tests)
        [switch]$AllowWindowsPowerShell
    )

    $pwsh = Get-RelaxedITPwshPath
    if (-not $pwsh -and $AllowWindowsPowerShell)
    {
        $pwsh = Get-RelaxedITWindowsPowerShellPath
        if ($pwsh) { Write-RelaxedIT -logtext "[INF] $Name runs in Windows PowerShell 5.1 (pwsh 7 missing)" }
    }
    if (-not $pwsh)
    {
        throw "pwsh 7 not found"
    }
    # only a terminating error (throw / -ErrorAction Stop) gives exit 1. Non terminating errors and native exit codes
    # inside $Command do not: commands that must fail the step have to throw.
    $wrapped = "try { $Command; exit 0 } catch { Write-Error `$_; exit 1 }"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($wrapped))

    $p = Start-Process -FilePath $pwsh -ArgumentList "-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded" -PassThru -WindowStyle Hidden
    $null = $p.Handle # needed so ExitCode is populated
    if (-not $p.WaitForExit($TimeoutMinutes * 60 * 1000))
    {
        Write-RelaxedIT -logtext "[ERR] $Name did not finish within $TimeoutMinutes min -> killing process tree" -ForegroundColor Red
        try { $p.Kill($true) } catch { try { $p.Kill() } catch { } }
        return -1
    }
    Write-RelaxedIT -logtext "[INF] $Name finished with exit code $($p.ExitCode)"
    return $p.ExitCode
}

# ---------------------------------------------------------------------------------------------
# self update of the RelaxedIT modules
# ---------------------------------------------------------------------------------------------
function Select-RelaxedITModuleVersion
{
    <#
    .SYNOPSIS
        Picks the newest gallery version a client is allowed to install.
    .DESCRIPTION
        Ring 0 takes the newest release. Ring 1 only takes releases that are at least -DelayHours old,
        so a broken or malicious release hits the admin PCs first and can be pulled before customers get it.
        Prerelease versions (not parseable as [version]) are ignored.
    .EXAMPLE
        Select-RelaxedITModuleVersion -Candidates (Find-Module RelaxedIT -AllVersions) -Ring 1 -DelayHours 48
    #>
    param (
        [object[]]$Candidates,
        [int]$Ring = 1,
        [int]$DelayHours = 48,
        [datetime]$Now = (Get-Date)
    )

    $minAgeHours = if ($Ring -le 0) { 0 } else { $DelayHours }
    $eligible = foreach ($c in @($Candidates))
    {
        if ($null -eq $c) { continue }
        $parsed = $null
        if (-not [version]::TryParse([string]$c.Version, [ref]$parsed)) { continue }
        if ($minAgeHours -gt 0)
        {
            if (-not $c.PublishedDate) { continue }
            if (($Now - [datetime]$c.PublishedDate).TotalHours -lt $minAgeHours) { continue }
        }
        [pscustomobject]@{ Version = $parsed; PublishedDate = $c.PublishedDate }
    }
    return ($eligible | Sort-Object -Property Version -Descending | Select-Object -First 1)
}

function Test-RelaxedITModuleImport
{
    <#
    .SYNOPSIS
        Imports one module version in a separate process. $true when it loads, $false when it does not,
        $null when it cannot be tested here (pwsh 7 missing and the module needs pwsh 7).
    .DESCRIPTION
        pwsh 7 when present. Without pwsh: Windows PowerShell 5.1 for modules that allow 5.1, so a client without pwsh
        can still update itself. $null must never mark a version as bad (that would block a good release for good).
    #>
    param (
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Version
    )
    if (-not (Get-RelaxedITPwshPath))
    {
        $installed = Get-RelaxedITInstalledModuleVersion -Name $Name | Where-Object { $_.Version.ToString() -eq $Version } | Select-Object -First 1
        $psd1 = if ($installed) { Join-Path $installed.Path "$Name.psd1" } else { $null }
        if (-not $psd1 -or -not (Test-Path -Path $psd1) -or -not (Get-RelaxedITWindowsPowerShellPath)) { return $null }
        if (-not (Test-RelaxedITManifestDesktop -Path $psd1)) { return $null }
        # 5.1 does not search Program Files\PowerShell\Modules: import by path, core module first (RequiredModules)
        $core = if ($Name -ne "RelaxedIT") { Get-RelaxedITModuleManifest -Name "RelaxedIT" } else { $null }
        $cmd = ""
        if ($core) { $cmd += "Import-Module -Name '$core' -Force -ErrorAction Stop; " }
        $cmd += "Import-Module -Name '$psd1' -Force -ErrorAction Stop"
        $code = Invoke-RelaxedITChildProcess -Name "import-test $Name $Version (5.1)" -TimeoutMinutes 10 -AllowWindowsPowerShell -Command $cmd
        return ($code -eq 0)
    }
    $code = Invoke-RelaxedITChildProcess -Name "import-test $Name $Version" -TimeoutMinutes 10 `
        -Command "Import-Module -Name '$Name' -RequiredVersion '$Version' -Force -ErrorAction Stop"
    return ($code -eq 0)
}

function Get-RelaxedITModuleRoot
{
    <#
    .SYNOPSIS
        Machine wide module folders. Windows PowerShell 5.1 (install.ps1, bootstrap) installs to WindowsPowerShell\Modules,
        pwsh 7 (the update task) to PowerShell\Modules. Both must be looked at, Get-InstalledModule only sees its own edition.
    #>
    $roots = @()
    if ($env:ProgramFiles)
    {
        $roots += (Join-Path $env:ProgramFiles "WindowsPowerShell\Modules")
        $roots += (Join-Path $env:ProgramFiles "PowerShell\Modules")
    }
    return @($roots | Where-Object { Test-Path -Path $_ })
}

function Get-RelaxedITInstalledModuleVersion
{
    <#
    .SYNOPSIS
        Every installed version folder of a module in the machine wide roots, newest first.
        Reads the file system, so it also finds versions without PowerShellGet metadata and from the other PowerShell edition.
    #>
    param (
        [Parameter(Mandatory = $true)][string]$Name,
        [string[]]$Root = (Get-RelaxedITModuleRoot)
    )
    $found = @()
    foreach ($r in $Root)
    {
        $base = Join-Path $r $Name
        if (-not (Test-Path -Path $base)) { continue }
        foreach ($dir in @(Get-ChildItem -Path $base -Directory -ErrorAction SilentlyContinue))
        {
            $v = $null
            if ([version]::TryParse($dir.Name, [ref]$v))
            {
                $found += [pscustomobject]@{ Name = $Name; Version = $v; Path = $dir.FullName }
            }
        }
    }
    return @($found | Sort-Object -Property Version -Descending)
}

function Get-RelaxedITModuleManifest
{
    <#
    .SYNOPSIS
        Full path of the newest installed <Name>.psd1 in both machine wide roots, $null if none.
    .DESCRIPTION
        Windows PowerShell 5.1 does not search Program Files\PowerShell\Modules, where the pwsh self update installs.
        Importing by path works in both editions, so 5.1 code (installer, smoke test, notify task) uses this.
    #>
    param (
        [Parameter(Mandatory = $true)][string]$Name,
        [string[]]$Root = (Get-RelaxedITModuleRoot)
    )
    foreach ($v in (Get-RelaxedITInstalledModuleVersion -Name $Name -Root $Root))
    {
        $psd1 = Join-Path $v.Path "$Name.psd1"
        if (Test-Path -Path $psd1) { return $psd1 }
    }
    return $null
}

function Import-RelaxedITModuleNewest
{
    <#
    .SYNOPSIS
        Imports the newest installed version of a RelaxedIT module from either root (by path), falls back to the
        normal module search. Throws when the module cannot be loaded.
    #>
    param (
        [Parameter(Mandatory = $true)][string]$Name
    )
    $psd1 = Get-RelaxedITModuleManifest -Name $Name
    $loaded = @(Get-Module -Name $Name) | Sort-Object -Property Version -Descending | Select-Object -First 1
    if ($loaded)
    {
        # an older version already loaded (e.g. 0.0.83 before the self update) must not hide the new one
        $newest = Get-RelaxedITInstalledModuleVersion -Name $Name | Select-Object -First 1
        if (-not $newest -or $loaded.Version -ge $newest.Version) { return }
        Write-RelaxedIT -logtext "[INF] ""$Name"" $($loaded.Version) loaded, newer $($newest.Version) installed -> re-import"
        Remove-Module -Name $Name -Force -ErrorAction SilentlyContinue
    }
    if ($psd1)
    {
        Import-Module -Name $psd1 -Global -Force -ErrorAction Stop
    }
    else
    {
        Import-Module -Name $Name -Global -ErrorAction Stop
    }
}

function Remove-RelaxedITOldModuleVersion
{
    <#
    .SYNOPSIS
        Keeps the newest -Keep versions (default 2 = current + N-1 as fallback for the bootstrap) and removes the rest,
        in both machine wide roots (WindowsPowerShell + PowerShell). Versions loaded in this session are never removed.
    #>
    param (
        [Parameter(Mandatory = $true)][string]$Name,
        [int]$Keep = 2,
        [string[]]$Root = (Get-RelaxedITModuleRoot)
    )
    $all = @(Get-RelaxedITInstalledModuleVersion -Name $Name -Root $Root)
    $keepVersions = @($all | Select-Object -ExpandProperty Version -Unique | Sort-Object -Descending | Select-Object -First $Keep)
    $loaded = @(Get-Module -Name $Name -ErrorAction SilentlyContinue | ForEach-Object { $_.Version })
    $removed = 0
    foreach ($old in $all)
    {
        if ($keepVersions -contains $old.Version) { continue }
        if ($loaded -contains $old.Version)
        {
            Write-RelaxedIT -logtext "[SKIP] ""$Name"" $($old.Version) is loaded, removing it next run"
            continue
        }
        try
        {
            Remove-Item -Path $old.Path -Recurse -Force -ErrorAction Stop
            Write-RelaxedIT -logtext "[INF] removed old version ""$($old.Version)"" of ""$Name"": ""$($old.Path)"""
            $removed++
            # no empty <root>\<Name> folder left behind (e.g. WindowsPowerShell\Modules\RelaxedIT after its last version)
            $parent = Split-Path -Path $old.Path -Parent
            if (-not (Get-ChildItem -Path $parent -Force -ErrorAction SilentlyContinue)) { Remove-Item -Path $parent -Force -ErrorAction SilentlyContinue }
        }
        catch
        {
            Write-RelaxedIT -logtext "[WRN] could not remove ""$Name"" $($old.Version) ""$($old.Path)"": $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
    return $removed
}

function Get-RelaxedITInstalledModuleName
{
    <#
    .SYNOPSIS
        Names of all RelaxedIT* modules in the machine wide roots (also ones that are not in the self update list).
    #>
    param (
        [string[]]$Root = (Get-RelaxedITModuleRoot)
    )
    $names = foreach ($r in $Root)
    {
        Get-ChildItem -Path $r -Directory -Filter "RelaxedIT*" -ErrorAction SilentlyContinue | ForEach-Object { $_.Name }
    }
    return @($names | Sort-Object -Unique)
}

function Remove-RelaxedITOldModuleVersions
{
    <#
    .SYNOPSIS
        Cleanup of old versions for every installed RelaxedIT module. Runs on every task run (file system only, cheap).
    .DESCRIPTION
        Before, the cleanup only ran together with the self update (every 72 h). The version the running task had loaded
        is skipped, so right after an update the old one stayed up to 72 h, and longer if the next self update again ran
        on an old version. Now it is gone one hour later.
    #>
    param (
        [int]$Keep = 2,
        [string[]]$Root = (Get-RelaxedITModuleRoot)
    )
    $total = 0
    foreach ($name in (Get-RelaxedITInstalledModuleName -Root $Root))
    {
        $total += [int](Remove-RelaxedITOldModuleVersion -Name $name -Keep $Keep -Root $Root)
    }
    return $total
}

function Get-RelaxedITCurrentUserModuleRoot
{
    <#
    .SYNOPSIS
        The current user's module folders (CurrentUser scope) of both PowerShell editions. Can be OneDrive redirected.
    #>
    $docs = [Environment]::GetFolderPath("MyDocuments")
    if (-not $docs) { return @() }
    return @((Join-Path $docs "PowerShell\Modules"), (Join-Path $docs "WindowsPowerShell\Modules") | Where-Object { Test-Path -Path $_ })
}

function Get-RelaxedITCurrentUserModule
{
    <#
    .SYNOPSIS
        RelaxedIT* module folders in the CurrentUser scope (old 0.0.x installs with -Scope CurrentUser).
    .DESCRIPTION
        The SYSTEM task never sees or uses them. But in the user's own PowerShell they come first in PSModulePath,
        so "Import-Module RelaxedIT" there can load an old 0.0.x instead of the current version from Program Files.
    #>
    param (
        [string[]]$Root = (Get-RelaxedITCurrentUserModuleRoot)
    )
    $found = foreach ($r in $Root)
    {
        Get-ChildItem -Path $r -Directory -Filter "RelaxedIT*" -ErrorAction SilentlyContinue
    }
    return @($found)
}

function Remove-RelaxedITCurrentUserModule
{
    <#
    .SYNOPSIS
        Removes the RelaxedIT* modules from the CURRENT USER's module folders. Run it as that user, not as SYSTEM.
        The machine wide installation in Program Files is not touched.
    .EXAMPLE
        Remove-RelaxedITCurrentUserModule -WhatIf    # show what would be removed
        Remove-RelaxedITCurrentUserModule            # remove
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param (
        [string[]]$Root = (Get-RelaxedITCurrentUserModuleRoot)
    )
    $removed = 0
    foreach ($dir in (Get-RelaxedITCurrentUserModule -Root $Root))
    {
        if ($PSCmdlet.ShouldProcess($dir.FullName, "Remove RelaxedIT module (CurrentUser scope)"))
        {
            try
            {
                Remove-Item -Path $dir.FullName -Recurse -Force -ErrorAction Stop
                Write-RelaxedIT -logtext "[INF] removed ""$($dir.FullName)"""
                $removed++
            }
            catch
            {
                Write-RelaxedIT -logtext "[WRN] could not remove ""$($dir.FullName)"" (module loaded in another window?): $($_.Exception.Message)" -ForegroundColor Yellow
            }
        }
    }
    return $removed
}

function Get-RelaxedITBadModuleVersion
{
    <#
    .SYNOPSIS
        Versions of a module that failed the import test after install (badversions.json). They are never installed again.
    #>
    param (
        [Parameter(Mandatory = $true)][string]$Name,
        [string]$Path = (Join-Path $script:RelaxedITRoot "badversions.json")
    )
    if (-not (Test-Path -Path $Path)) { return @() }
    try
    {
        $json = Get-Content -Path $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        return @($json.$Name | Where-Object { $_ } | ForEach-Object { [string]$_ })
    }
    catch
    {
        return @()
    }
}

function Add-RelaxedITBadModuleVersion
{
    param (
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Version,
        [string]$Path = (Join-Path $script:RelaxedITRoot "badversions.json")
    )
    $data = [ordered]@{}
    if (Test-Path -Path $Path)
    {
        try
        {
            $json = Get-Content -Path $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            foreach ($p in $json.PSObject.Properties) { $data[$p.Name] = @($p.Value) }
        }
        catch { }
    }
    $list = @($data[$Name] | Where-Object { $_ }) + $Version | Select-Object -Unique
    $data[$Name] = @($list)
    $dir = Split-Path -Path $Path
    if ($dir -and -not (Test-Path -Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    ([pscustomobject]$data) | ConvertTo-Json -Depth 3 | Set-Content -Path $Path -Encoding UTF8
}

Function Update-RelaxedITModuleAndRemoveOld
{
    <#
    .SYNOPSIS
        Updates the RelaxedIT modules safely: ring delay, only when newer, verify import, rollback, keep N-1.
    .OUTPUTS
        $true when every module is fine, $false when at least one failed (caller does not set its timestamp then).
    #>
    param (
        [string[]]$ModuleNames = $script:RelaxedITModules,
        [string]$Scope = "AllUsers",
        [int]$Ring = -1,
        [int]$DelayHours = -1,
        [int]$Keep = 2
    )

    $cfg = Get-RelaxedITClientConfig
    if ($Ring -lt 0) { $Ring = [int]$cfg.ring }
    if ($DelayHours -lt 0) { $DelayHours = [int]$cfg.ringDelayHours }

    $allOk = $true
    foreach ($ModuleName in $ModuleNames)
    {
        $cause = 10
        try
        {
            $candidates = @(Find-Module -Name $ModuleName -AllVersions -Repository PSGallery -ErrorAction Stop)
            # a version that did not import here once is skipped for good (otherwise: install + rollback every hour)
            $bad = @(Get-RelaxedITBadModuleVersion -Name $ModuleName)
            if ($bad.Count -gt 0)
            {
                $candidates = @($candidates | Where-Object { $bad -notcontains [string]$_.Version })
            }
            $target = Select-RelaxedITModuleVersion -Candidates $candidates -Ring $Ring -DelayHours $DelayHours
            if (-not $target)
            {
                Write-RelaxedIT -logtext "[SKIP] ""$ModuleName"": no release old enough for ring $Ring ($DelayHours h)"
                continue
            }

            # file system view: also sees versions installed by Windows PowerShell 5.1 (install.ps1)
            $current = Get-RelaxedITInstalledModuleVersion -Name $ModuleName | Select-Object -First 1

            if ($current -and ([version]$current.Version -ge $target.Version))
            {
                Write-RelaxedIT -logtext "[SKIP] ""$ModuleName"" $($current.Version) is up to date (ring $Ring target $($target.Version))"
            }
            else
            {
                $from = if ($current) { $current.Version } else { "none" }
                Write-RelaxedIT -logtext "[Updating] ""$ModuleName"" $from -> $($target.Version) (ring $Ring)"
                $cause = 20
                Install-Module -Name $ModuleName -RequiredVersion $target.Version.ToString() -Scope $Scope -Force -AllowClobber -ErrorAction Stop

                $imports = Test-RelaxedITModuleImport -Name $ModuleName -Version $target.Version.ToString()
                if ($null -eq $imports)
                {
                    Write-RelaxedIT -logtext "[WRN] ""$ModuleName"" $($target.Version) installed, import not testable without pwsh 7 (tested by the next run with pwsh)" -ForegroundColor Yellow
                }
                elseif (-not $imports)
                {
                    Write-RelaxedIT -logtext "[ERR] ""$ModuleName"" $($target.Version) does not import -> rollback to $from, version marked bad (badversions.json)" -ForegroundColor Red
                    Uninstall-Module -Name $ModuleName -RequiredVersion $target.Version.ToString() -Force -ErrorAction SilentlyContinue
                    Add-RelaxedITBadModuleVersion -Name $ModuleName -Version $target.Version.ToString()
                    $script:RelaxedITSelfUpdateCause = 30
                    $allOk = $false
                    continue
                }
            }

            $null = Remove-RelaxedITOldModuleVersion -Name $ModuleName -Keep $Keep
        }
        catch
        {
            Write-RelaxedIT -logtext "[ERR] update of ""$ModuleName"" failed: $($_.Exception.Message)" -ForegroundColor Red
            # several modules failed: the most serious cause wins
            $script:RelaxedITSelfUpdateCause = [math]::Max($script:RelaxedITSelfUpdateCause, $cause)
            $allOk = $false
        }
    }
    return $allOk
}

function Invoke-RelaxedITUpdateHandover
{
    <#
    .SYNOPSIS
        Runs RelaxedIT.Update.All of a newer, just installed RelaxedIT.Update in a fresh process (pwsh 7, else 5.1).
        Returns $true / $false (result of the new version), $null when the handover could not start.
    .DESCRIPTION
        RELAXEDIT_UPDATE_HANDOVER=1 tells the new version not to hand over again. An env var and not a parameter,
        so it also works with versions that do not know a new parameter.
    #>
    param (
        [Parameter(Mandatory = $true)][string]$UpdateManifest,
        [string]$Scope = "AllUsers"
    )
    $core = Get-RelaxedITModuleManifest -Name "RelaxedIT"
    $cmd = "`$env:RELAXEDIT_UPDATE_HANDOVER = '1'; "
    if ($core) { $cmd += "Import-Module -Name '$core' -Force -ErrorAction Stop; " }
    $cmd += "Import-Module -Name '$UpdateManifest' -Force -ErrorAction Stop; " +
            "if (-not (RelaxedIT.Update.All -Scope '$Scope')) { throw 'RelaxedIT.Update.All of the new version reported errors' }"
    try
    {
        $rc = Invoke-RelaxedITChildProcess -Name "self update handover" -TimeoutMinutes 60 -AllowWindowsPowerShell -Command $cmd
    }
    catch
    {
        Write-RelaxedIT -logtext "[WRN] self update handover could not start: $($_.Exception.Message)" -ForegroundColor Yellow
        return $null
    }
    return ($rc -eq 0)
}

function Invoke-RelaxedITSelfFirstUpdate
{
    <#
    .SYNOPSIS
        Self update in two phases: 1. RelaxedIT core + RelaxedIT.Update, 2. all other modules.
    .DESCRIPTION
        When phase 1 installed a newer RelaxedIT.Update, phase 2 runs in that new version (its module list, its fixes),
        so one run is enough to bring a client fully up to date, e.g. 0.1.10 -> new version + RelaxedIT.Search.
        Handover fails -> phase 2 runs here with the current version (fail-safe, never worse than before).
    .OUTPUTS
        $true when every module is fine.
    #>
    param (
        [string]$Scope = "AllUsers",
        [string[]]$ModuleNames = $script:RelaxedITModules
    )
    $selfOk = Update-RelaxedITModuleAndRemoveOld -Scope $Scope -ModuleNames @($ModuleNames | Where-Object { $script:RelaxedITSelfModules -contains $_ })
    $rest = @($ModuleNames | Where-Object { $script:RelaxedITSelfModules -notcontains $_ })

    $running = $MyInvocation.MyCommand.Module.Version
    $newest = Get-RelaxedITInstalledModuleVersion -Name "RelaxedIT.Update" | Select-Object -First 1
    if ($env:RELAXEDIT_UPDATE_HANDOVER -ne "1" -and $running -and $newest -and $newest.Version -gt $running)
    {
        $manifest = Join-Path $newest.Path "RelaxedIT.Update.psd1"
        Write-RelaxedIT -logtext "[INF] RelaxedIT.Update $running -> $($newest.Version) installed, the new version updates the other modules"
        $handover = Invoke-RelaxedITUpdateHandover -UpdateManifest $manifest -Scope $Scope
        if ($handover -eq $true) { return [bool]$selfOk }
        Write-RelaxedIT -logtext "[WRN] handover to RelaxedIT.Update $($newest.Version) failed -> updating the other modules with $running" -ForegroundColor Yellow
    }
    $restOk = $true
    if ($rest.Count -gt 0) { $restOk = Update-RelaxedITModuleAndRemoveOld -Scope $Scope -ModuleNames $rest }
    return ([bool]$selfOk -and [bool]$restOk)
}

function Invoke-RelaxedITSelfUpdateStep
{
    <#
    .SYNOPSIS
        Step "self update": RelaxedIT.Update.All, throws with the cause when it reports an error.
    #>
    param ([int]$MaxHours = 0)
    $ok = @(RelaxedIT.Update.All -MaxHours $MaxHours) | Select-Object -Last 1
    if ($ok) { return }
    $cause = [int]$script:RelaxedITSelfUpdateCause
    $text = switch ($cause) { 10 { "PowerShell Gallery not reachable" } 20 { "installing a module failed" } 30 { "new version does not import, rolled back" } 40 { "no admin rights" } default { "failed" } }
    if ($cause -le 0) { throw "self update $text (see log)" }
    throw (New-RelaxedITStepError -Cause $cause -Message "self update: $text (see log)")
}

function RelaxedIT.Update.All
{
    <#
    .SYNOPSIS
        Self update of all RelaxedIT modules. With -MaxHours it runs at most every X hours (timestamp only set on success).
    #>
    param (
        [string]$Scope = "AllUsers",
        [int]$MaxHours = 0,
        [string]$LastrunTime = (Join-Path $script:RelaxedITRoot "Update.Modules.json")
    )
    # why it failed, for the error code of the step: 10 = gallery, 20 = install, 30 = import test, 40 = no admin rights
    $script:RelaxedITSelfUpdateCause = 0

    if ($Scope -eq "AllUsers" -and -not (Test-RelaxedITAdmin))
    {
        Write-RelaxedIT -logtext "[ERR] Please run this script as an administrator or -`$scope CurrentUser"
        $script:RelaxedITSelfUpdateCause = 40
        return $false
    }

    if ($MaxHours -gt 0 -and -not (Compare-LastRun -LastrunTime $LastrunTime -maxHours $MaxHours))
    {
        return $true
    }

    $ok = $false
    try { $ok = Invoke-RelaxedITSelfFirstUpdate -Scope $Scope }
    finally { Set-RelaxedITSelfUpdateResult -Ok ([bool]$ok) }
    if ($ok)
    {
        Update-LastRunTime -LastrunTime $LastrunTime
        Write-RelaxedIT -logtext "RelaxedIT.Update.All: modules up to date."
    }
    else
    {
        Write-RelaxedIT -logtext "[WRN] RelaxedIT.Update.All: at least one module failed, retry at next run." -ForegroundColor Yellow
    }
    return $ok
}

function Compare-LastRun
{
    param (
        [string]$LastrunTime,
        [int]$maxHours
    )
    # Check if the file exists
    if (Test-Path $LastrunTime)
    {
        # Read the last run time from the file
        try
        {
            $lastRunData = Get-Content $LastrunTime | ConvertFrom-Json
            $lastRunTimestamp = Get-Date $lastRunData.LastRun

            # Calculate the hours since the last run
            $hoursSinceLastRun = (Get-Date) - $lastRunTimestamp
            $hours = [math]::Round($hoursSinceLastRun.TotalHours, 2)

            # If it ran less than $maxHours ago, skip (return $false)
            if ($hours -lt $maxHours)
            {
                Write-RelaxedIT -LogText  ("[SKIP] Task was executed less than $maxHours hours ago. LastRunHours: " + $hours)
                return $false
            }

            return $true
        }
        catch
        {
            Write-RelaxedIT -LogText ("[ERR] Compare-LastRun: failed to parse timestamp from file $LastrunTime " + $_.Exception.Message) -ForegroundColor Red
            Write-RelaxedIT -LogText  "[WRN] Proceeding with run."
            return $true
        }
    }
    else
    {
        Write-RelaxedIT -LogText  "Timestamp file ""$LastrunTime"" not found. Proceeding with run."
        return $true
    }
}

function Update-LastRunTime
{
    param (
        [string]$LastrunTime
    )

    # Ensure the folder exists
    $folderPath = Split-Path $LastrunTime
    if (-not (Test-Path $folderPath))
    {
        New-Item -ItemType Directory -Path $folderPath -Force | Out-Null
    }

    # Update the timestamp in the file
    $timestampData = @{
        LastRun = (Get-Date).ToString("o") # ISO 8601 format
    } | ConvertTo-Json -Depth 1
    $timestampData | Set-Content -Path $LastrunTime -Force

    Write-RelaxedIT -LogText  "Timestamp updated to ""$timestampData"" at File: ""$LastrunTime""."
}


# ---------------------------------------------------------------------------------------------
# installation pieces: folder ACL, bootstrap, scheduled task (all idempotent, used by installer AND self-heal)
# ---------------------------------------------------------------------------------------------
function Set-RelaxedITRootAcl
{
    <#
    .SYNOPSIS
        C:\ProgramData\RelaxedIT: SYSTEM + Administrators full, Users read only.
    .DESCRIPTION
        The SYSTEM task executes bootstrap.ps1 and loads DLLs from this folder. With the default ProgramData ACL
        a normal user may create files there, which would be a privilege escalation path.
    #>
    param (
        [string]$Path = $script:RelaxedITRoot
    )
    if (-not (Test-Path -Path $Path))
    {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
    # well known SIDs, language independent: S-1-5-18 SYSTEM, S-1-5-32-544 Administrators, S-1-5-32-545 Users
    $out = & icacls.exe $Path /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" "*S-1-5-32-545:(OI)(CI)RX" /C /Q 2>&1
    if ($LASTEXITCODE -ne 0)
    {
        Write-RelaxedIT -logtext "[WRN] icacls ""$Path"" rc $LASTEXITCODE : $out" -ForegroundColor Yellow
        return $false
    }
    return (Set-RelaxedITSecretAcl -Path (Join-Path $Path "azlog.json"))
}

function Set-RelaxedITSecretAcl
{
    <#
    .SYNOPSIS
        Files with secrets (azlog.json: SAS token / account key): SYSTEM + Administrators only, no Users read.
    #>
    param (
        [Parameter(Mandatory = $true)][string]$Path
    )
    if (-not (Test-Path -Path $Path)) { return $true }
    $out = & icacls.exe $Path /inheritance:r /grant:r "*S-1-5-18:F" "*S-1-5-32-544:F" /C /Q 2>&1
    if ($LASTEXITCODE -ne 0)
    {
        Write-RelaxedIT -logtext "[WRN] icacls ""$Path"" rc $LASTEXITCODE : $out" -ForegroundColor Yellow
        return $false
    }
    # /inheritance:r only drops inherited entries. An explicit Users entry (e.g. from an old 0.0.x copy of the file)
    # stayed, the smoke test showed "azlog.json secrets not readable by Users" as ERR. Remove it explicitly.
    $out = & icacls.exe $Path /remove:g "*S-1-5-32-545" "*S-1-5-11" "*S-1-1-0" /C /Q 2>&1
    if ($LASTEXITCODE -ne 0)
    {
        Write-RelaxedIT -logtext "[WRN] icacls /remove ""$Path"" rc $LASTEXITCODE : $out" -ForegroundColor Yellow
        return $false
    }
    return $true
}

function Get-RelaxedITScriptVersion
{
    <#
    .SYNOPSIS
        Version line of a static script in its first 5 lines: "# BootstrapVersion: 5", "# WatchdogVersion: 1". 0 = none.
    #>
    param (
        [string]$Path,
        [string]$Tag = "BootstrapVersion"
    )
    if (-not $Path -or -not (Test-Path -Path $Path)) { return 0 }
    $pattern = '^#\s*' + [regex]::Escape($Tag) + ':\s*(\d+)'
    $line = Get-Content -Path $Path -TotalCount 5 | Where-Object { $_ -match $pattern } | Select-Object -First 1
    if ($line -and ($line -match $pattern))
    {
        return [int]$Matches[1]
    }
    return 0
}

function Get-RelaxedITBootstrapVersion
{
    param ([string]$Path)
    return (Get-RelaxedITScriptVersion -Path $Path -Tag "BootstrapVersion")
}

function Install-RelaxedITScript
{
    <#
    .SYNOPSIS
        Copies a static script (bootstrap.ps1, watchdog.ps1) from the module to C:\ProgramData\RelaxedIT. Only replaces
        an existing one when the module ships a higher version (-Tag line) that parses without errors (or with -Force).
    #>
    param (
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Tag,
        [switch]$Force,
        [string]$Destination = (Join-Path $script:RelaxedITRoot $Name)
    )
    $source = Join-Path $PSScriptRoot $Name
    if (-not (Test-Path -Path $source))
    {
        Write-RelaxedIT -logtext "[ERR] $Name missing in module folder ""$PSScriptRoot""" -ForegroundColor Red
        return $false
    }

    $srcVer = Get-RelaxedITScriptVersion -Path $source -Tag $Tag
    $dstVer = Get-RelaxedITScriptVersion -Path $Destination -Tag $Tag
    if (-not $Force -and (Test-Path -Path $Destination) -and $srcVer -le $dstVer)
    {
        return $true
    }

    $parseErrors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$null, [ref]$parseErrors)
    if ($parseErrors -and $parseErrors.Count -gt 0)
    {
        Write-RelaxedIT -logtext "[ERR] $Name v$srcVer has parse errors, keeping v$dstVer" -ForegroundColor Red
        return $false
    }

    $dir = Split-Path -Path $Destination
    if (-not (Test-Path -Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    Copy-Item -Path $source -Destination "$Destination.new" -Force
    Move-Item -Path "$Destination.new" -Destination $Destination -Force
    Write-RelaxedIT -logtext "[INF] $Name v$dstVer -> v$srcVer installed: ""$Destination"""
    return $true
}

function Install-RelaxedITBootstrap
{
    <#
    .SYNOPSIS
        Copies bootstrap.ps1 from the module to C:\ProgramData\RelaxedIT. Only replaces an existing one when the module
        ships a higher BootstrapVersion that parses without errors (or with -Force).
    #>
    param (
        [switch]$Force,
        [string]$Destination = (Join-Path $script:RelaxedITRoot "bootstrap.ps1")
    )
    return (Install-RelaxedITScript -Name "bootstrap.ps1" -Tag "BootstrapVersion" -Force:$Force -Destination $Destination)
}

function Install-RelaxedITWatchdog
{
    <#
    .SYNOPSIS
        Copies watchdog.ps1 from the module to C:\ProgramData\RelaxedIT (higher WatchdogVersion only, or -Force).
    .DESCRIPTION
        The watchdog is the second leg: Windows PowerShell 5.1 only, no RelaxedIT module, no pwsh. Once a day it checks
        that the main task really runs and repairs bootstrap.ps1, the core modules and the task when not.
        See the header of watchdog.ps1.
    #>
    param (
        [switch]$Force,
        [string]$Destination = (Join-Path $script:RelaxedITRoot "watchdog.ps1")
    )
    return (Install-RelaxedITScript -Name "watchdog.ps1" -Tag "WatchdogVersion" -Force:$Force -Destination $Destination)
}

function Get-RelaxedITTaskCommand
{
    <#
    .SYNOPSIS
        What a SYSTEM task runs (Windows PowerShell 5.1): bootstrap.ps1 (main task) or watchdog.ps1 (watchdog task).
        When that file is gone, it first copies it back from the newest installed RelaxedIT.Update (Program Files,
        admin only). So a deleted script heals itself. Exit code 5 = script missing and no module to restore it from.
    #>
    param (
        [ValidateSet("bootstrap.ps1", "watchdog.ps1")][string]$Script = "bootstrap.ps1"
    )
    $log = $Script -replace '\.ps1$', '_'
    return @'
$b = Join-Path $env:ProgramData 'RelaxedIT\bootstrap.ps1'
if (-not (Test-Path $b))
{
    $src = $null; $best = $null
    foreach ($r in @((Join-Path $env:ProgramFiles 'WindowsPowerShell\Modules'), (Join-Path $env:ProgramFiles 'PowerShell\Modules')))
    {
        foreach ($d in @(Get-ChildItem -Path (Join-Path $r 'RelaxedIT.Update') -Directory -ErrorAction SilentlyContinue))
        {
            $v = $null
            if ([version]::TryParse($d.Name, [ref]$v) -and (Test-Path (Join-Path $d.FullName 'bootstrap.ps1')) -and ($null -eq $best -or $v -gt $best))
            {
                $best = $v; $src = Join-Path $d.FullName 'bootstrap.ps1'
            }
        }
    }
    if (-not $src) { exit 5 }
    New-Item -ItemType Directory -Path (Split-Path $b) -Force | Out-Null
    Copy-Item -Path $src -Destination $b -Force
    $logDir = Join-Path $env:ProgramData 'RelaxedIT\logs'
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    Add-Content -Path (Join-Path $logDir ('bootstrap_' + (Get-Date).ToString('yyyy-MM') + '.log')) -Value ((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd  HH:mm:ss') + ' Utc [REPAIR] bootstrap.ps1 was missing, restored from ' + $src)
}
& $b
exit $LASTEXITCODE
'@.Replace('bootstrap.ps1', $Script).Replace("'bootstrap_'", "'$log'")
}

function Register-RelaxedITTask
{
    <#
    .SYNOPSIS
        Creates or replaces the SYSTEM task in one step (Register -Force). Never unregisters first:
        if registering failed after an unregister, the client would have no task at all.
    .DESCRIPTION
        Triggers: hourly, at startup, at logon. The real intervals (8 h patching, 72 h self update) are
        decided by timestamps inside RelaxedIT.Update.Task, so a PC that is only on for an hour catches up.
    #>
    $powershell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes((Get-RelaxedITTaskCommand)))
    $action = New-ScheduledTaskAction -Execute $powershell `
        -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand $encoded"

    # no RepetitionDuration = repeat indefinitely (Windows 10 / Server 2016 and newer)
    $hourly = New-ScheduledTaskTrigger -Once -At ((Get-Date).Date.AddMinutes(20)) -RepetitionInterval (New-TimeSpan -Hours 1)
    $startup = New-ScheduledTaskTrigger -AtStartup -RandomDelay (New-TimeSpan -Minutes 10)
    $logon = New-ScheduledTaskTrigger -AtLogOn -RandomDelay (New-TimeSpan -Minutes 10)

    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -StartWhenAvailable -RunOnlyIfNetworkAvailable -DontStopOnIdleEnd `
        -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours $script:RelaxedITTaskLimitHours) `
        -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 15)

    $principal = New-ScheduledTaskPrincipal -UserId "S-1-5-18" -LogonType ServiceAccount -RunLevel Highest

    try
    {
        Register-ScheduledTask -TaskName $script:RelaxedITTaskName -TaskPath $script:RelaxedITTaskPath `
            -Description "RelaxedIT: self update + 3rd party patching (runs bootstrap.ps1) $($script:RelaxedITTaskTag)" `
            -Action $action -Trigger $hourly, $startup, $logon -Settings $settings -Principal $principal -Force -ErrorAction Stop | Out-Null
        Write-RelaxedIT -logtext "[INF] scheduled task ""$($script:RelaxedITTaskPath)$($script:RelaxedITTaskName)"" registered."
        return $true
    }
    catch
    {
        Write-RelaxedIT -logtext ("[ERR] Could not register scheduled task: " + $_.Exception.Message) -ForegroundColor Red
        return $false
    }
}

function Register-RelaxedITWatchdogTask
{
    <#
    .SYNOPSIS
        Creates or replaces the watchdog task (SYSTEM, Windows PowerShell 5.1, runs watchdog.ps1).
    .DESCRIPTION
        Triggers: daily 12:40 (StartWhenAvailable catches up a missed day) and at startup with 2 h delay, so the main task
        gets its chance first. Independent from the main task on purpose: other name, other script, no pwsh, no module.
    #>
    $powershell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes((Get-RelaxedITTaskCommand -Script "watchdog.ps1")))
    $action = New-ScheduledTaskAction -Execute $powershell `
        -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand $encoded"

    $daily = New-ScheduledTaskTrigger -Daily -At ((Get-Date).Date.AddHours(12).AddMinutes(40)) -RandomDelay (New-TimeSpan -Minutes 30)
    $startup = New-ScheduledTaskTrigger -AtStartup
    $startup.Delay = "PT2H"

    # a missing main task means the watchdog runs bootstrap.ps1 itself (up to its own 225 min limit)
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -StartWhenAvailable -RunOnlyIfNetworkAvailable -DontStopOnIdleEnd `
        -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours ($script:RelaxedITTaskLimitHours + 1))

    $principal = New-ScheduledTaskPrincipal -UserId "S-1-5-18" -LogonType ServiceAccount -RunLevel Highest

    try
    {
        Register-ScheduledTask -TaskName $script:RelaxedITWatchdogTaskName -TaskPath $script:RelaxedITTaskPath `
            -Description "RelaxedIT: daily check of the update task, repairs bootstrap/modules/task (runs watchdog.ps1) $($script:RelaxedITWatchdogTaskTag)" `
            -Action $action -Trigger $daily, $startup -Settings $settings -Principal $principal -Force -ErrorAction Stop | Out-Null
        Write-RelaxedIT -logtext "[INF] scheduled task ""$($script:RelaxedITTaskPath)$($script:RelaxedITWatchdogTaskName)"" registered."
        return $true
    }
    catch
    {
        Write-RelaxedIT -logtext ("[ERR] Could not register watchdog task: " + $_.Exception.Message) -ForegroundColor Red
        return $false
    }
}

function Test-RelaxedITWatchdogTask
{
    <#
    .SYNOPSIS
        $true when the watchdog task exists, is enabled and has the current definition (tag in the description).
    #>
    $task = Get-ScheduledTask -TaskName $script:RelaxedITWatchdogTaskName -TaskPath $script:RelaxedITTaskPath -ErrorAction SilentlyContinue
    if (-not $task) { return $false }
    if ($task.State -eq "Disabled") { return $false }
    if (-not "$($task.Description)".Contains($script:RelaxedITWatchdogTaskTag)) { return $false }
    return $true
}

function RelaxedIT.Update.Task.Install
{
    # kept for compatibility (older installers call this name)
    Register-RelaxedITTask
}

function Test-RelaxedITTask
{
    <#
    .SYNOPSIS
        $true when the task exists, is enabled, has the current definition (tag in the description) and all 3 triggers.
        An older definition (e.g. from 0.1.x without the bootstrap fallback) counts as changed and is re-registered.
    #>
    $task = Get-ScheduledTask -TaskName $script:RelaxedITTaskName -TaskPath $script:RelaxedITTaskPath -ErrorAction SilentlyContinue
    if (-not $task) { return $false }
    if ($task.State -eq "Disabled") { return $false }
    if (-not "$($task.Description)".Contains($script:RelaxedITTaskTag)) { return $false }
    if (@($task.Triggers).Count -lt 3) { return $false }
    return $true
}

function Repair-RelaxedITInstallation
{
    <#
    .SYNOPSIS
        Self heal, runs on every task run: folder ACL, bootstrap, scheduled task.
        Does everything first, then throws when something could not be repaired (cause of the first problem, all in the text).
    #>
    $problems = New-Object System.Collections.ArrayList
    if (-not (Set-RelaxedITRootAcl)) { $null = $problems.Add(@(10, "folder permissions not set")) }
    if (-not (Install-RelaxedITBootstrap)) { $null = $problems.Add(@(20, "bootstrap.ps1 not installed")) }
    if (-not (Test-RelaxedITTask))
    {
        Write-RelaxedIT -logtext "[REPAIR] scheduled task missing or changed -> register again" -ForegroundColor Yellow
        if (-not (Register-RelaxedITTask)) { $null = $problems.Add(@(30, "update task not registered")) }
    }
    # second leg: watchdog (5.1 only), so the update chain can heal even when bootstrap/pwsh/this module stop working
    if (-not (Install-RelaxedITWatchdog)) { $null = $problems.Add(@(40, "watchdog.ps1 not installed")) }
    if (-not (Test-RelaxedITWatchdogTask))
    {
        Write-RelaxedIT -logtext "[REPAIR] watchdog task missing or changed -> register again" -ForegroundColor Yellow
        if (-not (Register-RelaxedITWatchdogTask)) { $null = $problems.Add(@(40, "watchdog task not registered")) }
    }
    # 3rd party part: data folder ACL (request\ user writable) + user notify task
    try { Import-RelaxedITModuleNewest -Name RelaxedIT.3rdParty }
    catch
    {
        Write-RelaxedIT -logtext "[WRN] RelaxedIT.3rdParty not loadable: $($_.Exception.Message)"
        $null = $problems.Add(@(50, "RelaxedIT.3rdParty not loadable"))
    }
    if (Get-Command Repair-RelaxedIT3rdParty -ErrorAction SilentlyContinue)
    {
        try { Repair-RelaxedIT3rdParty }
        catch { $null = $problems.Add(@(60, "3rd party part: $($_.Exception.Message)")) }
    }
    if ($problems.Count -gt 0)
    {
        throw (New-RelaxedITStepError -Cause $problems[0][0] -Message ("not repaired: " + (($problems | ForEach-Object { $_[1] }) -join "; ")))
    }
}

function Invoke-RelaxedITFallback
{
    <#
    .SYNOPSIS
        Called by bootstrap.ps1 (v5+) in Windows PowerShell 5.1 when pwsh 7 is missing and could not be installed.
        Keeps the client reachable: self update (new releases can bring new fixes), self heal, pwsh install incl. MSI.
    .DESCRIPTION
        Lives in the module and not in bootstrap.ps1, so it can be improved with a normal release.
        No patching here, that needs pwsh. Returns 0 when pwsh is there afterwards, 3 when not.
    #>
    Start-RelaxedLog -action "Update.Fallback" -Daily
    Write-RelaxedIT -logtext "[START] fallback in Windows PowerShell $($PSVersionTable.PSVersion) (pwsh 7 missing)"
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor 3072
    $cfg = Get-RelaxedITClientConfig
    $null = Invoke-RelaxedITStep "self update (5.1)" { Invoke-RelaxedITSelfUpdateStep -MaxHours ([int]$cfg.moduleUpdateHours) }
    $null = Invoke-RelaxedITStep "self heal (5.1)" { $null = Repair-RelaxedITInstallation }
    # bootstrap already tried choco + winget this run, here the MSI straight from GitHub (~100 MB: at most once a day)
    $msiStamp = Join-Path $script:RelaxedITRoot "PwshMsi.json"
    if (Compare-LastRun -LastrunTime $msiStamp -maxHours 24)
    {
        Update-LastRunTime -LastrunTime $msiStamp
        $null = Invoke-RelaxedITStep "pwsh 7 (MSI)" { $null = Install-RelaxedITPwsh -Method msi }
    }
    if (Get-RelaxedITPwshPath)
    {
        Write-RelaxedIT -logtext "[END] fallback: pwsh 7 is there now"
        return 0
    }
    Write-RelaxedIT -logtext "[END] fallback: still no pwsh 7, patching skipped" -ForegroundColor Yellow
    return 3
}

# ---------------------------------------------------------------------------------------------
# resources (choco, pwsh, Az modules)
# ---------------------------------------------------------------------------------------------
$script:RelaxedITResourceModules = @("Az.Resources", "Az.Storage", "AzTable", "PSWindowsUpdate")

function Get-RelaxedITMissingResource
{
    <#
    .SYNOPSIS
        What RelaxedIT.Resources.Install should have installed but is not there: Cause (error code) + Name. Only looks.
    #>
    if (-not (Get-RelaxedITChocoPath)) { [pscustomobject]@{ Cause = 10; Name = "choco" } }
    if (-not (Get-RelaxedITPwshPath)) { [pscustomobject]@{ Cause = 20; Name = "pwsh 7" } }
    foreach ($module in $script:RelaxedITResourceModules)
    {
        if (-not (Get-Module -ListAvailable -Name $module)) { [pscustomobject]@{ Cause = 30; Name = "module $module" } }
    }
}

function Invoke-RelaxedITResourceStep
{
    <#
    .SYNOPSIS
        Step "resources": looks every run what is missing, installs at most every -MaxHours (something missing: every 24 h).
        Throws as long as something is missing, also in the hours between two attempts.
    #>
    param (
        [int]$MaxHours = 72,
        [string]$LastrunTime = (Join-Path $script:RelaxedITRoot "Resources.json")
    )
    $missing = @(Get-RelaxedITMissingResource)
    if ($missing.Count -gt 0) { $MaxHours = [math]::Min($MaxHours, 24) }
    if (Compare-LastRun -LastrunTime $LastrunTime -maxHours $MaxHours)
    {
        # timestamp first: also a crashing installer is only tried once a day, not every hour
        Update-LastRunTime -LastrunTime $LastrunTime
        $null = RelaxedIT.Resources.Install
        $missing = @(Get-RelaxedITMissingResource)
    }
    if ($missing.Count -gt 0)
    {
        throw (New-RelaxedITStepError -Cause $missing[0].Cause -Message "missing: $(($missing | ForEach-Object { $_.Name }) -join ', ')")
    }
}

function RelaxedIT.Resources.Install
{
    param (
        [string]$Scope = "AllUsers"
    )

    foreach ($module in $script:RelaxedITResourceModules)
    {
        if (-not (Get-Module -ListAvailable -Name $module))
        {
            Write-RelaxedIT -LogText  "Module '$module' is not installed. Installing now..."
            try
            {
                Install-Module -Name $module -Force -Scope $Scope -AllowClobber -ErrorAction Stop
            }
            catch
            {
                Write-RelaxedIT -LogText "[ERR] Install-Module $module : $($_.Exception.Message)" -ForegroundColor Red
            }
        }
        else
        {
            Write-RelaxedIT -LogText  "Module '$module' is already installed."
        }
    }

    if (-not (Get-RelaxedITChocoPath))
    {
        Write-RelaxedIT -LogText "[INF] installing chocolatey"
        Set-ExecutionPolicy Bypass -Scope Process -Force; [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor 3072; Invoke-Expression ((New-Object System.Net.WebClient).DownloadString('https://community.chocolatey.org/install.ps1'))
    }

    if (-not (Get-RelaxedITPwshPath))
    {
        $null = Install-RelaxedITPwsh
    }
}
# https://learn.microsoft.com/en-us/azure/storage/tables/table-storage-how-to-use-powershell

function RelaxedIT.Resources.OneclickInstall
{
    <#
    .SYNOPSIS
        Full client setup, idempotent (safe to run again). Returns $true when the smoke test is green.
    #>
    param (
        [string]$Scope = "AllUsers"
    )

    $null = Invoke-RelaxedITStep "Resources (choco, pwsh, Az modules)" { RelaxedIT.Resources.Install -Scope $Scope }
    $null = Invoke-RelaxedITStep "Folder ACL" { $null = Set-RelaxedITRootAcl }

    $pwsh = Get-RelaxedITPwshPath
    if ($pwsh)
    {
        $null = Invoke-RelaxedITStep "RelaxedIT modules" {
            & $pwsh -NoProfile -ExecutionPolicy Bypass -Command "Import-Module RelaxedIT.Update; if (-not (RelaxedIT.Update.All -Scope '$Scope')) { exit 1 }" | Out-Host
            if ($LASTEXITCODE -ne 0) { throw "RelaxedIT.Update.All in pwsh exit code $LASTEXITCODE (see log)" }
        }
    }
    else
    {
        # fail-safe: without pwsh the modules are still updated (here, in Windows PowerShell 5.1). Before, they stayed
        # on the old version (e.g. 3rdParty 0.0.83 without Repair-RelaxedIT3rdParty) and the next steps broke.
        Write-RelaxedIT -logtext "[WRN] pwsh 7 missing -> RelaxedIT modules are updated in Windows PowerShell 5.1" -ForegroundColor Yellow
        $null = Invoke-RelaxedITStep "RelaxedIT modules (Windows PowerShell 5.1)" {
            if (-not (RelaxedIT.Update.All -Scope $Scope)) { throw "RelaxedIT.Update.All reported errors (see log)" }
        }
    }

    $null = Invoke-RelaxedITStep "Bootstrap" { $null = Install-RelaxedITBootstrap -Force }
    $null = Invoke-RelaxedITStep "Scheduled task" { $null = Register-RelaxedITTask }
    $null = Invoke-RelaxedITStep "Watchdog" {
        if (-not (Install-RelaxedITWatchdog -Force)) { throw "watchdog.ps1 not installed" }
        if (-not (Register-RelaxedITWatchdogTask)) { throw "watchdog task not registered" }
    }
    $null = Invoke-RelaxedITStep "3rd party: request folder + notify task" {
        # by path: this runs in Windows PowerShell 5.1 (install.ps1), which does not see pwsh's module folder
        Import-RelaxedITModuleNewest -Name RelaxedIT.3rdParty
        if (-not (Get-Command Repair-RelaxedIT3rdParty -ErrorAction SilentlyContinue))
        {
            $v = (Get-Module -Name RelaxedIT.3rdParty | Select-Object -First 1).Version
            throw "RelaxedIT.3rdParty $v is too old (no Repair-RelaxedIT3rdParty), the module update above did not get through"
        }
        Repair-RelaxedIT3rdParty
    }

    $result = Test-RelaxedITInstallation
    if ($result)
    {
        $null = Invoke-RelaxedITStep "First run (background)" {
            $null = Start-ScheduledTask -TaskName $script:RelaxedITTaskName -TaskPath $script:RelaxedITTaskPath
            Write-RelaxedIT -logtext "[INF] first run started in background. Logs: ""$(Join-Path $script:RelaxedITRoot 'logs')"""
        }
    }
    return $result
}

function Test-RelaxedITInstallation
{
    <#
    .SYNOPSIS
        Smoke test of a client. Prints one line per check and returns $true when no check failed.
        Warnings (e.g. Azure logging not configured) do not fail the test.
    #>
    [CmdletBinding()]
    param (
        [switch]$PassThru
    )

    $checks = New-Object System.Collections.Generic.List[object]
    function Add-Check([string]$Name, [bool]$Ok, [string]$Detail = "", [string]$Level = "ERR")
    {
        $checks.Add([pscustomobject]@{ Check = $Name; Ok = $Ok; Level = $(if ($Ok) { "OK" } else { $Level }); Detail = $Detail })
    }

    Add-Check "running elevated" (Test-RelaxedITAdmin)

    $pwsh = Get-RelaxedITPwshPath
    Add-Check "pwsh 7" ([bool]$pwsh) "$pwsh"

    $choco = Get-RelaxedITChocoPath
    Add-Check "chocolatey" ([bool]$choco) "$choco"

    foreach ($m in @("RelaxedIT", "RelaxedIT.Update", "RelaxedIT.3rdParty", "RelaxedIT.AzLog", "RelaxedIT.Tools", "RelaxedIT.EnergySaver", "RelaxedIT.Search", "RelaxedIT.ConsoleMenu"))
    {
        # file system view of both machine wide roots: Get-Module -ListAvailable in Windows PowerShell 5.1 (install.ps1)
        # does not see Program Files\PowerShell\Modules, where the pwsh self update installs
        $latest = Get-RelaxedITInstalledModuleVersion -Name $m | Select-Object -First 1
        if (-not $latest)
        {
            $other = Get-Module -ListAvailable -Name $m -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($other)
            {
                Add-Check "module $m" $false "installed outside Program Files (CurrentUser?) - SYSTEM task cannot see it: $($other.ModuleBase)"
            }
            else
            {
                Add-Check "module $m" $false "not installed"
            }
            continue
        }
        $imports = Test-RelaxedITModuleImport -Name $m -Version $latest.Version.ToString()
        if ($null -eq $imports)
        {
            # pwsh missing and the module needs pwsh: the "pwsh 7" check above is the real error, not this module
            Add-Check "module $m" $false "v$($latest.Version), import not testable without pwsh 7 ($($latest.Path))" "WRN"
        }
        else
        {
            Add-Check "module $m" $imports "v$($latest.Version) ($($latest.Path))"
        }
    }

    $bootstrap = Join-Path $script:RelaxedITRoot "bootstrap.ps1"
    $bootVer = Get-RelaxedITBootstrapVersion -Path $bootstrap
    Add-Check "bootstrap.ps1" ($bootVer -gt 0) "v$bootVer"

    Add-Check "scheduled task" (Test-RelaxedITTask) "$($script:RelaxedITTaskPath)$($script:RelaxedITTaskName)"

    # WRN only: the watchdog is the safety net, the client patches without it
    $wdVer = Get-RelaxedITScriptVersion -Path (Join-Path $script:RelaxedITRoot "watchdog.ps1") -Tag "WatchdogVersion"
    Add-Check "watchdog.ps1" ($wdVer -gt 0) "v$wdVer" "WRN"
    Add-Check "watchdog task" (Test-RelaxedITWatchdogTask) "$($script:RelaxedITTaskPath)$($script:RelaxedITWatchdogTaskName)" "WRN"

    $notifyOk = $false
    try
    {
        Import-RelaxedITModuleNewest -Name RelaxedIT.3rdParty
        $notifyOk = Test-RelaxedIT3rdPartyNotifyTask
    }
    catch { }
    Add-Check "notify task (user popups)" $notifyOk "\RelaxedIT\RelaxedIT Notify"

    $usersCanWrite = $false
    try
    {
        $acl = Get-Acl -Path $script:RelaxedITRoot
        $usersCanWrite = [bool]($acl.Access | Where-Object {
                $_.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value -eq "S-1-5-32-545" -and
                ($_.FileSystemRights.ToString() -match "Write|Modify|FullControl|CreateFiles")
            })
    }
    catch { }
    Add-Check "folder ACL (Users read only)" (-not $usersCanWrite) "$($script:RelaxedITRoot)"

    $cfg = Get-RelaxedITClientConfig
    Add-Check "client ring" $true "ring $($cfg.ring) (delay $($cfg.ringDelayHours) h)"

    # the SYSTEM task never touches user profiles. Old CurrentUser installs are only reported here (this test runs as
    # the user), with the command the user can run himself.
    $userMods = @(Get-RelaxedITCurrentUserModule)
    $userDetail = if ($userMods.Count -gt 0) { "$($userMods.Count) folder(s) in $((Get-RelaxedITCurrentUserModuleRoot) -join ', ') -> as this user: Remove-RelaxedITCurrentUserModule -WhatIf, then without -WhatIf" } else { "none" }
    Add-Check "no old RelaxedIT copies in the CurrentUser scope" ($userMods.Count -eq 0) $userDetail "WRN"

    $azlog = Join-Path $script:RelaxedITRoot "azlog.json"
    $azOk = $false
    $azKey = $false
    if (Test-Path -Path $azlog)
    {
        try
        {
            $az = Get-Content -Path $azlog -Raw | ConvertFrom-Json
            $azOk = -not ("$($az.sasToken)" -like "#*") -and "$($az.sasToken)" -ne ""
            $azKey = ("$($az.accountKey)" -ne "") -and -not ("$($az.accountKey)" -like "#*")
        }
        catch { }
    }
    Add-Check "Azure logging configured" ($azOk -or $azKey) "$azlog" "WRN"
    Add-Check "no storage account key on client (use a table SAS)" (-not $azKey) "$azlog" "WRN"
    if (Test-Path -Path $azlog)
    {
        $usersCanRead = $true
        try
        {
            $usersCanRead = [bool]((Get-Acl -Path $azlog).Access | Where-Object {
                    $_.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value -in @("S-1-5-32-545", "S-1-5-11", "S-1-1-0")
                })
        }
        catch { }
        Add-Check "azlog.json secrets not readable by Users" (-not $usersCanRead) "$azlog"
    }

    foreach ($c in $checks)
    {
        $color = switch ($c.Level) { "OK" { "Green" } "WRN" { "Yellow" } default { "Red" } }
        Write-RelaxedIT -logtext ("[{0}] {1} ({2})" -f $c.Level, $c.Check, $c.Detail) -ForegroundColor $color
    }

    $failed = @($checks | Where-Object { $_.Level -eq "ERR" })
    if ($failed.Count -eq 0)
    {
        Write-RelaxedIT -logtext "[OK] RelaxedIT smoke test passed." -ForegroundColor Green
    }
    else
    {
        Write-RelaxedIT -logtext "[ERR] RelaxedIT smoke test: $($failed.Count) check(s) failed." -ForegroundColor Red
    }

    if ($PassThru) { return $checks }
    return ($failed.Count -eq 0)
}

# ---------------------------------------------------------------------------------------------
# the task itself (called by bootstrap.ps1 in pwsh 7)
# ---------------------------------------------------------------------------------------------
function ConvertTo-RelaxedITTaskDate
{
    <#
    .SYNOPSIS
        ISO time string (or datetime) -> [datetime], $null if not parseable. Never throws.
    #>
    param ($Value)
    if ($null -eq $Value -or "$Value" -eq "") { return $null }
    if ($Value -is [datetime]) { return $Value }
    $d = [datetime]::MinValue
    if ([datetime]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$d)) { return $d }
    return $null
}

function Get-RelaxedIT3rdPartyLastRun
{
    <#
    .SYNOPSIS
        lastRun summary the 3rd party child process wrote into 3rdParty\state.json ($null if missing/unreadable).
    #>
    param (
        [string]$Path = (Join-Path $script:RelaxedITRoot "3rdParty\state.json")
    )
    if (-not (Test-Path -Path $Path)) { return $null }
    try
    {
        $state = Get-Content -Path $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        return $state.lastRun
    }
    catch
    {
        return $null
    }
}

function Get-RelaxedITTaskExitCode
{
    <#
    .SYNOPSIS
        Exit code of one task run: 0 = ok, 1 = finished with errors (failed apps or a broken step), 2 = patching failed.
        bootstrap.ps1 passes it on, so "Last Run Result" in the Task Scheduler means something.
    #>
    param (
        $PatchExitCode = 0,
        [int]$FailedApps = 0,
        [int]$StepErrors = 0
    )
    if ($null -ne $PatchExitCode -and "$PatchExitCode" -ne "" -and [int]$PatchExitCode -ne 0) { return 2 }
    if ($FailedApps -gt 0 -or $StepErrors -gt 0) { return 1 }
    return 0
}

# ---------------------------------------------------------------------------------------------
# task steps as data + run.json
#   new step      = one entry in Get-RelaxedITTaskStep
#   new reporter  = one function + one entry in $script:RelaxedITReporters, it only reads run.json
# ---------------------------------------------------------------------------------------------
$script:RelaxedITRun = $null
$script:RelaxedITRunSchemaVersion = 1

function Get-RelaxedITTaskStep
{
    <#
    .SYNOPSIS
        The steps of one task run, in order. Every script block gets the task context ($ctx) as only argument.
    .DESCRIPTION
        When      always     every run, before the "due?" check (self update first: a client can repair itself
                             even when the 3rd party part is broken)
                  notDue     only when patching is not due (hourly runs between the 8 h runs)
                  due        the patching itself, its output is the child exit code
                  afterPatch after the patching (also when it failed)
        Key/Code  telemetry name and error code of the step: code + cause (docs/step-error-codes.md). Never reuse or change them
        Required  $true = cannot be switched off via relaxedit.json "disabledSteps" (self healing + patching)
    #>
    @(
        [pscustomobject]@{ Name = "self update"; Key = "SelfUpdate"; Code = 100; When = "always"; Required = $true; Script = {
                param($ctx)
                Invoke-RelaxedITSelfUpdateStep -MaxHours ([int]$ctx.Config.moduleUpdateHours)
            }
        }
        [pscustomobject]@{ Name = "self heal"; Key = "SelfHeal"; Code = 200; When = "always"; Required = $true; Script = {
                param($ctx)
                $null = Repair-RelaxedITInstallation
            }
        }
        [pscustomobject]@{ Name = "resources"; Key = "Resources"; Code = 300; When = "always"; Required = $false; Script = {
                param($ctx)
                Invoke-RelaxedITResourceStep -MaxHours ([int]$ctx.Config.moduleUpdateHours) -LastrunTime (Join-Path $ctx.Root "Resources.json")
            }
        }
        [pscustomobject]@{ Name = "module cleanup"; Key = "ModuleCleanup"; Code = 400; When = "always"; Required = $false; Script = {
                # every run, not only with the 72 h self update: keeps newest 2 versions per module (both roots)
                param($ctx)
                $removed = Remove-RelaxedITOldModuleVersions -Keep 2
                if ($removed -gt 0) { Write-RelaxedIT -logtext "[INF] removed $removed old module version(s)" }
            }
        }
        [pscustomobject]@{ Name = "log cleanup"; Key = "LogCleanup"; Code = 500; When = "always"; Required = $false; Script = {
                param($ctx)
                $removed = Remove-RelaxedITOldLogs -Days 90
                if ($removed -gt 0) { Write-RelaxedIT -logtext "[INF] removed $removed old log file(s)" }
            }
        }
        [pscustomobject]@{ Name = "user requests"; Key = "UserRequests"; Code = 600; When = "notDue"; Required = $false; Script = {
                # user clicked "Ja" in the popup: patch only those apps now, do not wait for the 8 h run
                param($ctx)
                Import-RelaxedITModuleNewest -Name RelaxedIT.3rdParty
                if (Test-RelaxedIT3rdPartyRequestPending)
                {
                    $rc = Invoke-RelaxedITChildProcess -Name "RelaxedIT.3rdParty.Update -OnlyRequested" -TimeoutMinutes $ctx.PatchTimeoutMinutes `
                        -Command "Import-Module RelaxedIT.3rdParty -Force -ErrorAction Stop; RelaxedIT.3rdParty.Update -OnlyRequested"
                    Assert-RelaxedITChildExitCode -Name "patching on request" -ExitCode $rc
                }
            }
        }
        [pscustomobject]@{ Name = "3rd party patching"; Key = "Patching"; Code = 700; When = "due"; Required = $true; Script = {
                param($ctx)
                $rc = Invoke-RelaxedITChildProcess -Name "RelaxedIT.3rdParty.Update" -TimeoutMinutes $ctx.PatchTimeoutMinutes `
                    -Command "Import-Module RelaxedIT.3rdParty -Force -ErrorAction Stop; RelaxedIT.3rdParty.Update"
                $rc # first the result for the task, then the error of the step
                Assert-RelaxedITChildExitCode -Name "3rd party patching" -ExitCode $rc
            }
        }
        [pscustomobject]@{ Name = "driver updates"; Key = "DriverUpdates"; Code = 800; When = "afterPatch"; Required = $false; Script = {
                param($ctx)
                $rc = Invoke-RelaxedITChildProcess -Name "RelaxedIT.3rdParty.WindowsDrivers" -TimeoutMinutes $ctx.DriverTimeoutMinutes `
                    -Command "Import-Module RelaxedIT.3rdParty -Force -ErrorAction Stop; RelaxedIT.3rdParty.WindowsDrivers"
                Assert-RelaxedITChildExitCode -Name "driver updates" -ExitCode $rc
            }
        }
    )
}

function Invoke-RelaxedITTaskPhase
{
    <#
    .SYNOPSIS
        Runs all steps of one phase (When) in order, each in its own try/catch. Returns what the steps return.
        A step listed in $Disabled is skipped (and noted in run.json), unless it is Required.
    #>
    param (
        [Parameter(Mandatory = $true)][object[]]$Steps,
        [Parameter(Mandatory = $true)][string]$When,
        $Context,
        [string[]]$Disabled = @()
    )
    foreach ($step in @($Steps | Where-Object { $_.When -eq $When }))
    {
        if ($Disabled -contains $step.Name)
        {
            if ($step.Required)
            {
                Write-RelaxedIT -logtext "[WRN] step ""$($step.Name)"" is required, ""disabledSteps"" in relaxedit.json ignored" -ForegroundColor Yellow
            }
            else
            {
                Write-RelaxedIT -logtext "[SKIP] step ""$($step.Name)"" disabled in relaxedit.json"
                Add-RelaxedITRunStep -Name $step.Name -Status "disabled"
                if ($step.Key) { $script:RelaxedITStepCodes[$step.Key] = 0 }
                continue
            }
        }
        Invoke-RelaxedITStep -Name $step.Name -Script $step.Script -ArgumentList @(, $Context) -Key $step.Key -Code ([int]$step.Code)
    }
}

function New-RelaxedITRun
{
    <#
    .SYNOPSIS
        Starts the summary of one task run (lives in memory until Save-RelaxedITRun writes it to run.json).
    #>
    param (
        [int]$Ring = 1
    )
    $version = $null
    $mod = Get-Module RelaxedIT.Update
    if ($mod) { $version = "" + ($mod | Sort-Object Version -Descending | Select-Object -First 1).Version }
    $script:RelaxedITRun = [ordered]@{
        schemaVersion = $script:RelaxedITRunSchemaVersion
        computer      = [System.Environment]::MachineName
        version       = $version
        ring          = $Ring
        start         = (Get-Date).ToString("o")
        end           = $null
        due           = $null
        action        = "Running"
        exitCode      = $null
        steps         = New-Object System.Collections.ArrayList
        patch         = $null
    }
    return $script:RelaxedITRun
}

function Add-RelaxedITRunStep
{
    <#
    .SYNOPSIS
        Notes one step result in the current run. Does nothing outside a task run.
    #>
    param (
        [string]$Name,
        [string]$Status,
        [double]$Seconds = 0,
        [string]$ErrorText = $null,
        [int]$Code = 0
    )
    if ($null -eq $script:RelaxedITRun) { return }
    $entry = [ordered]@{ name = $Name; status = $Status; seconds = [math]::Round($Seconds, 1) }
    if ($Code -gt 0) { $entry["code"] = $Code }
    if ($ErrorText) { $entry["error"] = $ErrorText }
    $null = $script:RelaxedITRun.steps.Add($entry)
}

function Save-RelaxedITRun
{
    <#
    .SYNOPSIS
        Writes the current run to run.json (atomic). A run that was due is also kept as lastpatchrun.json,
        so the hourly "Skip" runs do not hide the last real patch run.
    #>
    param (
        [string]$Root = $script:RelaxedITRoot
    )
    if ($null -eq $script:RelaxedITRun) { return $null }
    if (-not (Test-Path -Path $Root)) { New-Item -ItemType Directory -Path $Root -Force | Out-Null }
    $path = Join-Path $Root "run.json"
    $tmp = "$path.tmp"
    ([pscustomobject]$script:RelaxedITRun) | ConvertTo-Json -Depth 6 | Set-Content -Path $tmp -Encoding UTF8
    Move-Item -Path $tmp -Destination $path -Force
    if ($script:RelaxedITRun.due -eq $true)
    {
        Copy-Item -Path $path -Destination (Join-Path $Root "lastpatchrun.json") -Force
    }
    return $path
}

function Get-RelaxedITRun
{
    <#
    .SYNOPSIS
        Reads run.json (last task run) or lastpatchrun.json (-LastPatch). $null if missing/unreadable.
    #>
    param (
        [string]$Root = $script:RelaxedITRoot,
        [switch]$LastPatch,
        [string]$Path
    )
    if (-not $Path) { $Path = Join-Path $Root $(if ($LastPatch) { "lastpatchrun.json" } else { "run.json" }) }
    if (-not (Test-Path -Path $Path)) { return $null }
    try
    {
        return (Get-Content -Path $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop)
    }
    catch
    {
        Write-RelaxedIT -logtext "[WRN] Get-RelaxedITRun: ""$Path"" unreadable: $($_.Exception.Message)"
        return $null
    }
}

function Send-RelaxedITRunReportAzLog
{
    <#
    .SYNOPSIS
        Reporter "azlog": run.json -> Azure Table ping. Same columns as before (action + patch counters).
    .NOTES
        Lives in RelaxedIT.Update on purpose and only uses RelaxedIT.AzLog.Run.Ping, which every AzLog version has:
        after a partial self update (or a rollback) Update and AzLog can be on different versions.
    #>
    param (
        [Parameter(Mandatory = $true)]$Run
    )
    # run.json "patch" field -> table column (only the fields that are there)
    $columns = [ordered]@{
        outdated = "patchOutdated"; ok = "patchOk"; busy = "patchBusy"; failed = "patchFailed"
        engines = "patchEngines"; time = "patchTime"; exitCode = "patchExitCode"
    }
    $details = @{}
    if ($Run.patch)
    {
        foreach ($p in $Run.patch.PSObject.Properties)
        {
            if (-not $columns.Contains($p.Name)) { continue }
            $details[$columns[$p.Name]] = if ($p.Name -in @("engines", "time")) { [string]$p.Value } else { [int]$p.Value }
        }
    }
    if ($details.Count -gt 0)
    {
        $null = RelaxedIT.AzLog.Run.Ping -action ([string]$Run.action) -Details $details
    }
    else
    {
        $null = RelaxedIT.AzLog.Run.Ping -action ([string]$Run.action)
    }
}

# endpoint of the RelaxedIT telemetry worker (telemetry/ in the repo). Empty = telemetry sends nothing.
$script:RelaxedITTelemetryUrl = "https://api.relaxedit-telemetry.workers.dev/v1/event"
# app name of the 3rd party patching run in the telemetry (see docs/spec-telemetry.md for the list of apps)
$script:RelaxedITTelemetryApp = "relaxedit-3rdparty"
# app name of the step errors, kept apart from the patch run: an hourly step error must not look like a failed patch run
$script:RelaxedITTelemetryStepApp = "relaxedit-update"
$script:RelaxedITTelemetryActions = @("Done", "DoneWithErrors", "Error")

function Get-RelaxedITInstallId
{
    <#
    .SYNOPSIS
        Random id of this RelaxedIT installation (C:\ProgramData\RelaxedIT\installid), created once.
        Only used for telemetry: no hostname, no user, nothing that points back to the PC.
    #>
    param (
        [string]$Root = $script:RelaxedITRoot
    )
    $path = Join-Path $Root "installid"
    if (Test-Path -Path $path)
    {
        $id = ("" + (Get-Content -Path $path -Raw -ErrorAction SilentlyContinue)).Trim().ToLower()
        if ($id -match '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') { return $id }
    }
    if (-not (Test-Path -Path $Root)) { New-Item -ItemType Directory -Path $Root -Force | Out-Null }
    $id = [guid]::NewGuid().ToString()
    Set-Content -Path $path -Value $id -Encoding ASCII
    return $id
}

function Set-RelaxedITSelfUpdateResult
{
    <#
    .SYNOPSIS
        Notes the result of a self update that really ran (selfupdate.json). The next telemetry "run" event sends it
        as counter selfUpdateOk or selfUpdateFailed and deletes the file. Self update and patch run are rarely in the
        same task run (72 h vs 8 h), so the result has to wait in a file. Never throws.
    #>
    param (
        [bool]$Ok,
        [string]$Root = $script:RelaxedITRoot
    )
    try
    {
        if (-not (Test-Path -Path $Root)) { New-Item -ItemType Directory -Path $Root -Force | Out-Null }
        [pscustomobject]@{ result = $(if ($Ok) { "ok" } else { "failed" }); time = (Get-Date).ToString("o") } |
            ConvertTo-Json -Compress | Set-Content -Path (Join-Path $Root "selfupdate.json") -Encoding UTF8
    }
    catch
    {
        Write-RelaxedIT -logtext "[INF] selfupdate.json not written (ignored): $($_.Exception.Message)"
    }
}

function Test-RelaxedITTelemetryEnabled
{
    <#
    .SYNOPSIS
        On by default (opt-out). $false if relaxedit.json says "telemetry": false, RELAXEDIT_TELEMETRY is 0/false/off/no
        or no url is known.
    #>
    param (
        [Parameter(Mandatory = $true)]$Config
    )
    $envValue = "" + $env:RELAXEDIT_TELEMETRY
    if (-not $envValue) { $envValue = "" + [System.Environment]::GetEnvironmentVariable("RELAXEDIT_TELEMETRY", "Machine") }
    if ($envValue -and $envValue.Trim().ToLower() -in @("0", "false", "off", "no")) { return $false }
    if (-not $Config.telemetryUrl) { return $false }
    # not set = on. Only an explicit "off" value switches it off.
    if ($null -eq $Config.telemetry -or "$($Config.telemetry)" -eq "") { return $true }
    return ("$($Config.telemetry)".ToLower() -notin @("false", "0", "off", "no"))
}

function New-RelaxedITTelemetryEvent
{
    <#
    .SYNOPSIS
        The fields every "run" event has: random install id, app, version, action, ring, PowerShell and Windows build.
    #>
    param (
        [Parameter(Mandatory = $true)]$Run,
        [Parameter(Mandatory = $true)][string]$App,
        [Parameter(Mandatory = $true)][string]$Action,
        [string]$Root = $script:RelaxedITRoot
    )
    $os = 0
    try { $os = [System.Environment]::OSVersion.Version.Build } catch { }
    return [ordered]@{
        v          = 1
        installId  = Get-RelaxedITInstallId -Root $Root
        app        = $App
        appVersion = [string]$Run.version
        event      = "run"
        action     = $Action
        ring       = [int]$Run.ring
        ps         = "$($PSVersionTable.PSVersion.Major).$($PSVersionTable.PSVersion.Minor)"
        os         = [int]$os
    }
}

function Send-RelaxedITTelemetryEvent
{
    <#
    .SYNOPSIS
        One POST, short timeout. Throws when it did not get there, the caller decides what that means.
    #>
    param (
        [Parameter(Mandatory = $true)]$Payload,
        [Parameter(Mandatory = $true)][string]$Url,
        [int]$TimeoutSec = 3
    )
    $body = [pscustomobject]$Payload | ConvertTo-Json -Depth 3 -Compress
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
    $null = Invoke-WebRequest -Uri $Url -Method Post -Body $body -ContentType "application/json" -TimeoutSec $TimeoutSec -UseBasicParsing -ErrorAction Stop
}

function Get-RelaxedITTelemetryPayload
{
    <#
    .SYNOPSIS
        The complete telemetry event for one finished patch run (event "run"). Exactly this, nothing more,
        goes out (see docs/spec-telemetry.md).
    #>
    param (
        [Parameter(Mandatory = $true)]$Run,
        [string]$Root = $script:RelaxedITRoot
    )
    $payload = New-RelaxedITTelemetryEvent -Run $Run -App $script:RelaxedITTelemetryApp -Action ([string]$Run.action) -Root $Root
    if ($Run.patch)
    {
        $patch = [ordered]@{}
        foreach ($name in @("outdated", "ok", "busy", "failed"))
        {
            if ($null -ne $Run.patch.$name) { $patch[$name] = [int]$Run.patch.$name }
        }
        if ($Run.patch.engines) { $patch["engines"] = [string]$Run.patch.engines }
        $payload["patch"] = $patch
    }
    $counters = [ordered]@{}
    # why a run ended with "Error" (the worker only takes counters >= 0, so no raw exit code):
    # patchKilled = the whole patch child hit the task timeout, patchCrash = the child failed in any other way
    if ($Run.patch -and $null -ne $Run.patch.exitCode -and [int]$Run.patch.exitCode -ne 0)
    {
        if ([int]$Run.patch.exitCode -eq -1) { $counters["patchKilled"] = 1 } else { $counters["patchCrash"] = 1 }
    }
    # packages whose installer hung and was killed (the run itself went on)
    if ($Run.patch -and [int]$Run.patch.timeout -gt 0) { $counters["patchTimeouts"] = [int]$Run.patch.timeout }
    # result of the last self update that was not sent yet (see Set-RelaxedITSelfUpdateResult)
    $selfUpdate = Join-Path $Root "selfupdate.json"
    if (Test-Path -Path $selfUpdate)
    {
        $r = $null
        try { $r = Get-Content -Path $selfUpdate -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop } catch { }
        if ($r.result -eq "ok") { $counters["selfUpdateOk"] = 1 }
        elseif ($r.result -eq "failed") { $counters["selfUpdateFailed"] = 1 }
    }
    if ($counters.Count -gt 0) { $payload["counters"] = $counters }
    return [pscustomobject]$payload
}

function Send-RelaxedITRunReportTelemetry
{
    <#
    .SYNOPSIS
        Reporter "telemetry": one fire-and-forget POST per finished patch run (Done, DoneWithErrors, Error).
        Short timeout, every error is swallowed and only logged: telemetry never breaks or slows the patching.
    #>
    param (
        [Parameter(Mandatory = $true)]$Run,
        [string]$Url = $script:RelaxedITTelemetryUrl,
        [int]$TimeoutSec = 3,
        [string]$Root = $script:RelaxedITRoot
    )
    if ([string]$Run.action -notin $script:RelaxedITTelemetryActions) { return }
    if (-not $Url) { return }
    try
    {
        Send-RelaxedITTelemetryEvent -Payload (Get-RelaxedITTelemetryPayload -Run $Run -Root $Root) -Url $Url -TimeoutSec $TimeoutSec
        Write-RelaxedIT -logtext "[INF] telemetry sent ($($Run.action))"
        # self update result is out, do not send it twice
        Remove-Item -Path (Join-Path $Root "selfupdate.json") -Force -ErrorAction SilentlyContinue
    }
    catch
    {
        Write-RelaxedIT -logtext "[INF] telemetry not sent (ignored): $($_.Exception.Message)"
    }
}

function Get-RelaxedITStepState
{
    <#
    .SYNOPSIS
        steperrors.json: which steps are broken right now and what of it was already sent.
          open      step key -> code, since, checked (last run that really executed the step)
          sent      "key:code" -> when it was last sent
          reported  the "key:code" list of the last event, empty = all fine
          cleared   when the last "something is ok again" event was sent
        Missing or unreadable file = empty state.
    #>
    param ([string]$Root = $script:RelaxedITRoot)
    $state = @{ open = @{}; sent = @{}; reported = @(); cleared = $null }
    $path = Join-Path $Root "steperrors.json"
    if (-not (Test-Path -Path $path)) { return $state }
    try
    {
        $json = Get-Content -Path $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        foreach ($p in $json.open.PSObject.Properties)
        {
            $state.open[$p.Name] = @{ code = [int]$p.Value.code; since = ConvertTo-RelaxedITTaskDate $p.Value.since; checked = ConvertTo-RelaxedITTaskDate $p.Value.checked }
        }
        foreach ($p in $json.sent.PSObject.Properties) { $state.sent[$p.Name] = ConvertTo-RelaxedITTaskDate $p.Value }
        $state.reported = @($json.reported | Where-Object { $_ } | ForEach-Object { "$_" })
        $state.cleared = ConvertTo-RelaxedITTaskDate $json.cleared
    }
    catch
    {
        Write-RelaxedIT -logtext "[INF] steperrors.json unreadable, starting new: $($_.Exception.Message)"
        $state = @{ open = @{}; sent = @{}; reported = @(); cleared = $null }
    }
    return $state
}

function Save-RelaxedITStepState
{
    param ([Parameter(Mandatory = $true)][hashtable]$State, [string]$Root = $script:RelaxedITRoot)
    $iso = { param($d) if ($d) { ([datetime]$d).ToUniversalTime().ToString("o") } }
    $open = [ordered]@{}
    foreach ($k in ($State.open.Keys | Sort-Object)) { $o = $State.open[$k]; $open[$k] = [ordered]@{ code = $o.code; since = & $iso $o.since; checked = & $iso $o.checked } }
    $sent = [ordered]@{}
    foreach ($k in ($State.sent.Keys | Sort-Object)) { $sent[$k] = & $iso $State.sent[$k] }
    $path = Join-Path $Root "steperrors.json"
    [pscustomobject]@{ open = $open; sent = $sent; reported = @($State.reported); cleared = & $iso $State.cleared } |
        ConvertTo-Json -Depth 4 | Set-Content -Path "$path.tmp" -Encoding UTF8
    Move-Item -Path "$path.tmp" -Destination $path -Force
}

function Send-RelaxedITStepTelemetry
{
    <#
    .SYNOPSIS
        End of every task run: tells the telemetry which steps are broken on this client, as numbers only
        (counters errSelfUpdate = 110, ...). One event with the complete state, app "relaxedit-update".
    .DESCRIPTION
        Sends when a step error (step + code) was not sent in the last 24 h, or when an error that was sent is gone
        (action "Done" when nothing is left, also at most once in 24 h). Everything fine and nothing sent before = no event.
        A step that did not run this time (drivers only run with the patching) keeps its last result, for 7 days at most.
        Never throws. Not sent = next run tries again.
    #>
    param (
        [Parameter(Mandatory = $true)]$Run,
        [Parameter(Mandatory = $true)][hashtable]$Codes,
        [string]$Url = $script:RelaxedITTelemetryUrl,
        [int]$TimeoutSec = 3,
        [string]$Root = $script:RelaxedITRoot,
        [datetime]$Now = (Get-Date)
    )
    if (-not $Url) { return }
    try
    {
        $Now = $Now.ToUniversalTime()
        $day = $Now.AddHours(-24)
        $isOld = { param($d, $limit) (-not $d) -or ([datetime]$d).ToUniversalTime() -le $limit }
        $state = Get-RelaxedITStepState -Root $Root

        foreach ($key in $Codes.Keys)
        {
            $code = [int]$Codes[$key]
            if ($code -le 0) { $state.open.Remove($key); continue }
            $known = $state.open[$key]
            $since = if ($known -and $known.code -eq $code) { $known.since } else { $Now }
            $state.open[$key] = @{ code = $code; since = $since; checked = $Now }
        }
        foreach ($key in @($state.open.Keys)) { if (& $isOld $state.open[$key].checked $Now.AddDays(-7)) { $state.open.Remove($key) } }
        foreach ($id in @($state.sent.Keys)) { if (& $isOld $state.sent[$id] $day) { $state.sent.Remove($id) } }

        $current = @($state.open.Keys | Sort-Object | ForEach-Object { "${_}:$($state.open[$_].code)" })
        $new = @($current | Where-Object { -not $state.sent.ContainsKey($_) })
        $gone = @($state.reported | Where-Object { $current -notcontains $_ })
        $tellGone = $gone.Count -gt 0 -and (& $isOld $state.cleared $day)

        if ($new.Count -gt 0 -or $tellGone)
        {
            $payload = New-RelaxedITTelemetryEvent -Run $Run -App $script:RelaxedITTelemetryStepApp -Root $Root `
                -Action $(if ($current.Count -gt 0) { "DoneWithErrors" } else { "Done" })
            if ($current.Count -gt 0)
            {
                $counters = [ordered]@{}
                foreach ($key in ($state.open.Keys | Sort-Object)) { $counters["err$key"] = $state.open[$key].code }
                $payload["counters"] = $counters
            }
            try
            {
                Send-RelaxedITTelemetryEvent -Payload $payload -Url $Url -TimeoutSec $TimeoutSec
                Write-RelaxedIT -logtext "[INF] telemetry sent, step errors: $(if ($current.Count -gt 0) { $current -join ', ' } else { 'none any more' })"
                foreach ($id in $current) { $state.sent[$id] = $Now }
                $state.reported = $current
                if ($gone.Count -gt 0) { $state.cleared = $Now }
            }
            catch
            {
                Write-RelaxedIT -logtext "[INF] telemetry (step errors) not sent, next run tries again: $($_.Exception.Message)"
            }
        }
        Save-RelaxedITStepState -State $state -Root $Root
    }
    catch
    {
        Write-RelaxedIT -logtext "[INF] telemetry (step errors) skipped: $($_.Exception.Message)"
    }
}

function Test-RelaxedITTelemetry
{
    <#
    .SYNOPSIS
        Live test of the telemetry endpoint: sends ONE event (default app "relaxedit-test", so the real app
        numbers stay clean) and shows status code, answer and time. Works without opt-in, it is a manual test.
    .PARAMETER App
        App name in the event. Default "relaxedit-test". Allowed: a-z 0-9 and -, 2-40 chars.
        The worker can limit the names (variable ALLOWED_APPS), then a free name comes back as 400 "app not allowed".
    .PARAMETER Version
        appVersion in the event. Default: version of the loaded RelaxedIT.Update module.
        Format like 1.2.3 or 1.2.3-beta, the worker drops anything else (event is still counted, version empty).
    .EXAMPLE
        Test-RelaxedITTelemetry
        Test-RelaxedITTelemetry -App relaxedit-3rdparty -Version 0.1.6
        Test-RelaxedITTelemetry -Url "http://localhost:8787/v1/event"
    #>
    param (
        [string]$App = "relaxedit-test",
        [string]$Version,
        [string]$Url = $script:RelaxedITTelemetryUrl,
        [int]$TimeoutSec = 10,
        [string]$Root = $script:RelaxedITRoot
    )
    $installId = try { Get-RelaxedITInstallId -Root $Root } catch { [guid]::NewGuid().ToString() }
    $version = $Version
    if (-not $version)
    {
        $mod = Get-Module RelaxedIT.Update
        if ($mod) { $version = "" + ($mod | Sort-Object Version -Descending | Select-Object -First 1).Version }
    }
    $os = 0
    try { $os = [System.Environment]::OSVersion.Version.Build } catch { }
    $body = [ordered]@{
        v          = 1
        installId  = $installId
        app        = $App.ToLower()
        appVersion = $version
        event      = "start"
        ps         = "$($PSVersionTable.PSVersion.Major).$($PSVersionTable.PSVersion.Minor)"
        os         = [int]$os
    } | ConvertTo-Json -Compress

    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $status = 0
    $answer = ""
    $worker = ""
    try
    {
        $resp = Invoke-WebRequest -Uri $Url -Method Post -Body $body -ContentType "application/json" -TimeoutSec $TimeoutSec -UseBasicParsing -ErrorAction Stop
        $status = [int]$resp.StatusCode
        $answer = "" + $resp.Content
        if ($resp.Headers) { $worker = "" + ($resp.Headers["x-relaxedit-worker"] | Select-Object -First 1) }
    }
    catch
    {
        if ($_.Exception.Response) { try { $status = [int]$_.Exception.Response.StatusCode } catch { } }
        # pwsh 7 has the answer body (e.g. "bad field: app not allowed") in ErrorDetails
        $answer = if ($_.ErrorDetails.Message) { $_.ErrorDetails.Message } else { $_.Exception.Message }
    }
    $result = [pscustomobject]@{
        Ok         = ($status -eq 204)
        StatusCode = $status
        Answer     = $answer
        Ms         = [int]$watch.Elapsed.TotalMilliseconds
        Worker     = $worker
        Url        = $Url
        Sent       = $body
    }
    $color = if ($result.Ok) { "Green" } else { "Red" }
    Write-RelaxedIT -logtext "[TEST] telemetry $Url app $($App.ToLower()) $version -> $status in $($result.Ms) ms, worker $worker $answer" -ForegroundColor $color
    return $result
}

# reporter name (relaxedit.json "reporters") -> function that gets the run object read from run.json
$script:RelaxedITReporters = [ordered]@{
    azlog     = "Send-RelaxedITRunReportAzLog"
    telemetry = "Send-RelaxedITRunReportTelemetry"
}
# error code of the step "report <name>". telemetry has none: it never fails a run and could not report itself
$script:RelaxedITReporterCodes = @{ azlog = 900 }

function Send-RelaxedITRunReport
{
    <#
    .SYNOPSIS
        Saves the current run to run.json and hands it (read back from the file) to every configured reporter.
        Each reporter runs in its own step: a broken reporter never stops the task or the other reporters.
    #>
    param (
        [string[]]$Reporters = @("azlog"),
        [string]$Root = $script:RelaxedITRoot
    )
    $path = Save-RelaxedITRun -Root $Root
    $run = if ($path) { Get-RelaxedITRun -Path $path } else { $null }
    if ($null -eq $run) { return }
    foreach ($name in $Reporters)
    {
        $cmd = $script:RelaxedITReporters[$name]
        if (-not $cmd)
        {
            Write-RelaxedIT -logtext "[WRN] unknown reporter ""$name"" in relaxedit.json, known: $($script:RelaxedITReporters.Keys -join ', ')" -ForegroundColor Yellow
            continue
        }
        $null = Invoke-RelaxedITStep "report $name ($($run.action))" { param($c, $r) & $c -Run $r } -ArgumentList @($cmd, $run) `
            -Key $(if ($script:RelaxedITReporterCodes[$name]) { "Report" + $name.Substring(0, 1).ToUpper() + $name.Substring(1).ToLower() }) -Code ([int]$script:RelaxedITReporterCodes[$name])
    }
}

function RelaxedIT.Update.Task
{
    <#
    .SYNOPSIS
        One task run. The steps come from Get-RelaxedITTaskStep, every step has its own try/catch.
        Self update always runs first, so a client can repair itself even when the 3rd party part is broken.
    .DESCRIPTION
        1. lock (no parallel runs)            5. due? (patchIntervalHours, default 8) else steps "notDue" + report "Skip"
        2. steps "always": self update,       6. report "Start", 3rd party patching in child process, waited for
           self heal, resources, log cleanup  7. timestamp + report "Done" ONLY on success, else "Error" -> retry next hour
                                              8. steps "afterPatch" (driver updates with timeout)
        Every run ends up in C:\ProgramData\RelaxedIT\run.json (due runs also in lastpatchrun.json).
        Reporters (relaxedit.json "reporters", default azlog) only read run.json.
    .OUTPUTS
        [int] 0 = ok / nothing due, 1 = finished with errors, 2 = patching failed (see Get-RelaxedITTaskExitCode)
    #>
    param (
        [string]$LastrunTime = (Join-Path $script:RelaxedITRoot "Update.Task.json"),
        [int]$writemode = 1,
        [int]$maxhours = 0,
        [int]$PatchTimeoutMinutes = 120,
        [int]$DriverTimeoutMinutes = 20
    )

    # log first: also the "another run is active" line belongs into the daily task log
    Start-RelaxedLog -action "Update.Task" -Daily
    $script:RelaxedITStepErrors = 0
    $script:RelaxedITStepCodes = @{}
    $telemetryOn = $false

    $mutex = New-Object System.Threading.Mutex($false, "Global\RelaxedIT.UpdateTask")
    $hasLock = $false
    try { $hasLock = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $hasLock = $true }
    if (-not $hasLock)
    {
        Write-RelaxedIT -logtext "[SKIP] another RelaxedIT.Update.Task is running."
        $mutex.Dispose()
        return 0
    }

    try
    {
        $cfg = Get-RelaxedITClientConfig
        if ($maxhours -le 0) { $maxhours = [int]$cfg.patchIntervalHours }
        $disabled = @($cfg.disabledSteps | Where-Object { $_ } | ForEach-Object { "$_" })
        $reporters = @($cfg.reporters | Where-Object { $_ } | ForEach-Object { "$_" })
        $reporters = @($reporters | Where-Object { $_ -ne "telemetry" })
        $telemetryOn = Test-RelaxedITTelemetryEnabled -Config $cfg
        if ($telemetryOn) { $reporters += "telemetry" }
        if ($cfg.telemetryUrl) { $script:RelaxedITTelemetryUrl = [string]$cfg.telemetryUrl }
        Write-RelaxedIT -logtext "[START] RelaxedIT.Update.Task ring $($cfg.ring), patch every $maxhours h, self update every $($cfg.moduleUpdateHours) h, telemetry $(if ($telemetryOn) { 'on (off: Set-RelaxedITClientConfig -Telemetry off)' } else { 'off' })"

        $null = New-RelaxedITRun -Ring ([int]$cfg.ring)
        $ctx = [pscustomobject]@{
            Config               = $cfg
            Root                 = $script:RelaxedITRoot
            PatchTimeoutMinutes  = $PatchTimeoutMinutes
            DriverTimeoutMinutes = $DriverTimeoutMinutes
        }
        $steps = Get-RelaxedITTaskStep

        $null = Invoke-RelaxedITTaskPhase -Steps $steps -When "always" -Context $ctx -Disabled $disabled

        if ($writemode -gt 1)
        {
            Write-RelaxedIT -LogText "Remove Timestamp file ""$LastrunTime""" -ForegroundColor Magenta
            Remove-Item -Path $LastrunTime -ErrorAction SilentlyContinue
        }

        if (-not (Compare-LastRun -LastrunTime $LastrunTime -maxHours $maxhours))
        {
            $script:RelaxedITRun.due = $false
            $null = Invoke-RelaxedITTaskPhase -Steps $steps -When "notDue" -Context $ctx -Disabled $disabled
            # light heartbeat: no Windows Update scan, no package lists
            $script:RelaxedITRun.action = "Skip"
            Send-RelaxedITRunReport -Reporters $reporters
            $code = Get-RelaxedITTaskExitCode -StepErrors $script:RelaxedITStepErrors
            $script:RelaxedITRun.exitCode = $code
            Write-RelaxedIT -logtext "[END] not due, exit code $code"
            return $code
        }

        $script:RelaxedITRun.due = $true
        $script:RelaxedITRun.action = "Start"
        Send-RelaxedITRunReport -Reporters $reporters

        $patchExit = Invoke-RelaxedITTaskPhase -Steps $steps -When "due" -Context $ctx -Disabled $disabled
        $patchExit = @($patchExit | Where-Object { $_ -is [int] }) | Select-Object -Last 1
        if ($null -eq $patchExit) { $patchExit = -2 } # step crashed before the child returned

        # what the child did (written by RelaxedIT.3rdParty.Update into state.json)
        $lastRun = Get-RelaxedIT3rdPartyLastRun
        # child killed or crashed before it wrote state.json: lastRun is from an older run, its numbers do not belong here
        $childRunTime = if ($lastRun -and $lastRun.time) { ConvertTo-RelaxedITTaskDate $lastRun.time } else { $null }
        $runStart = ConvertTo-RelaxedITTaskDate $script:RelaxedITRun.start
        if ($childRunTime -and $runStart -and $childRunTime -lt $runStart.AddMinutes(-1)) { $lastRun = $null }
        $failedApps = 0
        $patch = [ordered]@{ exitCode = [int]$patchExit }
        if ($lastRun)
        {
            $failedApps = [int]$lastRun.failed
            $patch["outdated"] = [int]$lastRun.outdated
            $patch["ok"] = [int]$lastRun.ok
            $patch["busy"] = [int]$lastRun.busy
            $patch["failed"] = $failedApps
            if ($null -ne $lastRun.timeout) { $patch["timeout"] = [int]$lastRun.timeout }
            $patch["engines"] = [string]$lastRun.engines
            $patch["time"] = [string]$lastRun.time
        }
        $script:RelaxedITRun.patch = $patch

        if ($patchExit -eq 0)
        {
            Update-LastRunTime -LastrunTime $LastrunTime
            $script:RelaxedITRun.action = if ($failedApps -gt 0) { "DoneWithErrors" } else { "Done" }
            Send-RelaxedITRunReport -Reporters $reporters
            Write-RelaxedIT -logtext "[DONE] 3rd party patching finished ($failedApps app(s) failed), timestamp updated."
        }
        else
        {
            Write-RelaxedIT -logtext "[WRN] 3rd party patching failed (exit $patchExit). Timestamp NOT updated -> retry at next trigger." -ForegroundColor Yellow
            $script:RelaxedITRun.action = "Error"
            Send-RelaxedITRunReport -Reporters $reporters
        }

        $null = Invoke-RelaxedITTaskPhase -Steps $steps -When "afterPatch" -Context $ctx -Disabled $disabled

        $code = Get-RelaxedITTaskExitCode -PatchExitCode $patchExit -FailedApps $failedApps -StepErrors $script:RelaxedITStepErrors
        $script:RelaxedITRun.exitCode = $code
        Write-RelaxedIT -logtext "[END] exit code $code (patch exit $patchExit, failed apps $failedApps, step errors $($script:RelaxedITStepErrors))"
        return $code
    }
    finally
    {
        # final state of the run (end time, exit code, all steps) - reporters already got their copy
        if ($script:RelaxedITRun)
        {
            # here and not as reporter: only now all steps are done, also the drivers after the patching
            if ($telemetryOn) { Send-RelaxedITStepTelemetry -Run $script:RelaxedITRun -Codes $script:RelaxedITStepCodes }
            $script:RelaxedITRun.end = (Get-Date).ToString("o")
            try { $null = Save-RelaxedITRun } catch { Write-RelaxedIT -logtext "[WRN] run.json not written: $($_.Exception.Message)" }
            $script:RelaxedITRun = $null
        }
        try { $mutex.ReleaseMutex() } catch { }
        $mutex.Dispose()
    }
}

function RelaxedIT.Install.All
{
    param (
        [string]$Scope = "AllUsers"
    )

    if ($Scope -eq "AllUsers")
    {
        if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator"))
        {
            Write-RelaxedIT -logtext "[ERR] Please run this script as an administrator or use -Scope CurrentUser"
            return
        }
    }

    try
    {
        Install-Module -Name "RelaxedIT" -Force -Scope $Scope -AllowClobber -ErrorAction Stop
        Install-Module -Name "RelaxedIT.Update" -Force -Scope $Scope -AllowClobber -ErrorAction Stop
        Write-RelaxedIT -logtext "RelaxedIT.Install.All DONE"
    }
    catch
    {
        Write-RelaxedIT -logtext ("[ERR] RelaxedIT.Install.All failed: " + $_.Exception.Message) -ForegroundColor Red
    }
}

function Test-RelaxedITCompareLastRun
{
    <#
    .SYNOPSIS
        Prüft die Compare-LastRun-Logik mit mehreren Testfällen.
    .DESCRIPTION
        Legt temporäre Timestamp-Dateien an und vergleicht das Ergebnis von Compare-LastRun.
        Gibt am Ende $true zurück, wenn alle Tests erfolgreich sind, sonst $false.
    #>

    param (
        # own temp folder: before, the test files (recent/old/malformed.json) were left in C:\ProgramData\RelaxedIT
        [string]$LastrunTime = (Join-Path ([System.IO.Path]::GetTempPath()) ("RelaxedIT-CompareLastRun-" + [guid]::NewGuid().ToString("N") + "\Update.Task.json")),
        [int]$MaxHours = 72
    )

    $TempDir = Split-Path -Path $LastrunTime
    if (-not (Test-Path $TempDir)) { New-Item -ItemType Directory -Path $TempDir -Force | Out-Null }

    $failures = @()

    # Case A: Missing file -> should return $true (proceed)
    $fileA = Join-Path $TempDir "missing.json"
    if (Test-Path $fileA) { Remove-Item $fileA -Force }
    $resA = Compare-LastRun -LastrunTime $fileA -maxHours $MaxHours
    if (-not $resA) { $failures += "MissingFile expected true, got false" }

    # Case B: Recent run (1 hour ago) -> should return $false (skip)
    $fileB = Join-Path $TempDir "recent.json"
    $payloadB = @{ LastRun = ((Get-Date).AddHours(-1)).ToString("o") } | ConvertTo-Json
    $payloadB | Set-Content -Path $fileB -Force
    $resB = Compare-LastRun -LastrunTime $fileB -maxHours $MaxHours
    if ($resB) { $failures += "RecentRun expected false, got true" }

    # Case C: Old run (100 hours ago) -> should return $true (proceed)
    $fileC = Join-Path $TempDir "old.json"
    $payloadC = @{ LastRun = ((Get-Date).AddHours(-100)).ToString("o") } | ConvertTo-Json
    $payloadC | Set-Content -Path $fileC -Force
    $resC = Compare-LastRun -LastrunTime $fileC -maxHours $MaxHours
    if (-not $resC) { $failures += "OldRun expected true, got false" }

    # Case D: Malformed JSON -> should return $true (proceed, error handled)
    $fileD = Join-Path $TempDir "malformed.json"
    "{ NotAValidJson }" | Set-Content -Path $fileD -Force
    $resD = Compare-LastRun -LastrunTime $fileD -maxHours $MaxHours
    if (-not $resD) { $failures += "MalformedJSON expected true, got false" }

    # Clean up temp files
    foreach ($f in @($fileA, $fileB, $fileC, $fileD)) { Remove-Item -Path $f -Force -ErrorAction SilentlyContinue }
    if (-not (Get-ChildItem -Path $TempDir -Force -ErrorAction SilentlyContinue)) { Remove-Item -Path $TempDir -Force -ErrorAction SilentlyContinue }

    if ($failures.Count -eq 0)
    {
        Write-RelaxedIT -LogText "Test-CompareLastRun: ALL TESTS PASSED"
        return $true
    }
    else
    {
        Write-RelaxedIT -LogText ("Test-CompareLastRun: FAILURES: " + ($failures -join "; ")) -ForegroundColor Red
        return $false
    }
}
