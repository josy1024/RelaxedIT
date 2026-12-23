# Fehlercodes der Task-Steps

Jeder Step vom Update-Task hat einen festen Hunderter, die Ursache kommt dazu: 100 (Self-Update) + 10 (Gallery nicht erreichbar) = 110.
`x99` heißt immer: unerwarteter Fehler, Details im Log.

| Step | Counter | Code | Ursache |
|---|---|---|---|
| self update | `errSelfUpdate` | 110 | PowerShell Gallery nicht erreichbar |
| | | 120 | Modul-Installation fehlgeschlagen |
| | | 130 | neue Version lässt sich nicht laden, Rollback |
| | | 140 | keine Adminrechte |
| | | 199 | unerwarteter Fehler |
| self heal | `errSelfHeal` | 210 | Ordnerrechte nicht gesetzt |
| | | 220 | bootstrap.ps1 nicht installiert |
| | | 230 | Update-Task nicht registriert |
| | | 240 | Watchdog nicht installiert oder registriert |
| | | 250 | RelaxedIT.3rdParty nicht ladbar |
| | | 260 | Notify-Task oder request-Ordner kaputt |
| | | 299 | unerwarteter Fehler |
| resources | `errResources` | 310 | choco fehlt |
| | | 320 | pwsh 7 fehlt |
| | | 330 | PowerShell-Modul fehlt (PSWindowsUpdate, Az.*) |
| | | 399 | unerwarteter Fehler |
| module cleanup | `errModuleCleanup` | 499 | unerwarteter Fehler |
| log cleanup | `errLogCleanup` | 599 | unerwarteter Fehler |
| user requests | `errUserRequests` | 610 | Timeout, Prozess gekillt |
| | | 620 | Patchen auf Wunsch fehlgeschlagen |
| | | 699 | unerwarteter Fehler |
| 3rd party patching | `errPatching` | 710 | Timeout, Prozess gekillt |
| | | 720 | Patch-Lauf fehlgeschlagen |
| | | 799 | unerwarteter Fehler |
| driver updates | `errDriverUpdates` | 810 | Timeout, Prozess gekillt |
| | | 820 | Suche oder Installation fehlgeschlagen |
| | | 899 | unerwarteter Fehler |
| report azlog | `errReportAzlog` | 910 | Storage-Account fehlt in azlog.json |
| | | 930 | Senden fehlgeschlagen (Netz, SAS abgelaufen, Tabelle fehlt) |
| | | 999 | unerwarteter Fehler |

Einzelne Apps, die sich nicht patchen lassen, sind kein Step-Fehler. Die stehen wie bisher in den Patch-Zahlen.

## Wo man sie sieht

* `C:\ProgramData\RelaxedIT\run.json`: Feld `code` beim Step, dazu der Fehlertext (nur lokal)
* Task-Log: `[ERR] step "self update" (code 110): ...`
* `C:\ProgramData\RelaxedIT\steperrors.json`: was gerade kaputt ist und seit wann
* Telemetrie-Dashboard: Geräte je Step und Code

## Was gesendet wird

Am Ende von jedem Lauf, auch in den stündlichen ohne Patchen und nach dem Treiber-Update. App `relaxedit-update`, nur Zahlen:

```json
{ "event": "run", "action": "DoneWithErrors", "counters": { "errSelfUpdate": 110, "errResources": 330 } }
```

* ein Event mit dem ganzen Status, nicht eines pro Fehler
* derselbe Fehler (Step + Code) höchstens einmal in 24 Stunden, ein neuer sofort
* wieder gut: einmal `Done` ohne Counter, auch höchstens einmal in 24 Stunden
* alles ok: es wird nix gesendet

## Neuer Step oder neue Ursache

* Step: Eintrag in `Get-RelaxedITTaskStep` mit eigenem `Key` und dem nächsten freien Hunderter
* Ursache: `throw (New-RelaxedITStepError -Cause 40 -Message "...")`
* Zeile hier dazu und Text im Dashboard (Worker, `STEP_ERRORS`)
* Codes nie umnummerieren oder neu vergeben, alte Clients senden noch die alten
