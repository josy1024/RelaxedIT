# RelaxedIT.Search: Beispiele mit traindata

Testdaten liegen in `traindata/` (Mock-Daten, keine echten Personen):

* `MOCK_DATA.csv`: 100 Personen, `id,first_name,last_name,email,gender,ip_address`
* `MOCK_DATA_SW.csv`: 1000 Software-Einträge, `id,company,email,name,version`

Beide UTF-8 mit BOM und CRLF, so wie Excel bzw. mockaroo sie schreiben.
Die Ausgaben unten sind echte Läufe (Pfade gekürzt). Die Pester-Tests dazu: `tests/RelaxedIT.Search.Csv.Tests.ps1`.

```powershell
Import-Module .\src\RelaxedIT.Search\RelaxedIT.Search.psd1
cd C:\repos\RelaxedIT
```

## 1. Suche nach ID

`-Id` vergleicht exakt mit der Id-Spalte. `-Id 4` liefert also nicht 14, 40 oder 42.
Welche Spalte: `-IdColumn` (mehrere Namen gehen, der erste, den es in der Datei gibt), sonst `$env:RelaxedIT_CsvIdColumn`, sonst `id`, sonst die erste Spalte.
Bei den Auftragsexporten z. B. `-IdColumn Auftragsnummer, P_Nummern`.

```powershell
Search-RelaxedCsv -Id 42 -Path .\traindata\MOCK_DATA.csv -AsText
```

```text
# Search-RelaxedCsv "id=42" | 1 Zeilen in 1 Datei | MOCK_DATA.csv (Id)

## MOCK_DATA.csv
Zeile	id	first_name	last_name	email	gender	ip_address
43	42	Lacey	Barracks	lbarracks15@spiegel.de	Female	254.145.36.209
```

`-AsText` ist TSV (Tab getrennt), vorne die Zeilennummer in der Datei (Kopfzeile = 1). Damit holt der Agent später gezielt eine Zeile nach: `-Line 43`.

Ohne `-AsText` kommen Objekte, wie bei `Import-Csv`:

```powershell
Search-RelaxedCsv -Id 42 -Path .\traindata\MOCK_DATA.csv | Format-List
```

```text
id         : 42
first_name : Lacey
last_name  : Barracks
email      : lbarracks15@spiegel.de
gender     : Female
ip_address : 254.145.36.209
```

Mehrere IDs gehen auch: `Search-RelaxedCsv -Id 1, 2, 3 -Path ...`. Mit dem Ordner als `-Path` kommen die Treffer aus allen CSVs darunter (`-Id 42 -Path .\traindata` liefert Lacey und Yodoo/Fixflex).

## 2. Suche in einer Spalte (first_name)

`-Column` sucht nur in dieser Spalte, Teilstring, Groß/klein egal. `-Exact` will die ganze Zelle.

```powershell
Search-RelaxedCsv kim -Column first_name -Path .\traindata\MOCK_DATA.csv -AsText
```

```text
# Search-RelaxedCsv "kim" | 1 Zeilen in 1 Datei | MOCK_DATA.csv (Spalte first_name)

## MOCK_DATA.csv
Zeile	id	first_name	last_name	email	gender	ip_address
5	4	Kimmie	Bohlens	kbohlens3@alexa.com	Female	111.255.114.244
```

* `Search-RelaxedCsv "O'Hearn" -Column first_name` findet nix, weil O'Hearn ein `last_name` ist.
* `Search-RelaxedCsv male -Column gender` findet Male und Female, `-Exact` nur Male.
* Dateien ohne die Spalte werden übersprungen (`-Verbose` sagt welche).

## 3. Volltext

Ohne `-Column` wird die ganze Zeile durchsucht. Mehrere Begriffe = oder, mit `-All` = und.

```powershell
Search-RelaxedCsv zoombox -Path .\traindata -AsText
```

```text
# Search-RelaxedCsv "zoombox" | 3 Zeilen in 1 Datei | 2 Dateien (Volltext)

## MOCK_DATA_SW.csv
Zeile	id	company	email	name	version
3	2	Zoombox	jvanniekerk1@hibu.com	Solarbreeze	4.16
444	443	Zoombox	bcobbca@irs.gov	Flowdesk	1.0
712	711	Zoombox	nansteadjq@multiply.com	Zoolab	0.1.6
```

