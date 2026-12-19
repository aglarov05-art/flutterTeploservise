[Setup]
AppName=Pulse
AppVersion=5.1.16
DefaultDirName={autopf}\Pulse
DefaultGroupName=Pulse
OutputDir=installer
OutputBaseFilename=Pulse_Installer
SetupIconFile=windows\runner\resources\app_icon.ico
Compression=lzma2
SolidCompression=yes
PrivilegesRequired=lowest
SetupMutex=PulseUpdate_3AF9328A

[Files]
Source: "build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Pulse"; Filename: "{app}\Pulse.exe"; IconFilename: "{app}\data\flutter_assets\assets\icon\app_icon.png"
Name: "{autodesktop}\Pulse"; Filename: "{app}\Pulse.exe"; Tasks: desktopicon

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop icon"; GroupDescription: "Additional icons:"; Flags: unchecked

[Run]
Filename: "{app}\Pulse.exe"; Description: "Launch Pulse"; Flags: nowait postinstall skipifsilent
Filename: "{app}\Pulse.exe"; Flags: nowait skipifnotsilent; Check: IsPulseUpdate

[Code]
function IsPulseUpdate: Boolean;
begin
  Result := ExpandConstant('{param:PulseUpdate|0}') = '1';
end;
