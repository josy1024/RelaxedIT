
function Test-RelaxedIT
{
    $ver = "0.0.99"
    write-host (Get-ColorText -text "[Test] ""RelaxedIT.module"" - optimized for pwsh7 v: $ver :-)")
    return $ver
}

function Get-ColorText
{
    <#
    .SYNOPSIS
    Colors specific patterns in the input text. " ( nummber and dates "

    .DESCRIPTION
    The Get-ColorText function takes a string input and applies color formatting to specific patterns such as dates, digits, quoted text, and text within parentheses.

    .PARAMETER text
    The input text to be color formatted.

    .EXAMPLE
    $sampleText = "01/03/2025 [ERR][INF][Bracket] This is a null ""sample text"" dbNull @varname with a date 2023-03-04 18:15 (komment) and a number 123. bollean true and false "
    Get-ColorText -text $sampleText

    .NOTES
    Author: Josef Lahmer
    Date: 5.3.2025
    #>
    param (
        [string]$text
    )

    # Define regex patterns
    $digitPattern = '\b\d+\b'
    $digitPattern = '\ \d+\b'
    $varPattern = '@\w+'
    $datePatternDDMMYYYY = '\b\d{2}\.\d{2}\.\d{4}\b'
    $datePatternYYYYMMDD = '\b\d{4}-\d{2}-\d{2}\b'
    $datePatternDDMMYYYY_slash = '\b\d{2}/\d{2}/\d{4}\b'
    $hourPattern = '\b\d{2}:\d{2}(:\d{2})?\b'
    $quotePattern = '\"[^\"]*\"'
    $darkGrayPattern = '\(.*?\)'
    $BracketPattern = '\[.*?\]'
    $bluePattern = '(?i)\b(true|false|null|DBNull)\b'
    $redPattern = '\b\!\b' # red match !
    $keywordPattern = '\b(BUG|ERR|WARN|WRN|INF|DEBUG|TRACE|TODO|DOWN)\b'


    # Replace patterns with colored text
    try
    {
        $text = [regex]::Replace($text, $darkGrayPattern, { param($match) "$([char]27)[90m$($match.Value)$([char]27)[0m" })  # DarkGray
        $text = [regex]::Replace($text, $BracketPattern, { param($match) "$([char]27)[90m$($match.Value)$([char]27)[0m" })  # DarkGray
        $text = [regex]::Replace($text, $datePatternYYYYMMDD, { param($match) "$([char]27)[32m$($match.Value)$([char]27)[0m" })   # Green for YYYY-MM-DD
        $text = [regex]::Replace($text, $datePatternDDMMYYYY_slash, { param($match) "$([char]27)[32m$($match.Value)$([char]27)[0m" })   # Green for DD/MM/YYYY
        $text = [regex]::Replace($text, $datePatternDDMMYYYY, { param($match) "$([char]27)[32m$($match.Value)$([char]27)[0m" })   # Green for DD.MM.YYYY
        $text = [regex]::Replace($text, $hourPattern, { param($match) "$([char]27)[32m$($match.Value)$([char]27)[0m" })   # Green for HH:MM:SS
        $text = [regex]::Replace($text, $digitPattern, { param($match) "$([char]27)[95m$($match.Value)$([char]27)[0m" })  # bright magenta: 35 (DarkMagenta) is the background colour of the Windows PowerShell 5.1 console, numbers were invisible
        $text = [regex]::Replace($text, $varPattern, { param($match) "$([char]27)[93m$($match.Value)$([char]27)[0m" }) # @variablename
        $text = [regex]::Replace($text, $quotePattern, { param($match) "$([char]27)[96m$($match.Value)$([char]27)[0m" })  # Cyan
        $text = [regex]::Replace($text, $bluePattern, { param($match) "$([char]27)[34m$($match.Value)$([char]27)[0m" })  # blue
        $text = [regex]::Replace($text, $redPattern, { param($match) "$([char]27)[31m$($match.Value)$([char]27)[0m" })  # red
        $text = [regex]::Replace($text, $keywordPattern, { param($match) "$([char]27)[31m$($match.Value)$([char]27)[0m" })  # red

    }
    catch
    {
        write-host "Get-ColorText ERROR: $text" -ForegroundColor Red
    }

    # Output the colored text
    return $text
}

