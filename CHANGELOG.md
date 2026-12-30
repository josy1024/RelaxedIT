# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
missing version numbers are for refactoring, tests and code optimisations.

[README.md](README.md)

## [Unreleased]

### Fixed: winget zip packages failed in every SYSTEM run (2026-12-30)

`Failed to extract the contents of the archive`, exit -1978335140, for every package winget downloads as a zip.
winget extracts with the Windows Shell API by default, most likely that does not work as SYSTEM.

- before the winget upgrades the setting `installBehavior.archiveExtractionMethod` = `tar` is set, only for the system
  account, never for a user. Other values stay, a settings file with comments or broken JSON is left alone (`[WRN]`).
  Not yet proven on a client that tar solves it as SYSTEM.
- winget upgrade failed or hung: the error lines of winget's own log (with the extract error code) and the path of that
  log are in the RelaxedIT log, like for choco. winget deletes its old logs itself (7 days, 128 MB).

## [0.1.15] - 2026-12-30

### Added: error codes per step, reported by telemetry (2026-12-23)

Until now only the patch run sent something. Errors in the hourly runs and in the driver update were invisible, and
several steps said "ok" although something had failed.

- every task step has a fixed code + cause (110 = self update, gallery not reachable), list: `docs/step-error-codes.md`.
  In the task log, in `run.json` (`code`) and as numbers in the telemetry, never the error text.
- one event per run with the complete state, app `relaxedit-update`, also from the hourly runs and after the driver
  update. Same error at most once in 24 h, one "all fine again", nothing at all when everything is ok.
  State: `C:\ProgramData\RelaxedIT\steperrors.json`.
- honest steps: self update, self heal, resources, user requests, patching and driver updates are an error when they
  did not work. The task then ends with exit code 1, also in the hourly runs.
- resources: looks every run what is missing (choco, pwsh, modules), tries to install it once a day instead of every 72 h.
- driver updates: a failed Windows Update search or a failed driver is an error, not "nothing available".

### Fixed: Azure log did not send anything, the run still said "ok" (2026-12-23)

Seen on NB501: `Azure.Data.Tables.dll could not be loaded` in every run since at least 2026-12-07. Three faults in a row:
the check before loading made .NET remember "DLL not there"; the current Azure DLL wants .NET 10 libraries, pwsh 7.4 and
7.5 do not have them; the row could not be built from a hashtable.

- the row now goes out as one plain HTTPS request (Table REST API, insert or merge). No DLL, no nuget, nothing to install.
  Same table, same columns, same `azlog.json`.
- `Send-RelaxedITAzLogPing` throws when the row did not get there: the step `report azlog` is an error and the task ends
  with exit code 1 instead of "ok". No token configured is still only a `[WRN]`.
- the SAS token never lands in the log or in `run.json`, also not in error texts.
- a first run without `azlog.json` no longer needs RelaxedIT.Tools.
- `Install-RelaxedITAzLogPackage` does nothing any more (older RelaxedIT.Update versions still call it),
  `Import-RelaxedITAzLogAssembly` is gone. `C:\ProgramData\RelaxedIT\packages` is no longer used and can be deleted.
- the table is no longer created automatically, not even with an account key (a table SAS never could).

### Fixed: winget fallback for pwsh 7 also works in the SYSTEM task (2026-12-23)

- `bootstrap.ps1` (v6) and `Install-RelaxedITPwsh` looked for winget only on the PATH. SYSTEM does not have it there,
  so the winget step was silently skipped. Now they also look into the newest DesktopAppInstaller folder.
- winget exit code and last lines are in the log, also when winget is missing or cannot start

## [0.1.14] - 2026-12-22

### Added: RelaxedIT.ConsoleMenu, cursor menu for the console (2026-12-22)

New module `RelaxedIT.ConsoleMenu`: arrow keys or j/k, Enter, Esc, hotkeys, semantic colors. Fallback to text input
when input is redirected, `NO_COLOR` is set or ReadKey does not work, the menu says why. Works in PowerShell 5.1 and 7.

