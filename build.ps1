#Requires -Version 7.0
<#
.SYNOPSIS
    One build for local and GitHub: copies all RelaxedIT modules to ./out, sets the version, regenerates
    FunctionsToExport and optionally publishes to the PowerShell Gallery. The repo files are never changed.

.DESCRIPTION
    Needs pwsh 7 (RelaxedIT.AzLog is a PowerShell 7 module, Update-ModuleManifest validates that).
    Used by .github/workflows/release.yml (tag vX.Y.Z) and by publish.ps1 (local fallback).
      * version: from the parameter (= git tag), written into every manifest + Test-RelaxedIT
      * FunctionsToExport: all top level functions of the psm1 (nested helper functions are ignored)
      * publish order: RelaxedIT core first (others depend on it), RelaxedIT.Update last
      * versions that already exist in the gallery are skipped, so a re-run is safe

.EXAMPLE
    ./build.ps1 -Version 0.1.0                           # build only, look at ./out
.EXAMPLE
    ./build.ps1 -Version 0.1.0 -Publish -ApiKey $key     # build + publish
.EXAMPLE
    ./build.ps1 -CheckExports                            # CI/test: are the manifests in the repo in sync with the psm1?
#>
[CmdletBinding(DefaultParameterSetName = "Build")]
param (
    [Parameter(Mandatory = $true, ParameterSetName = "Build")]
    [ValidatePattern('^\d+\.\d+\.\d+$')]
    [string]$Version,

    [Parameter(ParameterSetName = "Build")]
    [switch]$Publish,

    [Parameter(ParameterSetName = "Build")]
    [string]$ApiKey = "",

    [Parameter(ParameterSetName = "Build")]
    [string]$OutDir = (Join-Path $PSScriptRoot "out"),

    [Parameter(Mandatory = $true, ParameterSetName = "Check")]
    [switch]$CheckExports
)

$ErrorActionPreference = "Stop"

# publish order: core first, RelaxedIT.Update last
$modules = @(
    @{ Name = "RelaxedIT"; Path = (Join-Path $PSScriptRoot "RelaxedIT") }
    @{ Name = "RelaxedIT.Tools"; Path = (Join-Path $PSScriptRoot "src/RelaxedIT.Tools") }
    @{ Name = "RelaxedIT.AzLog"; Path = (Join-Path $PSScriptRoot "src/RelaxedIT.AzLog") }
    @{ Name = "RelaxedIT.3rdParty"; Path = (Join-Path $PSScriptRoot "src/RelaxedIT.3rdParty") }
    @{ Name = "RelaxedIT.EnergySaver"; Path = (Join-Path $PSScriptRoot "src/RelaxedIT.EnergySaver") }
    @{ Name = "RelaxedIT.Search"; Path = (Join-Path $PSScriptRoot "src/RelaxedIT.Search") }
    @{ Name = "RelaxedIT.ConsoleMenu"; Path = (Join-Path $PSScriptRoot "src/RelaxedIT.ConsoleMenu") }
    @{ Name = "RelaxedIT.Update"; Path = (Join-Path $PSScriptRoot "src/RelaxedIT.Update") }
)

function Get-TopLevelFunction
{
    # top level functions only (a function defined inside another function is not exported)
    param ([string]$Path)
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
    return @($ast.FindAll({
                param ($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Parent -is [System.Management.Automation.Language.NamedBlockAst] -and
                $node.Parent.Parent -eq $ast
            }, $true) | ForEach-Object { $_.Name } | Sort-Object -Unique)
}

# ------------------------------------------------------------------ check only
if ($CheckExports)
{
    $problems = 0
    foreach ($m in $modules)
    {
        $psm1 = Join-Path $m.Path "$($m.Name).psm1"
        $psd1 = Join-Path $m.Path "$($m.Name).psd1"
        $declared = @((Import-PowerShellDataFile -Path $psd1).FunctionsToExport | Sort-Object -Unique)
        $actual = Get-TopLevelFunction -Path $psm1
        $missing = @($actual | Where-Object { $declared -notcontains $_ })
        $extra = @($declared | Where-Object { $actual -notcontains $_ })
        if ($missing.Count -or $extra.Count)
        {
            $problems++
            Write-Output "[ERR] $($m.Name): not exported: $($missing -join ', ') | exported but missing: $($extra -join ', ')"
        }
        else
        {
            Write-Output "[OK] $($m.Name): $($actual.Count) functions"
        }
    }
    if ($problems) { throw "$problems manifest(s) out of sync. The release build regenerates them, but please fix the repo too." }
    return
}

# ------------------------------------------------------------------ build
if (Test-Path -Path $OutDir) { Remove-Item -Path $OutDir -Recurse -Force }
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
# EnergySaver requires RelaxedIT: the freshly built core in ./out must be discoverable (core is built first)
$env:PSModulePath = $OutDir + [IO.Path]::PathSeparator + $env:PSModulePath

foreach ($m in $modules)
{
    $target = Join-Path $OutDir $m.Name
    Copy-Item -Path $m.Path -Destination $target -Recurse -Force
    $psd1 = Join-Path $target "$($m.Name).psd1"
    $psm1 = Join-Path $target "$($m.Name).psm1"
    $functions = Get-TopLevelFunction -Path $psm1
    Update-ModuleManifest -Path $psd1 -ModuleVersion $Version -FunctionsToExport $functions
    Write-Output "[BUILD] $($m.Name) $Version ($($functions.Count) functions)"
}

# version string reported by Test-RelaxedIT (sent with the Azure ping) and Test-RelaxedIT.Update
$core = Join-Path $OutDir "RelaxedIT/RelaxedIT.psm1"
$text = (Get-Content -Raw -Path $core) -replace '\$ver = "[\d\.]+"', ('$ver = "' + $Version + '"')
[System.IO.File]::WriteAllText($core, $text, (New-Object System.Text.UTF8Encoding($true)))
$update = Join-Path $OutDir "RelaxedIT.Update/RelaxedIT.Update.psm1"
$text = (Get-Content -Raw -Path $update) -replace 'Test-RelaxedIT\.Update v[\d\.]+', ("Test-RelaxedIT.Update v" + $Version)
[System.IO.File]::WriteAllText($update, $text, (New-Object System.Text.UTF8Encoding($true)))

# manifests must be valid
foreach ($m in $modules)
{
    $null = Test-ModuleManifest -Path (Join-Path $OutDir "$($m.Name)/$($m.Name).psd1")
}
Write-Output "[OK] build $Version in $OutDir"

# ------------------------------------------------------------------ publish
if ($Publish)
{
    if (-not $ApiKey) { throw "-Publish needs -ApiKey" }
    $env:DOTNET_CLI_UI_LANGUAGE = "en-US"
    $env:NUGET_CLI_LANGUAGE = "en-US"
    foreach ($m in $modules)
    {
        if (Find-Module -Name $m.Name -RequiredVersion $Version -Repository PSGallery -ErrorAction SilentlyContinue)
        {
            Write-Output "[SKIP] $($m.Name) $Version already in the gallery"
            continue
        }
        Write-Output "[PUBLISH] $($m.Name) $Version"
        Publish-Module -Path (Join-Path $OutDir $m.Name) -Repository PSGallery -NuGetApiKey $ApiKey -ErrorAction Stop
    }
    Write-Output "[DONE] published $Version. Ring 0 clients take it at their next self update, ring 1 after 48 h."
}
