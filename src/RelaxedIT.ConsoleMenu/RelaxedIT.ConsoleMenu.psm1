<#
.SYNOPSIS
  RelaxedIT.ConsoleMenu: Cursor-Menue und semantische Farben fuer die Konsole.
.DESCRIPTION
  Pfeile hoch/runter (oder j/k), graue Auswahlzeile mit > Marker, Enter
  waehlt, Esc zurueck, Hotkeys gehen direkt. Fallback auf Texteingabe bei
  umgeleitetem Input, NO_COLOR oder wenn ReadKey nicht geht, mit Grund in
  einer Zeile. Kommt gar keine Eingabe (Task, leere Pipeline), wirft das
  Menue einen Fehler, sonst dreht die Schleife vom Aufrufer endlos.
  Esc liefert 'z' (= zurueck). Hat ein Eintrag den Hotkey z und heisst was
  anderes, beim Aufruf -escapeKey mit einem anderen Wert mitgeben.
  Farben semantisch (RelaxedNight): Nav/Action/Ok/Error/Muted/Text,
  Farbe ist nur Verstaerker, der Text traegt die Information immer selbst.
  Write-Host ist hier Absicht: das ist Konsolen-UI, kein Log (dafuer
  Write-RelaxedIT).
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
# NO_COLOR oder umgeleitete Ausgabe = Plaintext.
$script:SemanticColors = @{
    Nav = 'Cyan'; Action = 'Yellow'; Warn = 'Yellow'; Ok = 'Green'
    Error = 'Red'; Muted = 'Gray'; Text = 'White'
}
$script:NoColor = [bool]$env:NO_COLOR -or [Console]::IsOutputRedirected
$script:InputRedirected = [Console]::IsInputRedirected
# als Variable, damit die Tests Tasten einspielen koennen
$script:ReadKey = { [Console]::ReadKey($true) }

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
        Write-Host ([string]$seg.Text) -ForegroundColor (Get-SemanticColor ([string]$seg.Color)) -NoNewline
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
    $answer = $null
    try { $answer = Read-Host -ErrorAction Stop } catch { throw "Menue: keine Eingabe moeglich ($($_.Exception.Message))" }
    # $null = Eingabe zu Ende, eine leere Zeile waere ''
    if ($null -eq $answer) { throw 'Menue: keine Eingabe moeglich (Eingabe ist zu Ende)' }
    return $answer.Trim().ToLower()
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
    # nie breiter als das Fenster: eine umgebrochene Zeile bringt das Neuzeichnen durcheinander
    $max = 0
    try { $max = [Console]::WindowWidth - 1 } catch { }
    if ($max -le 0) { $max = [int]::MaxValue }
    $width = [Math]::Min(78, $max)
    for ($i = 0; $i -lt $items.Count; $i++) {
        $item = $items[$i]
        $marker = if ($i -eq $selected) { '> ' } else { '  ' }
        $label = [string]$item.Label
        $suffix = [string]$item.Suffix
        # zu lang: Label kuerzen, der Zusatz (z.B. Anzahl) bleibt solange es geht
        $room = [Math]::Max(0, $max - "$marker[$($item.Key)] ".Length)
        if ($suffix.Length -gt $room) { $suffix = $suffix.Substring(0, $room) }
        $room -= $suffix.Length
        if ($label.Length -gt $room) {
            $label = if ($room -gt 2) { $label.Substring(0, $room - 2) + '..' } else { $label.Substring(0, $room) }
        }
        $pad = ' ' * [Math]::Max(0, $width - "$marker[$($item.Key)] $label$suffix".Length)
        if ($i -eq $selected) {
            Write-Host "$marker[$($item.Key)] " -ForegroundColor Cyan -BackgroundColor DarkGray -NoNewline
            Write-Host "$label$suffix$pad" -ForegroundColor White -BackgroundColor DarkGray
        } else {
            Show-SafeColorText -Segments @(
                @{ Text = "$marker[$($item.Key)] "; Color = $item.KeyColor }
                @{ Text = $label; Color = $item.LabelColor }
                @{ Text = "$suffix$pad"; Color = $item.SuffixColor }
            )
        }
    }
    $hint = '  Pfeile hoch/runter, Enter = wählen, Esc = zurück, Hotkeys gehen direkt'
    if ($hint.Length -gt $max) { $hint = $hint.Substring(0, $max) }
    Show-SafeColorText $hint -Color Muted
}

