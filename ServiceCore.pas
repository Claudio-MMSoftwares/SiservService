unit ServiceCore;

interface

uses
  SysUtils, Classes, IniFiles, DBAccess, IBC, Forms, ServiceDataModule, ServiceTAC,
  MemoryMonitor;

function ExecutarProcesso: Integer;
procedure GravarLog(const AMensagem: string);
procedure LimparLog;
function IntervaloProcessamento: Cardinal;
procedure LiberarRecursosCiclo;

implementation

function NomeArquivoIni: string;
begin
  Result := ChangeFileExt(Application.ExeName, '.ini');
  if SameText(ExtractFileName(Result), 'SiservService.ini') = False then
    Result := IncludeTrailingPathDelimiter(ExtractFilePath(Application.ExeName)) +
      'SiservService.ini';
end;

procedure GravarLinhasLog(const ALinhas: TStrings);
var
  I: Integer;
begin
  if not Assigned(ALinhas) then
    Exit;
  for I := 0 to ALinhas.Count - 1 do
    GravarLog(ALinhas[I]);
end;

function NomeArquivoLog: string;
var
  Ini: TIniFile;
begin
  Ini := TIniFile.Create(NomeArquivoIni);
  try
    Result := Ini.ReadString('Log', 'Arquivo',
      IncludeTrailingPathDelimiter(ExtractFilePath(Application.ExeName)) +
      'SiservService.log');
  finally
    Ini.Free;
  end;
  if ExtractFilePath(Result) = '' then
    Result := IncludeTrailingPathDelimiter(ExtractFilePath(Application.ExeName)) + Result;
end;

procedure GravarLog(const AMensagem: string);
var
  F: TextFile;
  Arquivo, Pasta: string;
begin
  Arquivo := NomeArquivoLog;
  Pasta := ExtractFilePath(Arquivo);
  if Pasta <> '' then
    ForceDirectories(Pasta);
  AssignFile(F, Arquivo);
  try
    if FileExists(Arquivo) then
      Append(F)
    else
      Rewrite(F);
    Writeln(F, FormatDateTime('yyyy-mm-dd hh:nn:ss', Now) + ' ' + AMensagem);
  finally
    CloseFile(F);
  end;
end;

procedure LimparLog;
var
  F: TextFile;
  Arquivo, Pasta: string;
begin
  Arquivo := NomeArquivoLog;
  Pasta := ExtractFilePath(Arquivo);
  if Pasta <> '' then
    ForceDirectories(Pasta);
  AssignFile(F, Arquivo);
  Rewrite(F);
  CloseFile(F);
end;

function DataConfigurada(Ini: TIniFile; const AChave: string; ADefault: TDateTime): TDateTime;
var
  S: string;
begin
  S := Trim(Ini.ReadString('Processamento', AChave, ''));
  if S = '' then
    Exit(ADefault);
  try
    Result := StrToDate(S);
  except
    GravarLog('Data invalida no INI (' + AChave + '): ' + S);
    Result := ADefault;
  end;
end;

function IntervaloProcessamento: Cardinal;
var
  Ini: TIniFile;
  Minutos: Integer;
begin
  Ini := TIniFile.Create(NomeArquivoIni);
  try
    Minutos := Ini.ReadInteger('Processamento', 'IntervaloMinutos', 15);
  finally
    Ini.Free;
  end;
  if Minutos < 1 then
    Minutos := 1;
  Result := Cardinal(Minutos) * 60000;
end;

function ExecutarTAC: Integer;
var
  Ini: TIniFile;
  Q: TIBCQuery;
  ServicoTAC: TServicoTAC;
  DataIni, DataFim: TDateTime;
  Notac: Integer;
  TeveBaixa, BaixaEncontrada: Boolean;
  Total, Sucesso, Encontrada, SemPagamento, Erros: Integer;
  Erros404Consecutivos: Integer;
  InterrompidoPor404: Boolean;
  MemoriaTACInicial, MemoriaTACFinal: UInt64;