- at the bottom of the window the menu is redrawn in place, long lines are cut to the window width
- item hotkeys win over j/k, unknown keys do nothing, unknown text input asks again
- no input at all (task, empty pipeline, `-NonInteractive`): error instead of an endless loop in the caller
- Esc returns `z`; other value with `-escapeKey` when an item uses the hotkey z for something else
- removed the adapter for `Set-ColorText`, RelaxedIT never had this function
- part of the self update and the smoke test, so it comes to every client

### Added: watchdog task, the second leg of the self update (2026-12-21)

Lesson learned from the old Dell: whoever updates the updater must not depend on what it updates. bootstrap v4 needed
pwsh 7 to ever get to v5, pwsh was gone, so the client was cut off for good.

- `watchdog.ps1` (WatchdogVersion 1): Windows PowerShell 5.1 only, loads no RelaxedIT module, needs no pwsh.
  Task `\RelaxedIT\RelaxedIT Watchdog` (SYSTEM, daily 12:40 + at startup with 2 h delay).
- checks: main task there and enabled, bootstrap.ps1 there/parses/not older than the module's, run.json younger than
  72 h (= the module task really ran in pwsh). Healthy -> does nothing, sends nothing.
- stuck -> at most every 20 h: RelaxedIT + RelaxedIT.Update from the PowerShell Gallery (only when the ring allows a
  newer one), bootstrap.ps1 from the newest installed RelaxedIT.Update, enable/start the main task, task missing ->
  run bootstrap.ps1 once (its self heal registers the task again).
- no new download source: the watchdog only uses the PowerShell Gallery (same trust as the normal self update) and
  files of installed modules. A raw script URL with SYSTEM rights would be a new supply chain door.
- telemetry (opt-out like the module): app `relaxedit-watchdog`, action `Error` with the reasons as counters
  (`noTask`, `taskDisabled`, `noBootstrap`, `badBootstrap`, `oldBootstrap`, `noRun`, `staleRun`, `noPwsh`,
  `modulesUpdated`, `bootstrapReplaced`, `hoursSinceRun`, `bootstrapVersion`, `watchdogVersion`), one `Done` with
  `recovered` when a stuck client works again. If `ALLOWED_APPS` is set in the worker, add `relaxedit-watchdog`.
- installed by the self heal (`Repair-RelaxedITInstallation`, every task run) and by the installer, smoke test shows
  `watchdog.ps1` + `watchdog task` (WRN only). Missing watchdog.ps1 is restored from the module by the task itself.
- limit: a client whose RelaxedIT.Update code never runs (bootstrap v4 without pwsh) does not get the watchdog this way.
  Those need install.ps1 once. bootstrap v5 clients always run module code (pwsh or 5.1 fallback), so they get it.
- log `logs\watchdog_yyyy-MM.log`, state `watchdog.json`, manual test: `powershell -File watchdog.ps1 -CheckOnly`

### Fixed: self update got stuck without pwsh 7, old modules stayed (2026-12-21)

Seen on an old Dell (Windows PowerShell 5.1, install.ps1 with 0.1.10): `choco install pwsh` failed silently, so the
installer skipped the module update. Only RelaxedIT + RelaxedIT.Update were on 0.1.10, 3rdParty/AzLog/Tools/EnergySaver
stayed on 0.0.83, Search was missing, "3rd party: request folder + notify task" broke (`Repair-RelaxedIT3rdParty` does
not exist in 0.0.83) and the smoke test showed every module red.

- self first: the self update updates RelaxedIT + RelaxedIT.Update first. Was a newer RelaxedIT.Update installed, that
  new version updates all other modules in a fresh process (its module list, its fixes). Handover fails -> the running
  version does it (fail-safe). `RELAXEDIT_UPDATE_HANDOVER=1` stops a second handover.
- no pwsh 7: the installer updates all modules in Windows PowerShell 5.1 instead of skipping them. Import tests run in
  5.1 where the module allows it; modules that need pwsh (AzLog, EnergySaver) are "not testable" (WRN), never marked bad.
