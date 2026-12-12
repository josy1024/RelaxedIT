# RelaxedIT.Search: local, scripted search (no AI) that returns only the relevant hits,
# so an LLM / harness context stays small. Extra module: not installed on clients, not part of the self update.
# Runs on Windows PowerShell 5.1 and pwsh 7 (no ?:, no ??, no ConvertFrom-Json -AsHashtable).
#
# Environment variables:
#   RelaxedIT_Brain           default start point (file = follow links, folder = whole folder)
#   RelaxedIT_Brain_<Name>    start point for -Brain <Name>, e.g. RelaxedIT_Brain_firma
#   RelaxedIT_Kontext         set by every search: compact text of the last search (this session only)
#   RelaxedIT_ContextFile     optional: other path for the context file

$script:MaxContextEntries = 50

function Get-RelaxedContextPath
{
    <#
    .SYNOPSIS
        Path of the context file (one JSON line per search), shared between PowerShell sessions and harness calls.
    #>
    [CmdletBinding()]
    param ()

    if ($env:RelaxedIT_ContextFile) { return $env:RelaxedIT_ContextFile }
    $base = $env:LOCALAPPDATA
    if (-not $base) { $base = Join-Path $HOME ".local/share" }
    return (Join-Path (Join-Path $base "RelaxedIT") "context.jsonl")
}

function Add-RelaxedContext
{
    <#
    .SYNOPSIS
        Stores one search result in the context: $global:RelaxedITContext, $env:RelaxedIT_Kontext (its text) and the context file.
    .DESCRIPTION
        Used by Search-RelaxedText and Find-RelaxedCommand. Entry needs at least Time, Command, Pattern, Source, Files, Hits, Text.
        The context file keeps the last 50 entries, one JSON line each.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [object]$Entry
    )

    if (-not $global:RelaxedITContext) { $global:RelaxedITContext = [System.Collections.Generic.List[object]]::new() }
    $global:RelaxedITContext.Add($Entry)
    $env:RelaxedIT_Kontext = $Entry.Text
    try
    {
        $utf8 = New-Object System.Text.UTF8Encoding($false)
        $file = Get-RelaxedContextPath
        $dir = Split-Path -Parent $file
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $old = @()
        if (Test-Path -LiteralPath $file) { $old = @([System.IO.File]::ReadAllLines($file, $utf8) | Where-Object { $_ }) }
        $keep = @($old | Select-Object -Last ($script:MaxContextEntries - 1)) + @($Entry | ConvertTo-Json -Depth 5 -Compress)
        [System.IO.File]::WriteAllLines($file, [string[]]$keep, $utf8)
    }
    catch { Write-Warning "context file not written: $($_.Exception.Message)" }
}

