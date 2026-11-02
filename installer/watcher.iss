; Watcher's Windows installer (Inno Setup 6). Installs for the current user only, so no admin
; rights and no UAC prompt: files go to %LOCALAPPDATA%\Programs\Watcher, with a Start menu entry.
; tool\package-windows.ps1 builds it; by hand:
;   ISCC.exe /DSourceDir=<folder with watcher.exe> /DAppVersion=1.0.0 /DOutputDir=dist\windows installer\watcher.iss
; With /DSign plus /Swatchersign="<signtool command> $f", the setup and uninstaller are signed.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\build\windows\x64\runner\Release"
#endif
#ifndef OutputDir
  #define OutputDir "..\dist\windows"
#endif

[Setup]
; Never change AppId: Windows uses it to recognise later versions as updates of this one.
AppId={{6E0F3B4A-7C51-4E1B-9A57-2D8C4F1E9B30}
AppName=Watcher
AppVersion={#AppVersion}
AppVerName=Watcher {#AppVersion}
AppPublisher=ARzero4
AppPublisherURL=https://github.com/ARzero4/watcher-releases
AppUpdatesURL=https://github.com/ARzero4/watcher-releases/releases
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

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Watcher"; Filename: "{app}\watcher.exe"
Name: "{autodesktop}\Watcher"; Filename: "{app}\watcher.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\watcher.exe"; Description: "{cm:LaunchProgram,Watcher}"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{sys}\taskkill.exe"; Parameters: "/F /IM watcher-torrent.exe"; Flags: runhidden; RunOnceId: "StopTorrentHelper"
; Downloaded films and Watcher's own data go with the app, as they do on a phone.
Filename: "{app}\watcher.exe"; Parameters: "--uninstall"; Flags: runhidden waituntilterminated; RunOnceId: "RemoveFilmsAndData"
