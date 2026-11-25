unit MemoryMonitor;

interface

uses
  Windows, SysUtils;

function MemoriaProcessoBytes: UInt64;
function FormatacaoMemoria(const ABytes: UInt64): string;

implementation

type
  TProcessMemoryCountersEx = record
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
    PrivateUsage: Cardinal;
  end;

function GetProcessMemoryInfo(Process: THandle; Counters: Pointer;
  Size: DWORD): BOOL; stdcall;
  external 'psapi.dll' name 'GetProcessMemoryInfo';

function MemoriaProcessoBytes: UInt64;
var
  C: TProcessMemoryCountersEx;
begin
  FillChar(C, SizeOf(C), 0);
  C.cb := SizeOf(C);
  if GetProcessMemoryInfo(GetCurrentProcess, @C, SizeOf(C)) then
    Result := C.PrivateUsage
  else
    Result := 0;
end;

function FormatacaoMemoria(const ABytes: UInt64): string;
begin
  Result := FormatFloat('0.00', ABytes / 1024 / 1024) + ' MB';
end;

end.