- bootstrap v5: pwsh missing and not installable -> `Invoke-RelaxedITFallback` in Windows PowerShell 5.1 (self update,
  self heal, pwsh via MSI at most once a day). Before, the task stopped with exit 3 every hour and the client was cut off
  from new releases.
- `Install-RelaxedITPwsh`: choco -> winget -> MSI from the PowerShell GitHub release, every try logs its exit code
  (choco: last lines + path of chocolatey.log). choco still lists pwsh but pwsh.exe is gone -> `--force` (plain
  `install` only said "already installed" and ended after 2 s, also in the bootstrap)
- installer: a too old RelaxedIT.3rdParty gives a clear error instead of "Repair-RelaxedIT3rdParty not recognized";
  `Import-RelaxedITModuleNewest` re-imports when an older version is already loaded
- azlog.json: explicit read entries for Users / Authenticated Users / Everyone are removed (`/inheritance:r` only
  dropped inherited ones, so the smoke test stayed red)
- log: numbers were invisible in the blue Windows PowerShell 5.1 console (ANSI 35 = its background colour), now 95

### Fixed: one hanging installer blocked the whole 3rd party patching (2026-12-21)

Seen on a real client: the winget upgrade of darktable never came back. The task killed the whole patch run after
120 min, the timestamp stayed old, the next hourly run hung on the same package. Result: an "Error" event every
few hours and nothing after darktable got patched any more. The existing "defer after 5 failures" never kicked in,
because the killed run never wrote state.json.

- every package upgrade (choco and winget) has its own timeout (`-PackageTimeoutMinutes`, default 30): the installer
  process tree is killed, the result is `timeout` (counts as failed), the run goes on with the next package
- a package that hung 2x in a row is skipped for 7 days, or until a newer version shows up (`[DEFER]` in the log)
- state.json (pending list) is written after every package, so even a killed run leaves the fail count behind
- lastRun numbers from an older run are no longer reported for a run that was killed or crashed
- telemetry counters say why: `patchKilled` (whole run hit the task timeout), `patchCrash` (child failed otherwise),
  `patchTimeouts` (packages killed, run went on)
- CI and release workflow set `RELAXEDIT_TELEMETRY=0`: on 2026-12-12 one CI run sent 8 test events (0.0.98, US)

### Changed: Search-RelaxedCsv, second round of agent feedback (for 0.1.9, 2026-12-21)

- hints only once: in an agent shell (`$env:CLAUDECODE`, override `$env:RelaxedIT_Agent=1/0`) with `-AsText`/`-Count`
  as `Hinweis:` line in the text and no warning; otherwise only the warning (before: both, ~200 chars per call).
- missing column: similar names ranked by edit distance, at most 3 (`Kalk_Auflge -> Kalk_Auflage, ...`), not "everything with Kalk_".
- `-Id`: ids without a hit are named (`Ohne Treffer (-Id): MA142248`), line in `-AsText`/`-Count`, warning for objects.
- `-AsText` is compact by default: `400,0` -> `400`, `5,5600` -> `5,56`, `2026-03-31T00:00:00` -> `2026-03-31`.
  Exactly 3 digits after the separator stay (`1.000` can be thousands). `-Compact:$false` = cells as they are. Objects are not changed.

### Changed: Search-RelaxedCsv after feedback from real agent runs (for 0.1.8, 2026-12-17)

Feedback: 6 agents on PrintPlus exports (47 columns, 2.5 MB). What cost them extra calls:

- `'a|b'` gave 0 hits without a word: now a warning (and a "Hinweis" line in the text) that the pattern is literal,
  with the fix (`'a','b'`). New `-Regex` for real regex (case insensitive, works with `-Column`, `-Exact`, `-All`).
- `-Path` takes several files/folders and wildcards (`pp-auftraege-20*-schlank.csv`); folders with `-Filter`/`-Include`
  (default `*.csv`). Missing paths: warning, error only when nothing is left. `$env:RelaxedIT_Csv` may hold several paths (`;`).
