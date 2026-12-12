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

`-Id` vergleicht exakt mit der Spalte `id` (gibt es keine, dann mit der ersten Spalte). `-Id 4` liefert also nicht 14, 40 oder 42.

```powershell
Search-RelaxedCsv -Id 42 -Path .\traindata\MOCK_DATA.csv -AsText
```

```text
# Search-RelaxedCsv "id=42" | 1 Zeilen in 1 Dateien | Quelle: C:\repos\RelaxedIT\traindata\MOCK_DATA.csv (Id)

## MOCK_DATA.csv
id,first_name,last_name,email,gender,ip_address
42,Lacey,Barracks,lbarracks15@spiegel.de,Female,254.145.36.209
```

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
# Search-RelaxedCsv "kim" | 1 Zeilen in 1 Dateien | Quelle: C:\repos\RelaxedIT\traindata\MOCK_DATA.csv (Spalte first_name)

## MOCK_DATA.csv
id,first_name,last_name,email,gender,ip_address
4,Kimmie,Bohlens,kbohlens3@alexa.com,Female,111.255.114.244
```

* `Search-RelaxedCsv "O'Hearn" -Column first_name` findet nix, weil O'Hearn ein `last_name` ist.
* `Search-RelaxedCsv male -Column gender` findet Male und Female, `-Exact` nur Male.
* Dateien ohne die Spalte werden übersprungen (`-Verbose` sagt welche).

## 3. Volltext

Ohne `-Id` und ohne `-Column` wird die ganze Zeile durchsucht. Mehrere Begriffe = oder.

```powershell
Search-RelaxedCsv zoombox -Path .\traindata -AsText
```

```text
# Search-RelaxedCsv "zoombox" | 3 Zeilen in 1 Dateien | Quelle: C:\repos\RelaxedIT\traindata (Volltext)

## MOCK_DATA_SW.csv
id,company,email,name,version
2,Zoombox,jvanniekerk1@hibu.com,Solarbreeze,4.16
443,Zoombox,bcobbca@irs.gov,Flowdesk,1.0
711,Zoombox,nansteadjq@multiply.com,Zoolab,0.1.6
```

Viele Treffer werden gekappt, damit der LLM-Kontext klein bleibt:

```powershell
Search-RelaxedCsv Female -Column gender -Exact -Path .\traindata\MOCK_DATA.csv -MaxRows 3 -AsText
```

```text
# Search-RelaxedCsv "Female" | 46 Zeilen in 1 Dateien | Quelle: ...\MOCK_DATA.csv (Spalte gender)

## MOCK_DATA.csv
id,first_name,last_name,email,gender,ip_address
3,Bendite,Kennelly,bkennelly2@meetup.com,Female,247.101.217.46
4,Kimmie,Bohlens,kbohlens3@alexa.com,Female,111.255.114.244
5,Gilda,Draysay,gdraysay4@blog.com,Female,249.4.177.97
(+43 weitere Zeilen, -MaxRows)
```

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

Jede Suche (ohne `-NoSave`) landet in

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
* Ohne `-Path` nimmt es `$env:RelaxedIT_Csv` (Datei oder Ordner).
* Eine Zeile = ein Datensatz. Zellen mit Zeilenumbruch drin (in Anführungszeichen) werden nicht sauber erkannt.
