# Spec: relaxedIT 3rd Party Patching

Stand: 2026-12-06, Ergebnis aus dem Grilling mit JoSy.

## Ziel

Unbetreute Clients (Privat-PCs, kleine Organisationen ohne zentrale IT) patchen alles Installierte selbst.
Relaxed, robust, transparent, hartnäckig. Niemand muss regelmäßig vorbeischauen.

## Nicht-Ziele

* Server (eigene Wartungsfenster, später)
* eigenes Pinning-Feature (im Notfall händisch `choco pin add -n=<paket>` bzw. `winget pin add <id>`)
* zentrales Monitoring der Azure Table (macht JoSy vorerst selbst, kein Teil der Lösung)
* Mandantentrennung in der Azure Table (bleibt vorerst wie sie ist)

## Ablauf (Scheduled Task als SYSTEM)

```
Task (stündlich + Start + Anmeldung)
 └─ powershell.exe 5.1 -File C:\ProgramData\RelaxedIT\bootstrap.ps1
     ├─ pwsh 7 fehlt?            -> choco / winget install
     ├─ RelaxedIT.Update testen  -> neueste, sonst N-1, sonst Neuinstallation aus der Gallery
     └─ pwsh: RelaxedIT.Update.Task
         1. Lock (keine parallelen Läufe)
         2. Selbst-Update der Module (alle 72 h, Ring-Verzögerung)
         3. Self-Heal: Ordner-ACL, bootstrap.ps1, Task
         4. Ressourcen + Log-Rotation (90 Tage)
         5. fällig? (alle 8 h) sonst Ping "Skip"
         6. 3rd-Party-Patching im Kindprozess, mit Timeout, Ergebnis wird abgewartet
         7. Timestamp + Ping "Done" NUR bei Erfolg, sonst Ping "Error" -> nächster Trigger versucht es wieder
         8. Treiber-Updates, eigener Schritt, 20 min Timeout
```

Zweites Bein, eigener Task (seit 2026-12-21):

```
Watchdog-Task (täglich 12:40 + Start mit 2 h Verzögerung)
 └─ powershell.exe 5.1 -File C:\ProgramData\RelaxedIT\watchdog.ps1   (kein Modul, kein pwsh)
     ├─ Haupttask da + aktiv? bootstrap.ps1 da + aktuell? run.json jünger als 72 h?
     ├─ alles ok                 -> nichts tun, nichts senden
     └─ hängt (max. alle 20 h)  -> RelaxedIT + .Update aus der Gallery (Ring), bootstrap.ps1 aus dem Modul,
                                    Haupttask aktivieren/starten, fehlt er -> bootstrap.ps1 einmal direkt,
                                    Telemetrie "relaxedit-watchdog" Error mit Gründen
```

Regel dahinter: wer den Updater updatet, darf nicht von dem abhängen, was er updatet. Kein eigener Download-Pfad,
nur die Gallery (gleiche Vertrauensbasis wie das Self-Update). Clients, auf denen nie Modul-Code läuft
(bootstrap v4 ohne pwsh), bekommen den Watchdog nur über install.ps1.

Die Schritte stehen als Liste in `Get-RelaxedITTaskStep` (Name, Phase always/notDue/due/afterPatch, Pflicht ja/nein).
Optionale Schritte lassen sich pro Client in `relaxedit.json` abschalten (`"disabledSteps": ["driver updates"]`).
Jeder Lauf landet in `C:\ProgramData\RelaxedIT\run.json` (fällige Läufe zusätzlich in `lastpatchrun.json`).
Reporting liest nur run.json (`"reporters": ["azlog"]`), der Orchestrator kennt kein Reporting-Ziel.

Jeder Schritt hat sein eigenes try/catch. Das Selbst-Update läuft immer zuerst: Auch wenn der Patching-Teil kaputt ist,
kann sich der Client selbst reparieren.

## Selbst-Update und Supply Chain