function Search-RelaxedText
{
    <#
    .SYNOPSIS
        Searches Markdown/text files locally and returns only the hits with a few lines of context.

    .DESCRIPTION
        Start point is a file or a folder:
          * file (e.g. brain.md): searches the file and everything it links to ([text](x.md) and [[x]]), up to -Depth
          * folder or -DeepIndex: searches every file below the folder (-Include, default *.md)
        Without -Path: -Brain <Name> reads $env:RelaxedIT_Brain_<Name>, otherwise $env:RelaxedIT_Brain.
        Every search is stored in $global:RelaxedITContext, $env:RelaxedIT_Kontext and the context file
        (see Get-RelaxedContextPath). Show-RelaxedContext / RelaxedIT.Explain shows it again.

    .EXAMPLE
        Search-RelaxedText prusa -Path C:\Users\me\OneDrive\ClaudeAI\brain.md -AsText

    .EXAMPLE
        $env:RelaxedIT_Brain_firma = "D:\SharePoint\IT\brain.md"
        Search-RelaxedText "vpn", "fortigate" -Brain firma -DeepIndex -Context 5
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true, Position = 0)]
        [string[]]$Pattern,

        [string]$Path,

        [string]$Brain,

        # follow the whole folder instead of the links only
        [switch]$DeepIndex,

        # link depth from the start file (0 = start file only)
        [ValidateRange(0, 10)]
        [int]$Depth = 2,

        # lines before/after a hit
        [ValidateRange(0, 50)]
        [int]$Context = 3,

        [string[]]$Include = @("*.md"),

        # Pattern is a regex (default: plain text, case insensitive)
        [switch]$Regex,

        [int]$MaxFiles = 20,

        [int]$MaxHitsPerFile = 5,

        # hard limit for -AsText and $env:RelaxedIT_Kontext
        [int]$MaxChars = 6000,

        # compact text for an LLM instead of objects
        [switch]$AsText,

        # do not store this search in the context
        [switch]$NoSave
    )

    # ---------------------------------------------------------------- start point
    $source = $Path
    if (-not $source -and $Brain)
    {
        $source = [Environment]::GetEnvironmentVariable("RelaxedIT_Brain_$Brain")
        if (-not $source) { throw "Brain '$Brain' unknown: set `$env:RelaxedIT_Brain_$Brain to a brain.md or a folder." }
    }
    if (-not $source) { $source = $env:RelaxedIT_Brain }
    if (-not $source) { throw "No start point: use -Path, -Brain <Name> or set `$env:RelaxedIT_Brain (e.g. to your brain.md)." }
    if (-not (Test-Path -LiteralPath $source)) { throw "Start point not found: $source" }
    $source = (Resolve-Path -LiteralPath $source).ProviderPath
    $isFile = Test-Path -LiteralPath $source -PathType Leaf
    if ($isFile) { $root = Split-Path -Parent $source } else { $root = $source }

    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $skipDirs = '[\\/](\.git|\.obsidian|\.trash|node_modules)[\\/]'

    function Test-IncludeName([string]$name)
    {
        foreach ($inc in $Include) { if ($name -like $inc) { return $true } }
        return $false
    }

    # ---------------------------------------------------------------- file list
    $files = [System.Collections.Generic.List[object]]::new()   # @{ Path; Depth }
    if ($DeepIndex -or -not $isFile)
    {
        $mode = "Ordner"
        Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { (Test-IncludeName $_.Name) -and $_.FullName -notmatch $skipDirs } |
            ForEach-Object { $files.Add([pscustomobject]@{ Path = $_.FullName; Depth = 0 }) }
    }
    else
    {
        $mode = "Links, Tiefe $Depth"
        $seen = @{}
        $wikiIndex = $null
        $queue = [System.Collections.Generic.Queue[object]]::new()
        $queue.Enqueue([pscustomobject]@{ Path = $source; Depth = 0 })
        $seen[$source.ToLowerInvariant()] = $true
        while ($queue.Count -gt 0)
        {
            $item = $queue.Dequeue()
            $files.Add($item)
            if ($item.Depth -ge $Depth -or $item.Path -notlike "*.md") { continue }

            $dir = Split-Path -Parent $item.Path
            $text = [System.IO.File]::ReadAllText($item.Path, $utf8)
            $targets = [System.Collections.Generic.List[string]]::new()

            # [text](target.md "title") and [text](<target with spaces.md>)
            foreach ($m in [regex]::Matches($text, '\]\(\s*<([^>]+)>\s*\)|\]\(\s*([^)\s]+)(?:\s+"[^"]*")?\s*\)'))
            {
                $t = $m.Groups[1].Value
                if (-not $t) { $t = $m.Groups[2].Value }
                if ($t -match '^[a-zA-Z][a-zA-Z0-9+.-]+:') { continue }   # http:, mailto:, onenote: ... (not C:)
                $t = ($t -split '[#?]')[0]
                if (-not $t) { continue }
                $t = [Uri]::UnescapeDataString($t)
                if (-not [System.IO.Path]::IsPathRooted($t)) { $t = Join-Path $dir $t }
                $targets.Add($t)
            }

            # [[name]], [[folder/name|alias]], [[name#heading]]
            foreach ($m in [regex]::Matches($text, '\[\[([^\]\|#]+)(?:#[^\]\|]*)?(?:\|[^\]]*)?\]\]'))
            {
                $name = $m.Groups[1].Value.Trim()
                $candidate = Join-Path $dir $name
                if (-not [System.IO.Path]::GetExtension($candidate)) { $candidate = "$candidate.md" }
                if (Test-Path -LiteralPath $candidate -PathType Leaf) { $targets.Add($candidate); continue }
                if ($null -eq $wikiIndex)
                {
                    # built once and only when needed: file name -> path below the brain root
                    $wikiIndex = @{}
                    Get-ChildItem -LiteralPath $root -Recurse -File -Filter *.md -ErrorAction SilentlyContinue |
                        Where-Object { $_.FullName -notmatch $skipDirs } |
                        ForEach-Object { if (-not $wikiIndex.ContainsKey($_.BaseName.ToLowerInvariant())) { $wikiIndex[$_.BaseName.ToLowerInvariant()] = $_.FullName } }
                }
                $key = [System.IO.Path]::GetFileNameWithoutExtension($name).ToLowerInvariant()
                if ($wikiIndex.ContainsKey($key)) { $targets.Add($wikiIndex[$key]) }
            }

            foreach ($t in $targets)
            {
                if (-not [System.IO.Path]::GetExtension($t) -and (Test-Path -LiteralPath "$t.md" -PathType Leaf)) { $t = "$t.md" }
                if (-not (Test-Path -LiteralPath $t -PathType Leaf)) { continue }
                $full = [System.IO.Path]::GetFullPath($t)
                $k = $full.ToLowerInvariant()
                if ($seen.ContainsKey($k)) { continue }
                $seen[$k] = $true
                if (Test-IncludeName (Split-Path -Leaf $full)) { $queue.Enqueue([pscustomobject]@{ Path = $full; Depth = $item.Depth + 1 }) }
            }
        }
    }

    # ---------------------------------------------------------------- search
    $results = [System.Collections.Generic.List[object]]::new()   # @{ Path; Rel; Depth; Lines; HitLines }
    foreach ($f in $files)
    {
        try { $lines = [System.IO.File]::ReadAllLines($f.Path, $utf8) }
        catch { Write-Verbose "skip $($f.Path): $($_.Exception.Message)"; continue }
        $hitLines = [System.Collections.Generic.List[int]]::new()
        for ($i = 0; $i -lt $lines.Length; $i++)
        {
            foreach ($p in $Pattern)
            {
                if ($Regex) { $hit = [regex]::IsMatch($lines[$i], $p, 'IgnoreCase') }
                else { $hit = $lines[$i].IndexOf($p, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 }
                if ($hit) { $hitLines.Add($i); break }
            }
        }
        if ($hitLines.Count -eq 0) { continue }
        $rel = $f.Path
        if ($rel.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) { $rel = $rel.Substring($root.Length).TrimStart('\', '/') }
        $results.Add([pscustomobject]@{ Path = $f.Path; Rel = $rel; Depth = $f.Depth; Lines = $lines; HitLines = $hitLines })
    }
    # folder mode: most hits first; link mode: closest to the start file first (list is already in that order)
    if ($mode -eq "Ordner") { $results = @($results | Sort-Object -Property @{ Expression = { $_.HitLines.Count }; Descending = $true }, @{ Expression = { $_.Rel } }) }
    $totalFiles = @($results).Count
    $results = @($results | Select-Object -First $MaxFiles)

    # ---------------------------------------------------------------- hits as objects
    $hits = [System.Collections.Generic.List[object]]::new()
    foreach ($r in $results)
    {
        foreach ($i in ($r.HitLines | Select-Object -First $MaxHitsPerFile))
        {
            $from = [Math]::Max(0, $i - $Context)
            $to = [Math]::Min($r.Lines.Length - 1, $i + $Context)
            $before = @(); $after = @()
            if ($i -gt $from) { $before = @($r.Lines[$from..($i - 1)]) }
            if ($to -gt $i) { $after = @($r.Lines[($i + 1)..$to]) }
            $hits.Add([pscustomobject]@{
                    PSTypeName   = "RelaxedIT.SearchHit"
                    File         = $r.Path
                    RelativePath = $r.Rel
                    Line         = $i + 1
                    Text         = $r.Lines[$i]
                    Before       = $before
                    After        = $after
                    LinkDepth    = $r.Depth
                })
        }
    }

    # ---------------------------------------------------------------- compact text (merged context ranges per file)
    $sb = New-Object System.Text.StringBuilder
    $hitCount = 0
    foreach ($r in $results) { $hitCount += $r.HitLines.Count }
    [void]$sb.AppendLine(("# Search-RelaxedText ""{0}"" | {1} Dateien, {2} Treffer | Quelle: {3} ({4})" -f ($Pattern -join '", "'), $totalFiles, $hitCount, $source, $mode))
    if ($totalFiles -gt $MaxFiles) { [void]$sb.AppendLine("(nur die ersten $MaxFiles Dateien, mehr mit -MaxFiles)") }
    $cut = $false
    foreach ($r in $results)
    {
        if ($sb.Length -ge $MaxChars) { $cut = $true; break }
        [void]$sb.AppendLine("")
        [void]$sb.AppendLine("## " + ($r.Rel -replace '\\', '/'))
        $shown = @($r.HitLines | Select-Object -First $MaxHitsPerFile)
        $ranges = [System.Collections.Generic.List[object]]::new()
        foreach ($i in $shown)
        {
            $from = [Math]::Max(0, $i - $Context); $to = [Math]::Min($r.Lines.Length - 1, $i + $Context)
            if ($ranges.Count -gt 0 -and $from -le $ranges[$ranges.Count - 1][1] + 1) { $ranges[$ranges.Count - 1][1] = $to }
            else { $ranges.Add(@($from, $to)) }
        }
        $first = $true
        foreach ($range in $ranges)
        {
            if (-not $first) { [void]$sb.AppendLine("  --") }
            $first = $false
            for ($n = $range[0]; $n -le $range[1]; $n++)
            {
                if ($shown -contains $n) { $mark = ">" } else { $mark = " " }
                [void]$sb.AppendLine(("{0}{1,5}  {2}" -f $mark, ($n + 1), $r.Lines[$n]))
            }
        }
        if ($r.HitLines.Count -gt $shown.Count) { [void]$sb.AppendLine("  (+$($r.HitLines.Count - $shown.Count) weitere Treffer, -MaxHitsPerFile)") }
    }
    $text = $sb.ToString()
    if ($cut -or $text.Length -gt $MaxChars)
    {
        $text = $text.Substring(0, [Math]::Min($text.Length, $MaxChars)) + "`n... gekürzt bei $MaxChars Zeichen (-MaxChars oder enger suchen)`n"
    }

    # ---------------------------------------------------------------- context: session variable, env variable, file
    if (-not $NoSave)
    {
        $entry = [pscustomobject]@{
            Time    = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            Command = "Search-RelaxedText"
            Pattern = @($Pattern)
            Source  = $source
            Mode    = $mode
            Files   = $totalFiles
            Hits    = @($hits | ForEach-Object { [pscustomobject]@{ File = $_.File; Line = $_.Line; Text = $_.Text } })
            Text    = $text
        }
        Add-RelaxedContext -Entry $entry
    }

    if ($AsText) { return $text }
    return $hits
}

function Find-RelaxedCommand
{
    <#
    .SYNOPSIS
        Finds PowerShell commands by name, help text (synopsis, description) and parameter names. Default: RelaxedIT modules.

    .DESCRIPTION
        Get-Command only matches names. Find-RelaxedCommand also reads the help (Get-Help) and the parameters,
        so "search" finds Search-RelaxedText as well as commands that only mention searching in their help.
        Ranking: name hit 3, synopsis 2, description or parameter 1. Modules that are installed but not
        imported are found too (PowerShell module discovery).
        Like Search-RelaxedText the result is stored in the context (Show-RelaxedContext / RelaxedIT.Explain).

    .EXAMPLE
        Find-RelaxedCommand search -AsText
    .EXAMPLE
        Find-RelaxedCommand                          # all RelaxedIT commands
    .EXAMPLE
        Find-RelaxedCommand csv -Module *            # all modules: slower, help is read for every command
    #>
    [CmdletBinding()]
    param (
        # words to look for (or); empty = list every command of -Module
        [Parameter(Position = 0)]
        [string[]]$Pattern = @(),

        # module filter (wildcards); also commands whose name contains "relaxed" are always included
        [string]$Module = "RelaxedIT*",

        [int]$First = 30,

        [int]$MaxChars = 6000,

        [switch]$AsText,

        [switch]$NoSave
    )

    $commands = @(Get-Command -CommandType Function, Cmdlet, Alias -ErrorAction SilentlyContinue |
            Where-Object { $_.ModuleName -like $Module -or $_.Name -like "*relaxed*" } |
            Sort-Object -Property Name -Unique)
    if ($Module -ne "*")
    {
        # installed but not yet imported RelaxedIT modules
        $loaded = @{}
        foreach ($c in $commands) { $loaded[$c.Name] = $true }
        foreach ($c in @(Get-Command -Module $Module -ErrorAction SilentlyContinue))
        {
            if (-not $loaded.ContainsKey($c.Name)) { $commands += $c; $loaded[$c.Name] = $true }
        }
    }

    $found = [System.Collections.Generic.List[object]]::new()
    foreach ($cmd in $commands)
    {
        $target = $cmd
        $aliasOf = ""
        if ($cmd.CommandType -eq "Alias" -and $cmd.ResolvedCommand) { $target = $cmd.ResolvedCommand; $aliasOf = $target.Name }

        $synopsis = ""
        $description = ""
        try
        {
            $help = Get-Help -Name $target.Name -ErrorAction Stop
            $synopsis = (("" + $help.Synopsis) -replace '\s+', " ").Trim()
            # no comment based help: PowerShell puts the syntax into Synopsis
            if ($synopsis -like "$($target.Name)*" -and $synopsis -match '\[') { $synopsis = "" }
            if ($help.Description) { $description = (@($help.Description | ForEach-Object { $_.Text }) -join " ").Trim() }
        }
        catch { Write-Verbose "no help for $($target.Name)" }
        $params = @()
        if ($target.Parameters) { $params = @($target.Parameters.Keys | Where-Object { [System.Management.Automation.PSCmdlet]::CommonParameters -notcontains $_ -and [System.Management.Automation.PSCmdlet]::OptionalCommonParameters -notcontains $_ }) }

        $score = 0
        $matchedIn = [System.Collections.Generic.List[string]]::new()
        if ($Pattern.Count -eq 0) { $score = 1 }
        foreach ($p in $Pattern)
        {
            if ($cmd.Name.IndexOf($p, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or ($aliasOf -and $aliasOf.IndexOf($p, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)) { $score += 3; $matchedIn.Add("Name") }
            if ($synopsis.IndexOf($p, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $score += 2; $matchedIn.Add("Synopsis") }
            if ($description.IndexOf($p, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $score += 1; $matchedIn.Add("Description") }
            if (@($params | Where-Object { $_.IndexOf($p, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 }).Count -gt 0) { $score += 1; $matchedIn.Add("Parameter") }
        }
        if ($score -eq 0) { continue }

        $found.Add([pscustomobject]@{
                PSTypeName = "RelaxedIT.CommandHit"
                Name       = $cmd.Name
                AliasOf    = $aliasOf
                Module     = $cmd.ModuleName
                Synopsis   = $synopsis
                Parameters = $params
                MatchedIn  = @($matchedIn | Select-Object -Unique)
                Score      = $score
            })
    }
    $total = $found.Count
    $result = @($found | Sort-Object -Property @{ Expression = { $_.Score }; Descending = $true }, @{ Expression = { $_.Name } } | Select-Object -First $First)

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine(("# Find-RelaxedCommand ""{0}"" | {1} Befehle | Module: {2}" -f ($Pattern -join '", "'), $total, $Module))
    if ($total -gt $First) { [void]$sb.AppendLine("(nur die ersten $First, mehr mit -First)") }
    foreach ($r in $result)
    {
        $line = "* " + $r.Name
        if ($r.AliasOf) { $line += " (Alias für $($r.AliasOf))" }
        if ($r.Module) { $line += " [$($r.Module)]" }
        if ($r.Synopsis) { $line += ": " + $r.Synopsis }
        [void]$sb.AppendLine($line)
        if ($r.Parameters.Count -gt 0) { [void]$sb.AppendLine("    -" + ($r.Parameters -join " -")) }
    }
    $text = $sb.ToString()
    if ($text.Length -gt $MaxChars) { $text = $text.Substring(0, $MaxChars) + "`n... gekürzt bei $MaxChars Zeichen (-MaxChars oder enger suchen)`n" }

    if (-not $NoSave)
    {
        Add-RelaxedContext -Entry ([pscustomobject]@{
                Time    = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                Command = "Find-RelaxedCommand"
                Pattern = @($Pattern)
                Source  = "Module $Module"
                Mode    = "Befehle"
                Files   = $total
                Hits    = @($result | ForEach-Object { [pscustomobject]@{ File = $_.Module; Line = 0; Text = $_.Name } })
                Text    = $text
            })
    }

    if ($AsText) { return $text }
    return $result
}

function Search-RelaxedCsv
{
    <#
    .SYNOPSIS
        Searches CSV files locally and returns only the matching rows (by id, by one column or full text).

    .DESCRIPTION
        Three ways to search, all case insensitive:
          * -Id 42             exact match in the column "id" (no such column: the first column)
          * -Column first_name  only this column ("contains", with -Exact the whole cell)
          * nothing of both     full text over the whole row
        -Path is a CSV file or a folder (all *.csv below it). Without -Path: $env:RelaxedIT_Csv.
        Delimiter is detected from the header (, ; or tab), -Delimiter overrides it. UTF-8 with or without BOM.
        Without -AsText you get the rows as objects (like Import-Csv), with -AsText a compact block:
        header + matching raw lines per file, capped at -MaxRows and -MaxChars. Ready for an LLM.
        Like Search-RelaxedText the search is stored in the context (Show-RelaxedContext / RelaxedIT.Explain).

    .EXAMPLE
        Search-RelaxedCsv -Id 42 -Path .\traindata\MOCK_DATA.csv -AsText
    .EXAMPLE
        Search-RelaxedCsv iorgos -Column first_name -Path .\traindata\MOCK_DATA.csv
    .EXAMPLE
        Search-RelaxedCsv zoombox -Path .\traindata -AsText      # full text, every CSV in the folder
    #>
    [CmdletBinding()]
    param (
        # text to look for (or); with -Id it is not needed
        [Parameter(Position = 0)]
        [string[]]$Pattern = @(),

        # CSV file or folder; default $env:RelaxedIT_Csv
        [string]$Path,

        # exact match in column "id" (or the first column)
        [string[]]$Id,

        # search only this column (name from the header)
        [string]$Column,

        # whole cell must match (default: contains)
        [switch]$Exact,

        [string]$Delimiter,

        [int]$MaxRows = 20,

        [int]$MaxChars = 6000,

        [switch]$AsText,

        [switch]$NoSave
    )

    if (-not $Path) { $Path = $env:RelaxedIT_Csv }
    if (-not $Path) { throw "No CSV: use -Path or set `$env:RelaxedIT_Csv (file or folder)." }
    if (-not (Test-Path -LiteralPath $Path)) { throw "CSV not found: $Path" }
    if (-not $Id -and $Pattern.Count -eq 0) { throw "Nothing to search: give a pattern or -Id." }
    $source = (Resolve-Path -LiteralPath $Path).ProviderPath
    if (Test-Path -LiteralPath $source -PathType Leaf) { $csvFiles = @($source) }
    else { $csvFiles = @(Get-ChildItem -LiteralPath $source -Recurse -File -Filter *.csv | Sort-Object FullName | ForEach-Object { $_.FullName }) }

    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $all = [System.Collections.Generic.List[object]]::new()      # matching rows (objects)
    $perFile = [System.Collections.Generic.List[object]]::new()  # @{ File; Header; Lines; Count }
    $mode = "Volltext"
    if ($Id) { $mode = "Id" } elseif ($Column) { $mode = "Spalte $Column" }

    foreach ($file in $csvFiles)
    {
        $lines = @([System.IO.File]::ReadAllLines($file, $utf8) | Where-Object { $_.Trim() })
        if ($lines.Count -lt 2) { continue }
        $header = $lines[0]
        $d = $Delimiter
        if (-not $d)
        {
            $d = ","
            if (($header.Split(';').Count) -gt ($header.Split(',').Count)) { $d = ";" }
            if (($header.Split("`t").Count) -gt ($header.Split($d).Count)) { $d = "`t" }
        }
        $rows = @($lines | ConvertFrom-Csv -Delimiter $d)
        $names = @($rows[0].PSObject.Properties | ForEach-Object { $_.Name })
        # one row per line: raw line i+1 belongs to row i (no line breaks inside quoted cells)
        $rawOk = ($rows.Count -eq $lines.Count - 1)

        $col = $null
        if ($Id) { $col = $names[0]; if ($names -contains "id") { $col = "id" } }
        elseif ($Column)
        {
            $col = @($names | Where-Object { $_ -eq $Column }) | Select-Object -First 1
            if (-not $col) { Write-Verbose "column '$Column' not in $file ($($names -join ', '))"; continue }
        }

        $hitLines = [System.Collections.Generic.List[string]]::new()
        $count = 0
        for ($i = 0; $i -lt $rows.Count; $i++)
        {
            $row = $rows[$i]
            $hit = $false
            if ($Id)
            {
                $hit = @($Id | Where-Object { [string]::Equals(("" + $row.$col).Trim(), $_, [System.StringComparison]::OrdinalIgnoreCase) }).Count -gt 0
            }
            else
            {
                if ($col) { $cells = @("" + $row.$col) } else { $cells = @($row.PSObject.Properties | ForEach-Object { "" + $_.Value }) }
                foreach ($p in $Pattern)
                {
                    foreach ($c in $cells)
                    {
                        if ($Exact) { $hit = [string]::Equals($c.Trim(), $p, [System.StringComparison]::OrdinalIgnoreCase) }
                        else { $hit = $c.IndexOf($p, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 }
                        if ($hit) { break }
                    }
                    if ($hit) { break }
                }
            }
            if (-not $hit) { continue }
            $count++
            $all.Add($row)
            if ($hitLines.Count -lt $MaxRows)
            {
                if ($rawOk) { $hitLines.Add($lines[$i + 1]) }
                else { $hitLines.Add((@($names | ForEach-Object { "" + $row.$_ }) -join $d)) }
            }
        }
        if ($count -gt 0) { $perFile.Add([pscustomobject]@{ File = $file; Header = $header; Lines = $hitLines; Count = $count }) }
    }

    $what = @($Pattern)
    if ($Id) { $what = @($Id | ForEach-Object { "id=$_" }) }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine(("# Search-RelaxedCsv ""{0}"" | {1} Zeilen in {2} Dateien | Quelle: {3} ({4})" -f ($what -join '", "'), $all.Count, $perFile.Count, $source, $mode))
    foreach ($f in $perFile)
    {
        [void]$sb.AppendLine("")
        [void]$sb.AppendLine("## " + (Split-Path -Leaf $f.File))
        [void]$sb.AppendLine($f.Header)
        foreach ($l in $f.Lines) { [void]$sb.AppendLine($l) }
        if ($f.Count -gt $f.Lines.Count) { [void]$sb.AppendLine("(+$($f.Count - $f.Lines.Count) weitere Zeilen, -MaxRows)") }
    }
    $text = $sb.ToString()
    if ($text.Length -gt $MaxChars) { $text = $text.Substring(0, $MaxChars) + "`n... gekürzt bei $MaxChars Zeichen (-MaxChars oder enger suchen)`n" }

    if (-not $NoSave)
    {
        Add-RelaxedContext -Entry ([pscustomobject]@{
                Time    = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                Command = "Search-RelaxedCsv"
                Pattern = $what
                Source  = $source
                Mode    = $mode
                Files   = $perFile.Count
                Hits    = @($perFile | ForEach-Object { $f = $_; $f.Lines | ForEach-Object { [pscustomobject]@{ File = $f.File; Line = 0; Text = $_ } } })
                Text    = $text
            })
    }

    if ($AsText) { return $text }
    return $all.ToArray()
}

function Show-RelaxedContext
{
    <#
    .SYNOPSIS
        Shows (explains) what the last searches found. Reads the context file, so it also works in a new session.

    .EXAMPLE
        RelaxedIT.Explain            # last search as compact text
    .EXAMPLE
        Show-RelaxedContext -List    # one line per stored search
    .EXAMPLE
        Show-RelaxedContext -Clear
    #>
    [CmdletBinding()]
    param (
        # how many of the last searches to show
        [int]$Last = 1,

        [switch]$List,

        [switch]$Clear
    )

    $file = Get-RelaxedContextPath
    if ($Clear)
    {
        if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force }
        $global:RelaxedITContext = $null
        $env:RelaxedIT_Kontext = $null
        return "Kontext geleert."
    }

    $entries = [System.Collections.Generic.List[object]]::new()
    if (Test-Path -LiteralPath $file)
    {
        foreach ($line in [System.IO.File]::ReadAllLines($file, (New-Object System.Text.UTF8Encoding($false))))
        {
            if (-not $line) { continue }
            try { $entries.Add(($line | ConvertFrom-Json)) } catch { Write-Verbose "broken context line skipped" }
        }
    }
    if ($entries.Count -eq 0) { return "Kontext ist leer. Erst suchen, z.B. Search-RelaxedText prusa -Path ...\brain.md" }

    if ($List)
    {
        return @($entries | ForEach-Object { "{0}  {1} ""{2}""  {3} gefunden, {4} Treffer  ({5})" -f $_.Time, $_.Command, (@($_.Pattern) -join '", "'), $_.Files, @($_.Hits).Count, $_.Source })
    }
    return @($entries | Select-Object -Last $Last | ForEach-Object { "[{0}]`n{1}" -f $_.Time, $_.Text })
}

Set-Alias -Name RelaxedIT.Explain -Value Show-RelaxedContext
Export-ModuleMember -Function * -Alias *