- `-Count` always gives one line `N Treffer in M Dateien (...)`, also without `-AsText`; files without hits are left out.
  Changed: was one object per file (also files with 0). Scripts read `.Hits`, `.Files`, `.PerFile` now.
- head line: file name instead of full path, long `-Where` cut at 60 chars, `(keine Treffer)` when empty. `-Quiet` = no head line.
- missing columns (`-Select`, `-Column`, `-IdColumn`, `-SortBy`, `-Where`): one warning per call with similar names,
  not one per column and file.
- new: `-Columns` (only the header, same headers grouped), `-MaxCellChars` (cut long cells with "…"), alias `-Query` for `-Pattern`.
- `-Where` also as string: `'Kalk_Auflage -le 400 -and Kunde -like *GmbH*'`, numbers go through `ConvertTo-RelaxedNumber`,
  empty cells are no hit. Help of `-Where` names `ConvertTo-RelaxedNumber`.

### Docs: Get-Help for every RelaxedIT.Search parameter, README (2026-12-15)

- every parameter of the RelaxedIT.Search functions has a help line (`Get-Help Search-RelaxedCsv -Parameter *`),
  Search-RelaxedText / Find-RelaxedCommand help names `$env:RelaxedIT_NoSave` and `CLAUDECODE`.
- new test: synopsis, example and parameter help for every exported RelaxedIT.Search function.
- README: section RelaxedIT.Search, module description and tags (csv).

### Changed: Search-RelaxedCsv for big exports and LLM agents, RelaxedIT.Search in the self update (2026-12-15)

- streaming instead of `ReadAllLines` + `ConvertFrom-Csv`: raw line prefilter with `IndexOf`, only header and candidates are parsed.
  8 MB / 12,000 rows / 155 columns: `-Id` 5.5 s / +427 MB -> 0.2 s / +22 MB.
- new: `-Select` (output columns, wildcards), `-IdColumn` (several names, first that exists; `$env:RelaxedIT_CsvIdColumn`),
  `-All` (every pattern must match), `-Count` (hits per file), `-Where { }`, `-SortBy` / `-Descending` / `-Top`, `-Line <n>`, `-Encoding`.
- `-AsText` is now TSV with the line number in front (`Zeile<TAB>col...`), line breaks in cells as `\n`.
- quoted cells with line breaks are one record (line = start line). Encoding: BOM, else UTF-8 if valid, else Windows-1252 (PrintPlus).
- `ConvertTo-RelaxedNumber`: `30,5`, `1.234,56`, `1,234.56`, `12 %` -> number, for `-Where` (`[double]"30,5"` is 305 in PowerShell).
- context store: nothing is written with `$env:RelaxedIT_NoSave=1` or in an agent shell (`$env:CLAUDECODE=1`), `RelaxedIT_NoSave=0` saves anyway.
  Applies to all searches (`Add-RelaxedContext`).
- `RelaxedIT.Search` is now in the module list of `RelaxedIT.Update`: installed and updated on every client (also customer PCs)
  and checked by the health check. Before it was only on the PCs where someone installed it by hand.

### Changed: telemetry on by default (opt-out), self update result in telemetry (2026-12-12)

- telemetry is now ON when `relaxedit.json` has no `"telemetry"` value, also on existing clients after the self update.
  An explicit `"telemetry": false` (`Set-RelaxedITClientConfig -Telemetry off`) and `RELAXEDIT_TELEMETRY=0` keep it off.
- `install.ps1 -NoTelemetry`, the installer and every task `[START]` log line show the telemetry state.
- `RelaxedIT.Update.All` notes ok/failed in `selfupdate.json` (`Set-RelaxedITSelfUpdateResult`), the next `run` event
  sends it as counter `selfUpdateOk` / `selfUpdateFailed` and deletes the file (stays when sending fails).
- `Test-RelaxedITTelemetry` shows the worker version (`Worker`, header `x-relaxedit-worker`) and the worker's answer
  text on errors (pwsh 7), e.g. `bad field: app not allowed`.

### Changed: Test-RelaxedITTelemetry -App -Version, README telemetry test and update (2026-12-12)

