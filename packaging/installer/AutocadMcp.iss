; Inno Setup 6 script. Built by scripts/package.ps1 (it passes /DAppVersion, /DSourceDir and /DMcpbFile).
; One file for the tester. It installs, per user and without administrator rights:
;   - the AutoCAD 2025 plugin (Autodesk bundle) into %APPDATA%\Autodesk\ApplicationPlugins\AutocadMcp.bundle;
;   - the Claude Desktop extension (.mcpb) into %LOCALAPPDATA%\AutocadMcp\setup: the last page offers to open it
;     in Claude Desktop, and the Start menu keeps "Подключить к Claude Desktop" for later;
;   - the Start menu shortcut "Журналы коннектора" (the folder the person sends to the developer).
; Before installing, the page "Проверка компьютера" checks what would stop the connector and says what to do:
;   AutoCAD is open            -> blocks (never closed automatically: unsaved work could be lost);
;   no AutoCAD 2025 / other    -> explains, the person may install anyway (decision of 04.12.2026);
;   "Run as administrator"     -> warns: AutoCAD and Claude with different rights cannot connect;
;   Claude Desktop not found   -> warns: connect later from the Start menu.
; Silent mode (/VERYSILENT) runs the same checks: AutoCAD open -> stops; no AutoCAD 2025 -> stops unless
; /ALLOWOTHERVERSION=1. The exit code is then not 0 and the log says why: lines start with "ACM-CHECK".
; The installer's own log is copied to %LOCALAPPDATA%\AutocadMcp\logs\install-*.log, next to the connector's journal.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\..\artifacts\bundle\AutocadMcp.bundle"
#endif
#ifndef McpbFile
  #define McpbFile "..\..\artifacts\autocad-mcp-" + AppVersion + ".mcpb"
#endif