# Gibt den Key vom gewählten Eintrag zurück oder $escapeKey (Esc), sonst nichts.
# Fallback auf Texteingabe, wenn keine interaktive Konsole da ist
# (umgeleitet, NO_COLOR, ReadKey geht nicht). Wirft, wenn keine Eingabe kommt.
function Invoke-CursorMenu([string]$name, $items, [string]$escapeKey = 'z') {
    $items = @($items | Where-Object { $_ })
    $reason = ''
    if ($script:InputRedirected) { $reason = 'Eingabe ist umgeleitet' }
    elseif ($script:NoColor) { $reason = 'NO_COLOR oder umgeleitete Ausgabe' }
    else {
        $selected = 0
        if ($script:MenuSelection.ContainsKey($name)) {
            $selected = [Math]::Max(0, [Math]::Min([int]$script:MenuSelection[$name], $items.Count - 1))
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
                # am unteren Rand hat das Zeichnen gescrollt: Startzeile von unten neu rechnen
                if ($null -ne $startRow) { $startRow = [Math]::Max(0, [Console]::CursorTop - $items.Count - 1) }
                $key = & $script:ReadKey
                $picked = $null
                switch ($key.Key) {
                    'UpArrow'   { $selected = Move-MenuSelection $selected $items.Count -1 }
                    'DownArrow' { $selected = Move-MenuSelection $selected $items.Count 1 }
                    'Enter'     { if ($items.Count) { $picked = [string]$items[$selected].Key } }
                    'Escape'    { $picked = $escapeKey }
                    default {
                        # Hotkey vom Eintrag geht vor j/k, unbekannte Tasten machen nichts
                        $ch = [string]$key.KeyChar
                        $hit = $items | Where-Object { [string]$_.Key -eq $ch } | Select-Object -First 1
                        if ($hit) { $picked = [string]$hit.Key }
                        elseif ($ch -eq $escapeKey) { $picked = $escapeKey }
                        elseif ($ch -eq 'k') { $selected = Move-MenuSelection $selected $items.Count -1 }
                        elseif ($ch -eq 'j') { $selected = Move-MenuSelection $selected $items.Count 1 }
                    }
                }
                if ($null -ne $picked) {
                    $script:MenuSelection[$name] = $selected
                    return $picked
                }
            }
        } catch {
            $reason = "Cursor-Menü geht hier nicht: $($_.Exception.Message)"
        } finally {
            try { [Console]::CursorVisible = $true } catch { }
        }
    }

    Show-SafeColorText "  (Texteingabe, $reason)" -Color Muted
    foreach ($item in $items) { Write-MenuItem $item.Key $item.Label $item.Suffix $item.KeyColor $item.LabelColor $item.SuffixColor }
    Write-Host ''
    while ($true) {
        $answer = Read-MenuChoice
        $hit = $items | Where-Object { [string]$_.Key -eq $answer } | Select-Object -First 1
        if ($hit) { return [string]$hit.Key }
        if ($answer -eq $escapeKey) { return $escapeKey }
        Show-SafeColorText "  '$answer' gibt es nicht ($escapeKey = zurück)" -Color Warn
    }
}


Export-ModuleMember -Function Show-SafeColorText, Get-SemanticColor, Get-PlainText, Write-MenuItem, Read-MenuChoice, New-MenuItem, Move-MenuSelection, Write-CursorMenuItems, Invoke-CursorMenu
