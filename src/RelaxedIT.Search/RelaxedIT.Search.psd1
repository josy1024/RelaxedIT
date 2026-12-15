@{

RootModule = 'RelaxedIT.Search.psm1'

ModuleVersion = '0.0.98'

CompatiblePSEditions = @('Desktop', 'Core')

GUID = 'a7d4c1e2-5b3f-4e8a-9c6d-2f1b0e9a7c35'

Author = 'Josef Lahmer'

CompanyName = 'Unknown'

Copyright = '(c) Josef Lahmer. All rights reserved.'

Description = 'relaxed IT Search: local scripted search (Markdown brain, big CSV exports, PowerShell commands) that returns only the relevant hits, so an LLM context stays small. No AI, runs offline.'

PowerShellVersion = '5.1'

FunctionsToExport = 'Add-RelaxedContext',
               'ConvertTo-RelaxedNumber',
               'Find-RelaxedCommand',
               'Get-RelaxedContextPath',
               'Search-RelaxedCsv',
               'Search-RelaxedText',
               'Show-RelaxedContext'

CmdletsToExport = @()

VariablesToExport = @()

AliasesToExport = 'RelaxedIT.Explain'

PrivateData = @{

    PSData = @{

        Tags = @('search', 'markdown', 'csv', 'llm', 'context', 'RelaxedIT')

        LicenseUri = 'https://github.com/josy1024/RelaxedIT/blob/main/LICENSE'

        ProjectUri = 'https://github.com/josy1024/RelaxedIT'

        IconUri = 'https://raw.githubusercontent.com/josy1024/RelaxedIT/refs/heads/main/img/logo.png'

    } # End of PSData hashtable

 } # End of PrivateData hashtable

}
