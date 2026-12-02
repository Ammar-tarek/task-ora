# TaskOra Windows installer

`TaskOra-Setup.exe` installs the TaskOra desktop app (Flutter Windows build) with
Inno Setup 6.

| File | Purpose |
|---|---|
| `installer/TaskOra.iss` | Inno Setup script |
| `installer/build_installer.ps1` | One-command build: version → Flutter build → checks → installer |
| `releases/TaskOra-Setup.exe` | Output: the installer to share |
| `releases/TaskOra-Setup-<version>.exe` | Same file, versioned copy for your records |

## What the installer does

- Installs the **whole** Release folder (`task_ora.exe`, `flutter_windows.dll`,
  plugin DLLs, `data\`) into `C:\Program Files\TaskOra`. The `.exe` alone does not run.
- Start Menu folder **TaskOra** (app + *Uninstall TaskOra*), optional Desktop shortcut,
  *Launch TaskOra* checkbox on the last page. Windows 10/11 64-bit only.
- Uninstall: *Settings → Apps → TaskOra → Uninstall*, or the Start Menu entry.

## User data is never touched

TaskOra stores settings and the **login session** in
`%APPDATA%\com.example\task_ora\` (`shared_preferences.json`). That is outside the
install folder, so installing, upgrading, reinstalling and uninstalling all keep it:
users stay logged in after an upgrade.

That folder name comes from `CompanyName` / `ProductName` in
`windows\runner\Runner.rc`. **Do not change those two values**, or every user's
settings and login are left behind in the old folder.

To fully remove a user's data after uninstalling (optional, manual): delete
`%APPDATA%\com.example\task_ora`.

## Launch at login

The app itself registers launch-at-login (`HKCU\...\Run`, value `task_ora`) and
rewrites it with its own path on every start, so it always points at the installed
exe and never creates a duplicate. The installer only repoints an *existing* entry
to `C:\Program Files\TaskOra\task_ora.exe`; the uninstaller removes the entry only
if it points into the install folder.

## Updating TaskOra on Windows

Windows has **no in-app updater** (the in-app updater is Android-only). To update a
PC, run a newer `TaskOra-Setup.exe`: it detects the installed version (same
`AppId`), installs over it in the same folder, and keeps data and login.

If TaskOra is running (often hidden in the tray), the installer asks the user to
*Exit* it from the tray icon first, because only one copy can run at a time.

## Releasing a new version — step by step

1. Bump the version in `pubspec.yaml`, e.g. `version: 1.6.4+10`.
2. Make sure TaskOra is not running from the build folder.
3. Run:

   ```powershell
   powershell -ExecutionPolicy Bypass -File installer\build_installer.ps1
   ```

   It reads the version from `pubspec.yaml`, runs `flutter build windows --release`,
   checks the Release folder is complete and matches the version, then writes
   `releases\TaskOra-Setup.exe` and `releases\TaskOra-Setup-1.6.4.exe`.
   (`-SkipFlutterBuild` reuses an existing Release build; it refuses if the exe's
   version doesn't match `pubspec.yaml`.)
4. Share `releases\TaskOra-Setup.exe`.

Never change `AppId` in `TaskOra.iss`; it is how Windows recognises upgrades.

## Antivirus / SmartScreen

TaskOra is **not code-signed**, so Windows SmartScreen may show *"Windows protected
your PC"* (users click *More info → Run anyway*) and some antivirus products may
still flag or quarantine it. An installer is a more normal way to ship an app than
a loose `.exe`, but it does **not** guarantee approval.

The installer contains no packing, obfuscation, encryption, Defender changes,
exclusions or SmartScreen workarounds.

What actually helps:
- **Report false positives**: Microsoft —
  https://www.microsoft.com/wdsi/filesubmission ("Incorrectly detected"); other
  vendors have similar forms. Submit both `TaskOra-Setup.exe` and `task_ora.exe`.
- **Code signing** (permanent fix): Azure Trusted Signing (~$10/month) or an OV/EV
  certificate. Sign `task_ora.exe` before packaging and `TaskOra-Setup.exe` after
  (Inno Setup supports `SignTool=` for this).

## Prerequisites (build machine)

- Flutter + Visual Studio (C++ desktop) as for normal Windows builds.
- Inno Setup 6: `winget install --id JRSoftware.InnoSetup -e`
