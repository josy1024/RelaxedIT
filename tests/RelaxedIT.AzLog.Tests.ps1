#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Azure log without Azure: the REST call is mocked. RelaxedIT.AzLog is a pwsh 7 module, skipped in Windows PowerShell 5.1.

BeforeDiscovery { $script:noPwsh = $PSVersionTable.PSVersion.Major -lt 7 }

Describe "Azure log ping" -Skip:$noPwsh {
    BeforeAll {
        if ($PSVersionTable.PSVersion.Major -lt 7) { return }
        $repo = Split-Path -Parent $PSScriptRoot
        Import-Module (Join-Path $repo "RelaxedIT/RelaxedIT.psd1") -Force
        Import-Module (Join-Path $repo "src/RelaxedIT.AzLog/RelaxedIT.AzLog.psd1") -Force
        $script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("relaxedit-azlog-" + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $script:tmp -Force | Out-Null
        $env:relaxedlog = Join-Path $script:tmp "test.log"
        $script:oldComputer = $env:COMPUTERNAME
        $env:COMPUTERNAME = "PC-TEST"
        function Set-TestConfig([hashtable]$Values)
        {
            $path = Join-Path $script:tmp ("azlog-" + [guid]::NewGuid() + ".json")
            $Values | ConvertTo-Json | Set-Content -Path $path -Encoding utf8BOM
            return $path
        }
        $script:good = @{ storageAccountName = "acc"; tableName = "table01"; sasToken = "?sv=1&sp=au&sig=GEHEIM%3D" }
    }
    AfterAll {
        if ($PSVersionTable.PSVersion.Major -lt 7) { return }
        Remove-Item -Path $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
        $env:relaxedlog = $null
        $env:COMPUTERNAME = $script:oldComputer
    }
    BeforeEach {
        # Get-EnvVar fallbacks of an earlier test must not leak into the next one
        foreach ($n in @("sasToken", "accountKey", "storageAccountName", "tableName")) { [Environment]::SetEnvironmentVariable("RelaxedIT.AzLog.$n", $null) }
        Mock -ModuleName RelaxedIT.AzLog Invoke-WebRequest { [pscustomobject]@{ StatusCode = 204 } }
    }

    It "sends one MERGE with the row of this computer and the patch counters" {
        RelaxedIT.AzLog.Run.Ping -config (Set-TestConfig $script:good) -action "Skip" -Details @{ patchOk = 2; patchEngines = "2/2"; nix = $null }
        Should -Invoke -ModuleName RelaxedIT.AzLog Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
            $row = [Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json
            "$Method" -eq "Merge" -and
            "$Uri" -eq "https://acc.table.core.windows.net/table01(PartitionKey='ping',RowKey='PC-TEST')?sv=1&sp=au&sig=GEHEIM%3D" -and
            $row.action -eq "Skip" -and $row.patchOk -eq 2 -and $row.patchEngines -eq "2/2" -and $row.PSObject.Properties.Name -notcontains "nix"
        }
    }

    It "needs no Azure DLL" {
        RelaxedIT.AzLog.Run.Ping -config (Set-TestConfig $script:good) -action "Skip"
        [System.AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetName().Name -like "Azure.*" } | Should -BeNullOrEmpty
    }

    It "throws when sending fails, and the SAS token is neither in the error nor in the log" {
        Mock -ModuleName RelaxedIT.AzLog Invoke-WebRequest { throw "403 for https://acc.table.core.windows.net/table01?sv=1&sig=GEHEIM%3D" }
        $err = { RelaxedIT.AzLog.Run.Ping -config (Set-TestConfig $script:good) -action "Skip" } | Should -Throw -PassThru
        $err.Exception.Message | Should -Match "sending failed: 403"
        $err.Exception.Message | Should -Not -Match "GEHEIM"
        $err.Exception.Data["RelaxedITCause"] | Should -Be 30
        Get-Content -Path $env:relaxedlog -Raw | Should -Not -Match "GEHEIM"
    }

    It "throws when the storage account is missing" {
        $cfg = $script:good.Clone(); $cfg.storageAccountName = ""
        $err = { RelaxedIT.AzLog.Run.Ping -config (Set-TestConfig $cfg) -action "Skip" } | Should -Throw -PassThru
        $err.Exception.Data["RelaxedITCause"] | Should -Be 10
    }

    It "no token configured: not used here, no error, nothing sent" {
        { RelaxedIT.AzLog.Run.Ping -config (Join-Path $script:tmp "neu/azlog.json") -action "Skip" } | Should -Not -Throw
        Should -Invoke -ModuleName RelaxedIT.AzLog Invoke-WebRequest -Times 0 -Exactly
    }

    It "account key: signed header, no token in the url" {
        $cfg = $script:good.Clone(); $cfg.accountKey = [Convert]::ToBase64String([byte[]](1..32))
        RelaxedIT.AzLog.Run.Ping -config (Set-TestConfig $cfg) -action "Skip"
        Should -Invoke -ModuleName RelaxedIT.AzLog Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
            $Headers["Authorization"] -match '^SharedKeyLite acc:[A-Za-z0-9+/]{43}=$' -and "$Uri" -notmatch "\?"
        }
    }
}