- `Test-RelaxedITTelemetry -App <name> -Version <x.y.z>`: app name and version of the test event can be set.
  Defaults stay as before (`relaxedit-test`, version of the loaded module). The log line shows app and version.
- README: how to test telemetry, what sends which event (`RelaxedIT.Update.All` sends none), worker `ALLOWED_APPS`,
  manual update with a new shell instead of `Import-Module -Force`.

### Added: Search-RelaxedCsv, examples and tests with traindata (2026-12-11)

- `Search-RelaxedCsv` in `RelaxedIT.Search`: `-Id 42` (exact, column id or first column), `-Column first_name`
  (only that column, `-Exact` for the whole cell) or full text over the row. File or folder, `$env:RelaxedIT_Csv` as default,
  delimiter `,` `;` or tab detected from the header. `-AsText` gives header + matching raw lines, capped at `-MaxRows`/`-MaxChars`,
  and lands in the context like `Search-RelaxedText`.
- `traindata/` (mock people + software CSV), `docs/RelaxedIT.Search-Beispiele.md` with real output,
  `tests/RelaxedIT.Search.Csv.Tests.ps1`.

### Added: opt-in telemetry (2026-12-11)

- new reporter `telemetry` in `RelaxedIT.Update`: after each due patch run (`Done`, `DoneWithErrors`, `Error`) one event
  `run` as app `relaxedit-3rdparty` goes to `https://api.relaxedit-telemetry.workers.dev/v1/event`.
  Fire-and-forget, 3 s timeout, every error only logged (never a step error, never a retry).
- off by default. `Set-RelaxedITClientConfig -Telemetry on|off` (`"telemetry"` in `relaxedit.json`, `"telemetryUrl"` to override),
  `RELAXEDIT_TELEMETRY=0` always wins.
- sends: random install id (`C:\ProgramData\RelaxedIT\installid`, `Get-RelaxedITInstallId`), version, ring, PowerShell version,
  Windows build, patch counters. No computer name, no user. Exact payload: `Get-RelaxedITTelemetryPayload`.
- `Test-RelaxedITTelemetry`: live test, sends one event as app `relaxedit-test` and shows status, answer and time.

### Added: RelaxedIT.Search, local search for a small LLM context (2026-12-07)

- new extra module `RelaxedIT.Search` (PS 5.1 + pwsh 7, Gallery only, not installed on clients, not in the self update).
- `Search-RelaxedText prusa -Path ...\brain.md`: searches the start file and everything it links to
  (`[text](x.md)`, `[[x]]`, up to `-Depth 2`); `-DeepIndex` or a folder as start point searches the whole folder.
  Hits come with `-Context 3` lines before/after; `-AsText` gives one compact block for an LLM, capped at `-MaxChars`.
- start point from `$env:RelaxedIT_Brain` or `-Brain <Name>` -> `$env:RelaxedIT_Brain_<Name>`.
- every search is kept in `$global:RelaxedITContext`, `$env:RelaxedIT_Kontext` (last search as text) and
  `%LOCALAPPDATA%\RelaxedIT\context.jsonl` (last 50, also readable by a new process / harness).
  `Show-RelaxedContext` (alias `RelaxedIT.Explain`) shows it again, `-List`, `-Clear`.
- `Find-RelaxedCommand search`: finds commands by name, synopsis, description and parameter names
  (default `-Module RelaxedIT*`, also installed but not imported modules), ranked by where it matched; `-AsText`, stored in the context.

### Changed: task steps as data + run.json (2026-12-07)

- `RelaxedIT.Update.Task` runs its steps from one list (`Get-RelaxedITTaskStep`: name, phase, required, script).
  A new step is one entry there. Optional steps can be switched off per client in `relaxedit.json`
  (`"disabledSteps": ["driver updates"]`); self update, self heal and patching cannot be switched off.
- every run writes `C:\ProgramData\RelaxedIT\run.json` (steps with status/duration/error, patch counters, action,
  exit code); runs that were due are also kept as `lastpatchrun.json`. Read with `Get-RelaxedITRun [-LastPatch]`.
