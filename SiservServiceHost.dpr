program SiservServiceHost;

uses
  FastMM4 in 'FastMM4\FastMM4.pas',
  Windows, SysUtils, IniFiles;

const
  SERVICE_NAME = 'SiservService';

type
  TIniciarServico = function: Integer; stdcall;
  TPararServico = procedure; stdcall;
  TServiceStatusHandle = THandle;
  TServiceStatus = record
    dwServiceType: DWORD;
    dwCurrentState: DWORD;
    dwControlsAccepted: DWORD;
    dwWin32ExitCode: DWORD;
    dwServiceSpecificExitCode: DWORD;
    dwCheckPoint: DWORD;
    dwWaitHint: DWORD;
  end;
  TServiceCtrlHandler = procedure(Control: DWORD); stdcall;
  TServiceMain = procedure(Argc: DWORD; Argv: PPChar); stdcall;
  TServiceTableEntry = record
    lpServiceName: PChar;
    lpServiceProc: TServiceMain;
  end;
  TProcessMemoryCounters = record
    cb: DWORD;
    PageFaultCount: DWORD;
    PeakWorkingSetSize: Cardinal;
    WorkingSetSize: Cardinal;
    QuotaPeakPagedPoolUsage: Cardinal;
    QuotaPagedPoolUsage: Cardinal;
    QuotaPeakNonPagedPoolUsage: Cardinal;
    QuotaNonPagedPoolUsage: Cardinal;
    PagefileUsage: Cardinal;
    PeakPagefileUsage: Cardinal;
  end;

function RegisterServiceCtrlHandlerA(lpServiceName: PChar;
  lpHandlerProc: TServiceCtrlHandler): TServiceStatusHandle; stdcall;
  external 'advapi32.dll' name 'RegisterServiceCtrlHandlerA';
function SetServiceStatus(hServiceStatus: TServiceStatusHandle;
  var lpServiceStatus: TServiceStatus): BOOL; stdcall;
  external 'advapi32.dll' name 'SetServiceStatus';
function StartServiceCtrlDispatcherA(
  var lpServiceStartTable: TServiceTableEntry): BOOL; stdcall;
  external 'advapi32.dll' name 'StartServiceCtrlDispatcherA';
function GetProcessMemoryInfo(Process: THandle; Counters: Pointer;
  Size: DWORD): BOOL; stdcall;
  external 'psapi.dll' name 'GetProcessMemoryInfo';

const
  SERVICE_WIN32_OWN_PROCESS = $00000010;
  SERVICE_ACCEPT_STOP = $00000001;
  SERVICE_ACCEPT_SHUTDOWN = $00000004;
  SERVICE_START_PENDING = $00000002;
  SERVICE_STOP_PENDING = $00000003;
  SERVICE_RUNNING = $00000004;
  SERVICE_STOPPED = $00000001;
  SERVICE_CONTROL_STOP = $00000001;
  SERVICE_CONTROL_SHUTDOWN = $00000005;
  ERROR_SERVICE_SPECIFIC_ERROR = 1066;
  STOP_TIMEOUT_MS = 30000;

var
  ServiceStatusHandle: TServiceStatusHandle;
  ServiceStatus: TServiceStatus;
  StopEvent: THandle;
  StopCompleteEvent: THandle;
  DllHandle: HMODULE;
  IniciarServico: TIniciarServico;
  PararServico: TPararServico;

function LimiteMemoriaBytes: Cardinal;
var
  Ini: TIniFile;
  MB: Integer;
begin
  Ini := TIniFile.Create(IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) +
    'SiservService.ini');
  try
    MB := Ini.ReadInteger('Processamento', 'MemoriaMaximaMB', 1536);
  finally
    Ini.Free;
  end;
  if MB < 1 then MB := 1;
  Result := Cardinal(MB) * 1024 * 1024;
end;

function MemoriaAcimaDoLimite: Boolean;
var
  Memoria: TProcessMemoryCounters;
begin
  FillChar(Memoria, SizeOf(Memoria), 0);
  Memoria.cb := SizeOf(Memoria);
  Result := GetProcessMemoryInfo(GetCurrentProcess, @Memoria, SizeOf(Memoria)) and
    (Memoria.WorkingSetSize >= LimiteMemoriaBytes);
