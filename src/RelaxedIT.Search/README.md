# RelaxedIT.Search

Lokale, geskriptete Suche ohne KI. Liefert nur die relevanten Treffer, damit ein LLM- oder Harness-Kontext klein bleibt.
Extra-Modul: läuft unter PS 5.1 und pwsh 7, kommt über die Gallery, nicht auf Kunden-PCs und nicht ins Self-Update.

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
```

* Datei als Start: folgt `[text](x.md)` und `[[x]]` bis `-Depth` (Default 2). Web-Links werden ignoriert.
* Ordner als Start oder `-DeepIndex`: alle Dateien darunter (`-Include`, Default `*.md`), meiste Treffer zuerst.
* Ohne Schalter kommen Objekte (Datei, Zeile, Text, Before, After), mit `-AsText` ein kompakter Block, gekappt bei `-MaxChars`.
* Jede Suche landet in `$global:RelaxedITContext`, `$env:RelaxedIT_Kontext` (letzte Suche als Text, nur diese Session)
  und in `%LOCALAPPDATA%\RelaxedIT\context.jsonl` (letzte 50 Suchen, auch für neue Prozesse). `-NoSave` lässt das weg.
* Find-RelaxedCommand sucht in Name, Synopsis, Beschreibung und Parametern (Name zählt am meisten). Default sind RelaxedIT*-Module, auch installierte, die noch nicht geladen sind. Landet ebenfalls im Kontext.
* Nur lesen, kein Index, keine Datenbank.

* Search-RelaxedCsv: `-Id` (exakt, Spalte id oder erste Spalte), `-Column` (nur diese Spalte, `-Exact` ganze Zelle) oder Volltext. Trennzeichen `,` `;` Tab automatisch. `-AsText` = Kopfzeile + Rohzeilen, gekappt bei `-MaxRows`/`-MaxChars`. Beispiele mit Ausgabe: [docs/RelaxedIT.Search-Beispiele.md](../../docs/RelaxedIT.Search-Beispiele.md).

Geplant: Search-RelaxedJson.