Viele Treffer werden gekappt, damit der LLM-Kontext klein bleibt:

```powershell
Search-RelaxedCsv Female -Column gender -Exact -Path .\traindata\MOCK_DATA.csv -MaxRows 3 -AsText
```

```text
# Search-RelaxedCsv "Female" | 46 Zeilen in 1 Datei | MOCK_DATA.csv (Spalte gender)

## MOCK_DATA.csv
Zeile	id	first_name	last_name	email	gender	ip_address
4	3	Bendite	Kennelly	bkennelly2@meetup.com	Female	247.101.217.46
5	4	Kimmie	Bohlens	kbohlens3@alexa.com	Female	111.255.114.244
6	5	Gilda	Draysay	gdraysay4@blog.com	Female	249.4.177.97
(+43 weitere Zeilen, -MaxRows)
```

## 3a. Große Exporte für Agenten (2-10 MB, bis 155 Spalten)

Reihenfolge, die sich bewährt: erst zählen, dann eng suchen, nur die Spalten holen, die du brauchst.

```powershell
# 1. wie breit ist die Suche?
Search-RelaxedCsv flowdesk -Count -Path .\traindata
```

```text
14 Treffer in 1 Datei ("flowdesk", Volltext; 2 Dateien durchsucht)
```

`-Count` gibt immer eine Zeile mit der Zahl, auch ohne `-AsText`. Bei Treffern in mehreren Dateien kommt je Datei eine Zeile dazu,
Dateien ohne Treffer fehlen. Im Skript: `(Search-RelaxedCsv ... -Count).Hits`, `.Files`, `.PerFile`.

```powershell
# 2. alle Begriffe müssen passen (-All), nur ein paar Spalten (-Select, Wildcards gehen: Kalk_*)
Search-RelaxedCsv zoombox, flowdesk -All -Path .\traindata -Select id,company,name -AsText
```

```text
# Search-RelaxedCsv "zoombox", "flowdesk" | 1 Zeilen in 1 Datei | 2 Dateien (Volltext, alle)

## MOCK_DATA_SW.csv
Zeile	id	company	name
444	443	Zoombox	Flowdesk
```

```powershell
# 3. eine Zeile komplett nachholen
Search-RelaxedCsv -Line 444 -Path .\traindata\MOCK_DATA_SW.csv -AsText
```

```text
# Search-RelaxedCsv "zeile=444" | 1 Zeilen in 1 Datei | MOCK_DATA_SW.csv (Zeile)

## MOCK_DATA_SW.csv
Zeile	id	company	email	name	version
444	443	Zoombox	bcobbca@irs.gov	Flowdesk	1.0
```

`-Where`, `-SortBy`, `-Top` laufen auf den geparsten Treffern:

```powershell
Search-RelaxedCsv -Path .\traindata\MOCK_DATA_SW.csv -Where { $_.company -eq "Zoombox" } -SortBy version -Descending -Select id,name,version -AsText
```

```text
# Search-RelaxedCsv "where $_.company -eq "Zoombox"" | 3 Zeilen in 1 Datei | MOCK_DATA_SW.csv (Where)

## MOCK_DATA_SW.csv
Zeile	id	name	version
3	2	Solarbreeze	4.16
444	443	Flowdesk	1.0
712	711	Zoolab	0.1.6
```

Achtung bei Zahlen: Zellen sind Text. `[double]"30,5"` ergibt in PowerShell 305, nicht 30,5 (Komma = Tausender).
Für deutsche Exporte daher `ConvertTo-RelaxedNumber` nehmen, das kann `30,5`, `1.234,56`, `1,234.56` und `12 %`:

```powershell
Search-RelaxedCsv "Müller" -Path .\export.csv -IdColumn Auftragsnummer `
    -Where { (ConvertTo-RelaxedNumber $_.PKZ_Prz) -gt 30 } -SortBy DB1 -Descending -Top 10 `
    -Select Auftragsnummer,Auftragsbezeichnung,Kalk_Auflage,DB1,PKZ_Prz -AsText
```

`-SortBy` sortiert eine Spalte als Zahl, wenn alle Werte Zahlen sind (auch mit Komma), sonst als Text.

