#ifndef MyAppVersion
  #define MyAppVersion "1.11.14"
#endif

[Setup]
AppId={{9C2E7B1F-5D4A-4A3B-8F7E-2A8D1C4F6E91}
AppName=WhiteSee
AppVersion={#MyAppVersion}
AppVerName=WhiteSee {#MyAppVersion}
AppPublisher=WhiteSee
AppPublisherURL=https://github.com/Baicaioo1/WhiteSee
DefaultDirName={autopf}\WhiteSee
DefaultGroupName=WhiteSee
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
SetupIconFile=..\assets\whitesee.ico
UninstallDisplayIcon={app}\WhiteSee.exe
UninstallDisplayName=WhiteSee {#MyAppVersion}
OutputDir=..\release
OutputBaseFilename=WhiteSee-{#MyAppVersion}-Windows-x64-Setup
Compression=lzma2/normal
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create Desktop shortcut / 创建桌面快捷方式"; GroupDescription: "Additional tasks / 附加选项:"
Name: "registeropenwith"; Description: "Register Open With & Explorer Context Menu / 加入右键菜单与打开方式"; GroupDescription: "Additional tasks / 附加选项:"

[Files]
Source: "..\dist\WhiteSee\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\WhiteSee"; Filename: "{app}\WhiteSee.exe"
Name: "{group}\WhiteSee 关联默认看图软件"; Filename: "{app}\WhiteSee.exe"; Parameters: "--associate"
Name: "{autodesktop}\WhiteSee"; Filename: "{app}\WhiteSee.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\WhiteSee.exe"; Parameters: "--register-silent"; Flags: runhidden nowait; Tasks: registeropenwith
Filename: "{app}\WhiteSee.exe"; Description: "Launch WhiteSee / 立即启动 WhiteSee"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{app}\WhiteSee.exe"; Parameters: "--unregister-silent"; Flags: runhidden; RunOnceId: "WhiteSeeUnregister"
