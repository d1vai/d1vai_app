; D1V for Windows: the per-user installer (Inno Setup 6.3+ or 7).
;
; Built by scripts\release.ps1, which passes the defines below (ISCC /D…); do not edit versions here.
;   AppVersion     1.2.3 or 1.2.3-beta.1   shown to the user, compared for upgrades/downgrades
;   FileVersion    1.2.3.45                setup.exe's version resource
;   Arch           x64 | arm64
;   SourceDir      the published app folder (D1V.exe, d1vd.exe, Windows App SDK, notices)
;   OutputDir      where D1V-Setup-<arch>.exe goes
;   OutputSuffix   "-unsigned" for unsigned builds
;   Signed         1 when release.ps1 signs (then ISCC gets /Sd1vsign=… and signs setup and uninstaller)
;
; What it does (docs/RELEASE.md has the reasoning):
; - installs for the current user only, without administrator rights, into
;   %LOCALAPPDATA%\Programs\D1V Desktop (not "...\d1v", where the d1v CLI may live);
; - Start menu shortcut with D1V's AppUserModelID, optional desktop shortcut;
; - registers d1v:// and d1vai:// ("D1V.exe" --uri "%1") at install, optionally "Open in D1V" in Explorer; both go at uninstall,
;   with the toast registration (AppUserModelId keys and activator CLSID) the app made;
; - wizard in English or Simplified Chinese (the Windows display language decides);
; - before replacing files: asks a running D1V to quit (event Local\D1V.App.Quit, waits for the
;   mutex Local\D1V.App.Running), then stops the local daemon with "d1vd --stop"; Restart Manager
;   is the fallback for anything still holding a file;
; - upgrades in place (old program files are removed first), refuses a downgrade, never touches
;   user data (%LOCALAPPDATA%\D1V, %LOCALAPPDATA%\ai.d1v, %USERPROFILE%\.d1v);
; - /D1VUPDATE=1 (the in-app updater) starts D1V again when it is done.

#ifndef AppVersion
  #error AppVersion is not defined (build with scripts\release.ps1)
#endif
#ifndef FileVersion
  #define FileVersion "0.0.0.0"
#endif
#ifndef Arch
  #define Arch "x64"
#endif
#ifndef SourceDir
  #error SourceDir is not defined
#endif
#ifndef OutputDir
  #define OutputDir "..\artifacts\installer"
#endif
; "-unsigned" for builds without a signature, so they cannot be mistaken for a release.
#ifndef OutputSuffix
  #define OutputSuffix ""
#endif

#define AppName "D1V"
#define AppExe "D1V.exe"
#define AppUserModelId "ai.d1v.D1V.Windows"
; Never change: it identifies the installation for upgrades and the uninstall entry.
#define AppGuid "{5DFC10AD-DB79-40FA-91C0-B43A441AEA1D}"
#define HasDaemon FileExists(AddBackslash(SourceDir) + "d1vd.exe")

