#Requires -Version 7.0
﻿<#
.SYNOPSIS
    LOCAL FALLBACK for publishing. The normal way is a git tag (see README "Release"):
        git tag v0.1.0; git push origin v0.1.0

.DESCRIPTION
    Same build as the GitHub pipeline (build.ps1): tests, build into ./out, publish. Repo files stay unchanged.
    Needs vars.ps1 (copy vars.template.ps1, gitignored) with $key = gallery API key.
    Afterwards tag the same version, so git and the gallery match:  git tag v<Version>; git push origin v<Version>
    (the pipeline then skips the modules that are already published).

.EXAMPLE
    .\publish.ps1 -Version 0.1.0
.EXAMPLE
    .\publish.ps1 -Version 0.1.0 -SkipTests
#>
[CmdletBinding()]
param (
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^\d+\.\d+\.\d+$')]
    [string]$Version,
    [switch]$SkipTests,
    # skip the "are you sure" question (for scripted use)
    [switch]$Force
)

$ErrorActionPreference = "Stop"
Set-Location -Path $PSScriptRoot

if (-not (Test-Path -Path ./vars.ps1))
{
    throw "vars.ps1 missing: copy vars.template.ps1 to vars.ps1 and set `$key"
}
. ./vars.ps1

if (-not $SkipTests)
{
    # Windows ships Pester 3.4; the tests need Pester 5 (Install-Module Pester -Scope CurrentUser -SkipPublisherCheck -Force)
    try
    {
        Remove-Module Pester -ErrorAction SilentlyContinue
        Import-Module Pester -MinimumVersion 5.0.0 -Force -ErrorAction Stop
    }
    catch
    {
        throw "Pester 5 missing. Install it once: Install-Module Pester -Scope CurrentUser -SkipPublisherCheck -Force"
    }
    $result = Invoke-Pester -Path ./tests -PassThru -Output Normal
    if ($result.FailedCount -gt 0) { throw "$($result.FailedCount) test(s) failed - not publishing" }
}

if (-not $Force)
{
    Write-Warning ("This publishes $Version to the PowerShell Gallery NOW. Ring 0 clients take it at their next self update, ring 1 after 48 h. " +
        "Clients still on 0.0.x have no ring delay and take it immediately. Normal way: test on a ring 0 PC, then git tag v$Version.")
    if ((Read-Host "Publish $Version now? (yes/no)") -ne "yes")
    {
        Write-Output "aborted, nothing published."
        return
    }
}

& ./build.ps1 -Version $Version -Publish -ApiKey $key
