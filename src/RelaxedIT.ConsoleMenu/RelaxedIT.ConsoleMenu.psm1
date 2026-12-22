<#
.SYNOPSIS
  RelaxedIT.ConsoleMenu: Cursor-Menue und semantische Farben fuer die Konsole.
.DESCRIPTION
  Pfeile hoch/runter (oder j/k), graue Auswahlzeile mit > Marker, Enter
  waehlt, Esc zurueck, Hotkeys gehen direkt. Fallback auf Texteingabe bei
  umgeleitetem Input, NO_COLOR oder wenn ReadKey nicht geht.
  Farben semantisch (RelaxedNight): Nav/Action/Ok/Error/Muted/Text,
  Farbe ist nur Verstaerker, der Text traegt die Information immer selbst.
  Ist Set-ColorText (RelaxedIT) geladen, laeuft die Ausgabe darueber,
  sonst Fallback auf Write-Host. Write-Host ist hier Absicht: das ist
  Konsolen-UI, kein Log (dafuer Write-RelaxedIT).
  Quelle fuer die eingebettete Kopie in setup-apps (Build-Schritt).
.EXAMPLE
  $choice = Invoke-CursorMenu 'Haupt' @(
      (New-MenuItem '1' 'Updates installieren' ' (3)' 'Action' 'Text' 'Action')
      (New-MenuItem '2' 'Einstellungen' ' >')
      (New-MenuItem 'q' 'Beenden' '' 'Muted' 'Muted')
  )
#>

# --- RelaxedNight / Cyberpunk: semantische Farben, a11y ---------------------
# Cyan=Navigation/Hotkeys, Yellow=Aktion/Warnung, Green=ok/aktuell,
# Red=Fehler, Gray=sekundaer (nicht zu dunkel, RDP/Tageslicht), White=Text.
# Farbe ist nur Verstaerker, der Text traegt die Information immer selbst.
# Ist Set-ColorText (RelaxedIT) geladen, laeuft die Ausgabe darueber, sonst
# Fallback auf Write-Host. NO_COLOR oder umgeleitete Ausgabe = Plaintext.
$script:SemanticColors = @{
    Nav = 'Cyan'; Action = 'Yellow'; Warn = 'Yellow'; Ok = 'Green'
    Error = 'Red'; Muted = 'Gray'; Text = 'White'
}
$script:NoColor = [bool]$env:NO_COLOR -or [Console]::IsOutputRedirected
$script:SetColorTextCmd = Get-Command Set-ColorText -ErrorAction SilentlyContinue

$script:InputRedirected=[Console]::IsInputRedirected
$script:ReadKey={[Console]::ReadKey($true)}
function Get-SemanticColor([string]$name) {
    if ($script:SemanticColors.ContainsKey($name)) { return $script:SemanticColors[$name] }
    return 'White'
}

function Get-PlainText($segments) {
    return (($segments | ForEach-Object { [string]$_.Text }) -join '')
}

function Show-SafeColorText {
    param(
        [string]$Text,
        [string]$Color = 'Text',
        $Segments,
        [switch]$NoNewline
    )
    if (-not $Segments) { $Segments = @(@{ Text = $Text; Color = $Color }) }
    if ($script:NoColor) {
        Write-Host (Get-PlainText $Segments) -NoNewline:$NoNewline
        return
    }
    foreach ($seg in $Segments) {
        $consoleColor = Get-SemanticColor ([string]$seg.Color)
        $done = $false
        if ($script:SetColorTextCmd) {
            try {
                $params = $script:SetColorTextCmd.Parameters
                $out = $null
                if ($params.ContainsKey('Text') -and $params.ContainsKey('Color')) {
                    $out = Set-ColorText -Text ([string]$seg.Text) -Color $consoleColor
                } elseif ($params.ContainsKey('Text') -and $params.ContainsKey('ForegroundColor')) {
                    $out = Set-ColorText -Text ([string]$seg.Text) -ForegroundColor $consoleColor
                } elseif ($params.ContainsKey('Message')) {
                    $out = Set-ColorText -Message ([string]$seg.Text) -Color $consoleColor
                } else {
                    $out = Set-ColorText ([string]$seg.Text) $consoleColor
                }
                if ($out -is [string] -and $out) { Write-Host $out -NoNewline }
                $done = $true
            } catch {
                # RelaxedIT-Funktion passt nicht oder fehlt: einmalig abschalten,
                # danach stiller Fallback, niemals Abbruch.
                $script:SetColorTextCmd = $null
            }
        }
        if (-not $done) {
            Write-Host ([string]$seg.Text) -ForegroundColor $consoleColor -NoNewline
        }
    }
    if (-not $NoNewline) { Write-Host '' }
}

# Menuezeile: Hotkey cyan, Label weiss, Zusatz/ Pfeil gedaempft
function Write-MenuItem([string]$key, [string]$label, [string]$suffix = '', [string]$keyColor = 'Nav', [string]$labelColor = 'Text', [string]$suffixColor = 'Muted') {
    Show-SafeColorText -Segments @(
        @{ Text = "  [$key] "; Color = $keyColor }
        @{ Text = $label; Color = $labelColor }
        @{ Text = $suffix; Color = $suffixColor }
    )
}