[Setup]
AppId={{#AppGuid}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher=d1vai
AppPublisherURL=https://d1v.ai/
AppSupportURL=https://github.com/d1vai/d1vai_app/issues
AppUpdatesURL=https://d1v.ai/download
AppCopyright=Copyright (c) 2026 d1vai
VersionInfoVersion={#FileVersion}
VersionInfoProductVersion={#FileVersion}
VersionInfoProductTextVersion={#AppVersion}
VersionInfoDescription={#AppName} Setup
VersionInfoCompany=d1vai
PrivilegesRequired=lowest
DefaultDirName={autopf}\D1V Desktop
DisableDirPage=yes
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
DisableReadyPage=yes
DisableWelcomePage=yes
MinVersion=10.0.19041
#if Arch == "arm64"
ArchitecturesAllowed=arm64
ArchitecturesInstallIn64BitMode=arm64
#else
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
#endif
OutputDir={#OutputDir}
OutputBaseFilename=D1V-Setup-{#Arch}{#OutputSuffix}
SetupIconFile=..\src\D1V.App\Assets\D1V.ico
UninstallDisplayIcon={app}\{#AppExe}
UninstallDisplayName={#AppName}
WizardStyle=modern
Compression=lzma2/ultra64
SolidCompression=yes
LZMAUseSeparateProcess=yes
CloseApplications=force
RestartApplications=no
SetupMutex=D1VSetup-5DFC10AD
ChangesAssociations=yes
UsedUserAreasWarning=no
ShowLanguageDialog=auto
TimeStampsInUTC=yes
#ifdef Signed
SignTool=d1vsign
SignedUninstaller=yes
#endif

[Languages]
; Simplified Chinese: Inno Setup 7 ships it (Languages\ChineseSimplified.isl); Inno Setup 6 does not
; (it is an unofficial translation there), so a copy of the official repository's file is kept in
; Languages\ (from jrsoftware/issrc tag is-6_7_4, Files\Languages\Unofficial\ChineseSimplified.isl,
; unchanged; Inno Setup licence in Languages\InnoSetup-License.txt). The wizard follows the Windows
; display language; the language dialog shows only when it matches neither.
Name: "english"; MessagesFile: "compiler:Default.isl"
#define HasChinese
#ifexist "compiler:Languages\ChineseSimplified.isl"
Name: "chinesesimplified"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"
#else
Name: "chinesesimplified"; MessagesFile: "Languages\ChineseSimplified.isl"
#endif

[CustomMessages]
english.ExplorerVerb=Add "Open in D1V" to the folder menu in File Explorer
english.AppRunning=D1V is running. Setup will close it and stop its local agent: running sessions and background tasks will stop.%n%nContinue?
english.Downgrade=A newer version of D1V (%1) is already installed. Setup will not replace it with %2.%n%nUninstall it first to go back to an older version.
english.Cancelled=Setup was cancelled because D1V is running.
english.LaunchApp=Launch D1V
#ifdef HasChinese
chinesesimplified.ExplorerVerb=在文件资源管理器的文件夹菜单中添加“在 D1V 中打开”
chinesesimplified.AppRunning=D1V 正在运行。安装程序会关闭它并停止本地代理：正在运行的会话和后台任务将停止。%n%n是否继续？
chinesesimplified.Downgrade=已安装更新的 D1V 版本（%1）。安装程序不会用 %2 替换它。%n%n如需回退到旧版本，请先卸载。
chinesesimplified.Cancelled=D1V 正在运行，已取消安装。
chinesesimplified.LaunchApp=启动 D1V
#endif

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked
Name: "explorerverb"; Description: "{cm:ExplorerVerb}"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExe}"; AppUserModelID: "{#AppUserModelId}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; AppUserModelID: "{#AppUserModelId}"; Tasks: desktopicon

[Registry]
; d1v:// links: the same command the app writes at each start (ProtocolRegistration in D1V.Platform);
; --uri makes the app read the rest of the command line as one link and nothing else.
Root: HKCU; Subkey: "Software\Classes\d1v"; ValueType: string; ValueName: ""; ValueData: "URL:D1V"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\d1v"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\d1v\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\{#AppExe}"",0"
Root: HKCU; Subkey: "Software\Classes\d1v\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#AppExe}"" --uri ""%1"""
; d1vai:// is the sign-in callback scheme; registered the same way.
Root: HKCU; Subkey: "Software\Classes\d1vai"; ValueType: string; ValueName: ""; ValueData: "URL:D1V sign-in"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\d1vai"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\d1vai\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\{#AppExe}"",0"
Root: HKCU; Subkey: "Software\Classes\d1vai\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#AppExe}"" --uri ""%1"""

[Run]
; The Explorer verb ("D1V.exe" --open-folder "%V\.") is written by the app itself, so its setting and the menu stay in step.
Filename: "{app}\{#AppExe}"; Parameters: "--integrations explorer-on"; Tasks: explorerverb; Flags: runhidden waituntilterminated
Filename: "{app}\{#AppExe}"; Description: "{cm:LaunchApp}"; Flags: nowait postinstall skipifsilent
Filename: "{app}\{#AppExe}"; Flags: nowait; Check: IsUpdateRun

[Code]
const
  RunningMutex = 'Local\D1V.App.Running';
  QuitEvent = 'Local\D1V.App.Quit';
  EVENT_MODIFY_STATE = $0002;
  UninstallKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{#AppGuid}_is1';

function OpenEventW(dwDesiredAccess: Cardinal; bInheritHandle: Integer; lpName: String): THandle;
  external 'OpenEventW@kernel32.dll stdcall';
function SetEvent(hEvent: THandle): Integer;
  external 'SetEvent@kernel32.dll stdcall';
function CloseHandle(hObject: THandle): Integer;
  external 'CloseHandle@kernel32.dll stdcall';

function HasSwitch(const Name: String): Boolean;
begin
  Result := Pos(Uppercase(Name), Uppercase(GetCmdTail)) > 0;
end;

function IsUpdateRun: Boolean;
begin
  Result := HasSwitch('/D1VUPDATE=1');
end;

{ Numeric part n of "a.b.c[-pre]" (0 when missing). }
function VersionPart(Version: String; Index: Integer): Integer;
var
  I, P: Integer;
  S: String;
begin
  P := Pos('-', Version);
  if P > 0 then Version := Copy(Version, 1, P - 1);
  P := Pos('+', Version);
  if P > 0 then Version := Copy(Version, 1, P - 1);
  for I := 0 to Index do
  begin
    P := Pos('.', Version);
    if P > 0 then
    begin
      S := Copy(Version, 1, P - 1);
      Version := Copy(Version, P + 1, Length(Version));
    end else begin
      S := Version;
      Version := '';
    end;
  end;
  Result := StrToIntDef(S, 0);
end;

{ <0, 0, >0 like SemVer for major.minor.patch; a prerelease sorts before its release. }
function CompareVersions(A, B: String): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to 2 do
  begin
    Result := VersionPart(A, I) - VersionPart(B, I);
    if Result <> 0 then Exit;
  end;
  if (Pos('-', A) > 0) and (Pos('-', B) = 0) then Result := -1
  else if (Pos('-', A) = 0) and (Pos('-', B) > 0) then Result := 1
  else Result := CompareText(A, B);
end;

function InitializeSetup: Boolean;
var
  Installed: String;
begin
  Result := True;
  if RegQueryStringValue(HKCU, UninstallKey, 'DisplayVersion', Installed) then
  begin
    if (CompareVersions(Installed, '{#AppVersion}') > 0) and not HasSwitch('/ALLOWDOWNGRADE') then
    begin
      SuppressibleMsgBox(FmtMessage(CustomMessage('Downgrade'), [Installed, '{#AppVersion}']), mbError, MB_OK, IDOK);
      Result := False;
    end;
  end;
end;

{ Asks a running D1V to quit (as its tray menu's Quit does) and waits up to TimeoutMs for it. }
function QuitRunningApp(TimeoutMs: Integer): Boolean;
var
  Handle: THandle;
  Waited: Integer;
begin
  Result := True;
  if not CheckForMutexes(RunningMutex) then Exit;
  Handle := OpenEventW(EVENT_MODIFY_STATE, 0, QuitEvent);
  if Handle <> 0 then
  begin
    SetEvent(Handle);
    CloseHandle(Handle);
  end;
  Waited := 0;
  while CheckForMutexes(RunningMutex) and (Waited < TimeoutMs) do
  begin
    Sleep(200);
    Waited := Waited + 200;
  end;
  Result := not CheckForMutexes(RunningMutex);
  Log(Format('Running D1V quit: %d (waited %d ms)', [Ord(Result), Waited]));
end;

{ Stops the local daemon on the user's default root; exit code 1 means none was running. }
procedure StopDaemon(const Exe: String);
var
  Code: Integer;
begin
  if not FileExists(Exe) then Exit;
  if Exec(Exe, '--stop', '', SW_HIDE, ewWaitUntilTerminated, Code) then
    Log(Format('d1vd --stop exited with %d', [Code]))
  else
    Log('d1vd --stop could not be started');
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if CheckForMutexes(RunningMutex) and not WizardSilent and not IsUpdateRun then
  begin
    if MsgBox(CustomMessage('AppRunning'), mbConfirmation, MB_YESNO) <> IDYES then
    begin
      Result := CustomMessage('Cancelled');
      Exit;
    end;
  end;
  QuitRunningApp(20000);
#if HasDaemon
  { The new d1vd stops whichever daemon serves the root (the stop event's name is stable). }
  ExtractTemporaryFile('d1vd.exe');
  StopDaemon(ExpandConstant('{tmp}\d1vd.exe'));
#endif
end;

{ Upgrade in place: remove the previous version's program files (not the uninstaller) first, so
  nothing stale from an older Windows App SDK or .NET stays behind. User data is elsewhere. }
procedure RemoveOldProgramFiles;
var
  Dir: String;
  Find: TFindRec;
begin
  Dir := ExpandConstant('{app}');
  { Only a folder that holds a D1V install (a /DIR= pointing elsewhere must never be emptied). }
  if not FileExists(Dir + '\{#AppExe}') then Exit;
  if FindFirst(Dir + '\*', Find) then
  try
    repeat
      if (Find.Name <> '.') and (Find.Name <> '..') and (Pos('unins', Lowercase(Find.Name)) <> 1) then
      begin
        if Find.Attributes and FILE_ATTRIBUTE_DIRECTORY <> 0 then
          DelTree(Dir + '\' + Find.Name, True, True, True)
        else
          DeleteFile(Dir + '\' + Find.Name);
      end;
    until not FindNext(Find);
  finally
    FindClose(Find);
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssInstall then RemoveOldProgramFiles;
end;

{ Deletes a per-user registry value or key only when it points into this installation. }
procedure RemoveIfOurs(const Key, ValueName: String; DeleteKey: Boolean);
var
  Data: String;
begin
  if RegQueryStringValue(HKCU, Key, ValueName, Data) and (Pos(Lowercase(ExpandConstant('{app}')), Lowercase(Data)) > 0) then
  begin
    if DeleteKey then RegDeleteKeyIncludingSubkeys(HKCU, Key)
    else RegDeleteValue(HKCU, Key, ValueName);
  end;
end;

{ The AppUserModelID Windows derives for this exe when none is set: its path with dots for backslashes. }
function PathDerivedAppUserModelId: String;
begin
  Result := ExpandConstant('{app}\{#AppExe}');
  StringChangeEx(Result, '\', '.', True);
end;

{ Removes HKCU\Software\Classes\AppUserModelId\<Aumid> and the toast activator CLSID it names,
  the CLSID only when its LocalServer32 starts this install's exe. D1V's fixed id is kept when its
  icon or activator belong to another copy of D1V; the path-derived id (Derived) is always ours. }
procedure RemoveToastRegistration(const Aumid: String; Derived: Boolean);
var
  Key, Clsid, Command, Icon, App: String;
  ActivatorOurs, Elsewhere: Boolean;
begin
  Key := 'Software\Classes\AppUserModelId\' + Aumid;
  if not RegKeyExists(HKCU, Key) then Exit;
  App := Lowercase(ExpandConstant('{app}'));
  ActivatorOurs := False;
  Elsewhere := False;
  if RegQueryStringValue(HKCU, Key, 'CustomActivator', Clsid) and (Length(Clsid) = 38) and (Copy(Clsid, 1, 1) = '{') then
  begin
    if RegQueryStringValue(HKCU, 'Software\Classes\CLSID\' + Clsid + '\LocalServer32', '', Command) then
    begin
      ActivatorOurs := Pos(Lowercase(ExpandConstant('{app}\{#AppExe}')), Lowercase(Command)) > 0;
      Elsewhere := not ActivatorOurs;
    end;
  end else
    Clsid := '';
  if RegQueryStringValue(HKCU, Key, 'IconUri', Icon) and (Pos(App + '\', Lowercase(Icon)) = 0) then
    Elsewhere := True;
  if Elsewhere and not Derived then Exit;
  if ActivatorOurs then RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\CLSID\' + Clsid);
  RegDeleteKeyIncludingSubkeys(HKCU, Key);
  Log('Removed toast registration ' + Aumid);
end;

{ True when File can be deleted: it opens for writing. A mapped executable image refuses that
  (renaming would not tell: a loaded DLL can still be renamed). }
function FileUnlocked(const FileName: String): Boolean;
var
  Stream: TFileStream;
begin
  Result := True;
  if not FileExists(FileName) then Exit;
  try
    Stream := TFileStream.Create(FileName, fmOpenReadWrite or fmShareDenyNone);
    Stream.Free;
  except
    Result := False;
  end;
end;

{ Right after the processes this uninstall started or stopped exit (D1V.exe --integrations
  remove, the app, d1vd), their files can still be mapped by someone else for a while: antivirus
  scanning, and on Arm64 Windows the x64 emulator's cache service (XtaCache), which reads x64
  binaries after they ran. Deleting then leaves files behind, so wait until the main ones are free. }
procedure WaitForProgramFiles(TimeoutMs: Integer);
var
  Dir: String;
  Waited: Integer;
begin
  Dir := ExpandConstant('{app}');
  Waited := 0;
  while (Waited < TimeoutMs) and not (FileUnlocked(Dir + '\{#AppExe}') and FileUnlocked(Dir + '\d1vd.exe')
      and FileUnlocked(Dir + '\WinRT.Runtime.dll') and FileUnlocked(Dir + '\Microsoft.Windows.AppNotifications.Projection.dll')
      and FileUnlocked(Dir + '\Microsoft.WindowsAppRuntime.dll') and FileUnlocked(Dir + '\coreclr.dll')
      and FileUnlocked(Dir + '\D1V.dll') and FileUnlocked(Dir + '\D1V.Core.dll') and FileUnlocked(Dir + '\D1V.Platform.dll')) do
  begin
    Sleep(250);
    Waited := Waited + 250;
  end;
  Log(Format('Program files free after %d ms', [Waited]));
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  ResultCode: Integer;
begin
  if CurUninstallStep = usUninstall then
  begin
    QuitRunningApp(20000);
    StopDaemon(ExpandConstant('{app}\d1vd.exe'));
    { Removes the protocol handlers, the Explorer verb, the start-at-sign-in value and the
      notification registration (AppNotificationManager.UnregisterAll under D1V's AppUserModelID,
      then the AppUserModelId keys and the toast activator CLSID), where they belong to this install. }
    Exec(ExpandConstant('{app}\{#AppExe}'), '--integrations remove', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
    Log(Format('D1V.exe --integrations remove: exit %d', [ResultCode]));
    WaitForProgramFiles(30000);
  end;
  if CurUninstallStep = usPostUninstall then
  begin
    { Fallback for what "D1V.exe --integrations remove" handles, should it not have run. }
    RemoveIfOurs('Software\Classes\Directory\shell\D1V.Open\command', '', False);
    if not RegValueExists(HKCU, 'Software\Classes\Directory\shell\D1V.Open\command', '') then
    begin
      RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\Directory\shell\D1V.Open');
      RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\Directory\Background\shell\D1V.Open');
      RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\Drive\shell\D1V.Open');
    end;
    RemoveIfOurs('Software\Microsoft\Windows\CurrentVersion\Run', 'D1V', False);
    { Toast registration (InstallerIntegration.RemoveNotificationRegistrations does the same):
      D1V's own AppUserModelID, and the one Windows derives from this exe's path. }
    RemoveToastRegistration('{#AppUserModelId}', False);
    RemoveToastRegistration(PathDerivedAppUserModelId, True);
  end;
end;