begin
  Result := 1;
  Ini := TIniFile.Create(NomeArquivoIni);
  Q := TIBCQuery.Create(nil);
  ServicoTAC := nil;
  try
    if not ServiceDM.DBConnec.Connected then
      ServiceDM.DBConnec.Connected := True;
    Q.Connection := ServiceDM.DBConnec;
    Q.SQL.Text :=
      'select tabpg.notac ' +
      '  from tabpg ' +
      ' inner join tabintegrador on tabintegrador.nointegrador = tabpg.nointegrador ' +
      ' where tabpg.notac > 0 ' +
      '   and coalesce(tabintegrador.efrete, ''F'') = ''T'' ' +
      '   and (tabpg.cancelado = ''F'' or tabpg.cancelado is null) ' +
      '   and (tabpg.arquivar = ''F'' or tabpg.arquivar is null) ' +
      '   and (((select ciot_gratuito from tabcli_tac where tabcli_tac.notac = tabpg.notac) = ''F'') ' +
      '     or ((select ciot_gratuito from tabcli_tac where tabcli_tac.notac = tabpg.notac) is null)) ' +
      ' group by tabpg.notac ' +
      'having sum(coalesce(tabpg.totpg, 0) - coalesce(tabpg.totalpago, 0) - coalesce(tabpg.despg, 0)) > 0.01 ' +
      ' order by tabpg.notac';
    Q.Open;

    Total := 0;
    Sucesso := 0;
    Encontrada := 0;
    SemPagamento := 0;
    Erros := 0;
    Erros404Consecutivos := 0;
    InterrompidoPor404 := False;
    while not Q.Eof do
    begin
      Inc(Total);
      Notac := Q.FieldByName('NOTAC').AsInteger;
      MemoriaTACInicial := MemoriaProcessoBytes;
      try
        ServicoTAC := TServicoTAC.Create(ServiceDM.DBConnec, ServiceDM.Usuario);
        try
          try
            ServicoTAC.Processar(Notac, TeveBaixa, BaixaEncontrada);
            GravarLinhasLog(ServicoTAC.LogLinhas);
            if TeveBaixa then
            begin
              Inc(Sucesso);
              GravarLog(Format('TAC %d processado com baixa.', [Notac]));
            end
            else if BaixaEncontrada then
            begin
              Inc(Encontrada);
              GravarLog(Format('TAC %d ja possuia baixa.', [Notac]));
            end
            else
            begin
              Inc(SemPagamento);
              GravarLog(Format('TAC %d consultado sem pagamento localizado.', [Notac]));
            end;
          except
            on E: Exception do
            begin
              GravarLinhasLog(ServicoTAC.LogLinhas);
              raise;
            end;
          end;
        finally
          FreeAndNil(ServicoTAC);
        end;
      except
        on E: Exception do
        begin
          Inc(Erros);
          GravarLog(Format('ERRO TAC %d: %s: %s', [Notac, E.ClassName, E.Message]));
          if Pos('404', E.Message) > 0 then
            Inc(Erros404Consecutivos)
          else
            Erros404Consecutivos := 0;
          if Erros404Consecutivos >= 3 then
          begin
            InterrompidoPor404 := True;
            GravarLog('CICLO INTERROMPIDO: 3 respostas HTTP 404 consecutivas do E-Frete.');
            Break;
          end;
        end;
      end;
      MemoriaTACFinal := MemoriaProcessoBytes;
      if MemoriaTACFinal > MemoriaTACInicial + (64 * 1024) then
        GravarLog(Format('[MEMORIA_TAC] TAC %d; antes=%s; depois=%s; crescimento=%s',
          [Notac, FormatacaoMemoria(MemoriaTACInicial),
           FormatacaoMemoria(MemoriaTACFinal),
           FormatacaoMemoria(MemoriaTACFinal - MemoriaTACInicial)]));
      Q.Next;
    end;
    if InterrompidoPor404 then
      GravarLog(Format('FINALIZADO PARCIALMENTE. Analisados=%d; Baixas=%d; Já baixados=%d; Sem pagamento=%d; Erros=%d; Motivo=HTTP 404.',
        [Total, Sucesso, Encontrada, SemPagamento, Erros]))
    else
      GravarLog(Format('FINALIZADO. Analisados=%d; Baixas=%d; Já baixados=%d; Sem pagamento=%d; Erros=%d',
        [Total, Sucesso, Encontrada, SemPagamento, Erros]));
    Result := Ord(Erros > 0);
  finally
    Q.Free;
    Ini.Free;
  end;
end;

procedure LiberarRecursosCiclo;
begin
  try
    if Assigned(ServiceDM) and ServiceDM.DBConnec.Connected then
    begin
      if ServiceDM.DBConnec.InTransaction then
        ServiceDM.DBConnec.Rollback;
      ServiceDM.DBConnec.Connected := False;
    end;
  except
    on E: Exception do
      GravarLog('ERRO AO LIBERAR RECURSOS DO CICLO: ' + E.ClassName + ': ' + E.Message);
  end;
end;

function ExecutarProcesso: Integer;
var
  MemoriaInicial, MemoriaFinal: UInt64;
begin
  MemoriaInicial := MemoriaProcessoBytes;
  GravarLog('[MEMORIA] Inicio do ciclo: ' + FormatacaoMemoria(MemoriaInicial));
  try
    Result := ExecutarTAC;
  finally
    LiberarRecursosCiclo;
    MemoriaFinal := MemoriaProcessoBytes;
    if MemoriaFinal >= MemoriaInicial then
      GravarLog(Format('[MEMORIA] Fim do ciclo: %s; crescimento: %s',
        [FormatacaoMemoria(MemoriaFinal),
         FormatacaoMemoria(MemoriaFinal - MemoriaInicial)]))
    else
      GravarLog(Format('[MEMORIA] Fim do ciclo: %s; reducao: %s',
        [FormatacaoMemoria(MemoriaFinal),
         FormatacaoMemoria(MemoriaInicial - MemoriaFinal)]));
  end;
end;


end.
