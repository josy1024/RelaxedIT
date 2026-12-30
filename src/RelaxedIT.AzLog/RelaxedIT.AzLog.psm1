$script:RelaxedITRoot = if ($env:ProgramData) { Join-Path $env:ProgramData "RelaxedIT" } else { Join-Path ([System.IO.Path]::GetTempPath()) "RelaxedIT" }
$script:AzLogConfig = Join-Path $script:RelaxedITRoot "azlog.json"
# Azure Table: one string property may hold at most 64 KB (32 K UTF-16 chars)
$script:AzLogMaxChars = 30000

function New-RelaxedITAzLogError
{
    <#
    .SYNOPSIS
        Exception with a cause number in Data["RelaxedITCause"]: 10 = config incomplete, 30 = sending failed.
        RelaxedIT.Update can turn it into an error code, for everybody else it is a normal exception.
    #>
    param ([int]$Cause, [string]$Message)
    $e = New-Object System.InvalidOperationException($Message)
    $e.Data["RelaxedITCause"] = $Cause
    return $e
}

function Get-RelaxedITAzLogKeySignature
{
    <#
    .SYNOPSIS
        "SharedKeyLite" Authorization header for the Table service (only for clients that still have an accountKey).
        https://learn.microsoft.com/rest/api/storageservices/authorize-with-shared-key
    #>
    param (
        [Parameter(Mandatory = $true)][string]$StorageAccountName,
        [Parameter(Mandatory = $true)][string]$AccountKey,
        [Parameter(Mandatory = $true)][string]$Date,
        [Parameter(Mandatory = $true)][uri]$Uri
    )
    $hmac = New-Object System.Security.Cryptography.HMACSHA256
    try
    {
        $hmac.Key = [Convert]::FromBase64String($AccountKey)
        $text = "$Date`n/$StorageAccountName$($Uri.AbsolutePath)"
        $signature = [Convert]::ToBase64String($hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes($text)))
    }
    finally { $hmac.Dispose() }
    return "SharedKeyLite ${StorageAccountName}:$signature"
}

