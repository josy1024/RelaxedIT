Get-Module RelaxedIT* | Remove-Module -Force

import-module .\src\RelaxedIT.Update\RelaxedIT.Update.psm1
import-module .\src\RelaxedIT.3rdParty\RelaxedIT.3rdParty.psm1
import-module .\src\RelaxedIT.AzLog\RelaxedIT.AzLog.psm1

Test-RelaxedIT.Update

Set-RelaxedITClientConfig -Ring 0 -Telemetry on
RelaxedIT.Update.All
