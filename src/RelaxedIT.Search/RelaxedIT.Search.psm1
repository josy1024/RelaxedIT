# RelaxedIT.Search: local, scripted search (no AI) that returns only the relevant hits,
# so an LLM / harness context stays small. Part of the self update (RelaxedIT.Update), so it is on every client too.
# Runs on Windows PowerShell 5.1 and pwsh 7 (no ?:, no ??, no ConvertFrom-Json -AsHashtable).
#
# Environment variables:
#   RelaxedIT_Brain           default start point (file = follow links, folder = whole folder)
#   RelaxedIT_Brain_<Name>    start point for -Brain <Name>, e.g. RelaxedIT_Brain_firma
#   RelaxedIT_Kontext         set by every search: compact text of the last search (this session only)
#   RelaxedIT_ContextFile     optional: other path for the context file
#   RelaxedIT_NoSave          1 = never write the context (agent runs, clients); 0 = write it even in an agent shell
#   CLAUDECODE                set by Claude Code: agent shell, the context is not written (unless RelaxedIT_NoSave=0)
#   RelaxedIT_Csv             default -Path of Search-RelaxedCsv
#   RelaxedIT_CsvIdColumn     default -IdColumn of Search-RelaxedCsv, e.g. "Auftragsnummer,P_Nummern"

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
        Writes nothing when $env:RelaxedIT_NoSave is 1/true, or in an agent shell ($env:CLAUDECODE=1) unless $env:RelaxedIT_NoSave is 0.
    #>
    [CmdletBinding()]
    param (
        # search result: Time, Command, Pattern, Source, Files, Hits, Text
        [Parameter(Mandatory = $true)]
        [object]$Entry
    )

    $ns = "" + $env:RelaxedIT_NoSave
    if ($ns -match '^(1|true|yes|ja)$') { return }
    if ($env:CLAUDECODE -and $ns -notmatch '^(0|false|no|nein)$') { return }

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
        Not stored with -NoSave, $env:RelaxedIT_NoSave=1 or in an agent shell ($env:CLAUDECODE=1; $env:RelaxedIT_NoSave=0 stores anyway).

    .EXAMPLE
        Search-RelaxedText prusa -Path C:\Users\me\OneDrive\ClaudeAI\brain.md -AsText

    .EXAMPLE
        $env:RelaxedIT_Brain_firma = "D:\SharePoint\IT\brain.md"
        Search-RelaxedText "vpn", "fortigate" -Brain firma -DeepIndex -Context 5
    #>
    [CmdletBinding()]
    param (
        # words to look for (or)
        [Parameter(Mandatory = $true, Position = 0)]
        [string[]]$Pattern,

        # start point: file (follow links) or folder; default $env:RelaxedIT_Brain
        [string]$Path,

        # named start point: reads $env:RelaxedIT_Brain_<Name>, e.g. firma
        [string]$Brain,

        # follow the whole folder instead of the links only
        [switch]$DeepIndex,

        # link depth from the start file (0 = start file only)
        [ValidateRange(0, 10)]
        [int]$Depth = 2,

        # lines before/after a hit
        [ValidateRange(0, 50)]
        [int]$Context = 3,

        # file filter for folders and -DeepIndex
        [string[]]$Include = @("*.md"),

        # Pattern is a regex (default: plain text, case insensitive)
        [switch]$Regex,

        # at most this many files in the answer (most hits first)
        [int]$MaxFiles = 20,

        # at most this many hits per file
        [int]$MaxHitsPerFile = 5,

        # hard limit for -AsText and $env:RelaxedIT_Kontext
        [int]$MaxChars = 6000,

        # compact text for an LLM instead of objects
        [switch]$AsText,

        # do not store this search in the context (same as $env:RelaxedIT_NoSave=1)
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
        Like Search-RelaxedText the result is stored in the context (Show-RelaxedContext / RelaxedIT.Explain),
        not with -NoSave, $env:RelaxedIT_NoSave=1 or in an agent shell ($env:CLAUDECODE=1).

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

        # at most this many commands (best ranking first)
        [int]$First = 30,

        # -AsText: hard limit for the text
        [int]$MaxChars = 6000,

        # compact list for an LLM instead of objects
        [switch]$AsText,

        # do not store this search in the context (same as $env:RelaxedIT_NoSave=1)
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

function ConvertTo-RelaxedNumber
{
    <#
    .SYNOPSIS
        Turns a CSV cell into a number: 30.5, 30,5, 1.234,56, 1,234.56, 12 %. Returns $null when it is no number.
    .DESCRIPTION
        For -Where in Search-RelaxedCsv. [double]"30,5" gives 305 in PowerShell (comma = thousands separator),
        so German exports need this. Rules: last of "." or "," is the decimal separator when the other one comes before it;
        only "," -> decimal comma; "1.234" (dot + exactly 3 digits, more than one group or a comma after) -> thousands.
    .EXAMPLE
        Search-RelaxedCsv -Path .\auftraege.csv -Where { (ConvertTo-RelaxedNumber $_.PKZ_Prz) -gt 30 }
    .EXAMPLE
        ConvertTo-RelaxedNumber "1.234,56"     # 1234.56
    #>
    # simple function on purpose (no CmdletBinding): it runs once per row in -Where, advanced functions cost ~3x more
    param (
        # cell text (or a number), e.g. "30,5", "1.234,56", "12 %"
        [object]$Value
    )
        if ($null -eq $Value) { return $null }
        if ($Value -is [double] -or $Value -is [int] -or $Value -is [long] -or $Value -is [decimal]) { return [double]$Value }
        $s = ("" + $Value).Trim().TrimEnd('%').Trim().Replace(' ', '').Replace([string][char]0xA0, '').Replace("'", '')
        if (-not $s) { return $null }
        $c = $s.LastIndexOf([char]44); $p = $s.LastIndexOf([char]46)
        if ($c -ge 0 -and $p -ge 0)
        {
            if ($c -gt $p) { $s = $s.Replace('.', '').Replace(',', '.') } else { $s = $s.Replace(',', '') }
        }
        elseif ($c -ge 0)
        {
            if ($s -match '^-?\d{1,3}(,\d{3}){2,}$') { $s = $s.Replace(',', '') } else { $s = $s.Replace(',', '.') }
        }
        elseif ($p -ge 0 -and $s -match '^-?\d{1,3}(\.\d{3}){2,}$') { $s = $s.Replace('.', '') }
        $n = 0.0
        if ([double]::TryParse($s, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$n)) { return $n }
        return $null
}

function Search-RelaxedCsv
{
    <#
    .SYNOPSIS
        Searches big CSV files locally and returns only the matching rows, small enough for an LLM context.

    .DESCRIPTION
        Streams the file line by line (no Import-Csv of the whole file), checks the raw line with IndexOf first
        and parses only the header and the candidate rows. 10 MB / 155 columns: well under a second, little RAM.

        Filters, all case insensitive, all must match (and):
          * Pattern            full text over the row, LITERAL (no regex); several patterns = or, with -All = and.
                               'a|b' searches for the text "a|b" (warning). Several words: 'a','b'. Regex: -Regex.
          * -Column x          pattern only in this column (-Exact: whole cell)
          * -Id 42             exact match in the id column (-IdColumn, $env:RelaxedIT_CsvIdColumn, "id", else the first column)
          * -Line 120          the record that starts at this line of the file (header = line 1)
          * -Where { ... }     scriptblock on the parsed row. Cells are text, numbers with decimal comma need
                               ConvertTo-RelaxedNumber: { (ConvertTo-RelaxedNumber $_.PKZ_Prz) -gt 30 }
                               Short form as string, numbers converted for you: -Where 'Kalk_Auflage -le 400 -and Kunde -like *GmbH*'
        Then -SortBy / -Descending / -Top, then -Select picks the output columns (wildcards ok: Kalk_*).
        -Count gives one line "N Treffer in M Dateien" (+ one line per file with hits, when there are several).
        -Columns shows only the column names (one line per kind of header).

        -Path takes files, folders and wildcards, several at once: -Path .\pp-auftraege-20*-schlank.csv, .\alt
        Folders are searched recursively for -Filter (default *.csv, e.g. -Filter *-schlank.csv).

        Cells with line breaks inside quotes are one record. Line = the line where the record starts.
        Encoding: BOM wins; without BOM UTF-8 if valid, else Windows-1252 (PrintPlus, Excel "CSV (Trennzeichen-getrennt)").
        -Encoding forces one (UTF8, 1252, ...). Delimiter , ; or tab is detected from the header.

        Without -AsText you get objects (like Import-Csv). With -AsText a compact TSV block per file:
        "Zeile<TAB>col1<TAB>col2", capped at -MaxRows, -MaxChars and -MaxCellChars. Get one full row later with -Line <n>.
        -Quiet leaves out the "# Search-RelaxedCsv ..." head line. -AsText values are compact (400,0 -> 400,
        5,5600 -> 5,56, 2026-03-31T00:00:00 -> 2026-03-31; 3 digits after the separator stay), -Compact:$false turns it off.
        -Id values without a hit are named: "Ohne Treffer (-Id): MA142248".

        Hints (| in the pattern, missing columns with the nearest names, missing paths) come once: in an agent shell
        ($env:CLAUDECODE, override $env:RelaxedIT_Agent=1/0) with -AsText/-Count as "Hinweis:" line in the text, else as warning.

        The search is stored in the context (Show-RelaxedContext) unless -NoSave, $env:RelaxedIT_NoSave=1
        or an agent shell ($env:CLAUDECODE=1; $env:RelaxedIT_NoSave=0 saves anyway).

    .EXAMPLE
        Search-RelaxedCsv -Id 42 -Path .\traindata\MOCK_DATA.csv -AsText
    .EXAMPLE
        Search-RelaxedCsv iorgos -Column first_name -Path .\traindata\MOCK_DATA.csv
    .EXAMPLE
        Search-RelaxedCsv "Kunde X", "Broschüre" -All -Count -Path .\export          # how many, before showing anything
    .EXAMPLE
        Search-RelaxedCsv "Kunde X" -Path .\export.csv -IdColumn Auftragsnummer -Select Auftragsnummer,Auftragsbezeichnung,DB1 -SortBy DB1 -Descending -Top 10 -AsText
    .EXAMPLE
        Search-RelaxedCsv -Line 1234 -Path .\export.csv -AsText                       # one full row
    .EXAMPLE
        Search-RelaxedCsv "Fadenheft" -Count -Path .\pp-auftraege-202*-schlank.csv    # 12 Treffer in 2 Dateien
    .EXAMPLE
        Search-RelaxedCsv "Pappband" -Path .\export -Filter *-schlank.csv -Where 'Kalk_Auflage -le 400' -Select Auftragsnummer,Kalk_Auflage -AsText
    .EXAMPLE
        Search-RelaxedCsv -Columns -Path .\export.csv                                 # column names only
    .EXAMPLE
        Search-RelaxedCsv 'fadenh(eft|eftung)' -Regex -Path .\export.csv -Count
    #>
    [CmdletBinding()]
    param (
        # text to look for, literal (or, with -All: and); several words as array: 'a','b'. Not needed with -Id, -Line, -Where, -Count, -Columns
        [Parameter(Position = 0)]
        [Alias("Query")]
        [string[]]$Pattern = @(),

        # CSV files and/or folders, wildcards ok (pp-auftraege-20*-schlank.csv); default $env:RelaxedIT_Csv
        [string[]]$Path,

        # file names searched in folders, wildcards (default *.csv), e.g. *-schlank.csv
        [Alias("Include")]
        [string[]]$Filter = @("*.csv"),

        # pattern is a .NET regex (case insensitive), e.g. 'fadenheft|klebebindung'
        [switch]$Regex,

        # exact match in the id column
        [string[]]$Id,

        # name of the id column; several names = first one that exists in the file. Default $env:RelaxedIT_CsvIdColumn, "id", first column
        [string[]]$IdColumn,

        # search the pattern only in this column (name from the header)
        [string]$Column,

        # whole cell must match (default: contains)
        [switch]$Exact,

        # every pattern must match (default: one is enough)
        [switch]$All,

        # only these lines (start line of the record, header = 1)
        [int[]]$Line,

        # filter on the parsed row ($_), after the pattern. Cells are text: { (ConvertTo-RelaxedNumber $_.Kalk_Auflage) -le 400 }.
        # Or a string 'Kalk_Auflage -le 400 -and Kunde -like *GmbH*' (numbers converted with ConvertTo-RelaxedNumber)
        [object]$Where,

        # sort the hits by these columns (numbers are sorted as numbers, 30,5 too)
        [string[]]$SortBy,

        # with -SortBy: biggest first
        [switch]$Descending,

        # only the first n hits (after -SortBy)
        [int]$Top = 0,

        # output only these columns (wildcards ok)
        [string[]]$Select,

        # only the number of hits: one line "N Treffer in M Dateien" (.Hits / .Files / .PerFile for scripts)
        [switch]$Count,

        # only the column names of the files, one line per kind of header
        [switch]$Columns,

        # , ; or tab; default: detected from the header
        [string]$Delimiter,

        # Auto (default), UTF8, 1252 / Windows-1252 / ANSI or any .NET encoding name
        [string]$Encoding = "Auto",

        # -AsText: at most this many rows per file (the rest is counted: "+n weitere Zeilen")
        [int]$MaxRows = 20,

        # -AsText: hard limit for the whole text (and $env:RelaxedIT_Kontext)
        [int]$MaxChars = 6000,

        # -AsText: cut every cell after this many chars ("…"), 0 = off. Good for long text columns (Beschr_*)
        [int]$MaxCellChars = 0,

        # compact TSV text for an LLM (line number + columns) instead of objects
        [switch]$AsText,

        # -AsText / -Count: no "# Search-RelaxedCsv ..." head line
        [switch]$Quiet,

        # -AsText: shorter values, 400,0 -> 400, 5,5600 -> 5,56, 2026-03-31T00:00:00 -> 2026-03-31. On by default with -AsText, -Compact:$false = cells as they are
        [switch]$Compact,

        # do not store this search in the context (same as $env:RelaxedIT_NoSave=1)
        [switch]$NoSave
    )

    # hints (| in pattern, missing columns, missing paths): only once. Agent shell + text output: as "Hinweis:" line in
    # the text (the agent reads it anyway), otherwise as warning. $env:RelaxedIT_Agent=1/0 overrides CLAUDECODE.
    $agentShell = [bool]$env:CLAUDECODE
    if ("" + $env:RelaxedIT_Agent -match '^(1|true|yes|ja)$') { $agentShell = $true }
    if ("" + $env:RelaxedIT_Agent -match '^(0|false|no|nein)$') { $agentShell = $false }
    $hintsInText = $agentShell -and ($AsText -or $Count -or $Columns)
    $notes = [System.Collections.Generic.List[string]]::new()
    function Add-Note ([string]$Msg)
    {
        if ($hintsInText) { $notes.Add($Msg) } else { Write-Warning $Msg }
    }
    $useCompact = $AsText -and (-not $PSBoundParameters.ContainsKey('Compact') -or $Compact)

    if (-not $Path) { $Path = @($env:RelaxedIT_Csv -split ';' | Where-Object { $_ }) }
    if (-not $Path) { throw "No CSV: use -Path or set `$env:RelaxedIT_Csv (file or folder)." }
    $Pattern = @($Pattern | Where-Object { $_ })
    if (-not $Id -and $Pattern.Count -eq 0 -and -not $Line -and -not $Where -and -not $Count -and -not $Columns) { throw "Nothing to search: give a pattern, -Id, -Line, -Where, -Count or -Columns." }
    if (-not $IdColumn -and $env:RelaxedIT_CsvIdColumn) { $IdColumn = @($env:RelaxedIT_CsvIdColumn -split '[,;]' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }

    # -------- files: several paths, files and/or folders, wildcards; folders recursive with -Filter
    $csvList = [System.Collections.Generic.List[string]]::new()
    $seenFiles = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $missingPaths = @()
    foreach ($p in $Path)
    {
        if (Test-Path -LiteralPath $p) { $items = @(Get-Item -LiteralPath $p -Force) }
        elseif ([System.Management.Automation.WildcardPattern]::ContainsWildcardCharacters($p)) { $items = @(Get-Item -Path $p -Force -ErrorAction SilentlyContinue) }
        else { $items = @() }
        if ($items.Count -eq 0) { $missingPaths += $p; continue }
        foreach ($it in ($items | Sort-Object FullName))
        {
            if ($it.PSIsContainer)
            {
                $found = @(Get-ChildItem -LiteralPath $it.FullName -Recurse -File | Where-Object { $n = $_.Name; @($Filter | Where-Object { $n -like $_ }).Count -gt 0 } | Sort-Object FullName)
                foreach ($f in $found) { if ($seenFiles.Add($f.FullName)) { $csvList.Add($f.FullName) } }
            }
            elseif ($seenFiles.Add($it.FullName)) { $csvList.Add($it.FullName) }
        }
    }
    if ($csvList.Count -eq 0) { throw "CSV not found: $($Path -join ', ')" }
    if ($missingPaths.Count -gt 0) { Add-Note ("Nicht gefunden: " + ($missingPaths -join ', ')) }
    $csvFiles = $csvList.ToArray()
    $source = $Path -join ', '
    if ($csvFiles.Count -eq 1) { $sourceShort = Split-Path -Leaf $csvFiles[0] } else { $sourceShort = "$($csvFiles.Count) Dateien" }

    # -------- 'a|b' without -Regex: literal, agents often expect regex
    $pipeHint = $null
    if (-not $Regex -and @($Pattern | Where-Object { $_.IndexOf('|') -ge 0 }).Count -gt 0)
    {
        $parts = @($Pattern | ForEach-Object { $_ -split '\|' } | Where-Object { $_ } | ForEach-Object { "'$_'" })
        $pipeHint = "Pattern ist Text, kein Regex: '|' wird wörtlich gesucht. Mehrere Begriffe als Array: $($parts -join ',') (oder -Regex)."
        Add-Note $pipeHint
    }
    $rx = $null
    if ($Regex -and $Pattern.Count -gt 0)
    {
        $rxOpt = [System.Text.RegularExpressions.RegexOptions]'IgnoreCase, CultureInvariant, Compiled'
        $rxRaw = @($Pattern | ForEach-Object { New-Object regex ($_, $rxOpt) })
        if ($Exact) { $rx = @($Pattern | ForEach-Object { New-Object regex ("^(?:$_)$", $rxOpt) }) } else { $rx = $rxRaw }
        # anchors (^ $ \A \z \b at a cell edge ...) mean something else on the raw line: then no raw prefilter
        $rxPrefilter = @($Pattern | Where-Object { $_ -match '[\^\$]|\\[AzZGbB]' }).Count -eq 0
    }

    # -------- -Where: scriptblock, or string short form 'Col -op value -and Col2 -op value2'
    $whereText = $null
    if ($null -ne $Where -and $Where -isnot [scriptblock])
    {
        $whereText = ("" + $Where).Trim()
        $ops = 'eq|ne|lt|le|gt|ge|like|notlike|match|notmatch'
        $partsW = @([regex]::Split($whereText, '\s+(-and|-or)\s+', 'IgnoreCase'))
        $code = @()
        $simple = $true
        foreach ($pw in $partsW)
        {
            if ($pw -match '^-(and|or)$') { $code += $pw.ToLower(); continue }
            $mw = [regex]::Match($pw, "^\s*['""]?([^\s'""\$]+)['""]?\s+-($ops)\s+(.*?)\s*$", 'IgnoreCase')
            if (-not $mw.Success) { $simple = $false; break }
            $colW = $mw.Groups[1].Value.Replace("'", "''"); $opW = $mw.Groups[2].Value.ToLower(); $valW = $mw.Groups[3].Value.Trim().Trim("'", '"')
            $numW = $null
            if ($opW -in @('eq', 'ne', 'lt', 'le', 'gt', 'ge')) { $numW = ConvertTo-RelaxedNumber $valW }
            # empty / text cell -> no hit ($null -le 400 would be true)
            if ($null -ne $numW) { $code += "(`$null -ne (`$w$($code.Count) = ConvertTo-RelaxedNumber `$_.'$colW') -and `$w$($code.Count) -$opW $($numW.ToString([System.Globalization.CultureInfo]::InvariantCulture)))" }
            else { $code += "(`$_.'$colW' -$opW '$($valW.Replace("'", "''"))')" }
        }
        if ($simple) { $Where = [scriptblock]::Create($code -join ' ') }
        else { $Where = [scriptblock]::Create($whereText) }
        Write-Verbose "-Where: $Where"
    }
    elseif ($null -ne $Where) { $whereText = $Where.ToString().Trim() }

    $ic = [System.StringComparison]::OrdinalIgnoreCase
    $qc = [char]34      # IndexOf with a [char] is ordinal; IndexOf('"') with a string is culture aware and ~10x slower
    $idSet = $null
    if ($Id) { $idSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase); foreach ($x in $Id) { [void]$idSet.Add($x.Trim()) }; $idArr = @($idSet) }
    $idFound = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $lineSet = $null
    if ($Line) { $lineSet = New-Object 'System.Collections.Generic.HashSet[int]'; foreach ($x in $Line) { [void]$lineSet.Add($x) } }
    $maxLine = 0
    if ($Line) { $maxLine = ($Line | Measure-Object -Maximum).Maximum }

    # ------------------------------------------------------------------ helpers (nested: not exported)
    function Get-CsvEncoding ([string]$File)
    {
        $e = $Encoding
        if ($e -and $e -ne "Auto")
        {
            if ($e -match '^(utf-?8)$') { return (New-Object System.Text.UTF8Encoding($false)) }
            if ($e -match '^(1252|windows-?1252|ansi|cp1252)$') { return [System.Text.Encoding]::GetEncoding(1252) }
            if ($e -match '^\d+$') { return [System.Text.Encoding]::GetEncoding([int]$e) }
            return [System.Text.Encoding]::GetEncoding($e)
        }
        # no BOM: probe the first 1 MB as strict UTF-8, invalid -> Windows-1252 (BOM is handled by the StreamReader)
        $fs = [System.IO.File]::OpenRead($File)
        try
        {
            $buf = New-Object byte[] ([Math]::Min(1MB, [Math]::Max(1, $fs.Length)))
            $n = $fs.Read($buf, 0, $buf.Length)
        }
        finally { $fs.Dispose() }
        $strict = New-Object System.Text.UTF8Encoding($false, $true)
        try { [void]$strict.GetDecoder().GetCharCount($buf, 0, $n, $false); return (New-Object System.Text.UTF8Encoding($false)) }
        catch { return [System.Text.Encoding]::GetEncoding(1252) }
    }

    function Split-CsvRecord ([string]$Text, [string]$D)
    {
        # fast path: no quotes -> plain split
        if ($Text.IndexOf($qc) -lt 0) { return , $Text.Split([string[]]@($D), [System.StringSplitOptions]::None) }
        $ed = [regex]::Escape($D)
        $ms = [regex]::Matches($Text, "(?<=^|$ed)(?:""((?:[^""]|"""")*)""|([^$ed]*))(?=$ed|$)")
        $cells = New-Object string[] $ms.Count
        for ($k = 0; $k -lt $ms.Count; $k++)
        {
            if ($ms[$k].Groups[1].Success) { $cells[$k] = $ms[$k].Groups[1].Value.Replace('""', '"') } else { $cells[$k] = $ms[$k].Groups[2].Value }
        }
        return , $cells
    }

    function Compress-CsvCell ([string]$V)
    {
        # 400,0 -> 400 | 5,5600 -> 5,56 | 2026-03-31T00:00:00 -> 2026-03-31. Exactly 3 digits after the separator
        # stays (1.000 / 1,500 can be a thousands separator), so nothing changes its value.
        if ($V.Length -lt 3 -or $V.Length -gt 40) { return $V }
        $m = [regex]::Match($V, '^(-?\d+)([.,])(\d+)$')
        if ($m.Success)
        {
            $frac = $m.Groups[3].Value
            if ($frac.Length -eq 3 -and $m.Groups[1].Value.TrimStart('-').Length -le 3) { return $V }
            $frac = $frac.TrimEnd('0')
            if ($frac) { return $m.Groups[1].Value + $m.Groups[2].Value + $frac }
            return $m.Groups[1].Value
        }
        if ($V -match '^\d{4}-\d{2}-\d{2}[T ]00:00(:00(\.0+)?)?$') { return $V.Substring(0, 10) }
        if ($V -match '^\d{1,2}\.\d{1,2}\.\d{4} 00:00(:00)?$') { return $V.Substring(0, $V.IndexOf(' ')) }
        return $V
    }

    function ConvertTo-CsvRow ([string[]]$Cells, [string[]]$Names)
    {
        $h = [ordered]@{}
        for ($k = 0; $k -lt $Names.Count; $k++)
        {
            if ($k -lt $Cells.Count) { $h[$Names[$k]] = $Cells[$k] } else { $h[$Names[$k]] = $null }
        }
        return [pscustomobject]$h
    }

    # -Where only reads a few columns? Then it gets a slim object with just those (155 columns -> 2), much faster.
    $whereCols = $null
    $whereVars = New-Object 'System.Collections.Generic.List[System.Management.Automation.PSVariable]'
    if ($Where)
    {
        $refs = @($Where.Ast.FindAll({ param($a) $a -is [System.Management.Automation.Language.VariableExpressionAst] -and $a.VariablePath.UserPath -in @('_', 'PSItem') }, $true))
        $members = @($Where.Ast.FindAll({ param($a) $a -is [System.Management.Automation.Language.MemberExpressionAst] -and $a.Expression -is [System.Management.Automation.Language.VariableExpressionAst] -and $a.Expression.VariablePath.UserPath -in @('_', 'PSItem') }, $true))
        $static = @($members | Where-Object { $_.Member -is [System.Management.Automation.Language.StringConstantExpressionAst] -and -not ($_ -is [System.Management.Automation.Language.InvokeMemberExpressionAst]) })
        if ($refs.Count -eq $members.Count -and $static.Count -eq $members.Count)
        {
            $whereCols = [string[]]@($static | ForEach-Object { $_.Member.Value } | Select-Object -Unique)
        }
    }

    # ------------------------------------------------------------------ stream every file
    $hits = [System.Collections.Generic.List[object]]::new()      # @{ File; Line; Row }
    $perFile = [System.Collections.Generic.List[object]]::new()   # @{ File; Names; OutNames; Count; Encoding }
    $mode = @()
    if ($Id) { $mode += "Id" }
    if ($Pattern.Count -gt 0) { if ($Column) { $mode += "Spalte $Column" } else { $mode += "Volltext" }; if ($Regex) { $mode += "Regex" }; if ($All -and $Pattern.Count -gt 1) { $mode += "alle" } }
    if ($Line) { $mode += "Zeile" }
    if ($Where) { $mode += "Where" }
    if ($Count) { $mode += "Count" }
    $mode = $mode -join ", "

    # missing columns: collected, one warning per call (a folder of mixed CSVs gave one line per column and file)
    $missAll = [ordered]@{}       # column -> number of files without it (-Column, -IdColumn, -Where): warn if missing everywhere
    $missSelect = [ordered]@{}    # -Select column -> file names with hits but without it
    $similarCols = [ordered]@{}   # column -> similar names
    $columnInfo = [System.Collections.Generic.List[object]]::new()
    function Add-Similar ([string]$Col, [string[]]$Names)
    {
        # collect all candidate names here, ranked by edit distance at the end (Get-SimilarColumn)
        if (-not $similarCols.Contains($Col)) { $similarCols[$Col] = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase) }
        foreach ($x in $Names) { if ($similarCols[$Col].Count -lt 5000) { [void]$similarCols[$Col].Add($x) } }
    }
    function Get-EditDistance ([string]$A, [string]$B)
    {
        $A = $A.ToLowerInvariant(); $B = $B.ToLowerInvariant()
        $prev = New-Object int[] ($B.Length + 1); $cur = New-Object int[] ($B.Length + 1)
        for ($j = 0; $j -le $B.Length; $j++) { $prev[$j] = $j }
        for ($i = 1; $i -le $A.Length; $i++)
        {
            $cur[0] = $i
            for ($j = 1; $j -le $B.Length; $j++)
            {
                $cost = 1; if ($A[$i - 1] -eq $B[$j - 1]) { $cost = 0 }
                $cur[$j] = [Math]::Min([Math]::Min($prev[$j] + 1, $cur[$j - 1] + 1), $prev[$j - 1] + $cost)
            }
            $tmp = $prev; $prev = $cur; $cur = $tmp
        }
        return $prev[$B.Length]
    }
    function Get-SimilarColumn ([string]$Col, [int]$Max = 3)
    {
        # nearest names by edit distance (typo Kalk_Auflge -> Kalk_Auflage first); a name that contains the
        # searched one (or the other way round) also counts, e.g. Artikel -> Art
        $key = $Col.Trim('*')
        if (-not $key -or -not $similarCols.Contains($Col)) { return @() }
        $limit = [Math]::Max(2, [int][Math]::Floor($key.Length * 0.4))
        $ranked = foreach ($n in $similarCols[$Col])
        {
            $dist = Get-EditDistance $key $n
            $contains = ($n.IndexOf($key, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -or ($n.Length -ge 3 -and $key.IndexOf($n, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
            if ($dist -le $limit -or $contains) { [pscustomobject]@{ Name = $n; Dist = $dist } }
        }
        return @($ranked | Sort-Object Dist, Name | Select-Object -First $Max | ForEach-Object { $_.Name })
    }
    function Add-MissAll ([string]$Col, [string[]]$Names)
    {
        if ($missAll.Contains($Col)) { $missAll[$Col]++ } else { $missAll[$Col] = 1 }
        Add-Similar $Col $Names
    }

    foreach ($file in $csvFiles)
    {
        $enc = Get-CsvEncoding $file
        Write-Verbose "$file : encoding $($enc.WebName)"
        $reader = New-Object System.IO.StreamReader($file, $enc, $true)
        try
        {
            $names = $null; $d = $Delimiter; $idCol = $null; $colIdx = -1; $fileCount = 0; $skip = $false
            $lineNo = 0
            while ($true)
            {
                # -------- read one record (quoted cells may span lines)
                $raw = $reader.ReadLine()
                if ($null -eq $raw) { break }
                $lineNo++
                $start = $lineNo
                $quotes = 0
                if ($raw.IndexOf($qc) -ge 0) { $quotes = $raw.Length - $raw.Replace('"', '').Length }
                if ($quotes % 2 -eq 1)
                {
                    $sbRec = New-Object System.Text.StringBuilder($raw)
                    while ($quotes % 2 -eq 1)
                    {
                        $next = $reader.ReadLine()
                        if ($null -eq $next) { break }
                        $lineNo++
                        [void]$sbRec.Append("`n").Append($next)
                        $quotes += $next.Length - $next.Replace('"', '').Length
                    }
                    $raw = $sbRec.ToString()
                }
                if ($raw.Length -eq 0 -or ($raw[0] -le ' ' -and -not $raw.Trim())) { continue }

                # -------- header
                if ($null -eq $names)
                {
                    if (-not $d)
                    {
                        $d = ","
                        if (($raw.Split(';').Count) -gt ($raw.Split(',').Count)) { $d = ";" }
                        if (($raw.Split("`t").Count) -gt ($raw.Split($d).Count)) { $d = "`t" }
                    }
                    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
                    $hdr = Split-CsvRecord $raw $d
                    $names = New-Object string[] $hdr.Count
                    for ($k = 0; $k -lt $hdr.Count; $k++)
                    {
                        $n = ("" + $hdr[$k]).Trim()
                        if (-not $n) { $n = "H$($k + 1)" }
                        $base = $n; $j = 1
                        while (-not $seen.Add($n)) { $j++; $n = "${base}_$j" }
                        $names[$k] = $n
                    }
                    if ($Columns)
                    {
                        $columnInfo.Add([pscustomobject]@{ File = $file; Names = $names; Delimiter = $d })
                        $skip = $true; break
                    }
                    if ($Id)
                    {
                        foreach ($c in @($IdColumn) + @("id")) { if ($c -and ($names -contains $c)) { $idCol = @($names | Where-Object { $_ -eq $c })[0]; break } }
                        if (-not $idCol)
                        {
                            if ($IdColumn) { Write-Verbose "id column '$($IdColumn -join ', ')' not in $file"; Add-MissAll ($IdColumn -join '/') $names; $skip = $true; break }
                            $idCol = $names[0]
                        }
                    }
                    if ($Column)
                    {
                        $colIdx = [Array]::FindIndex([string[]]$names, [Predicate[string]] { param($x) [string]::Equals($x, $Column, [System.StringComparison]::OrdinalIgnoreCase) })
                        if ($colIdx -lt 0) { Write-Verbose "column '$Column' not in $file"; Add-MissAll $Column $names; $skip = $true; break }
                    }
                    # pattern without delimiter / quote / line break: raw hit = cell hit, no cell check needed
                    $needCellCheck = [bool]($Exact -or $colIdx -ge 0 -or $Regex)
                    foreach ($p in $Pattern) { if ($p.IndexOf($d) -ge 0 -or $p.IndexOf($qc) -ge 0 -or $p.IndexOf([char]10) -ge 0) { $needCellCheck = $true } }
                    $whereIdx = $null
                    if ($null -ne $whereCols)
                    {
                        $whereIdx = @($whereCols | ForEach-Object { $wc = $_; [Array]::FindIndex([string[]]$names, [Predicate[string]] { param($x) [string]::Equals($x, $wc, [System.StringComparison]::OrdinalIgnoreCase) }) })
                        for ($k = 0; $k -lt $whereCols.Count; $k++) { if ($whereIdx[$k] -lt 0) { Add-MissAll $whereCols[$k] $names } }
                    }
                    continue
                }

                # -------- cheap prefilter on the raw text
                if ($lineSet)
                {
                    if (-not $lineSet.Contains($start)) { if ($start -gt $maxLine) { break } ; continue }
                }
                if ($idSet)
                {
                    $any = $false
                    foreach ($x in $idArr) { if ($raw.IndexOf($x, $ic) -ge 0) { $any = $true; break } }
                    if (-not $any) { continue }
                }
                if ($Pattern.Count -gt 0 -and (-not $rx -or $rxPrefilter))
                {
                    $ok = $All
                    for ($pi = 0; $pi -lt $Pattern.Count; $pi++)
                    {
                        if ($rx) { $in = $rxRaw[$pi].IsMatch($raw) } else { $in = $raw.IndexOf($Pattern[$pi], $ic) -ge 0 }
                        if ($All -and -not $in) { $ok = $false; break }
                        if (-not $All -and $in) { $ok = $true; break }
                    }
                    if (-not $ok) { continue }
                }

                # -------- parse and check exactly
                $cells = Split-CsvRecord $raw $d
                if ($idSet)
                {
                    $idIdx = [Array]::IndexOf([string[]]$names, $idCol)
                    if ($idIdx -ge $cells.Count -or -not $idSet.Contains(("" + $cells[$idIdx]).Trim())) { continue }
                }
                if ($Pattern.Count -gt 0 -and $needCellCheck)
                {
                    if ($colIdx -ge 0) { $check = @(if ($colIdx -lt $cells.Count) { $cells[$colIdx] } else { "" }) } else { $check = $cells }
                    $ok = $All
                    for ($pi = 0; $pi -lt $Pattern.Count; $pi++)
                    {
                        $p = $Pattern[$pi]
                        $in = $false
                        foreach ($c in $check)
                        {
                            if ($rx) { $cv = "" + $c; if ($Exact) { $cv = $cv.Trim() }; if ($rx[$pi].IsMatch($cv)) { $in = $true; break } }
                            elseif ($Exact) { if ([string]::Equals(("" + $c).Trim(), $p, $ic)) { $in = $true; break } }
                            elseif (("" + $c).IndexOf($p, $ic) -ge 0) { $in = $true; break }
                        }
                        if ($All -and -not $in) { $ok = $false; break }
                        if (-not $All -and $in) { $ok = $true; break }
                    }
                    if (-not $ok) { continue }
                }
                $row = $null
                if ($Where)
                {
                    if ($null -ne $whereIdx)
                    {
                        $wh = [ordered]@{}
                        foreach ($wi in $whereIdx) { if ($wi -ge 0 -and $wi -lt $cells.Count) { $wh[$names[$wi]] = $cells[$wi] } }
                        $probe = [pscustomobject]$wh
                    }
                    else { $row = ConvertTo-CsvRow $cells $names; $probe = $row }
                    # InvokeWithContext with $_ is ~4x faster than Where-Object per row
                    $whereVars.Clear(); $whereVars.Add((New-Object System.Management.Automation.PSVariable('_', $probe)))
                    if (-not [System.Management.Automation.LanguagePrimitives]::IsTrue($Where.InvokeWithContext($null, $whereVars))) { continue }
                }
                $fileCount++
                if ($idSet) { [void]$idFound.Add(("" + $cells[$idIdx]).Trim()) }
                if (-not $Count)
                {
                    if ($null -eq $row) { $row = ConvertTo-CsvRow $cells $names }
                    $hits.Add([pscustomobject]@{ File = $file; Line = $start; Row = $row })
                }
            }
        }
        finally { $reader.Dispose() }
        if ($skip -or $null -eq $names) { continue }

        # output columns for this file
        $outNames = $names
        if ($Select)
        {
            $outNames = [System.Collections.Generic.List[string]]::new()
            foreach ($s in $Select)
            {
                $m = @($names | Where-Object { $_ -like $s })
                if ($m.Count -eq 0 -and $fileCount -gt 0)
                {
                    # only for files with hits, a folder of mixed CSVs would warn for every file otherwise
                    if (-not $missSelect.Contains($s)) { $missSelect[$s] = [System.Collections.Generic.List[string]]::new() }
                    $missSelect[$s].Add((Split-Path -Leaf $file))
                    Add-Similar $s $names
                }
                foreach ($x in $m) { if (-not $outNames.Contains($x)) { $outNames.Add($x) } }
            }
            $outNames = $outNames.ToArray()
        }
        $perFile.Add([pscustomobject]@{ File = $file; Names = $names; OutNames = $outNames; Count = $fileCount; Encoding = $enc.WebName })
    }

    # ------------------------------------------------------------------ sort, top
    $list = @($hits.ToArray())
    if ($SortBy -and $list.Count -gt 1)
    {
        $props = @()
        foreach ($sb0 in $SortBy)
        {
            $colName = $sb0
            $vals = @($list | ForEach-Object { $_.Row.$colName } | Where-Object { "$_".Trim() })
            $numeric = $vals.Count -gt 0 -and @($vals | Where-Object { $null -eq (ConvertTo-RelaxedNumber $_) }).Count -eq 0
            if ($numeric)
            {
                $props += @{ Expression = [scriptblock]::Create("`$n = ConvertTo-RelaxedNumber `$_.Row.'$($colName.Replace("'", "''"))'; if (`$null -eq `$n) { [double]::MinValue } else { `$n }"); Descending = [bool]$Descending }
            }
            else
            {
                $props += @{ Expression = [scriptblock]::Create("`"`" + `$_.Row.'$($colName.Replace("'", "''"))'"); Descending = [bool]$Descending }
            }
        }
        $list = @($list | Sort-Object -Property $props)
    }
    if ($Top -gt 0) { $list = @($list | Select-Object -First $Top) }

    # ------------------------------------------------------------------ one warning for all missing columns
    foreach ($sc in @($SortBy))
    {
        if ($sc -and $perFile.Count -gt 0 -and @($perFile | Where-Object { $_.Names -contains $sc }).Count -eq 0)
        {
            $missAll[$sc] = $csvFiles.Count
            Add-Similar $sc @($perFile | ForEach-Object { $_.Names } | Select-Object -Unique)
        }
    }
    $missMsg = @()
    $nSearched = $csvFiles.Count
    foreach ($k in $missAll.Keys) { if ($missAll[$k] -ge $nSearched) { $missMsg += "'$k'" } }
    foreach ($k in $missSelect.Keys) { $fl = @($missSelect[$k]); $missMsg += "'$k' (in $($fl.Count) Datei(en) mit Treffern)" }
    $missWarn = $null
    if ($missMsg.Count -gt 0)
    {
        $missWarn = "Spalte fehlt: " + ($missMsg -join ', ') + "."
        $sim = @()
        foreach ($k in $similarCols.Keys)
        {
            if (-not ($missMsg -match [regex]::Escape("'$k'"))) { continue }
            $near = @(Get-SimilarColumn $k)
            if ($near.Count -gt 0) { $sim += "$k -> " + ($near -join ', ') }
        }
        if ($sim.Count -gt 0) { $missWarn += " Ähnlich: " + ($sim -join '; ') }
        $missWarn += " (-Columns zeigt alle)"
        Add-Note $missWarn
    }

    # ------------------------------------------------------------------ -Columns: header only
    if ($Columns)
    {
        $sbc = New-Object System.Text.StringBuilder
        $groups = @($columnInfo | Group-Object { $_.Names -join [char]31 })
        foreach ($g in $groups)
        {
            $fs = @($g.Group | ForEach-Object { Split-Path -Leaf $_.File })
            $label = ($fs | Select-Object -First 3) -join ', '
            if ($fs.Count -gt 3) { $label += " +$($fs.Count - 3)" }
            $nm = $g.Group[0].Names
            [void]$sbc.AppendLine(("{0} ({1} Spalten): {2}" -f $label, $nm.Count, ($nm -join ', ')))
        }
        foreach ($n0 in $notes) { [void]$sbc.AppendLine("Hinweis: $n0") }
        $ctext = $sbc.ToString()
        if ($ctext.Length -gt $MaxChars) { $ctext = $ctext.Substring(0, $MaxChars) + "`n... gekürzt bei $MaxChars Zeichen (-MaxChars, -Filter)`n" }
        return $ctext
    }

    # ------------------------------------------------------------------ text (TSV) for the LLM
    $what = @($Pattern)
    if ($Id) { $what += @($Id | ForEach-Object { "id=$_" }) }
    if ($Line) { $what += @($Line | ForEach-Object { "zeile=$_" }) }
    if ($whereText)
    {
        $wt = ($whereText -replace '\s+', ' ')
        if ($wt.Length -gt 60) { $wt = $wt.Substring(0, 57) + "..." }
        $what += "where " + $wt
    }
    $totalCount = ($perFile | Measure-Object -Property Count -Sum).Sum
    if (-not $totalCount) { $totalCount = 0 }
    $hitFiles = @($perFile | Where-Object { $_.Count -gt 0 })
    $fileWord = "Dateien"; if ($hitFiles.Count -eq 1) { $fileWord = "Datei" }
    $sb = New-Object System.Text.StringBuilder
    $ctxHits = [System.Collections.Generic.List[object]]::new()
    $hints = @()
    if ($idSet)
    {
        # ids without a hit: say so, the agent does not have to search again (also when -Where dropped the row)
        $idMissing = @($Id | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $idFound.Contains($_) } | Select-Object -Unique)
        if ($idMissing.Count -gt 0)
        {
            $idMsg = "Ohne Treffer (-Id): " + ($idMissing -join ', ')
            if ($AsText -or $Count) { $hints += $idMsg } else { Write-Warning $idMsg }
        }
    }
    foreach ($n0 in $notes) { $hints += "Hinweis: $n0" }

    if ($Count)
    {
        # always one line with the number (agents read "no number" from a file list), then files with hits
        $cParts = @()
        if ($what.Count -gt 0) { $cParts += '"' + ($what -join '", "') + '"' }
        $cParts += @($mode -split ', ' | Where-Object { $_ -and $_ -ne 'Count' })
        if ($cParts.Count -eq 0) { $cParts += "alle Zeilen" }
        [void]$sb.AppendLine(("{0} Treffer in {1} {2} ({3}; {4} durchsucht)" -f $totalCount, $hitFiles.Count, $fileWord, ($cParts -join ', '), $sourceShort))
        if ($hitFiles.Count -gt 1) { foreach ($f in $hitFiles) { [void]$sb.AppendLine(("{0}`t{1}" -f $f.Count, (Split-Path -Leaf $f.File))) } }
        foreach ($h in $hints) { [void]$sb.AppendLine($h) }
    }
    else
    {
        if (-not $Quiet) { [void]$sb.AppendLine(("# Search-RelaxedCsv ""{0}"" | {1} Zeilen in {2} {3} | {4} ({5})" -f ($what -join '", "'), $list.Count, $hitFiles.Count, $fileWord, $sourceShort, $mode)) }
        if ($list.Count -eq 0) { [void]$sb.AppendLine("(keine Treffer)") }
        foreach ($h in $hints) { [void]$sb.AppendLine($h) }
        foreach ($f in $hitFiles)
        {
            $mine = @($list | Where-Object { $_.File -eq $f.File })
            if ($mine.Count -eq 0) { continue }
            if ($sb.Length -gt 0) { [void]$sb.AppendLine("") }
            [void]$sb.AppendLine("## " + (Split-Path -Leaf $f.File))
            if (-not $Select -and $f.Names.Count -gt 15) { [void]$sb.AppendLine("($($f.Names.Count) Spalten, -Select spart Platz)") }
            [void]$sb.AppendLine("Zeile`t" + ($f.OutNames -join "`t"))
            $shown = 0
            foreach ($h in $mine)
            {
                if ($shown -ge $MaxRows) { break }
                $vals = foreach ($n in $f.OutNames)
                {
                    $v = ("" + $h.Row.$n).Replace("`t", " ").Replace("`r", "").Replace("`n", "\n")
                    if ($useCompact) { $v = Compress-CsvCell $v }
                    if ($MaxCellChars -gt 0 -and $v.Length -gt $MaxCellChars) { $v = $v.Substring(0, [Math]::Max(1, $MaxCellChars - 1)) + [char]0x2026 }
                    $v
                }
                $l = "$($h.Line)`t" + (@($vals) -join "`t")
                [void]$sb.AppendLine($l)
                $ctxHits.Add([pscustomobject]@{ File = $f.File; Line = $h.Line; Text = $l })
                $shown++
            }
            if ($mine.Count -gt $shown) { [void]$sb.AppendLine("(+$($mine.Count - $shown) weitere Zeilen, -MaxRows)") }
        }
    }
    $text = $sb.ToString()
    if ($text.Length -gt $MaxChars) { $text = $text.Substring(0, $MaxChars) + "`n... gekürzt bei $MaxChars Zeichen (-MaxChars, -MaxCellChars, -Select oder enger suchen)`n" }

    if (-not $NoSave)
    {
        Add-RelaxedContext -Entry ([pscustomobject]@{
                Time    = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                Command = "Search-RelaxedCsv"
                Pattern = $what
                Source  = $source
                Mode    = $mode
                Files   = $hitFiles.Count
                Hits    = $ctxHits.ToArray()
                Text    = $text
            })
    }

    if ($Count)
    {
        # shows as the line; scripts read .Hits, .Files, .PerFile (only files with hits)
        $o = New-Object psobject -ArgumentList $text.TrimEnd()
        $o | Add-Member -NotePropertyName Hits -NotePropertyValue ([int]$totalCount)
        $o | Add-Member -NotePropertyName Files -NotePropertyValue $hitFiles.Count
        $o | Add-Member -NotePropertyName PerFile -NotePropertyValue @($hitFiles | ForEach-Object { [pscustomobject]@{ File = $_.File; Count = $_.Count } })
        return $o
    }
    if ($AsText) { return $text }
    $out = foreach ($h in $list)
    {
        if (-not $Select) { $h.Row; continue }
        $f = $perFile | Where-Object { $_.File -eq $h.File } | Select-Object -First 1
        $o = [ordered]@{}
        foreach ($n in $f.OutNames) { $o[$n] = $h.Row.$n }
        [pscustomobject]$o
    }
    return @($out)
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

        # one line per stored search instead of the text
        [switch]$List,

        # delete the context (variable, env variable, file)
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