Gemessen mit einem Export wie bei den Aufträgen (8 MB, 12.000 Zeilen, 155 Spalten, `;`, Windows-1252), pwsh 7.4:

| Aufruf | vorher (0.1.6-Code) | jetzt |
|---|---|---|
| `-Id 205000` | 5,5 s, +427 MB | 0,2 s, +22 MB |
| Volltext, 1 Treffer, `-Select` | | 0,4 s |
| `-Count` bei 2.400 Treffern | | 0,4 s |
| `-Where` über alle Zeilen | | 1-2 s |
| `-Line 5000` | | 0,03 s |

Warum schnell: die Datei wird Zeile für Zeile gestreamt, die Rohzeile mit `IndexOf` vorgefiltert, geparst werden nur Kopfzeile und Kandidaten.
`-Where` bekommt nur die Spalten, die der Scriptblock per `$_.Name` anspricht.

## 3b. Was Agenten oft falsch machen (Feedback aus echten Läufen)

Begriffe sind Text, kein Regex. `'a|b'` sucht wörtlich nach "a|b" und warnt:

```powershell
Search-RelaxedCsv 'zoombox|flowdesk' -Count -Path .\traindata
```

```text
WARNING: Pattern ist Text, kein Regex: '|' wird wörtlich gesucht. Mehrere Begriffe als Array: 'zoombox','flowdesk' (oder -Regex).
0 Treffer in 0 Dateien ("zoombox|flowdesk", Volltext; 2 Dateien durchsucht)
Hinweis: Pattern ist Text, kein Regex: '|' wird wörtlich gesucht. Mehrere Begriffe als Array: 'zoombox','flowdesk' (oder -Regex).
```

Hinweise kommen nur einmal: in einer Agenten-Shell (`$env:CLAUDECODE`, übersteuern mit `$env:RelaxedIT_Agent=1/0`) mit `-AsText`/`-Count`
als `Hinweis:`-Zeile im Text und ohne Warnung, sonst nur als Warnung.

Richtig: `Search-RelaxedCsv zoombox, flowdesk ...` oder `Search-RelaxedCsv 'zoombox|flowdesk' -Regex ...` (beides 16 Treffer).
`-Query` geht als Alias für den Begriff.

Mehrere Dateien auf einmal, Wildcards gehen, Ordner mit `-Filter`:

```powershell
Search-RelaxedCsv Fadenheft -Count -Path .\pp-auftraege-20*-schlank.csv
Search-RelaxedCsv Fadenheft -Count -Path .\2025, .\2026 -Filter *-schlank.csv
```

Welche Spalten gibt es? `-Columns` liest nur die Kopfzeile, gleiche Köpfe werden zusammengefasst:

```powershell
Search-RelaxedCsv -Columns -Path .\traindata
```

```text
MOCK_DATA_SW.csv (5 Spalten): id, company, email, name, version
MOCK_DATA.csv (6 Spalten): id, first_name, last_name, email, gender, ip_address
```

Fehlende Spalten kommen als eine Warnung je Aufruf, mit den (höchstens 3) nächsten Namen nach Tippabstand:

```text
WARNING: Spalte fehlt: 'mail' (in 2 Datei(en) mit Treffern). Ähnlich: mail -> email (-Columns zeigt alle)
```

`-Where` als String, Zahlen mit Komma werden selbst umgewandelt (leere Zellen sind kein Treffer).
`-Quiet` lässt die Kopfzeile weg, `-MaxCellChars 80` kürzt lange Textspalten mit "…":

```powershell
Search-RelaxedCsv -Path .\export.csv -Where 'Kalk_Auflage -le 400 -and Kunde -like *GmbH*' -Select Auftragsnummer,Kalk_Auflage,Beschr_Text -MaxCellChars 80 -AsText -Quiet
Search-RelaxedCsv -Path .\traindata\MOCK_DATA_SW.csv -Where 'company -eq Zoombox' -SortBy version -Descending -Select id,name,version -AsText -Quiet
```

```text
## MOCK_DATA_SW.csv
Zeile	id	name	version
3	2	Solarbreeze	4.16
444	443	Flowdesk	1.0
712	711	Zoolab	0.1.6
```

`-Id` mit mehreren Werten sagt, welche nichts gefunden haben, z.B. `Ohne Treffer (-Id): MA142248`.

