; Inno Setup 6 script for NexVPN Windows.
; Build the app first with scripts\build_windows.ps1, then compile this file
; (scripts\build_windows.ps1 -Installer does both).
#define MyAppName "NexVPN"
#define MyAppVersion "0.2.2"
#define MyAppPublisher "NexVPN contributors"
#define MyAppExeName "nexvpn.exe"
#define MyCoreExeName "singbox-core.exe"

[Setup]
AppId={{7E2F6B1A-3C4D-4D8E-9F10-2A6B8C5D4E71}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
OutputDir=..\..\dist
OutputBaseFilename=NexVPN-Setup-{#MyAppVersion}
Compression=lzma2
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Request administrator approval once during install/upgrade/uninstall so the
; scoped NexVPNService helper handles WinTUN without per-connect UAC prompts.
PrivilegesRequired=admin
CloseApplications=yes
RestartApplications=no
WizardStyle=modern
SetupIconFile=..\..\app\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Files]
Source: "..\..\app\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Additional shortcuts:"; Flags: unchecked

[Run]
Filename: "{app}\{#MyCoreExeName}"; Parameters: "--install-service"; Flags: runhidden waituntilterminated; StatusMsg: "Installing NexVPN Tunnel Service..."
Filename: "{app}\{#MyAppExeName}"; Description: "Launch {#MyAppName}"; Flags: nowait postinstall skipifsilent runasoriginaluser

[UninstallRun]
Filename: "{app}\{#MyCoreExeName}"; Parameters: "--uninstall-service"; Flags: runhidden waituntilterminated; RunOnceId: "UninstallNexVPNService"

[Code]
procedure CurStepChanged(CurStep: TSetupStep);
var
  ResultCode: Integer;
begin
  if CurStep = ssInstall then
  begin
    // Stop any previous NexVPNService cleanly before replacing binaries on upgrade.
    Exec(ExpandConstant('{sys}\sc.exe'), 'stop NexVPNService', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
    Sleep(800);
  end;
end;