- reporting reads only run.json: `Send-RelaxedITRunReport` hands the run to every reporter in `relaxedit.json`
  `"reporters"` (default `["azlog"]`). The Azure Table gets the same actions and columns as before.
  A new reporter is one function + one entry in `$script:RelaxedITReporters`.

### Fixed

- old module versions were never removed when they sat in the other PowerShell edition's folder
  (`WindowsPowerShell\Modules` vs `PowerShell\Modules`) or had no PowerShellGet metadata. Cleanup now reads both
  machine wide folders from disk and keeps the newest 2 versions.
- bootstrap.ps1 (v2) also finds RelaxedIT.Update versions that the pwsh self update installed to `PowerShell\Modules`,
  which Windows PowerShell 5.1 does not list.

### Module cleanup on every run (2026-12-07)

- old module versions are cleaned up on every task run (all `RelaxedIT*` modules in both machine wide folders), not
  only with the 72 h self update. Before, the version the running task had loaded stayed until the next self update.
  Empty module folders are removed too.
- old CurrentUser installs (`Documents\PowerShell\Modules`, `Documents\WindowsPowerShell\Modules`) are reported by
  `Test-RelaxedITInstallation`; the user removes them himself with `Remove-RelaxedITCurrentUserModule` (-WhatIf first).
  The SYSTEM task never touches user profiles.

### Robustness review, part 2 (2026-12-07)

- SYSTEM task restores a deleted `bootstrap.ps1` from the newest RelaxedIT.Update module before running it; task
  definition carries a tag (`[task-v2]`), self heal re-registers older definitions. Task limit 4 h.
- bootstrap v4: whole run has a timeout (225 min) and kills the process tree (choco/winget/installers) on timeout;
  falls back to RelaxedIT core N-1/N-2 too; a gallery reinstall respects the ring delay.
- a module version that fails the import test is remembered in `badversions.json` and never installed again
  (no more install + rollback every hour).
- winget ids cut off by winget ("...") are skipped with a warning; `inventory.json` says that per user installs are
  not included (`scope`).
- `RequiredModules = RelaxedIT` for 3rdParty, Update, AzLog, Tools; Tools + EnergySaver declare PowerShell 7.
- small fixes: Get-LogDateString/-FileString use `-date`; Get-RelaxedITConfig reads UTF-8 with -Raw and handles
  missing/broken files; OneclickInstall checks the pwsh child exit codes; smoke test covers EnergySaver;
  Test-RelaxedITCompareLastRun uses a temp folder; Tools: Wait-RelaxedProcesses (Reset-FitProcesses), 
  Out-NetworkTestPretty address, New-AustriaFirewallRules csv path; EnergySaver loop survives errors;
  chocolist uses the real choco path.

### Robustness + transparency review (2026-12-07)

- notify task (popups) works in Windows PowerShell 5.1 again: it imports the newest RelaxedIT + RelaxedIT.3rdParty by
  path from both module folders (5.1 does not see `PowerShell\Modules`). Existing notify tasks are re-registered
  automatically (description tag `[notify-v2]`). The smoke test and the installer read the module folders from disk too.
- failed upgrades no longer count as "busy": they never trigger popups/voice, are listed in `state.json` warnings and
  are only retried once a day after 5 failures in a row (`failCount`, history result `deferred`).
- winget listing errors (offline, broken source) no longer look like "everything up to date": the engine counts as
  failed, the pending list stays, no timestamp, ping "Error". `inventory.json` has `complete = false` then.
- azlog.json (SAS token / key) is readable for SYSTEM + Administrators only. `RelaxedIT.AzLog.AddToken` creates a
  table SAS with add+update only (the account-wide SAS fallback is gone). A storage account key on a client is
  reported (ping log + smoke test).
- exit codes: task 0 = ok, 1 = finished with errors, 2 = patching failed, 4 = crashed (bootstrap v3 passes them to
  the Task Scheduler "Last Run Result"). Ping `DoneWithErrors` + patch counters (patchOk, patchFailed, ...).