`-AsText` kürzt Werte ohne sie zu ändern: `400,0` -> `400`, `5,5600` -> `5,56`, `2026-03-31T00:00:00` -> `2026-03-31`.
Genau 3 Stellen nach dem Trenner bleiben stehen (`1.000` kann Tausender sein). `-Compact:$false` zeigt die Zellen wie in der Datei.

Operatoren in der Kurzform: `-eq -ne -lt -le -gt -ge -like -notlike -match -notmatch`, verbunden mit `-and` / `-or`.
Alles andere wird als normaler PowerShell-Ausdruck mit `$_` genommen.

### Alternative: Search-RelaxedText auf CSV

Kennt keine Spalten, zeigt dafür Zeilennummer und Nachbarzeilen. Gut, wenn du wissen willst, wo was steht.

```powershell
Search-RelaxedText zoombox -Path .\traindata -Include *.csv -Context 1 -AsText
```

```text
# Search-RelaxedText "zoombox" | 1 Dateien, 3 Treffer | Quelle: C:\repos\RelaxedIT\traindata (Ordner)

## MOCK_DATA_SW.csv
     2  1,Gabspot,ataffrey0@who.int,Voltsillam,0.1.4
>    3  2,Zoombox,jvanniekerk1@hibu.com,Solarbreeze,4.16
     4  3,Omba,ebernardos2@newyorker.com,Zathin,0.17
  --
   443  442,Izio,mciccottinic9@dailymail.co.uk,Flowdesk,7.53
>  444  443,Zoombox,bcobbca@irs.gov,Flowdesk,1.0
   445  444,Kwimbee,tgalecb@abc.net.au,It,0.2.3
  --
   711  710,Yodo,gcasselljp@posterous.com,Vagram,2.1.7
>  712  711,Zoombox,nansteadjq@multiply.com,Zoolab,0.1.6
   713  712,Dablist,moliffjr@ovh.net,Konklab,7.8
```

## 4. Die Antwort: wo landet das Ergebnis

Jede Suche landet in (außer mit `-NoSave`, `$env:RelaxedIT_NoSave=1` oder in einer Agenten-Shell mit `$env:CLAUDECODE=1`; `$env:RelaxedIT_NoSave=0` speichert trotzdem)

* `$env:RelaxedIT_Kontext`: der `-AsText`-Block der letzten Suche, z.B. für den nächsten Harness-Aufruf
* `$global:RelaxedITContext`: alle Suchen dieser Session als Objekte
* `%LOCALAPPDATA%\RelaxedIT\context.jsonl`: die letzten 50 Suchen, auch für neue Prozesse

```powershell
RelaxedIT.Explain              # letzte Suche nochmal als Text
Show-RelaxedContext -List
```

```text
2026-12-11 23:45:49  Search-RelaxedCsv "id=42"  1 gefunden, 1 Treffer  (C:\repos\RelaxedIT\traindata\MOCK_DATA.csv)
2026-12-11 23:45:50  Search-RelaxedCsv "kim"  1 gefunden, 1 Treffer  (C:\repos\RelaxedIT\traindata\MOCK_DATA.csv)
2026-12-11 23:45:50  Search-RelaxedCsv "zoombox"  1 gefunden, 3 Treffer  (C:\repos\RelaxedIT\traindata)
2026-12-11 23:45:50  Search-RelaxedText "zoombox"  1 gefunden, 3 Treffer  (C:\repos\RelaxedIT\traindata)
```

## Sonstiges

* Trennzeichen wird aus der Kopfzeile erkannt: `,` `;` (deutsches Excel) oder Tab. `-Delimiter` übersteuert.
* Ohne `-Path` nimmt es `$env:RelaxedIT_Csv` (Datei oder Ordner, mehrere mit `;` getrennt).
* Zellen mit Zeilenumbruch in Anführungszeichen sind ein Datensatz. `Zeile` ist die Zeile, in der er anfängt. In `-AsText` steht der Umbruch als `\n`.
* Encoding: BOM gewinnt. Ohne BOM UTF-8, wenn das erste MB gültiges UTF-8 ist, sonst Windows-1252 (PrintPlus, Excel "CSV (Trennzeichen-getrennt)"). `-Encoding UTF8` / `-Encoding 1252` erzwingt es. `-Verbose` zeigt, was genommen wurde.
