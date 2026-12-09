{ SPDX-License-Identifier: GPL-3.0-or-later }
program mklua_run;
{ Command line runner: mkluarun script.lua [args]  (console terminal, files confined to the script's folder) }
{$mode objfpc}{$H+}

uses
  {$IF DEFINED(UNIX) AND NOT DEFINED(MKLUA_NOTHREADS)}cthreads,{$ENDIF}
  SysUtils, MKFile, lua_harness, lua_interp, mklua;

var
  Term: TConsoleTerm;
  Files: TDiskFiles;
  S: TLuaSession;
  Dir, Name: string;
  How: TRunResult;
  I: Integer;
begin
  if ParamCount < 1 then
  begin
    WriteLn('usage: mkluarun script.lua [args]');
    Halt(2);
  end;
  Dir := ExtractFilePath(mfExpand(ParamStr(1)));
  Name := ExtractFileName(ParamStr(1));
  Term := TConsoleTerm.Create;
  Files := TDiskFiles.Create(Dir);
  S := TLuaSession.Create(Term, Files);
  try
    for I := 2 to ParamCount do S.Interp.Params.Add(ParamStr(I));
    if not S.LoadFile(Name) then
    begin
      WriteLn(StdErr, 'lua: ', S.LastError);
      Halt(1);
    end;
    How := S.Run;
    case How of
      rrError: begin WriteLn(StdErr, 'lua: ', S.LastError); Halt(1); end;
      rrLimit: begin WriteLn(StdErr, 'lua: limit reached (', S.LastError, ')'); Halt(1); end;
      rrBreak: begin WriteLn(StdErr, 'lua: interrupted'); Halt(1); end;
      rrHalt: Halt(S.ExitCode);
    end;
  finally
    S.Free;
    Files.Free;
    Term.Free;
  end;
end.
