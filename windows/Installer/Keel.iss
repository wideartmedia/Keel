; Autor: Sebastian Jętczak. Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.
; Instalacja tylko dla bieżącego użytkownika: bez UAC, bez zmian w PATH i w rejestrze komputera.
; Wywoływane przez windows/build.ps1: ISCC /DVersion=... /DSource=... /DOutput=... Keel.iss

[Setup]
AppId={{6E0B2F0D-7C52-4B1B-9E57-8D2D1C3A5F41}
AppName=Keel
AppVersion={#Version}
AppVerName=Keel {#Version}
AppPublisher=Sebastian Jętczak
AppCopyright=Copyright © Sebastian Jętczak. All rights reserved.
VersionInfoVersion={#Version}
VersionInfoDescription=Keel Setup
PrivilegesRequired=lowest
DefaultDirName={localappdata}\Programs\Keel
DefaultGroupName=Keel
DisableProgramGroupPage=yes
DisableDirPage=auto
UsePreviousAppDir=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.18362
ChangesEnvironment=no
ChangesAssociations=no
CloseApplications=yes
RestartApplications=no
SetupIconFile=..\App\Keel.ico
UninstallDisplayIcon={app}\Keel.exe
UninstallDisplayName=Keel
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
OutputDir={#Output}
OutputBaseFilename=Keel-{#Version}-Windows-x64-Setup
ShowLanguageDialog=yes
LanguageDetectionMethod=none

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "pl"; MessagesFile: "compiler:Languages\Polish.isl"
Name: "de"; MessagesFile: "compiler:Languages\German.isl"
Name: "es"; MessagesFile: "compiler:Languages\Spanish.isl"

[CustomMessages]
en.StartMenu=Add a Start menu shortcut
pl.StartMenu=Dodaj skrót w menu Start
de.StartMenu=Verknüpfung im Startmenü anlegen
es.StartMenu=Añadir un acceso directo al menú Inicio

[Tasks]
Name: "startmenu"; Description: "{cm:StartMenu}"

[Files]
Source: "{#Source}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs

[Icons]
Name: "{userprograms}\Keel"; Filename: "{app}\Keel.exe"; Tasks: startmenu

[Run]
Filename: "{app}\Keel.exe"; Description: "{cm:LaunchProgram,Keel}"; Flags: nowait postinstall skipifsilent

; Ustawienia i pliki robocze programu znikają razem z nim.
[UninstallDelete]
Type: filesandordirs; Name: "{localappdata}\Keel"
Type: dirifempty; Name: "{app}"