[Setup]
AppId={{D510F497-769B-4DC3-B82D-23E443666469}
AppName=AutoCAD MCP Connector
AppVersion={#AppVersion}
AppPublisher=Autodesk-Connector (internal)
DefaultDirName={userappdata}\Autodesk\ApplicationPlugins\AutocadMcp.bundle
DisableDirPage=yes
DisableProgramGroupPage=yes
; Inno Setup 6 hides the welcome page by default; ours says what will be installed.
DisableWelcomePage=no
PrivilegesRequired=lowest
; AutoCAD 2025 is 64-bit only.
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\..\artifacts
OutputBaseFilename=AutocadMcp-Setup-{#AppVersion}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
; The installer's own log (%TEMP%\Setup Log ...), copied next to the connector's journal at the end.
SetupLogging=yes
; Never close AutoCAD automatically: the user could lose unsaved work. The check page asks to close it instead.
CloseApplications=no
Uninstallable=yes

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"

[Messages]
russian.WelcomeLabel2=Будет установлен коннектор, через который Claude сможет чертить в AutoCAD 2025: надстройка для AutoCAD и расширение для Claude Desktop.%n%nНа следующем шаге установщик проверит компьютер и подскажет, если что-то помешает.
russian.FinishedHeadingLabel=Готово! Коннектор установлен

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#McpbFile}"; DestDir: "{localappdata}\AutocadMcp\setup"; DestName: "autocad-mcp.mcpb"; Flags: ignoreversion

[Dirs]
Name: "{localappdata}\AutocadMcp\logs"; Flags: uninsneveruninstall

[Icons]
Name: "{userprograms}\AutoCAD MCP\Журналы коннектора"; Filename: "{localappdata}\AutocadMcp\logs"; Comment: "Если коннектор не работает, заархивируй эту папку и пришли разработчику (или набери MCPLOG в AutoCAD)"
Name: "{userprograms}\AutoCAD MCP\Подключить к Claude Desktop"; Filename: "{localappdata}\AutocadMcp\setup\autocad-mcp.mcpb"; Comment: "Открыть расширение AutoCAD в Claude Desktop"

[Run]
Filename: "{localappdata}\AutocadMcp\setup\autocad-mcp.mcpb"; Description: "Подключить к Claude Desktop (откроется Claude, в нём нажми «Установить»)"; Flags: shellexec postinstall skipifsilent nowait; Check: ClaudeDesktopFound

[UninstallDelete]
Type: filesandordirs; Name: "{app}"

[Code]
const
  AcadKey = 'SOFTWARE\Autodesk\AutoCAD';
  AcadLtKey = 'SOFTWARE\Autodesk\AutoCAD LT';
  LayersKey = 'Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers';
  UninstallKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{D510F497-769B-4DC3-B82D-23E443666469}_is1';
  ColorOk = $00007A00;
  ColorBlock = $000000C8;
  ColorWarn = $000060D0;
  RowCount = 4;

var
  ChecksPage: TWizardPage;
  RowStatus: array[0..3] of TNewStaticText;
  RowText: array[0..3] of TNewStaticText;
  RecheckButton: TNewButton;
  AcadRunning: Boolean;
  Acad2025Found: Boolean;
  OtherVersions: String;
  AdminApps: String;
  ClaudeFound: Boolean;
  SetupLogCopied: Boolean;

function Flag(const Value: Boolean): String;
begin
  if Value then
    Result := '1'
  else
    Result := '0';
end;

{ acad.exe among the running processes (WMI works without administrator rights). }
function IsAcadRunning: Boolean;
var
  Locator, Service, Found: Variant;
begin
  Result := False;
  try
    Locator := CreateOleObject('WbemScripting.SWbemLocator');
    Service := Locator.ConnectServer('.', 'root\CIMV2');
    Found := Service.ExecQuery('SELECT ProcessId FROM Win32_Process WHERE Name = ''acad.exe''');
    Result := Found.Count > 0;
  except
    Log('ACM-CHECK acad_running=unknown: ' + GetExceptionMessage);
  end;
end;

function ReleaseName(const Release: String): String;
begin
  if Release = 'R24.0' then
    Result := 'AutoCAD 2021'
  else if Release = 'R24.1' then
    Result := 'AutoCAD 2022'
  else if Release = 'R24.2' then
    Result := 'AutoCAD 2023'
  else if Release = 'R24.3' then
    Result := 'AutoCAD 2024'
  else if Release = 'R25.0' then
    Result := 'AutoCAD 2025'
  else if Release = 'R25.1' then
    Result := 'AutoCAD 2026'
  else
    Result := 'AutoCAD ' + Release;
end;

procedure AddName(var List: String; const Name: String);
begin
  if Pos(Name, List) > 0 then
    Exit;
  if List <> '' then
    List := List + ', ';
  List := List + Name;
end;

procedure AddOtherReleases(const RootKey: Integer; var List: String);
var
  Names: TArrayOfString;
  I: Integer;
begin
  if RegGetSubkeyNames(RootKey, AcadKey, Names) then
    for I := 0 to GetArrayLength(Names) - 1 do
      if (Copy(Names[I], 1, 1) = 'R') and (Names[I] <> 'R25.0') then
        AddName(List, ReleaseName(Names[I]));
end;

{ Compatibility flag "Run this program as an administrator" set for an exe with this file name. }
function RunsAsAdmin(const RootKey: Integer; const ExeName: String): Boolean;
var
  Names: TArrayOfString;
  Data: String;
  I: Integer;
begin
  Result := False;
  if RegGetValueNames(RootKey, LayersKey, Names) then
    for I := 0 to GetArrayLength(Names) - 1 do
      if CompareText(ExtractFileName(Names[I]), ExeName) = 0 then
        if RegQueryStringValue(RootKey, LayersKey, Names[I], Data) then
          if Pos('RUNASADMIN', Uppercase(Data)) > 0 then
          begin
            Result := True;
            Exit;
          end;
end;

function AppRunsAsAdmin(const ExeName: String): Boolean;
begin
  Result := RunsAsAdmin(HKCU, ExeName) or RunsAsAdmin(HKLM64, ExeName);
end;

{ Claude Desktop registers the .mcpb file type; without it the extension cannot be opened. }
function ClaudeDesktopFound: Boolean;
begin
  Result := RegKeyExists(HKCR, '.mcpb');
end;

procedure RunChecks;
begin
  AcadRunning := IsAcadRunning;
  Acad2025Found := RegKeyExists(HKLM64, AcadKey + '\R25.0') or RegKeyExists(HKCU, AcadKey + '\R25.0');
  OtherVersions := '';
  AddOtherReleases(HKLM64, OtherVersions);
  AddOtherReleases(HKCU, OtherVersions);
  if RegKeyExists(HKLM64, AcadLtKey) or RegKeyExists(HKCU, AcadLtKey) then
    AddName(OtherVersions, 'AutoCAD LT');
  AdminApps := '';
  if AppRunsAsAdmin('acad.exe') then
    AddName(AdminApps, 'AutoCAD');
  if AppRunsAsAdmin('claude.exe') then
    AddName(AdminApps, 'Claude Desktop');
  ClaudeFound := ClaudeDesktopFound;
  Log('ACM-CHECK acad_running=' + Flag(AcadRunning) + ' acad2025=' + Flag(Acad2025Found) +
    ' other="' + OtherVersions + '" runasadmin="' + AdminApps + '" claude=' + Flag(ClaudeFound));
end;

procedure CopySetupLog;
var
  Source, Folder: String;
begin
  if SetupLogCopied then
    Exit;
  Source := ExpandConstant('{log}');
  if Source = '' then
    Exit;
  Folder := ExpandConstant('{localappdata}\AutocadMcp\logs');
  if ForceDirectories(Folder) and
     FileCopy(Source, Folder + '\install-' + GetDateTimeString('yyyymmdd-hhnnss', '-', ':') + '.log', False) then
    SetupLogCopied := True
  else
    Log('ACM-CHECK log_copy_failed');
end;

{ ---------- the page "Проверка компьютера" ---------- }

procedure SetRow(const I: Integer; const Status: String; const Color: Integer; const Text: String);
begin
  RowStatus[I].Caption := Status;
  RowStatus[I].Font.Color := Color;
  RowText[I].Caption := Text;
end;

procedure ShowChecks;
var
  I, Y: Integer;
begin
  if AcadRunning then
    SetRow(0, 'Мешает', ColorBlock, 'AutoCAD открыт. Сохрани чертежи, закрой AutoCAD и нажми «Проверить снова». Сам установщик AutoCAD не закрывает.')
  else
    SetRow(0, 'ОК', ColorOk, 'AutoCAD закрыт.');

  if Acad2025Found then
    SetRow(1, 'ОК', ColorOk, 'AutoCAD 2025 найден.')
  else if OtherVersions <> '' then
    SetRow(1, 'Внимание', ColorWarn, 'AutoCAD 2025 не найден, есть: ' + OtherVersions + '. Коннектор работает только в полном AutoCAD 2025 (в LT надстройки не работают).')
  else
    SetRow(1, 'Внимание', ColorWarn, 'AutoCAD 2025 не найден. Если он точно установлен, продолжай; если нет, сначала установи AutoCAD 2025.');

  if AdminApps <> '' then
    SetRow(2, 'Внимание', ColorWarn, AdminApps + ': стоит запуск «от имени администратора», так Claude не подключится. Ярлык → Свойства → Совместимость → снять эту галочку.')
  else
    SetRow(2, 'ОК', ColorOk, 'Запуск от имени администратора не настроен. Открывай AutoCAD и Claude обычным двойным щелчком.');

  if ClaudeFound then
    SetRow(3, 'ОК', ColorOk, 'Claude Desktop найден: в конце установки коннектор к нему подключится.')
  else
    SetRow(3, 'Внимание', ColorWarn, 'Claude Desktop не найден. Подключишь позже: установи его с claude.ai/download и открой в меню Пуск «AutoCAD MCP → Подключить к Claude Desktop».');

  Y := 0;
  for I := 0 to RowCount - 1 do
  begin
    RowStatus[I].Top := Y;
    RowText[I].Top := Y;
    Y := Y + RowText[I].Height + ScaleY(10);
  end;
end;

procedure RecheckClick(Sender: TObject);
begin
  RunChecks;
  ShowChecks;
end;

procedure ShowFinishText;
var
  Text: String;
begin
  Text := 'Что дальше:' + #13#10#13#10;
  if ClaudeDesktopFound then
    Text := Text + '1. Оставь галочку «Подключить к Claude Desktop» и нажми «Завершить». В открывшемся окне Claude нажми «Установить».'
  else
    Text := Text + '1. Установи Claude Desktop с claude.ai/download, потом открой в меню Пуск «AutoCAD MCP → Подключить к Claude Desktop».';
  Text := Text + #13#10#13#10 + '2. Запусти AutoCAD 2025. Если он спросит про надстройку AutocadMcp, выбери «Всегда загружать». В командной строке появится «[Claude] Коннектор AutoCAD MCP загружен».';
  Text := Text + #13#10#13#10 + '3. Если что-то не работает, набери в AutoCAD команду MCPLOG: на Рабочем столе появится архив с журналами, пришли его разработчику.';
  if AdminApps <> '' then
    Text := Text + #13#10#13#10 + 'Важно: ' + AdminApps + ' запускается «от имени администратора». Сними эту галочку в свойствах ярлыка, иначе Claude не подключится.';
  WizardForm.FinishedLabel.Caption := Text;
  WizardForm.AdjustLabelHeight(WizardForm.FinishedLabel);
  WizardForm.RunList.Top := WizardForm.FinishedLabel.Top + WizardForm.FinishedLabel.Height + ScaleY(12);
end;

{ ---------- events ---------- }

function InitializeSetup: Boolean;
begin
  Result := True;
  if not WizardSilent then
    Exit;
  RunChecks;
  if AdminApps <> '' then
    Log('ACM-CHECK WARN runasadmin: ' + AdminApps);
  if AcadRunning then
  begin
    Log('ACM-CHECK STOP acad_running: AutoCAD открыт. Закрой его и запусти установку снова.');
    Result := False;
  end
  else if (not Acad2025Found) and (ExpandConstant('{param:ALLOWOTHERVERSION|0}') <> '1') then
  begin
    Log('ACM-CHECK STOP acad2025_missing: AutoCAD 2025 не найден. Установить всё равно: /ALLOWOTHERVERSION=1');
    Result := False;
  end
  else if not Acad2025Found then
    Log('ACM-CHECK allow_other_version=param');
  if not Result then
    CopySetupLog;
end;

procedure InitializeWizard;
var
  I: Integer;
  Description, Previous: String;
begin
  Description := 'Что может помешать коннектору работать и что с этим сделать.';
  if RegQueryStringValue(HKCU, UninstallKey, 'DisplayVersion', Previous) then
    Description := 'Сейчас установлена версия ' + Previous + ', она будет обновлена до {#AppVersion}.';
  ChecksPage := CreateCustomPage(wpWelcome, 'Проверка компьютера', Description);

  for I := 0 to RowCount - 1 do
  begin
    RowStatus[I] := TNewStaticText.Create(ChecksPage);
    RowStatus[I].Parent := ChecksPage.Surface;
    RowStatus[I].Left := 0;
    RowStatus[I].Font.Style := [fsBold];
    RowStatus[I].AutoSize := True;

    RowText[I] := TNewStaticText.Create(ChecksPage);
    RowText[I].Parent := ChecksPage.Surface;
    RowText[I].Left := ScaleX(80);
    RowText[I].Width := ChecksPage.SurfaceWidth - ScaleX(80);
    RowText[I].WordWrap := True;
    RowText[I].AutoSize := True;
  end;

  RecheckButton := TNewButton.Create(ChecksPage);
  RecheckButton.Parent := ChecksPage.Surface;
  RecheckButton.Caption := 'Проверить снова';
  RecheckButton.Width := ScaleX(140);
  RecheckButton.Height := WizardForm.NextButton.Height;
  RecheckButton.Left := ChecksPage.SurfaceWidth - RecheckButton.Width;
  RecheckButton.Top := ChecksPage.SurfaceHeight - RecheckButton.Height;
  RecheckButton.OnClick := @RecheckClick;
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if CurPageID = ChecksPage.ID then
  begin
    RunChecks;
    ShowChecks;
  end
  else if CurPageID = wpFinished then
    ShowFinishText;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  { Silent install: Setup "clicks" Next by itself and still calls this function, but a MsgBox
    here would wait for a click nobody can make (/SUPPRESSMSGBOXES does not hide MsgBox).
    The checks already ran in InitializeSetup; only repeat the AutoCAD check before copying. }
  if WizardSilent then
  begin
    if (CurPageID = wpReady) and IsAcadRunning then
    begin
      Log('ACM-CHECK STOP acad_running: AutoCAD открыт. Закрой его и запусти установку снова.');
      Result := False;
    end;
    Exit;
  end;

  if CurPageID = ChecksPage.ID then
  begin
    RunChecks;
    ShowChecks;
    if AcadRunning then
    begin
      MsgBox('AutoCAD открыт.' + #13#10#13#10 + 'Сохрани чертежи, закрой AutoCAD и нажми «Далее» ещё раз.', mbError, MB_OK);
      Result := False;
    end
    else if not Acad2025Found then
    begin
      Result := MsgBox('AutoCAD 2025 не найден.' + #13#10#13#10 +
        'Коннектор работает только в AutoCAD 2025. Всё равно установить?', mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES;
      if Result then
        Log('ACM-CHECK allow_other_version=user');
    end;
  end
  else if CurPageID = wpReady then
  begin
    { The person could have opened AutoCAD again while reading the pages. }
    while IsAcadRunning do
      if MsgBox('AutoCAD снова открыт.' + #13#10#13#10 + 'Сохрани чертежи, закрой AutoCAD и нажми «Повтор».', mbError, MB_RETRYCANCEL) = IDCANCEL then
      begin
        Result := False;
        Exit;
      end;
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssDone then
    CopySetupLog;
end;

procedure DeinitializeSetup;
begin
  CopySetupLog;
end;

function InitializeUninstall: Boolean;
begin
  Result := True;
  while IsAcadRunning do
  begin
    if UninstallSilent then
    begin
      Log('ACM-CHECK STOP acad_running (uninstall)');
      Result := False;
      Exit;
    end;
    if MsgBox('AutoCAD открыт.' + #13#10#13#10 + 'Сохрани чертежи, закрой AutoCAD и нажми «Повтор».', mbError, MB_RETRYCANCEL) = IDCANCEL then
    begin
      Result := False;
      Exit;
    end;
  end;
end;
