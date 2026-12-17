# RelaxedIT.Search

Lokale, geskriptete Suche ohne KI. Liefert nur die relevanten Treffer, damit ein LLM- oder Harness-Kontext klein bleibt.
Läuft unter PS 5.1 und pwsh 7, kommt über die Gallery und ist im Self-Update (RelaxedIT.Update), also auch auf den Kunden-PCs.
Dort schreibt es nur dann in den Kontextspeicher, wenn jemand interaktiv sucht. Der Update-Task ruft nichts davon auf.

```powershell
Install-Module RelaxedIT.Search -Scope CurrentUser

# Start-Punkte einmal setzen (dauerhaft für deinen User)
[Environment]::SetEnvironmentVariable("RelaxedIT_Brain", "$env:OneDriveConsumer\ClaudeAI\brain.md", "User")
[Environment]::SetEnvironmentVariable("RelaxedIT_Brain_firma", "D:\SharePoint\IT\brain.md", "User")

Search-RelaxedText prusa -AsText                    # brain.md + alles, was verlinkt ist (Tiefe 2)
Search-RelaxedText vpn -Brain firma -DeepIndex      # ganzer Ordner der Firma
Search-RelaxedText "core one", "petg" -Context 5    # mehrere Begriffe (oder), 5 Zeilen Kontext
RelaxedIT.Explain                                   # letzte Suche nochmal zeigen

Find-RelaxedCommand search -AsText                  # Befehle in Name, Hilfe und Parametern finden
Find-RelaxedCommand csv -Module *                   # alle Module, dauert länger

Search-RelaxedCsv -Id 42 -Path .\traindata -AsText              # exakt nach id
Search-RelaxedCsv kim -Column first_name -Path .\traindata       # nur eine Spalte
Search-RelaxedCsv zoombox -Path .\traindata -AsText              # Volltext, ganze Zeile

# große Exporte (Agenten): erst zählen, dann eng + wenige Spalten
$env:RelaxedIT_NoSave = 1                                        # Agenten-Lauf: nix in den Kontextspeicher
$env:RelaxedIT_CsvIdColumn = "Auftragsnummer,P_Nummern"
Search-RelaxedCsv -Columns -Path .\export.csv                       # welche Spalten gibt es
Search-RelaxedCsv "Müller", "Broschüre" -All -Count -Path .\pp-auftraege-20*-schlank.csv   # "N Treffer in M Dateien"
Search-RelaxedCsv "Müller", "Broschüre" -All -Path .\export.csv -Select Auftragsnummer,Auftragsbezeichnung,DB1 -AsText
Search-RelaxedCsv -Id 4711 -Path .\export.csv -Select Auftragsnummer,Kalk_* -AsText
Search-RelaxedCsv -Path .\export.csv -Where { (ConvertTo-RelaxedNumber $_.PKZ_Prz) -gt 30 } -SortBy DB1 -Descending -Top 10 -Select Auftragsnummer,DB1,PKZ_Prz -AsText
Search-RelaxedCsv -Line 1234 -Path .\export.csv -AsText           # eine Zeile komplett
Search-RelaxedCsv -Path .\export -Filter *-schlank.csv -Where 'Kalk_Auflage -le 400' -Select Auftragsnummer,Kalk_Auflage -AsText -Quiet
Search-RelaxedCsv 'fadenheft|pappband' -Regex -Count -Path .\export.csv   # ohne -Regex ist | Text (Warnung)
```

* Datei als Start: folgt `[text](x.md)` und `[[x]]` bis `-Depth` (Default 2). Web-Links werden ignoriert.
* Ordner als Start oder `-DeepIndex`: alle Dateien darunter (`-Include`, Default `*.md`), meiste Treffer zuerst.
* Ohne Schalter kommen Objekte (Datei, Zeile, Text, Before, After), mit `-AsText` ein kompakter Block, gekappt bei `-MaxChars`.
* Jede Suche landet in `$global:RelaxedITContext`, `$env:RelaxedIT_Kontext` (letzte Suche als Text, nur diese Session)
  und in `%LOCALAPPDATA%\RelaxedIT\context.jsonl` (letzte 50 Suchen, auch für neue Prozesse). `-NoSave` lässt das weg,
  ebenso `$env:RelaxedIT_NoSave=1` und eine Agenten-Shell (`$env:CLAUDECODE=1`, Claude Code setzt das). `$env:RelaxedIT_NoSave=0` speichert trotzdem.
* Find-RelaxedCommand sucht in Name, Synopsis, Beschreibung und Parametern (Name zählt am meisten). Default sind RelaxedIT*-Module, auch installierte, die noch nicht geladen sind. Landet ebenfalls im Kontext.
* Nur lesen, kein Index, keine Datenbank.

* Search-RelaxedCsv streamt die Datei (kein Import-Csv), filtert die Rohzeile mit `IndexOf` vor und parst nur Treffer. 8 MB / 155 Spalten: 0,2 s statt 5,5 s.
  Filter (alle zusammen = und): Begriffe (oder, `-All` = und), `-Column` (`-Exact`), `-Id` (`-IdColumn`), `-Line`, `-Where { }`.
  Begriffe sind Text, mit `-Regex` ein Regex. `-Where` auch als String (`'Kalk_Auflage -le 400'`, Zahlen mit Komma ok).
  Dann `-SortBy`/`-Descending`/`-Top`, `-Select` (Wildcards), `-Count` = eine Zeile "N Treffer in M Dateien", `-Columns` = nur Spaltennamen.
  `-Path` nimmt mehrere Dateien/Ordner und Wildcards, Ordner mit `-Filter` (Default `*.csv`).
  `-AsText` = TSV mit Zeilennummer, gekappt bei `-MaxRows`/`-MaxChars`/`-MaxCellChars`, `-Quiet` ohne Kopfzeile.
  Zellen mit Zeilenumbruch ok, Encoding BOM / UTF-8 / sonst Windows-1252 (`-Encoding`). Zahlen mit Komma: `ConvertTo-RelaxedNumber`. Beispiele mit Ausgabe: [docs/RelaxedIT.Search-Beispiele.md](../../docs/RelaxedIT.Search-Beispiele.md).

Geplant: Search-RelaxedJson.