function Get-RelaxedITConfig
{
    <#
    .SYNOPSIS
        json array config file
    .DESCRIPTION
        use a json config file
    .NOTES
        Information or caveats about the function e.g. 'This function is not supported in Linux'
    .LINK
        Specify a URI to a help page, this will show when Get-Help -Online is used.
    .EXAMPLE
        # $config = Get-RelaxedITConfig -match "2" -config .\mandant.json
        # $config.ConfigValue
    #>
    param (
        [String]$config = "config.json",
        [String]$id = "id",
        [String]$match = ""
    )

    if (-not (Test-Path -Path $config))
    {
        Write-RelaxedIT -logtext "[WRN] Get-RelaxedITConfig: config file ""$config"" not found"
        return
    }
    # -Raw + UTF8: Windows PowerShell 5.1 would read a file without BOM as ANSI (umlauts broken)
    try
    {
        $jsonobj = Get-Content -Path $config -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    }
    catch
    {
        Write-RelaxedIT -logtext "[ERR] Get-RelaxedITConfig: ""$config"" unreadable: $($_.Exception.Message)"
        return
    }

    # Find the object with the matching "anbieternr"
    if ($match -ne "")
    {
        $result = $jsonobj | Where-Object { $_.($id) -eq $match }
    }
    else
    {
        $result = $jsonobj
    }

    if ($result)
    {
        return $result
    }
    else
    {
        Write-RelaxedIT -logtext ("No configuration found for $id : $match")
    }
}

function Start-RelaxedLog
{
    [CmdletBinding()]
    param (
        [Parameter()]
        [string]$action = "action",
        [string]$logfilepath = "",
        # one file per day (e.g. Update.Task_2026-12-07.log) instead of one per start: the hourly task would create ~2000 files in 90 days
        [switch]$Daily
    )
    if (-not $logfilepath)
    {
        $logfilepath = Join-Path (Get-RelaxedITLogDir) "default.log"
    }
    if ($Daily)
    {
        $logname = "$action" + "_" + [datetime]::UtcNow.ToString("yyyy-MM-dd") + ".log"
    }
    else
    {
        $scriptName = ""
        if ($MyInvocation.ScriptName)
        {
            $scriptName = [System.IO.Path]::GetFileNameWithoutExtension($MyInvocation.ScriptName)
        }
        $logname = "$action" + $scriptName + (Get-LogDateFileString) + ".log"
    }

    $logfilepath = $logfilepath -replace "default\.log", $logname
    Set-EnvVar -name "relaxedlog" -value $logfilepath
}

