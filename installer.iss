; Party Sync - Windows installer (Inno Setup 6+)
;
; Build the release app first:
;     flutter build windows --release
;
; Then compile this script:
;     iscc installer.iss
; or open it in the Inno Setup IDE and press F9.
;
; The installer is written to .\installers\PartySync-Setup-1.0.0.exe

#define MyAppName "Party Sync"
#define MyAppVersion "1.0.0"
#define MyAppPublisher "Party Sync"
#define MyAppExeName "party_sync.exe"
#define MyAppId "{{8F4A2C1E-6B3D-4B7A-9E2C-1D5A7B9C3E42}"

[Setup]
AppId={#MyAppId}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
; The firewall rules below need administrator rights.
PrivilegesRequired=admin
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
MinVersion=10.0
OutputDir=installers
OutputBaseFilename=PartySync-Setup-{#MyAppVersion}
SetupIconFile=windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
; Release bundle produced by `flutter build windows --release`.
Source: "build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{group}\{cm:UninstallProgram,{#MyAppName}}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
; Remove a previous copy of each rule (ignoring "rule not found") and then add
; it again, so upgrading the app never creates duplicate firewall entries.
Filename: "{cmd}"; Parameters: "/c netsh advfirewall firewall delete rule name=""Party Sync TCP 8080"" >nul 2>&1 & netsh advfirewall firewall add rule name=""Party Sync TCP 8080"" dir=in action=allow protocol=TCP localport=8080 profile=private,domain"; Flags: runhidden; StatusMsg: "Allowing Party Sync through Windows Firewall (TCP 8080)..."
Filename: "{cmd}"; Parameters: "/c netsh advfirewall firewall delete rule name=""Party Sync UDP 45454"" >nul 2>&1 & netsh advfirewall firewall add rule name=""Party Sync UDP 45454"" dir=in action=allow protocol=UDP localport=45454 profile=private,domain"; Flags: runhidden; StatusMsg: "Allowing Party Sync through Windows Firewall (UDP 45454)..."
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{cmd}"; Parameters: "/c netsh advfirewall firewall delete rule name=""Party Sync TCP 8080"" >nul 2>&1 & exit /b 0"; Flags: runhidden
Filename: "{cmd}"; Parameters: "/c netsh advfirewall firewall delete rule name=""Party Sync UDP 45454"" >nul 2>&1 & exit /b 0"; Flags: runhidden