function Send-RelaxedITAzLogEntity
{
    <#
    .SYNOPSIS
        Insert or merge of one row in an Azure Table, plain REST call. Returns the HTTP status (204 = ok), throws on errors.
    .DESCRIPTION
        No Azure.Data.Tables.dll on purpose. The DLL (and 20+ dependencies via nuget) had to match the .NET version of
        pwsh: the current one does not run in pwsh 7.4/7.5. One HTTPS request needs nothing installed.
        The SAS needs "add" + "update" (see Add-RelaxedITAzLogToken).
    #>
    param (
        [Parameter(Mandatory = $true)][string]$StorageAccountName,
        [Parameter(Mandatory = $true)][string]$TableName,
        [Parameter(Mandatory = $true)][hashtable]$Entity,
        [string]$SasToken,
        [string]$AccountKey,
        [string]$Endpoint = "https://$StorageAccountName.table.core.windows.net",
        [int]$TimeoutSec = 30
    )
    $keys = foreach ($k in @("PartitionKey", "RowKey")) { [uri]::EscapeDataString(([string]$Entity[$k]).Replace("'", "''")) }
    $uri = "$Endpoint/$TableName(PartitionKey='$($keys[0])',RowKey='$($keys[1])')"
    $date = [datetime]::UtcNow.ToString("R", [Globalization.CultureInfo]::InvariantCulture)
    $headers = @{ "x-ms-date" = $date; "x-ms-version" = "2019-02-02"; Accept = "application/json;odata=nometadata" }
    if ($AccountKey)
    {
        $headers["Authorization"] = Get-RelaxedITAzLogKeySignature -StorageAccountName $StorageAccountName -AccountKey $AccountKey -Date $date -Uri $uri
    }
    else
    {
        $uri += "?" + $SasToken.TrimStart("?")
    }
    # bytes, not a string: umlauts must arrive as UTF-8
    $body = [Text.Encoding]::UTF8.GetBytes(($Entity | ConvertTo-Json -Compress))
    $response = Invoke-WebRequest -Uri $uri -Method Merge -Headers $headers -Body $body -ContentType "application/json" `
        -TimeoutSec $TimeoutSec -UseBasicParsing -ErrorAction Stop
    return [int]$response.StatusCode
}

function Limit-RelaxedITAzLogText
{
    <#
    .SYNOPSIS
        Cuts a string to what one Azure Table property can hold, marks the cut.
    #>
    param ([string]$Text, [int]$Max = $script:AzLogMaxChars)
    if ($null -eq $Text -or $Text.Length -le $Max) { return $Text }
    return $Text.Substring(0, $Max - 20) + " ...[cut " + $Text.Length + "]"
}

function Send-RelaxedITAzLogPing
{
    <#
    .SYNOPSIS
        Writes the row of this computer to the Azure Table. Throws when it did not get there, so the task step
        "report azlog" is an error and not "ok". No token configured = Azure log not used on this client, only a [WRN].
    #>
    [CmdletBinding()]
    param (
        [int]$interval = 300,
        [string]$config = $script:AzLogConfig,
        [string]$action = "",
        [string]$sasToken = "# initial",
        [string]$accountKey = "",
        # extra columns, e.g. patch counters from RelaxedIT.Update.Task (patchOk, patchFailed, ...)
        [hashtable]$Details = @{},
        # heartbeat only: no Windows Update scan, no package list (used for the hourly "Skip"); default for action Skip
        [switch]$Light
    )
    if ($action -eq "Skip") { $Light = $true }

    if (!(Test-Path -Path $config))
    {
        $base = (Get-Module RelaxedIT.AzLog).ModuleBase
        if (-not $base)
        {
            $base = $PSScriptRoot
        }
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $config) -Force
        Copy-Item -Path (Join-Path $base "azlog.json") -Destination $config
        Write-RelaxedIT "[Initial]: copy default config: ""$config"""
    }

    $configobj = Get-RelaxedITConfig -config $config

    if ($sasToken -ne "# initial")
    {
        $configobj.sasToken = $sasToken
        $configobj | ConvertTo-Json | Set-Content -Path $config -Encoding utf8BOM
    }

    if (-not [string]::IsNullOrWhiteSpace($accountKey))
    {
        $configobj | Add-Member -NotePropertyName "accountKey" -NotePropertyValue $accountKey -Force
        $configobj | ConvertTo-Json | Set-Content -Path $config -Encoding utf8BOM
    }

    $cfg = Get-RelaxedITConfig -config $config

    $currentSas = if ($cfg.sasToken) { [string]$cfg.sasToken } else { [string](Get-EnvVar -name "RelaxedIT.AzLog.sasToken") }
    $currentKey = if ($cfg.accountKey) { [string]$cfg.accountKey } else { [string](Get-EnvVar -name "RelaxedIT.AzLog.accountKey") }
    $storageAccountName = if ($cfg.storageAccountName) { [string]$cfg.storageAccountName } else { [string](Get-EnvVar -name "RelaxedIT.AzLog.storageAccountName") }
    $tableName = if ($cfg.tableName) { [string]$cfg.tableName } else { [string](Get-EnvVar -name "RelaxedIT.AzLog.tableName") }

    if (-not [string]::IsNullOrWhiteSpace($currentSas))
    {
        Set-EnvVar -name "RelaxedIT.AzLog.sasToken" -value $currentSas
    }
    if (-not [string]::IsNullOrWhiteSpace($currentKey))
    {
        Set-EnvVar -name "RelaxedIT.AzLog.accountKey" -value $currentKey
    }
    if (-not [string]::IsNullOrWhiteSpace($storageAccountName))
    {
        Set-EnvVar -name "RelaxedIT.AzLog.storageAccountName" -value $storageAccountName
    }
    if (-not [string]::IsNullOrWhiteSpace($tableName))
    {
        Set-EnvVar -name "RelaxedIT.AzLog.tableName" -value $tableName
    }

    $hasSas = (-not [string]::IsNullOrWhiteSpace($currentSas)) -and (-not $currentSas.StartsWith("#"))
    $hasKey = (-not [string]::IsNullOrWhiteSpace($currentKey)) -and (-not $currentKey.StartsWith("#"))

    if (-not $hasSas -and -not $hasKey)
    {
        Write-RelaxedIT -logtext "[WRN] RelaxedIT.AzLog.Run: CONFIG: No valid sasToken or accountKey configured for table ""$tableName""!"
        return
    }

    if (-not $storageAccountName)
    {
        Write-RelaxedIT -logtext "[ERR] RelaxedIT.AzLog.Run: Missing storage account name in config: $config" -ForegroundColor Red
        throw (New-RelaxedITAzLogError -Cause 10 -Message "Azure log: storage account name missing in ""$config""")
    }

    if ($hasKey)
    {
        Write-RelaxedIT -logtext "[WRN] RelaxedIT.AzLog: storage account KEY on this client = full access to every table of ""$storageAccountName"". Switch to a table SAS (RelaxedIT.AzLog.AddToken) and remove accountKey from ""$config""." -ForegroundColor Yellow
    }

    # Collect OS & Hardware inventory using PowerShell 7 compatible CIM cmdlets
    try
    {
        $winNtReg = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
        $displayVersion = $winNtReg.DisplayVersion
        $currentBuildNumber = $winNtReg.CurrentBuildNumber

        $productName = (Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue).Caption
        $biosVersion = (Get-CimInstance -ClassName Win32_BIOS -ErrorAction SilentlyContinue).SMBIOSBIOSVersion

        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue
        $manufacturer = $cs.Manufacturer
        $model = $cs.Model

        $relaxedver = Test-RelaxedIT -ErrorAction SilentlyContinue

        $cpu_info = Get-CimInstance -ClassName Win32_Processor -ErrorAction SilentlyContinue |
        Select-Object -Property Name, NumberOfCores, NumberOfLogicalProcessors

        $ram_info = Get-CimInstance -ClassName Win32_PhysicalMemory -ErrorAction SilentlyContinue |
        Measure-Object -Property Capacity -Sum
        $ramGB = if ($ram_info.Sum) { [math]::round($ram_info.Sum / 1GB, 2) } else { 0 }

        # Optional driver updates check (slow: Windows Update scan) - not for the hourly heartbeat
        $pendingdrivers = $null
        try
        {
            if (-not $Light -and (Get-Command Get-WindowsUpdate -ErrorAction SilentlyContinue))
            {
                $drivers = Get-WindowsUpdate -Category "Drivers" -ErrorAction SilentlyContinue
                if ($drivers)
                {
                    $pendingdrivers = Limit-RelaxedITAzLogText -Text (($drivers.Title | Sort-Object -Unique) -join "; ")
                }
            }
        }
        catch {}

        # Outdated third-party packages check
        $outdated = $null
        try
        {
            if (-not $Light -and (Get-Command RelaxedIT.3rdParty.chocolist -ErrorAction SilentlyContinue))
            {
                $outdated = Limit-RelaxedITAzLogText -Text ([string](RelaxedIT.3rdParty.chocolist -ErrorAction SilentlyContinue))
            }
        }
        catch {}
    }
    catch
    {
        Write-RelaxedIT -logtext ("# GetOSInventory (" + ($MyInvocation.ScriptName.Split("\")[-1]) + ") """ + $MyInvocation.MyCommand.Name + """: " + $MyInvocation.PSCommandPath + ": " + $_.Exception.Message + $_.Exception.ItemName) -ForegroundColor Red
        Write-RelaxedIT -logtext ($_ | Format-List * -Force | Out-String) -ForegroundColor Red
    }

    $entity = @{
        PartitionKey       = "ping"
        RowKey             = $env:COMPUTERNAME
        ServerName         = $env:COMPUTERNAME
        action             = $action
        displayVersion     = $displayVersion
        productName        = $productName
        currentBuildNumber = $currentBuildNumber
        biosVersion        = $biosVersion
        manufacturer       = $manufacturer
        model              = $model
        ramGB              = $ramGB
        cpu                = ($cpu_info | ConvertTo-Json -Compress)
        version            = $relaxedver
        pendingdrivers     = $pendingdrivers
        SoftwareOutdated   = $outdated
        PingTimeUTC        = (Get-LogDateFileString)
    }
    foreach ($d in $Details.GetEnumerator())
    {
        if ($entity.ContainsKey($d.Key)) { continue }
        $entity[$d.Key] = if ($d.Value -is [string]) { Limit-RelaxedITAzLogText -Text $d.Value } else { $d.Value }
    }
    # merge: a column that is not sent keeps its old value in the table
    foreach ($k in @($entity.Keys)) { if ($null -eq $entity[$k]) { $entity.Remove($k) } }

    $auth = if ($hasKey) { @{ AccountKey = $currentKey } } else { @{ SasToken = $currentSas } }
    try
    {
        $status = Send-RelaxedITAzLogEntity -StorageAccountName $storageAccountName -TableName $tableName -Entity $entity @auth
        Write-RelaxedIT -logtext "Azure log: ""$model"" $action OK (status $status)" -ForegroundColor Green
    }
    catch
    {
        # only the message: the full error record holds the request url, and that one ends with the SAS token
        $reason = "$($_.Exception.Message) $($_.ErrorDetails.Message)".Trim() -replace 'sig=[^&\s"]+', 'sig=***' -replace '\s+', ' '
        Write-RelaxedIT -logtext "[ERR] Azure log: ""$storageAccountName"" table ""$tableName"": $reason" -ForegroundColor Red
        throw (New-RelaxedITAzLogError -Cause 30 -Message "Azure log: sending failed: $reason")
    }
}

function Protect-RelaxedITAzLogConfig
{
    <#
    .SYNOPSIS
        azlog.json holds the SAS token: readable for SYSTEM + Administrators only (the folder gives Users read).
        The SYSTEM task re-applies this every hour (Set-RelaxedITRootAcl), this is for right after writing it.
    #>
    param ([string]$Path = $script:AzLogConfig)
    if (-not (Test-Path -Path $Path)) { return }
    if (-not ($PSVersionTable.PSVersion.Major -le 5 -or $IsWindows)) { return }
    $out = & icacls.exe $Path /inheritance:r /grant:r "*S-1-5-18:F" "*S-1-5-32-544:F" /C /Q 2>&1
    if ($LASTEXITCODE -ne 0) { Write-RelaxedIT -logtext "[WRN] icacls ""$Path"" rc $LASTEXITCODE : $out" -ForegroundColor Yellow }
}

function Install-RelaxedITAzLogPackage
{
    <#
    .SYNOPSIS
        Does nothing any more, the Azure log needs no packages. Kept because an older RelaxedIT.Update still calls it.
    #>
    [CmdletBinding()]
    param ([string]$PackageDestination)
    Write-RelaxedIT -logtext "[INF] Azure log: no packages needed any more, nothing to install"
}

function Add-RelaxedITAzLogToken
{
    <#
    .SYNOPSIS
        Creates a table-only SAS (add + update, no read/delete) with the Azure CLI on an admin PC and saves it to azlog.json.
    .DESCRIPTION
        The storage account key is only used here to sign the SAS and is never written to the client.
        -accountKey still stores a key (legacy), but the ping warns about it on every run.
    #>
    [CmdletBinding()]
    param(
        [string]$config = $script:AzLogConfig,
        [int]$years = 5,
        [string]$accountKey = ""
    )

    if (!(Test-Path -Path $config))
    {
        $base = (Get-Module RelaxedIT.AzLog).ModuleBase
        if (-not $base)
        {
            $base = $PSScriptRoot
        }
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $config) -Force
        Copy-Item -Path (Join-Path $base "azlog.json") -Destination $config
        Write-RelaxedIT "[Initial]: copy default config: '$config'"
    }

    $configobj = Get-RelaxedITConfig -config $config

    $storageAccountName = $configobj.storageAccountName
    if (-not $storageAccountName)
    {
        $storageAccountName = Read-Host "Enter storage account name"
        if (-not $storageAccountName) { Write-RelaxedIT -logtext "No storage account name provided. Aborting." -ForegroundColor Red; return }
        $configobj.storageAccountName = $storageAccountName
    }

    $tableName = $configobj.tableName
    if (-not $tableName)
    {
        $tableName = Read-Host "Enter table name (default: table01)"
        if (-not $tableName) { $tableName = "table01" }
        $configobj.tableName = $tableName
    }

    if (-not [string]::IsNullOrWhiteSpace($accountKey))
    {
        $configobj | Add-Member -NotePropertyName "accountKey" -NotePropertyValue $accountKey -Force
        $configobj | ConvertTo-Json | Set-Content -Path $config -Encoding utf8BOM
        Protect-RelaxedITAzLogConfig -Path $config
        Write-RelaxedIT -logtext "[WRN] Account key saved to $config - full storage access on this client. Prefer a table SAS." -ForegroundColor Yellow
        return $accountKey
    }

    $expiry = (Get-Date).AddYears($years).ToUniversalTime().ToString("yyyy-MM-ddTHH:mmZ")

    $azCmd = Get-Command az -ErrorAction SilentlyContinue
    if (-not $azCmd)
    {
        Write-RelaxedIT -logtext "[ERR] Azure CLI 'az' not found. Install Azure CLI and login ('az login') or configure accountKey/sasToken manually." -ForegroundColor Red
        return
    }

    # Table-level SAS, permissions "au" = add + update (upsert). No read, no delete, no other tables.
    # (the old fallback was an ACCOUNT SAS with rwdlacup = full access to all tables of all clients - removed)
    # The table must exist (a table SAS cannot create it): az storage table create --name <table> --account-name <account>
    $sas = $null
    try
    {
        $signKey = & az storage account keys list --account-name $storageAccountName --query "[0].value" -o tsv 2>$null
        if ($signKey)
        {
            $sas = & az storage table generate-sas --name $tableName --account-name $storageAccountName --account-key $signKey --expiry $expiry --permissions au --https-only -o tsv 2>$null
        }
    }
    catch {}

    if (-not $sas -or $sas -eq "")
    {
        Write-RelaxedIT -logtext "[ERR] Could not generate a table SAS via Azure CLI. Needs 'az login' with permission to list the storage account keys (only used to sign, not stored)." -ForegroundColor Red
        return
    }
    $sas = "$sas".Trim()

    if ($sas.StartsWith("?")) { $sas = $sas.Substring(1) }

    $configobj.sasToken = $sas
    $configobj | ConvertTo-Json | Set-Content -Path $config -Encoding utf8BOM

    Protect-RelaxedITAzLogConfig -Path $config
    Write-RelaxedIT -logtext "SAS token generated and saved to $config" -ForegroundColor Green
    return $sas
}

# Export Aliases for backwards compatibility with dot-separated names
Set-Alias -Name 'RelaxedIT.AzLog.Run.Ping' -Value 'Send-RelaxedITAzLogPing'
Set-Alias -Name 'RelaxedIT.AzLog.AddToken' -Value 'Add-RelaxedITAzLogToken'
Set-Alias -Name 'RelaxedIT.AzLog.InstalRequiredPackages' -Value 'Install-RelaxedITAzLogPackage'
Set-Alias -Name 'RelaxedIT.AzLog.InstallRequiredPackages' -Value 'Install-RelaxedITAzLogPackage'

Export-ModuleMember -Function 'Send-RelaxedITAzLogPing', 'Send-RelaxedITAzLogEntity', 'Get-RelaxedITAzLogKeySignature', 'New-RelaxedITAzLogError', 'Add-RelaxedITAzLogToken', 'Install-RelaxedITAzLogPackage', 'Limit-RelaxedITAzLogText', 'Protect-RelaxedITAzLogConfig' -Alias 'RelaxedIT.AzLog.Run.Ping', 'RelaxedIT.AzLog.AddToken', 'RelaxedIT.AzLog.InstalRequiredPackages', 'RelaxedIT.AzLog.InstallRequiredPackages'
