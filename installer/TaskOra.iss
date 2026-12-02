; ============================================================================
; TaskOra — Windows installer (Inno Setup 6)
; ============================================================================
; Build with installer\build_installer.ps1 (reads the version from pubspec.yaml
; and passes it in). Manual build:
;   ISCC.exe /DAppVersion=1.6.3 /DAppBuild=9 installer\TaskOra.iss
;
; What this installer does — and deliberately does NOT do:
;  • Installs the COMPLETE Flutter Release folder (exe + DLLs + data\) into
;    {autopf}\TaskOra (C:\Program Files\TaskOra). The exe alone cannot run.
;  • NEVER touches user data. TaskOra keeps settings + the Supabase login
;    session in %APPDATA%\com.example\task_ora\ (shared_preferences.json),
;    outside the install folder, so install / upgrade / uninstall leave it as is.
;    (That path comes from CompanyName/ProductName in windows\runner\Runner.rc —
;    do not change those or existing users are logged out.)
;  • Launch-at-login stays owned by the APP (launch_at_startup package: HKCU\…\Run
;    value "task_ora" = its own exe path, rewritten on every launch, so there is
;    never a duplicate). The installer only repoints an EXISTING "task_ora" value
;    to the installed exe, and the uninstaller removes it only if it points into
;    the install folder.
;  • No packing, obfuscation, encryption, Defender changes, exclusions, or
;    SmartScreen workarounds. The app is unsigned; antivirus approval is NOT
;    guaranteed (see installer\README.md).
;  • Windows has no in-app updater (ApkUpdateService is Android-only): updating =
;    running a newer TaskOra-Setup.exe over the installed version.
; ============================================================================

#define MyAppName      "TaskOra"
#define MyAppPublisher "CashBack"
#define MyAppExeName   "task_ora.exe"
#define MyAppMutex     "TaskOra_SingleInstance_Mutex"   ; created in windows\runner\main.cpp
#define RunKey         "Software\Microsoft\Windows\CurrentVersion\Run"
#define ApprovedRunKey "Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"
#define RunValueName   "task_ora"                       ; launch_at_startup appName (ProductName)

; Version: passed by build_installer.ps1 from pubspec.yaml ("1.6.3+9").
#ifndef AppVersion
  #define AppVersion "1.6.3"
#endif
#ifndef AppBuild
  #define AppBuild "9"
#endif
; Release folder produced by `flutter build windows --release`.
#ifndef ReleaseDir
  #define ReleaseDir "..\build\windows\x64\runner\Release"
#endif
#ifndef OutputDir
  #define OutputDir "..\releases"
#endif

[Setup]
; AppId identifies TaskOra for upgrades/uninstall. NEVER change it, or Windows
; will treat a new version as a different program.
AppId={{AB5CBF87-47A9-4A8F-90C0-EDE646CEC4BD}
AppName={#MyAppName}
AppVersion={#AppVersion}
AppVerName={#MyAppName} {#AppVersion}
AppPublisher={#MyAppPublisher}
VersionInfoVersion={#AppVersion}.{#AppBuild}
VersionInfoProductName={#MyAppName}
VersionInfoDescription={#MyAppName} Setup
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
UsePreviousAppDir=yes
OutputDir={#OutputDir}
#ifdef TestMode
OutputBaseFilename=TaskOra-Setup-TEST
#else
OutputBaseFilename=TaskOra-Setup
#endif
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
UninstallDisplayName={#MyAppName}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
; 64-bit Windows 10 / 11 only.
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
; Program Files needs admin. Shortcuts/postinstall launch still run as the
; logged-in user (see [Run] runasoriginaluser).
#ifdef TestMode
; Automated test build only (ISCC /DTestMode): per-user install, no UAC.
PrivilegesRequired=lowest
#else
PrivilegesRequired=admin
#endif
; If files are in use during an upgrade, close TaskOra (it hides to the tray
; instead of quitting, so a normal close request is not enough).
CloseApplications=force
RestartApplications=no
ShowLanguageDialog=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[InstallDelete]
; Replace the app's own bundled code/assets cleanly on upgrade (no stale files
; from older versions). Only inside the install folder — user data lives in
; %APPDATA% and is never touched.
Type: filesandordirs; Name: "{app}\data"

[UninstallDelete]
; Diagnostic log the app may write next to its exe (LocalNotificationService
; .logDiag). App-generated, not user data — remove it so the folder goes away.
Type: files; Name: "{app}\taskora_notif.log"

[Files]
; The whole Release folder: exe, flutter_windows.dll, plugin DLLs, data\.
Source: "{#ReleaseDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{group}\Uninstall {#MyAppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#MyAppName}}"; Flags: nowait postinstall skipifsilent runasoriginaluser

[Code]
const
  RunningMsg =
    'TaskOra is running (it may be hidden in the system tray).'#13#10#13#10 +
    'Please right-click the TaskOra tray icon and choose "Exit", then click Retry.'#13#10 +
    'Your data and login are kept — nothing is deleted.';

{ Ask the user to exit TaskOra first (including a copy running from another
  folder): the app is single-instance, so a still-running old copy would
  otherwise keep running instead of the newly installed one. }
function WaitForTaskOraClosed(): Boolean;
begin
  Result := True;
  while CheckForMutexes('{#MyAppMutex}') do
  begin
    if MsgBox(RunningMsg, mbInformation, MB_RETRYCANCEL) = IDCANCEL then
    begin
      Result := False;
      Exit;
    end;
  end;
end;

function InitializeSetup(): Boolean;
begin
  Result := WaitForTaskOraClosed();
end;

function InitializeUninstall(): Boolean;
begin
  Result := WaitForTaskOraClosed();
end;

{ After install: if a launch-at-login entry already exists (e.g. from a copy run
  out of a build folder), point it at the installed exe. Never create a new or
  second entry — the app creates/refreshes its own on launch. }
procedure CurStepChanged(CurStep: TSetupStep);
var
  Existing: String;
begin
  if CurStep = ssPostInstall then
  begin
    if RegQueryStringValue(HKCU, '{#RunKey}', '{#RunValueName}', Existing) then
      RegWriteStringValue(HKCU, '{#RunKey}', '{#RunValueName}',
        ExpandConstant('{app}\{#MyAppExeName}'));
  end;
end;

{ After uninstall: remove the launch-at-login entry ONLY if it points into this
  install folder (so Windows doesn't try to start a deleted exe). User data in
  %APPDATA%\com.example\task_ora is intentionally left in place. }
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Existing: String;
begin
  if CurUninstallStep = usPostUninstall then
  begin
    if RegQueryStringValue(HKCU, '{#RunKey}', '{#RunValueName}', Existing) then
      if Pos(Lowercase(ExpandConstant('{app}')), Lowercase(Existing)) > 0 then
      begin
        RegDeleteValue(HKCU, '{#RunKey}', '{#RunValueName}');
        RegDeleteValue(HKCU, '{#ApprovedRunKey}', '{#RunValueName}');
      end;
  end;
end;