end;

procedure GravarLog(const Mensagem: string);
var
  Arquivo: TextFile;
  Nome: string;
begin
  Nome := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) +
    'SiservServiceHost.log';
  try
    AssignFile(Arquivo, Nome);
    if FileExists(Nome) then Append(Arquivo) else Rewrite(Arquivo);
    try
      Writeln(Arquivo, FormatDateTime('yyyy-mm-dd hh:nn:ss', Now) + ' ' + Mensagem);
    finally
      CloseFile(Arquivo);
    end;
  except
  end;
end;

procedure AgendarReinicioServico;
var
  StartupInfo: TStartupInfo;
  ProcessInfo: TProcessInformation;
  LinhaComando: array[0..511] of Char;
begin
  FillChar(StartupInfo, SizeOf(StartupInfo), 0);
  StartupInfo.cb := SizeOf(StartupInfo);
  FillChar(ProcessInfo, SizeOf(ProcessInfo), 0);
  StrPCopy(LinhaComando,
    'cmd.exe /c timeout /t 5 /nobreak >nul & sc.exe start "SiservService"');
  if CreateProcess(nil, LinhaComando, nil, nil, False, CREATE_NO_WINDOW,
    nil, nil, StartupInfo, ProcessInfo) then
  begin
    CloseHandle(ProcessInfo.hThread);
    CloseHandle(ProcessInfo.hProcess);
    GravarLog('Reinicio do servico agendado para 5 segundos.');
  end
  else
    GravarLog('ERRO AO AGENDAR REINICIO: ' + SysErrorMessage(GetLastError));
end;

procedure GerarRelatorioMemoria;
var
  NomeRelatorio: string;
begin
  NomeRelatorio := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) +
    'SiservServiceHost_MemoryManager_EventLog.txt';
  try
    if FastMM4.LogMemoryManagerStateToFile(NomeRelatorio,
      'Relatorio solicitado pelo SiservServiceHost antes do encerramento.') then
      GravarLog('Relatorio FastMM gerado: ' + NomeRelatorio)
    else
      GravarLog('FastMM nao gerou o relatorio: ' + NomeRelatorio);
  except
    on E: Exception do
      GravarLog('ERRO AO GERAR RELATORIO FASTMM: ' + E.ClassName + ': ' + E.Message);
  end;
end;

procedure InformarStatus(const Estado: DWORD; CodigoWin32: DWORD = NO_ERROR);
begin
  ServiceStatus.dwServiceType := SERVICE_WIN32_OWN_PROCESS;
  ServiceStatus.dwCurrentState := Estado;
  ServiceStatus.dwControlsAccepted := SERVICE_ACCEPT_STOP or SERVICE_ACCEPT_SHUTDOWN;
  ServiceStatus.dwWin32ExitCode := CodigoWin32;
  ServiceStatus.dwServiceSpecificExitCode := 0;
  ServiceStatus.dwCheckPoint := 0;
  ServiceStatus.dwWaitHint := 0;
  if (Estado = SERVICE_START_PENDING) or (Estado = SERVICE_STOP_PENDING) then
    ServiceStatus.dwWaitHint := STOP_TIMEOUT_MS + 5000;
  SetServiceStatus(ServiceStatusHandle, ServiceStatus);
end;

procedure ServiceCtrlHandler(Control: DWORD); stdcall;
begin
  if (Control = SERVICE_CONTROL_STOP) or (Control = SERVICE_CONTROL_SHUTDOWN) then
  begin
    InformarStatus(SERVICE_STOP_PENDING);
    SetEvent(StopEvent);
  end;
end;

function FinalizarServicoThread(Parameter: Pointer): DWORD; stdcall;
begin
  try
    if Assigned(PararServico) then
      PararServico();
    if DllHandle <> 0 then
    begin
      FreeLibrary(DllHandle);
      DllHandle := 0;
    end;
    GravarLog('Servico parado.');
  except
    on E: Exception do
      GravarLog('ERRO AO PARAR: ' + E.ClassName + ': ' + E.Message);
  end;
  InformarStatus(SERVICE_STOPPED);
  if StopCompleteEvent <> 0 then
    SetEvent(StopCompleteEvent);
  Result := 0;
end;