function Test-RelaxedITAdmin
{
    <#
    .SYNOPSIS
        Returns $true when the current process runs elevated (Administrator or SYSTEM) on Windows.
    #>
    if (-not ($PSVersionTable.PSVersion.Major -le 5 -or $IsWindows))
    {
        return $false
    }
    try
    {
        $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    catch
    {
        return $false
    }
}

function Get-RelaxedITLogDir
{
    <#
    .SYNOPSIS
        Log folder: C:\ProgramData\RelaxedIT\logs when elevated (SYSTEM task, installer), otherwise the user's TEMP\RelaxedIT.
    #>
    if ($env:ProgramData -and (Test-RelaxedITAdmin))
    {
        return (Join-Path $env:ProgramData "RelaxedIT\logs")
    }
    return (Join-Path ([System.IO.Path]::GetTempPath()) "RelaxedIT")
}

function Remove-RelaxedITOldLogs
{
    <#
    .SYNOPSIS
        Deletes *.log files older than -Days (default 90) from the RelaxedIT log folder.
        bootstrap_*.log is excluded: bootstrap.ps1 keeps its monthly files ~400 days and cleans them up itself.
    #>
    [CmdletBinding()]
    param (
        [int]$Days = 90,
        [string]$Path = "",
        [string[]]$Exclude = @("bootstrap_*.log")
    )
    if (-not $Path)
    {
        $Path = Get-RelaxedITLogDir
    }
    if (-not (Test-Path -Path $Path))
    {
        return 0
    }
    $limit = (Get-Date).AddDays(-$Days)
    $old = @(Get-ChildItem -Path $Path -Filter "*.log" -File -ErrorAction SilentlyContinue | Where-Object {
            $name = $_.Name
            $_.LastWriteTime -lt $limit -and -not ($Exclude | Where-Object { $name -like $_ })
        })
    foreach ($file in $old)
    {
        Remove-Item -Path $file.FullName -Force -ErrorAction SilentlyContinue
    }
    return $old.Count
}
function Write-RelaxedIT
{
    [CmdletBinding()]
    param (
        [Parameter()]
        [string]$logtext,
        [string]$logfilepath = "",
        [string]$ForegroundColor = "green", #compat only to Write-Host
        [string]$Color = "green", #compat only to Write-Host #todo add alias!
        [int]$level = 0,
        [switch]$noNewline = $false,
        [switch]$noWriteDate = $false
    )

    if (!($noWriteDate))
    {

        $envVarName = "LogDateStringEnv"
        $CurrentHour = [datetime]::UtcNow.ToString("yyyyMM.dd___HH")
        $StoredHour = [Environment]::GetEnvironmentVariable($envVarName, "Process")

        if ($StoredHour -ne $CurrentHour)
        {
            # New hour: write full date and update env var
            $dateString = (GET-LogDateString) + " "
            [Environment]::SetEnvironmentVariable($envVarName, $CurrentHour, "Process")
        }
        else
        {
            # Same hour: write only time
            $dateString = [datetime]::UtcNow.ToString("HH:mm:ss U\tc") + " "
        }

        write-host ("" + $dateString ) -ForegroundColor darkgray -NoNewline
    }

    write-host (Get-ColorText -text $logtext) -NoNewline:$noNewline


    # Überprüfen der Umgebungsvariable "relaxedlog"
    $relaxedlog = Get-EnvVar -name "relaxedlog"

    if (-not $relaxedlog)
    {
        if (-not $logfilepath)
        {
            $logfilepath = Join-Path (Get-RelaxedITLogDir) "default.log"
        }
        # name the file after the calling script/module, not after this function ("Write-RelaxedIT_...log" said nothing)
        $caller = "RelaxedIT"
        if ($MyInvocation.ScriptName)
        {
            $caller = [System.IO.Path]::GetFileNameWithoutExtension($MyInvocation.ScriptName)
        }
        $psscript = $caller + "_" + (Get-LogDateFileString) + ".log"
        $logfilepath = $logfilepath -replace "default\.log", $psscript
        Set-EnvVar -name "relaxedlog" -value $logfilepath
    }
    elseif (-not $logfilepath)
    {
        # bugfix: before, every line after the first one went to the parameter default (c:\temp\ps\default.log)
        $logfilepath = $relaxedlog
    }

    if ($relaxedlog -ne "nolog")
    {
        $baseDirectory = Split-Path -Path $logfilepath
        if ($baseDirectory -and -not (Test-Path -Path $baseDirectory))
        {
            New-Item -ItemType Directory -Path $baseDirectory -Force | Out-Null
        }
        # Logtext in die Datei schreiben
        try
        {
            # -ErrorAction Stop: otherwise a locked/unwritable file never reaches the catch and the line is lost silently
            Add-Content -Path $logfilepath -Value ("" + (Get-LogDateString) + " " + $logtext) -ErrorAction Stop
        }
        catch
        {
            $errortext = "[ERR]: `$logfilepath = ""$logfilepath"", `$relaxedlog = ""$relaxedlog"", `$baseDirectory = ""$baseDirectory"""
            write-host (Get-ColorText -text $errortext)
        }
    }
}

Function Get-LogDateString
{
    [CmdletBinding()]
    param (
        [Parameter()]
        [datetime] $date = [datetime]::UtcNow
    )
    <#
	.SYNOPSIS
		#GET-LogDateString #get-date
	.DESCRIPTION
		gibt #z_templates standard schoen formatiertes datum innerhalb der logfiles zurück
	#>
    return $date.ToUniversalTime().ToString("yyyy-MM-dd  HH:mm:ss U\tc")
}


Function Get-LogDateFileString
{
    [CmdletBinding()]
    param (
        [Parameter()]
        [datetime] $date = [datetime]::UtcNow
    )
    <#
	.SYNOPSIS
		#GET-LogDateString #get-date
	.DESCRIPTION
		gibt #z_templates standard schoen formatiertes datum innerhalb der logfiles zurück
	#>
    return $date.ToUniversalTime().ToString("yyyy-MM-dd___HHmm_ss_U\tc")
}

function Get-EnvVar
{
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true, ValueFromPipelineByPropertyName = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Name,

        [Parameter(Position = 1)]
        [System.EnvironmentVariableTarget]$Target = [System.EnvironmentVariableTarget]::Process,

        [Parameter(Position = 2)]
        [string]$Default = $null
    )

    process
    {
        try
        {
            $val = [System.Environment]::GetEnvironmentVariable($Name, $Target)
            if ($null -eq $val -and $null -ne $Default)
            {
                return $Default
            }
            return $val
        }
        catch
        {
            return $Default
        }
    }
}

# Funktion zum Setzen einer Umgebungsvariablen
function Set-EnvVar
{
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true, Position = 0, ValueFromPipelineByPropertyName = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Name,

        [Parameter(Position = 1, ValueFromPipeline = $true, ValueFromPipelineByPropertyName = $true)]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Value,

        [Parameter(Position = 2)]
        [System.EnvironmentVariableTarget]$Target = [System.EnvironmentVariableTarget]::Process
    )

    process
    {
        try
        {
            [System.Environment]::SetEnvironmentVariable($Name, $Value, $Target)
        }
        catch
        {
            Write-RelaxedIT -logtext "[ERR] Set-EnvVar: Failed to set '$Name': $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}