function Read-MenuChoice {
    Show-SafeColorText -Text 'Auswahl: ' -Color Nav -NoNewline
    return (Read-Host).Trim().ToLower()
}


# --- Cursor-Menü: Pfeile hoch/runter, graue Auswahlzeile ---------------------
$script:MenuSelection = @{}

function Move-MenuSelection([int]$index, [int]$count, [int]$delta) {
    if ($count -le 0) { return 0 }
    return (($index + $delta) % $count + $count) % $count
}

function New-MenuItem([string]$key, [string]$label, [string]$suffix = '', [string]$keyColor = 'Nav', [string]$labelColor = 'Text', [string]$suffixColor = 'Muted') {
    return @{ Key = $key; Label = $label; Suffix = $suffix; KeyColor = $keyColor; LabelColor = $labelColor; SuffixColor = $suffixColor }
}

function Write-CursorMenuItems($items, [int]$selected) {
    $width = 78
    try { $width = [Math]::Min(78, [Console]::WindowWidth - 1) } catch { }
    if ($width -lt 20) { $width = 20 }
    for ($i = 0; $i -lt $items.Count; $i++) {
        $item = $items[$i]
        $marker = if ($i -eq $selected) { '> ' } else { '  ' }
        $plain = "$marker[$($item.Key)] $($item.Label)$($item.Suffix)"
        $pad = ' ' * [Math]::Max(0, $width - $plain.Length)
        if ($i -eq $selected -and -not $script:NoColor) {
            Write-Host $marker -ForegroundColor Cyan -BackgroundColor DarkGray -NoNewline
            Write-Host "[$($item.Key)] " -ForegroundColor Cyan -BackgroundColor DarkGray -NoNewline
            Write-Host "$($item.Label)$($item.Suffix)$pad" -ForegroundColor White -BackgroundColor DarkGray
        } else {
            Show-SafeColorText -Segments @(
                @{ Text = "$marker[$($item.Key)] "; Color = $item.KeyColor }
                @{ Text = $item.Label; Color = $item.LabelColor }
                @{ Text = "$($item.Suffix)$pad"; Color = $item.SuffixColor }
            )
        }
    }
    Show-SafeColorText '  Pfeile hoch/runter, Enter = wählen, Esc = zurück, Hotkeys gehen direkt' -Color Muted
}

# Gibt den gewählten Key zurück. Fallback auf Texteingabe, wenn keine
# interaktive Konsole da ist (umgeleitet, NO_COLOR, ReadKey geht nicht).
function Invoke-CursorMenu([string]$name, $items) {
    $items = @($items)
    if ($script:NoColor -or $script:InputRedirected) {
        foreach ($item in $items) { Write-MenuItem $item.Key $item.Label $item.Suffix $item.KeyColor $item.LabelColor $item.SuffixColor }
        Write-Host ''
        return (Read-MenuChoice)
    }
    $selected = 0
    if ($script:MenuSelection.ContainsKey($name)) {
        $selected = [Math]::Min([int]$script:MenuSelection[$name], $items.Count - 1)
    }
    $startRow = $null
    try { $startRow = [Console]::CursorTop } catch { }
    try {
        try { [Console]::CursorVisible = $false } catch { }
        while ($true) {
            if ($null -ne $startRow) {
                try { [Console]::SetCursorPosition(0, $startRow) } catch { $startRow = $null }
            }
            Write-CursorMenuItems $items $selected
            $key = & $script:ReadKey
            switch ($key.Key) {
                'UpArrow'   { $selected = Move-MenuSelection $selected $items.Count -1 }
                'DownArrow' { $selected = Move-MenuSelection $selected $items.Count 1 }
                'Enter'     { $script:MenuSelection[$name] = $selected; return $items[$selected].Key }
                'Escape'    { $script:MenuSelection[$name] = $selected; return 'z' }
                default {
                    $ch = ([string]$key.KeyChar).ToLower()
                    if ($ch -eq 'k') { $selected = Move-MenuSelection $selected $items.Count -1 }
                    elseif ($ch -eq 'j') { $selected = Move-MenuSelection $selected $items.Count 1 }
                    elseif ($ch -match '^[a-z0-9]$') {
                        $script:MenuSelection[$name] = $selected
                        return $ch
                    }
                }
            }
        }
    } catch {
        foreach ($item in $items) { Write-MenuItem $item.Key $item.Label $item.Suffix $item.KeyColor $item.LabelColor $item.SuffixColor }
        Write-Host ''
        return (Read-MenuChoice)
    } finally {
        try { [Console]::CursorVisible = $true } catch { }
    }
}


Export-ModuleMember -Function Show-SafeColorText, Get-SemanticColor, Get-PlainText, Write-MenuItem, Read-MenuChoice, New-MenuItem, Move-MenuSelection, Write-CursorMenuItems, Invoke-CursorMenu
