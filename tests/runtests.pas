{ SPDX-License-Identifier: GPL-3.0-or-later }
program runtests;
// Runs every tests/cases/NAME.lua and compares the output with NAME.out.
//   NAME.in      (optional) lines of input for io.read
//   NAME.f.FILE  (optional) a file FILE in the script's file harness (a memory file system)
//   NAME.out     expected output with LF line ends; a run-time error adds a last line "ERROR: text",
//                a compile error is the whole output ("COMPILE: text")
{$mode objfpc}{$H+}

uses
  {$IF DEFINED(UNIX) AND NOT DEFINED(MKLUA_NOTHREADS)}cthreads,{$ENDIF}
  SysUtils, Classes, lua_harness, lua_interp, mklua;

function ReadAll(const Path: string): string;
var
  F: TFileStream;
begin
  F := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, F.Size);
    if F.Size > 0 then F.ReadBuffer(Result[1], F.Size);
  finally
    F.Free;
  end;
end;

function Norm(const S: string): string;
begin
  Result := StringReplace(S, #13#10, #10, [rfReplaceAll]);
end;

function RunCase(const Dir, Base: string): Boolean;
var
  Src, Expected, Actual: string;
  Term: TBufferTerm;
  Files: TMemoryFiles;
  S: TLuaSession;
  Lines: TStringList;
  SR: TSearchRec;
  I: Integer;
  P, Pre: string;
  How: TRunResult;
begin
  P := IncludeTrailingPathDelimiter(Dir) + Base;
  Src := ReadAll(P + '.lua');
  Expected := '';
  if FileExists(P + '.out') then Expected := Norm(ReadAll(P + '.out'));
  Term := TBufferTerm.Create;
  Files := TMemoryFiles.Create;
  S := TLuaSession.Create(Term, Files);
  Lines := TStringList.Create;
  try
    Pre := Base + '.f.';
    if FindFirst(IncludeTrailingPathDelimiter(Dir) + Pre + '*', faAnyFile, SR) = 0 then
    begin
      repeat Files.WriteFile(Copy(SR.Name, Length(Pre) + 1, MaxInt), ReadAll(IncludeTrailingPathDelimiter(Dir) + SR.Name)); until FindNext(SR) <> 0;
      FindClose(SR);
    end;
    if FileExists(P + '.in') then
    begin
      Lines.LoadFromFile(P + '.in');
      for I := 0 to Lines.Count - 1 do Term.AddLine(Lines[I]);
    end;
    if not S.LoadSource(Src, Base) then
      Actual := 'COMPILE: ' + S.LastError + #10
    else
    begin
      How := S.Run;
      Actual := Norm(Term.Output);
      case How of
        rrError: Actual := Actual + 'ERROR: ' + S.LastError + #10;
        rrLimit: Actual := Actual + 'LIMIT: ' + S.LastError + #10;
        rrBreak: Actual := Actual + 'BREAK' + #10;
        rrHalt: Actual := Actual + 'HALT ' + IntToStr(S.ExitCode) + #10;
      end;
    end;
    Result := Actual = Expected;
    if not Result then
    begin
      WriteLn('FAIL ', Base, ':');
      WriteLn('  expected: ', StringReplace(Expected, #10, '\n', [rfReplaceAll]));
      WriteLn('  actual:   ', StringReplace(Actual, #10, '\n', [rfReplaceAll]));
    end;
  finally
    Lines.Free;
    S.Free;
    Files.Free;
    Term.Free;
  end;
end;

var
  Dir, Only: string;
  SR: TSearchRec;
  Names: TStringList;
  I, Pass, Fail: Integer;
begin
  Dir := 'tests/cases';
  Only := '';
  if ParamCount >= 1 then Dir := ParamStr(1);
  if ParamCount >= 2 then Only := ParamStr(2);
  Names := TStringList.Create;
  Names.Sorted := True;
  if FindFirst(IncludeTrailingPathDelimiter(Dir) + '*.lua', faAnyFile, SR) = 0 then
  begin
    repeat Names.Add(ChangeFileExt(SR.Name, '')); until FindNext(SR) <> 0;
    FindClose(SR);
  end;
  Pass := 0; Fail := 0;
  for I := 0 to Names.Count - 1 do
  begin
    if (Only <> '') and (Names[I] <> Only) then Continue;
    {$IFDEF MKLUA_NOTHREADS}
    if FileExists(IncludeTrailingPathDelimiter(Dir) + Names[I] + '.threads') then begin WriteLn('skip ', Names[I], ' (needs threads)'); Continue; end;
    {$ENDIF}
    if RunCase(Dir, Names[I]) then Inc(Pass) else Inc(Fail);
  end;
  WriteLn(Pass, ' passed, ', Fail, ' failed');
  Names.Free;
  if Fail > 0 then Halt(1);
end.