* Ring 0 (Admin-/Test-PCs) bekommt neue Gallery-Versionen sofort, Ring 1 (Default) erst wenn sie 48 h alt sind.
  `C:\ProgramData\RelaxedIT\relaxedit.json`, setzen mit `Set-RelaxedITClientConfig -Ring 0` oder `install.ps1 -Ring 0`.
* Nur installieren, wenn die Version wirklich neuer ist. Neue Version in eigenem pwsh-Prozess importieren,
  bei Fehler sofort deinstallieren (Rollback). Es bleiben immer 2 Versionen (aktuell + N-1) als Fallback für den Bootstrap.
* Gallery-Account mit 2FA, API-Key nur für RelaxedIT* und mit kurzer Laufzeit (JoSy, organisatorisch).
* Später: Module mit Authenticode signieren.

## Sicherheit

* `C:\ProgramData\RelaxedIT`: SYSTEM + Administratoren Vollzugriff, Users nur lesen. Dort liegen Skripte und DLLs,
  die SYSTEM ausführt. Mit dem Default-ACL von ProgramData könnte ein normaler User dort Dateien anlegen.
* Installer braucht Admin (startet sich per UAC selbst neu). Kein CurrentUser-Fallback mehr, weil der SYSTEM-Task
  CurrentUser-Module nicht sieht.

## Patching (PR 2)

* Erst `choco upgrade all`, dann `winget upgrade --all`. Von choco verwaltete Apps überspringt der Agent bei winget (App-Map in `3rdParty.json`, Prefix-Match auf die winget-Id). Statt `winget pin` wird nichts am winget-Zustand verändert, das ist einfacher und hinterlässt keinen Zustand.
  Einzige Ausnahme: für das Systemkonto setzt der Agent `archiveExtractionMethod` = `tar` in der settings.json von winget, damit ZIP-Pakete auch im SYSTEM-Task entpackt werden.
  Ping-Pong (dieselbe App zwei Läufe hintereinander) gibt eine Warnung.
* App offen: Vorab-Check über eine Prozess-Map der gängigsten Apps (`3rdParty.json`), sonst zählt ein Fehlschlag als "busy".
* Eskalation pro App: 1. und 2. Mal still überspringen, ab dem 3. Mal Popup (Ja / Nein), ab Tag 3 zusätzlich Sprachausgabe. "Ja" heißt: User schließt die Apps, der SYSTEM-Task patcht sie innerhalb der nächsten Stunde. "Nein" erinnert nach 4 h wieder.
  Sprachausgabe nur 8 bis 20 Uhr, nur wenn der User aktiv ist, max. 1x pro Tag, deutsch, System.Speech.
* Nie eine App killen, nie automatisch neu starten. Ein ausstehender Neustart: 3 Tage still, dann Popup, ab Tag 5 auch Sprachausgabe.
* UI: ein User-Task ("RelaxedIT Notify", Windows PowerShell 5.1, startet bei Anmeldung und bleibt resident, prüft alle 30 min) liest `state.json` (schreibt nur SYSTEM). Der User darf nur nach `request\` schreiben.
  SYSTEM nimmt daraus nur Paket-IDs an, die sowieso in seiner Warteliste stehen.
* Lokal: Status und Software-Inventar als JSON und CSV, Update-Verlauf als CSV, 90 Tage. Der Azure-Ping bleibt wie er ist.
* Desktop-Aufräumen: nur .lnk löschen, die während des Laufs neu dazugekommen sind.

## Qualität (PR 3)

* GitHub Actions: PSScriptAnalyzer und Pester bei jedem Push. Publish nur per Git-Tag, der Gallery-Key liegt als GitHub Secret.
* Windows Sandbox (`tests/sandbox/*.wsb`): frisches Windows, One-Click-Installer, Smoke-Test. Vor jedem Release händisch.

## Lieferung

| PR | Inhalt |
|----|--------|
| 1 | Bootstrap, robustes Selbst-Update, Task-Self-Heal, Installer, Logging-Fixes, Pester-Basis, diese Spec |
| 2 | Patching-Engine choco + winget, Eskalation, Popup/Sprachausgabe, Status/Inventar/Verlauf |
| 3 | CI, Publish per Tag, Windows-Sandbox-Test |