procedure ServiceMain(Argc: DWORD; Argv: PPChar); stdcall;
var
  NomeDLL: string;
  Codigo: Integer;
  ThreadId: DWORD;
  Espera: DWORD;
begin
  ServiceStatusHandle := RegisterServiceCtrlHandlerA(PChar(SERVICE_NAME), @ServiceCtrlHandler);
  if ServiceStatusHandle = 0 then Exit;
  FillChar(ServiceStatus, SizeOf(ServiceStatus), 0);
  InformarStatus(SERVICE_START_PENDING);
  try
    StopEvent := CreateEvent(nil, True, False, nil);
    if StopEvent = 0 then
      RaiseLastOSError;
    StopCompleteEvent := CreateEvent(nil, True, False, nil);
    if StopCompleteEvent = 0 then
      RaiseLastOSError;
    NomeDLL := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) + 'SiservService.dll';
    DllHandle := LoadLibrary(PChar(NomeDLL));
    if DllHandle = 0 then
      RaiseLastOSError;
    @IniciarServico := GetProcAddress(DllHandle, 'IniciarServico');
    @PararServico := GetProcAddress(DllHandle, 'PararServico');
    if not Assigned(IniciarServico) or not Assigned(PararServico) then
      raise Exception.Create('Funcoes do SiservService.dll nao encontradas.');
    Codigo := IniciarServico();
    if Codigo <> 0 then
      raise Exception.CreateFmt('IniciarServico retornou %d.', [Codigo]);
    GravarLog('Servico iniciado.');
    GravarLog(Format('Limite de memoria configurado: %d MB.',
      [LimiteMemoriaBytes div (1024 * 1024)]));
    InformarStatus(SERVICE_RUNNING);
    repeat
      Espera := WaitForSingleObject(StopEvent, 60000);
      if (Espera <> WAIT_OBJECT_0) and MemoriaAcimaDoLimite then
      begin
        GravarLog('REINICIO AUTOMATICO: consumo de memoria acima do limite configurado.');
        // Nao executar PararServico aqui: o worker pode estar bloqueado em
        // SOAP/HTTP e impediria que o processo chegasse ao reinicio.
        // O SCM detectara a terminacao com codigo 1 e aplicara a recuperacao.
        AgendarReinicioServico;
        ExitProcess(1);
      end;
    until Espera = WAIT_OBJECT_0;
    InformarStatus(SERVICE_STOP_PENDING);
    if CreateThread(nil, 0, @FinalizarServicoThread, nil, 0, ThreadId) = 0 then
      raise Exception.Create('Nao foi possivel criar a thread de parada.');
    if WaitForSingleObject(StopCompleteEvent, STOP_TIMEOUT_MS) = WAIT_TIMEOUT then
    begin
      GravarLog('ERRO: tempo limite excedido ao parar o worker. Encerrando o host.');
      GerarRelatorioMemoria;
      InformarStatus(SERVICE_STOPPED, ERROR_SERVICE_SPECIFIC_ERROR);
      ExitProcess(1);
    end;
    GerarRelatorioMemoria;
    CloseHandle(StopEvent);
    CloseHandle(StopCompleteEvent);
  except
    on E: Exception do
    begin
      GravarLog('ERRO FATAL: ' + E.ClassName + ': ' + E.Message);
      if DllHandle <> 0 then FreeLibrary(DllHandle);
      if StopEvent <> 0 then CloseHandle(StopEvent);
      if StopCompleteEvent <> 0 then CloseHandle(StopCompleteEvent);
      InformarStatus(SERVICE_STOPPED, ERROR_SERVICE_SPECIFIC_ERROR);
    end;
  end;
end;

var
  DispatchTable: array[0..1] of TServiceTableEntry;

begin
  DllHandle := 0;
  StopEvent := 0;
  StopCompleteEvent := 0;
  FillChar(DispatchTable, SizeOf(DispatchTable), 0);
  DispatchTable[0].lpServiceName := PChar(SERVICE_NAME);
  DispatchTable[0].lpServiceProc := @ServiceMain;
  if not StartServiceCtrlDispatcherA(DispatchTable[0]) then
    GravarLog('StartServiceCtrlDispatcher falhou: ' + IntToStr(GetLastError));
end.