- failed choco/winget upgrades log the last 15 output lines, choco uninstall and driver updates log their results.
- hourly "Skip" ping is a plain heartbeat (no Windows Update scan, no package list); long texts are cut to fit Azure.
- RelaxedIT.AzLog no longer installs packages when the module is imported (no network side effect, no recursion
  for normal users).
- one task log per day (`Update.Task_yyyy-MM-dd.log`), the log cleanup keeps `bootstrap_*.log`, log write errors are
  reported, fallback log files are named after the calling script.

* get-help for all modules
* RelaxedIT.GetConfigfromAz ? (Company/Unit/Team)

### Robust update + install (spec: [docs/spec-3rdparty-patching.md](docs/spec-3rdparty-patching.md))

* NEW bootstrap.ps1 (Windows PowerShell 5.1): the task runs it instead of the module; falls back to N-1, reinstalls from the gallery, repairs a missing pwsh
* NEW ring delay: ring 1 (default) installs gallery releases only after 48 h, ring 0 immediately (`Set-RelaxedITClientConfig -Ring 0`, `install.ps1 -Ring 0`)
* self update only when newer, import verified in a separate process, rollback on failure, keeps current + N-1, runs every 72 h
* task: hourly + startup + logon triggers, real intervals via timestamps (patching every 8 h); registered with -Force (no more unregister-then-register); self heal on every run
* task run: lock against parallel runs, every step in its own try, 3rd party patching is waited for, timestamp only on success (retry at next trigger), ping "Error", drivers with 20 min timeout
* C:\ProgramData\RelaxedIT ACL: Users read only (SYSTEM executes scripts/DLLs from there)
* install.ps1: self elevation (UAC), NuGet provider + PowerShellGet up front, AllUsers only, retries, smoke test (`Test-RelaxedITInstallation`), exit code; never `exit` when started via iex
* FIX Write-RelaxedIT: every line after the first one went to c:\temp\ps\default.log
* logs: C:\ProgramData\RelaxedIT\logs when elevated (else %TEMP%\RelaxedIT), 90 day rotation
* FIX console colors in Windows PowerShell 5.1 (`e escape is pwsh 7 only)
* Pester tests in ./tests

### 3rd party patching engine

* patches everything installed: choco (all outdated packages) first, then winget (`winget upgrade`), winget skips apps a choco package manages (app map in 3rdParty.json, winget id prefix match e.g. Mozilla.Firefox.de) + `excludeWinget`
* open apps: busy check via process map, otherwise exit code (winget IN_USE codes) -> counter per app; 1-2 silent, from the 3rd popup, after 3 days popup + voice
* NEW user task "RelaxedIT Notify" (Windows PowerShell 5.1, at logon, resident): popup "Ja" writes request\, SYSTEM patches those apps within the hour; voice only 08-20 h, unlocked, once a day; never kills apps, never reboots
* pending reboot: silent 3 days, then popup, from day 5 voice
* C:\ProgramData\RelaxedIT\3rdParty\: state.json + status.csv, inventory.json + inventory.csv, history.csv (90 days); ping-pong warning (same app updated 3x in 3 days)
* module default 3rdParty.json is always the base, local C:\ProgramData\RelaxedIT\3rdParty.json only overrides (old "programs" format still read)
* FIX empty uninstall list skipped the whole update; desktop cleanup only removes shortcuts created during the run

### CI, release, sandbox

* build.ps1: one build for pipeline and local publish.ps1 (./out copy, version from tag, FunctionsToExport regenerated, publish order, skip existing); publish.ps1 is now the local fallback (-Version, runs tests); Pester checks manifest exports

* GitHub Actions CI: PSScriptAnalyzer (errors fail) + Pester in pwsh 7 AND Windows PowerShell 5.1
* release only via tag `vX.Y.Z`: tests, version into all manifests, publish core first / RelaxedIT.Update last, key from secret PSGALLERY_API_KEY
* Windows Sandbox end to end test: tests/sandbox/Start-RelaxedITSandbox.ps1 (-Source Local|Gallery): fresh Windows, install twice, smoke test, first task run, self heal check

## [0.0.94] - 2026-09-24

* 0.0.98 envvar handling
* 0.0.97 install update handling loop!
* 0.0.95 refactor .net8 AZ Table
* 0.0.94 better sas key handling

## [0.0.91]

* 0.0.91 Feature calling Subscript Testing: Invoke-RelaxedSubScript

## [0.0.87] - 2025-11-20

* 0.0.87 New Feature: Out-NetworkTestPretty

## [0.0.86] - 2025-11-17

* 0.0.86 New Feature: Convert-IpRangeToCidr, New-AustriaFirewallRules

## [0.0.85] - 2025-08-18

* 0.0.85 Feature: Get-HwInfo

## [0.0.84] - 2025-08-18

* 0.0.84 Fix: Productname W11 Recognition
* 0.0.84 Optimize: Date-Outputs in Write-RelaxedIT

## [0.0.83] - 2025-06-17

* 0.0.83 fixes and error handling on azlog
* 0.0.82 version logging to azlog, make faster maxhours skip TTL to 72h

## [0.0.78] - 2025-06-02

* 0.0.7* fixes
* 0.0.69, trycatch azlog
* 0.0.68, Rename RelaxedIT.3rdParty.chocolist
* 0.0.67, Fixes
* 0.0.66 FeatureTest: SoftwareOutdated
* 0.0.65 Fix: install.ps1, OneclickInstall, Feature: choco list depricated, RelaxedIT.3rdParty.chocolist,

## [0.0.64] - 2025-05-21

* 0.0.64 Fixes, Fixes, Fixes
* 0.0.62 New: Write-RelaxedIT params $noNewline $noWriteDate
* 0.0.61 Fixes, Fixes, optimizes in outputs debugs
* 0.0.58 New: skip state in azlog
* 0.0.57 New: Azlog pendingdrivers updates
* 0.0.56 Fix: azlog "action" write table not found error
* 0.0.55 New: Prepare Auto-install Windows Optional Updates

## [0.0.53] - 2025-05-15

* 0.0.53 New: Azlog CPU + RAM
* 0.0.52 New: Azlog Hardware + OS Infos
* 0.0.51 New: example config for [energysaver.json](config/energysaver.json)

## [0.0.50] - 2025-04-19

* 0.0.50 Mew: monitor-timeout-ac  n energysaver.json

## [0.0.47] - 2025-04-04

* v0.0.48 New: Uninstall then Install 3rd party Software
* v0.0.47 New: RelaxedIT.3rdParty.Update manage weekly 3rd Party Software upgrades via <https://chocolatey.org/>

## [0.0.44] - 2025-03-24

* v0.0.44 New: Start/Stop Log to Azure Table: RelaxedIT.AzLog.Run.Ping -action "Start" / "Done"
* v0.0.37 replace: global write-host in submodules: via publish.ps1 Update-InFileContent
* V0.0.36 New: RelaxdeIT.Tools
* v0.0.35 Fix: #1 (requirements check energysaver)

## [0.0.30] - 2025-03-13

* V0.0.30 New: Start-RelaxedLog -action "logfilepraefix"
* V0.0.29 New: AUTOUPDATER Task: **RelaxedIT.Update.Task.Install**
* V0.0.28 New: RelaxedIT.Install.All
* V0.0.27 Output Color Changes
* V0.0.26 Rename Write-Host Function to "Write-RelaxedIT"
* v0.0.25 Editor Colors, Get-ColorText colors

## [0.0.21] - 2025-03-11

* v0.0.21 Fix: Update-RelaxedITModuleAndRemoveOld
* v0.0.20 Fix: Version Numbering, Update
* v0.0.17 Initial Release for RelaxedIT.Update.All

## [0.0.12] - 2025-03-07

* v0.0.12 RelaxedIT.EnergySaver.Run

## [0.0.1] - 2025-03-07

### Added

* v0.0.1 Initial Release for <https://www.powershellgallery.com/>

### Changed

### Fixed
