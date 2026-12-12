; Watcher's Windows installer (Inno Setup 6). Installs for the current user only, so no admin
; rights and no UAC prompt: files go to %LOCALAPPDATA%\Programs\Watcher, with a Start menu entry.
; tool\package-windows.ps1 builds it; by hand:
;   ISCC.exe /DSourceDir=<folder with watcher.exe> /DAppVersion=1.0.0 /DOutputDir=dist\windows installer\watcher.iss
; With /DSign plus /Swatchersign="<signtool command> $f", the setup and uninstaller are signed.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef SourceDir
  #define SourceDir AddBackslash(SourcePath) + "..\build\windows\x64\runner\Release"
#endif
#ifndef OutputDir
  #define OutputDir "..\dist\windows"
#endif

; What tool\package-windows.ps1 adds to the build and checks: without the Visual C++ runtime
; Watcher can't start on a clean PC, and the licence texts must travel with it.
#if !FileExists(SourceDir + "\vcruntime140.dll") || !FileExists(SourceDir + "\msvcp140.dll") || !FileExists(SourceDir + "\vcruntime140_1.dll")
  #error The Visual C++ runtime DLLs are missing from SourceDir; package with tool\package-windows.ps1
#endif
#if !FileExists(SourceDir + "\licences\ffmpeg.txt")
  #error The licences folder is missing from SourceDir; package with tool\package-windows.ps1
#endif

[Setup]
; Never change AppId: Windows uses it to recognise later versions as updates of this one.
AppId={{6E0F3B4A-7C51-4E1B-9A57-2D8C4F1E9B30}
AppName=Watcher
AppVersion={#AppVersion}
AppVerName=Watcher {#AppVersion}
AppPublisher=ARzero4
VersionInfoVersion={#AppVersion}
PrivilegesRequired=lowest
DefaultDirName={autopf}\Watcher
DefaultGroupName=Watcher
DisableProgramGroupPage=yes
DisableDirPage=auto
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputDir={#OutputDir}
OutputBaseFilename=Watcher-windows-setup
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\watcher.exe
UninstallDisplayName=Watcher
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
; Close a running Watcher (and its torrent helper) before replacing its files.
CloseApplications=yes
RestartApplications=no
#ifdef Sign
SignTool=watchersign
SignedUninstaller=yes
#endif

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[InstallDelete]
; Files from an older version that the new one no longer ships.
Type: filesandordirs; Name: "{app}\data\flutter_assets"
Type: filesandordirs; Name: "{app}\licences"
Type: files; Name: "{app}\vulkan-1.dll"
Type: files; Name: "{app}\vk_swiftshader.dll"
Type: files; Name: "{app}\zlib.dll"
; Windows 10 and 11 have their own (System32), which Flutter's ANGLE already uses.
Type: files; Name: "{app}\d3dcompiler_47.dll"
; The gamepads package's plugin, gone with it. (The SDL controller list it read went with the
; flutter_assets and licences folders above.)
Type: files; Name: "{app}\gamepads_windows_plugin.dll"

[Files]
; Everything in the package, the licences folder and the Visual C++ runtime included. The runtime
; stays private to Watcher's folder, so it never touches the system's copy.
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Registry]
; Rooms' links (watcher://join/<CODE>) and invites (watcher://invite/<CODE>) open Watcher. The
; installed Watcher writes the same at each start if another copy took them; other copies take
; them only when none is registered, it's gone, or it's older (windows\runner\main.cpp).
Root: HKCU; Subkey: "Software\Classes\watcher"; ValueType: string; ValueName: ""; ValueData: "URL:Watcher room link"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\watcher"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\watcher\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\watcher.exe"",0"
Root: HKCU; Subkey: "Software\Classes\watcher\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\watcher.exe"" ""%1"""

[Icons]
Name: "{autoprograms}\Watcher"; Filename: "{app}\watcher.exe"
Name: "{autodesktop}\Watcher"; Filename: "{app}\watcher.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\watcher.exe"; Description: "{cm:LaunchProgram,Watcher}"; Flags: nowait postinstall skipifsilent
; Watcher updating itself runs this installer silently: it opens again once the update is in.
Filename: "{app}\watcher.exe"; Flags: nowait; Check: WizardSilent

[Code]
const
  CopiesKey = 'Software\dev.abhiman\watcher\Copies';

// Every Watcher that has run on this PC notes its path under CopiesKey (windows\runner\main.cpp):
// the installed one, a portable one, a development build. They all keep their data in the same
// folder, so it stays while another of them is still there.
function OtherCopy(): Boolean;
var
  Names: TArrayOfString;
  I: Integer;
  Own: String;
begin
  Result := False;
  Own := ExpandConstant('{app}\watcher.exe');
  if RegGetValueNames(HKCU, CopiesKey, Names) then
    for I := 0 to GetArrayLength(Names) - 1 do
      if (CompareText(Names[I], Own) <> 0) and FileExists(Names[I]) then
        Result := True;
end;

// Watcher's own data goes with it (watcher.exe --uninstall --remove-data, run before its files
// are removed), and the films it downloaded only if the viewer says so, kept by default and in a
// silent uninstall. Films in a folder the viewer chose always stay. (Uninstall logs of older
// versions also run a plain "watcher.exe --uninstall", which does nothing now.)
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Params, Ask: String;
  ResultCode: Integer;
begin
  if CurUninstallStep <> usUninstall then
    Exit;
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM watcher-torrent.exe', '', SW_HIDE,
    ewWaitUntilTerminated, ResultCode);
  if OtherCopy() then
  begin
    RegDeleteValue(HKCU, CopiesKey, ExpandConstant('{app}\watcher.exe'));
    Exit;
  end;
  Params := '--uninstall --remove-data';
  Ask := 'Also delete the films Watcher downloaded?' + #13#10 + #13#10 + 'Only films in ' +
    'Watcher''s own folder (Downloads\Watcher) are deleted. Films in a folder you chose always stay.';
  if not UninstallSilent and
      (SuppressibleMsgBox(Ask, mbConfirmation, MB_YESNO or MB_DEFBUTTON2, IDNO) = IDYES) then
    Params := Params + ' --delete-films';
  Exec(ExpandConstant('{app}\watcher.exe'), Params, '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  RegDeleteKeyIncludingSubkeys(HKCU, CopiesKey);
  RegDeleteKeyIfEmpty(HKCU, 'Software\dev.abhiman\watcher');
  RegDeleteKeyIfEmpty(HKCU, 'Software\dev.abhiman');
end;

// Uninstalling while Watcher is open would leave behind the files it holds. It waits until
// Watcher is closed (the mutex windows\runner\main.cpp holds while it runs), or stops if asked
// to. Setup itself doesn't ask: Watcher updating itself starts it just as it closes, and the
// installer closes anything still open (CloseApplications) before it replaces files.
function InitializeUninstall(): Boolean;
begin
  Result := True;
  while CheckForMutexes('Local\dev.abhiman.watcher') do
    if SuppressibleMsgBox('Watcher is open. Close it, then choose OK to uninstall it.',
        mbError, MB_OKCANCEL, IDCANCEL) <> IDOK then
    begin
      Result := False;
      Exit;
    end;
end;
