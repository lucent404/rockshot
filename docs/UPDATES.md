# Manual installation, diagnostics and problem reporting

This build has no update service. Opening About shows the installed version and build number without fetching release notes. Old update preferences are ignored. To package a new build and replace the app manually, follow [BUILD.md](BUILD.md).

## Diagnostics

- `DiagnosticLogger` (`Rockshot/Services/Diagnostics/DiagnosticLogger.swift`): appends to daily files `~/Library/Logs/Rockshot/rockshot_yyyy-MM-dd.txt` on a serial queue (`ai.qiaomu.rockshot.diagnosticlogger`), writes a session header per launch (`startSession()`), exposes `log(level:category:message:context:)` + `logError` helpers with source location capture.
- Levels (`DiagnosticLogLevel`): `DBG`, `INF`, `WRN`, `ERR`, `CRS`.
- 16 categories (`DiagnosticLogCategory`): SYSTEM, CAPTURE, RECORDING, EDITOR, ACTION, UI, LIFECYCLE, UPDATE, ANNOTATE, OCR, CLIPBOARD, EXPORT, PREFERENCES, CLOUD, HISTORY, FILE_ACCESS.
- Opt-in toggle `diagnostics.enabled`, default on; surfaced in onboarding (diagnostics step) and Settings → Advanced → Diagnostics.
- Retention: `LogCleanupScheduler` deletes files older than `diagnostics.retentionDays` — default 3 days, range 1–30 (clamped). Started/stopped by `AppCoordinator` (see [APP_LIFECYCLE.md](APP_LIFECYCLE.md)).
- Crash detection: `CrashSentinel` — UserDefaults flag `diagnostics.sessionActive`; `checkAndReset()` at launch reports whether the previous session ended abnormally, `markTerminated()` on clean quit. The flag feeds the (currently menu-unwired) crash prompt state in `AppStatusBarController`.
- Toasts: `AppToastManager` — global in-app toast notifications (config sync results, import notices, etc.).

## Problem reporting

```mermaid
flowchart TD
    A["CrashReportService.presentAlert()"] --> B["ProblemReportLogArchive.makeArchive"]
    B --> C["collect rockshot_*.txt<br/>(retained logs)"]
    C --> D["generate README.txt<br/>(date, log count, paths, report URL)"]
    D --> E["ZipArchiveWriter<br/>(dependency-free zip)"]
    E --> F["rockshot-problem-report-&lt;yyyyMMdd-HHmmss&gt;.zip<br/>in tmp/RockshotProblemReports"]
    F --> G["NSAlert + CrashReportAccessoryView<br/>(draggable zip icon)"]
    G -- Submit --> H["open https://qiaomu.ai/bug-report"]
```

- `CrashReportService.presentAlert()` (`Rockshot/Features/CrashReport/CrashReportService.swift`): builds the archive, shows an informational alert with a draggable zip accessory (`CrashReportAccessoryView`), Submit opens `https://qiaomu.ai/bug-report`.
- Archive contents: `README.txt` (generated summary) + `diagnostic-logs/rockshot_*.txt` for every retained log; older archives in the temp folder are cleaned up on each build. `ZipArchiveWriter` is a local dependency-free zip implementation.
- Entry points:
  - Settings → About → **Report a Bug** (support link, opens GitHub issues directly — no bundle).
  - Settings → General → Help → **Report Issue** (opens the bug-report page directly, no bundle).
  - Status bar: `AppStatusBarController.reportProblemAction` calls `CrashReportService.presentAlert()` but is **not wired into `buildMenu()`** — see Unresolved questions.
- Privacy: the zip is never sent automatically; the user attaches it manually on the report page.

## Unresolved questions

- `reportProblemAction` / `didDetectCrash` in `AppStatusBarController` exist but no menu item triggers them — dead code or pending status-bar "Report a Problem" item? (Also flagged in [APP_LIFECYCLE.md](APP_LIFECYCLE.md).)

## Related docs

- [APP_LIFECYCLE.md](APP_LIFECYCLE.md) — scheduler startup, CrashSentinel wiring, entitlements
- [PREFERENCES.md](PREFERENCES.md) — General/Advanced/About tab settings
- [BUILD.md](BUILD.md) — local packaging and manual replacement
- [CONFIGURATION.md](CONFIGURATION.md) — TOML sync of diagnostic preferences
