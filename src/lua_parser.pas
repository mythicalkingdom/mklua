{ SPDX-License-Identifier: GPL-3.0-or-later }
unit lua_parser;
{ Recursive descent parser for Lua 5.4: source text -> the node tree of lua_interp, with every name already resolved
  (local slot, upvalue index or global). }
{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, lua_value, lua_lexer, lua_interp;

function CompileChunk(Interp: TLuaInterp; const Source: RawByteString; const ChunkName: string; HasEnv: Boolean = False): TLClosure;

implementation

const
  MaxChain = 5000;         // operators in a row at one level (a+b+c+...): left-leaning trees are evaluated and freed recursively; 20000 still fits 8 MB, 50000 does not
  MaxSyntaxLevels = 200;   // nested blocks and sub-expressions (real Lua: 200 C levels); deeper source would overflow the stack of the parser


type
  TFuncState = class
  public
    Parent: TFuncState;
    Proto: TFuncProto;
    Vars: TList;              // active local variables (TVarInfo), innermost last
    ScopeMarks: TList;        // Vars.Count at each block start
    UpVars: TList;            // TVarInfo each upvalue stands for
    EnvVar: TVarInfo;         // main chunk of load(..., env): its _ENV upvalue (index 0)
    NSlots: Integer;
    LoopDepth: Integer;
    constructor Create;
    destructor Destroy; override;
  end;

  TParser = class
  private
    Ip: TLuaInterp;
    Lex: TLexer;
    Tok: TToken;
    Ahead: TToken;
    HaveAhead: Boolean;
    Chunk: string;
    FS: TFuncState;
    Nest: Integer;                       // syntax nesting (blocks, expressions); the parser recurses, so it is limited like real Lua's 200 levels
    procedure Enter;
    procedure Advance;
    function PeekTok: TToken;
    procedure ErrAt(const Msg: string; ALine: Integer);
    function NearText(const T: TToken): string;
    procedure ErrNear(const Msg: string);
    procedure Expect(K: TTok);
    procedure ExpectMatch(K, Opener: TTok; OpenLine: Integer);
    function Accept(K: TTok): Boolean;
    function ExpectName: string;
    function Declare(const Name: string): TVarInfo;
    procedure OpenScope;
    procedure CloseScope;
    function FindLocal(S: TFuncState; const Name: string): TVarInfo;
    function ResolveUp(S: TFuncState; const Name: string; out V: TVarInfo): Integer;
    function NameExpr(const Name: string; ALine: Integer): TExpr;
    function StrConst(const S: RawByteString; ALine: Integer): TConstExpr;
    function ParseBlock(Closing: array of TTok): TBlockStmt;
    function ParseStatement(Blk: TBlockStmt): TStmt;
    function ParseIf: TStmt;
    function ParseWhile: TStmt;
    function ParseFor: TStmt;
    function ParseRepeat: TStmt;
    function ParseFunctionStat: TStmt;
    function ParseLocal: TStmt;
    function ParseReturn: TStmt;
    function ParseExprStat: TStmt;
    function ParseFuncBody(const Name: string; IsMethod: Boolean; ALine: Integer): TFuncExpr;
    function ParseExpr(Limit: Integer = 0): TExpr;
    function ParseSimple: TExpr;
    function ParsePrimary: TExpr;
    function ParseSuffixed: TExpr;
    function ParseTable: TExpr;
    function ParseArgs(Fn: TExpr; IsMeth: Boolean; const MName: RawByteString; ALine: Integer): TExpr;
    function ParseExprList: TExprList;
    function BlockOrEnd(Closing: array of TTok): Boolean;
  public
    constructor Create(AIp: TLuaInterp; const Source: RawByteString; const AChunk: string);
    destructor Destroy; override;
    function ParseMain(HasEnv: Boolean): TLClosure;
  end;

constructor TFuncState.Create;
begin
  inherited Create;
  Vars := TList.Create;
  ScopeMarks := TList.Create;
  UpVars := TList.Create;
end;

destructor TFuncState.Destroy;
begin
  Vars.Free;
  ScopeMarks.Free;
  UpVars.Free;
  inherited Destroy;
end;

constructor TParser.Create(AIp: TLuaInterp; const Source: RawByteString; const AChunk: string);
begin
  inherited Create;
  Ip := AIp;
  Chunk := AChunk;
  Lex := TLexer.Create(Source, AChunk);
  Advance;
end;

destructor TParser.Destroy;
begin
  Lex.Free;
  inherited Destroy;
end;

procedure TParser.Advance;
begin
  if HaveAhead then begin Tok := Ahead; HaveAhead := False; end
  else Tok := Lex.Next;
end;

function TParser.PeekTok: TToken;
begin
  if not HaveAhead then begin Ahead := Lex.Next; HaveAhead := True; end;
  Result := Ahead;
end;

procedure TParser.ErrAt(const Msg: string; ALine: Integer);
begin
  raise ELuaSyntax.CreateAt(Chunk, Msg, ALine);
end;

function TParser.NearText(const T: TToken): string;
begin
  case T.Kind of
    tkEOF: Result := '<eof>';
    tkName, tkString: Result := '''' + T.Text + '''';
    tkInt: Result := '''' + IntToStr(T.IntVal) + '''';
    tkFloat: Result := '''' + FormatFloat14(T.FloatVal) + '''';
  else
    Result := '''' + TokenText(T.Kind) + '''';
  end;
end;

procedure TParser.ErrNear(const Msg: string);
begin
  ErrAt(Msg + ' near ' + NearText(Tok), Tok.Line);
end;

procedure TParser.Expect(K: TTok);
begin
  if Tok.Kind <> K then ErrNear('''' + TokenText(K) + ''' expected');
  Advance;
end;

procedure TParser.ExpectMatch(K, Opener: TTok; OpenLine: Integer);
begin
  if Tok.Kind <> K then
  begin
    if OpenLine = Tok.Line then ErrNear('''' + TokenText(K) + ''' expected')
    else ErrNear('''' + TokenText(K) + ''' expected (to close ''' + TokenText(Opener) + ''' at line ' + IntToStr(OpenLine) + ')');
  end;
  Advance;
end;

function TParser.Accept(K: TTok): Boolean;
begin
  Result := Tok.Kind = K;
  if Result then Advance;
end;

function TParser.ExpectName: string;
begin
  if Tok.Kind <> tkName then ErrNear('<name> expected');
  Result := Tok.Text;
  Advance;
end;

{ ---------------- scopes ---------------- }

function TParser.Declare(const Name: string): TVarInfo;
begin
  Result := TVarInfo.Create;
  Result.Name := Name;
  Result.Slot := FS.NSlots;
  Inc(FS.NSlots);
  FS.Vars.Add(Result);
  { owned by the prototype's lifetime: kept alive in a list on the interpreter's heap-less side }
end;

procedure TParser.OpenScope;
begin
  FS.ScopeMarks.Add(Pointer(PtrInt(FS.Vars.Count)));
end;

procedure TParser.CloseScope;
var
  M: Integer;
begin
  M := PtrInt(FS.ScopeMarks[FS.ScopeMarks.Count - 1]);
  FS.ScopeMarks.Delete(FS.ScopeMarks.Count - 1);
  while FS.Vars.Count > M do FS.Vars.Delete(FS.Vars.Count - 1);
end;

function TParser.FindLocal(S: TFuncState; const Name: string): TVarInfo;
var
  I: Integer;
begin
  for I := S.Vars.Count - 1 downto 0 do
    if TVarInfo(S.Vars[I]).Name = Name then
    begin
      Result := TVarInfo(S.Vars[I]);
      Exit;
    end;
  Result := nil;
end;

function TParser.ResolveUp(S: TFuncState; const Name: string; out V: TVarInfo): Integer;
var
  PV: TVarInfo;
  PI, I, N: Integer;
begin
  Result := -1;
  V := nil;
  if S.Parent = nil then
  begin
    if (S.EnvVar <> nil) and (Name = '_ENV') then begin V := S.EnvVar; Result := 0; end;
    Exit;
  end;
  PV := FindLocal(S.Parent, Name);
  if PV <> nil then
  begin
    PV.Captured := True;
    for I := 0 to S.UpVars.Count - 1 do
      if TVarInfo(S.UpVars[I]) = PV then begin Result := I; V := PV; Exit; end;
    N := Length(S.Proto.Ups);
    SetLength(S.Proto.Ups, N + 1);
    S.Proto.Ups[N].FromParentLocal := True;
    S.Proto.Ups[N].Idx := PV.Slot;
    S.Proto.Ups[N].Name := Name;
    S.UpVars.Add(PV);
    Result := N;
    V := PV;
    Exit;
  end;
  PI := ResolveUp(S.Parent, Name, PV);
  if PI < 0 then Exit;
  for I := 0 to S.UpVars.Count - 1 do
    if TVarInfo(S.UpVars[I]) = PV then begin Result := I; V := PV; Exit; end;
  N := Length(S.Proto.Ups);
  SetLength(S.Proto.Ups, N + 1);
  S.Proto.Ups[N].FromParentLocal := False;
  S.Proto.Ups[N].Idx := PI;
  S.Proto.Ups[N].Name := Name;
  S.UpVars.Add(PV);
  Result := N;
  V := PV;
end;

function TParser.StrConst(const S: RawByteString; ALine: Integer): TConstExpr;
var
  I: Integer;
begin
  Result := TConstExpr.Create;
  Result.Line := ALine;
  if Ip.Interned = nil then
  begin
    Ip.Interned := TStringList.Create;
    Ip.Interned.Sorted := True;
    Ip.Interned.CaseSensitive := True;
    Ip.Interned.Duplicates := dupIgnore;
  end;
  if Ip.Interned.Find(S, I) then Result.V := MkStrObj(TLStr(Ip.Interned.Objects[I]))
  else
  begin
    Result.V := Ip.NewStr(S);
    Ip.Interned.AddObject(S, TLStr(Result.V.P));
  end;
end;

function TParser.NameExpr(const Name: string; ALine: Integer): TExpr;
var
  L: TVarInfo;
  U: Integer;
  V: TVarInfo;
  LE: TLocalExpr;
  UE: TUpExpr;
  GE: TGlobalExpr;
  EnvE: TExpr;
  IE: TIndexExpr;
begin
  L := FindLocal(FS, Name);
  if L <> nil then
  begin
    LE := TLocalExpr.Create;
    LE.Line := ALine;
    LE.Info := L;
    Result := LE;
    Exit;
  end;
  U := ResolveUp(FS, Name, V);
  if U >= 0 then
  begin
    UE := TUpExpr.Create;
    UE.Line := ALine;
    UE.Idx := U;
    UE.Name := Name;
    Result := UE;
    Exit;
  end;
  if Name = '_ENV' then
  begin
    Result := TGlobalsExpr.Create;
    Result.Line := ALine;
    Exit;
  end;
  { a visible _ENV (a local, a parameter, or the upvalue of load's env argument) turns a global name into a field of it }
  EnvE := NameExpr('_ENV', ALine);
  if not (EnvE is TGlobalsExpr) then
  begin
    IE := TIndexExpr.Create;
    IE.Line := ALine;
    IE.Obj := EnvE;
    IE.IsEnvField := True;
    IE.Key := StrConst(Name, ALine);
    Result := IE;
    Exit;
  end;
  GE := TGlobalExpr.Create;
  GE.Line := ALine;
  GE.Name := Name;
  GE.Key := Ip.NewStr(Name);
  Result := GE;
end;

{ ---------------- blocks and statements ---------------- }

function TParser.BlockOrEnd(Closing: array of TTok): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(Closing) do
    if Tok.Kind = Closing[I] then begin Result := True; Exit; end;
end;

procedure TParser.Enter;
begin
  Inc(Nest);
  if Nest > MaxSyntaxLevels then ErrNear('chunk has too many syntax levels');
end;

function TParser.ParseBlock(Closing: array of TTok): TBlockStmt;
var
  S: TStmt;
  CS: TCloseStmt;
  N: Integer;
begin
  Enter;
  Result := TBlockStmt.Create;
  Result.Line := Tok.Line;
  while not (BlockOrEnd(Closing) or (Tok.Kind = tkEOF)) do
  begin
    if Tok.Kind = tkReturn then
    begin
      S := ParseReturn;
      N := Length(Result.Stmts);
      SetLength(Result.Stmts, N + 1);
      Result.Stmts[N] := S;
      Break;
    end;
    S := ParseStatement(Result);
    if S <> nil then
    begin
      if (S is TLocalStmt) and (TLocalStmt(S).CloseVar <> nil) then
      begin
        CS := TCloseStmt.Create;
        CS.Line := S.Line;
        CS.Decl := TLocalStmt(S);
        CS.Rest := ParseBlock(Closing);
        S := CS;
      end;
      N := Length(Result.Stmts);
      SetLength(Result.Stmts, N + 1);
      Result.Stmts[N] := S;
      if S is TCloseStmt then Break;
    end;
  end;
  Dec(Nest);
end;

function TParser.ParseStatement(Blk: TBlockStmt): TStmt;
var
  L: Integer;
  Nm: string;
  G: TGotoStmt;
  N: Integer;
begin
  L := Tok.Line;
  case Tok.Kind of
    tkSemi: begin Advance; Result := nil; end;
    tkIf: Result := ParseIf;
    tkWhile: Result := ParseWhile;
    tkDo:
      begin
        Advance;
        OpenScope;
        N := FS.NSlots;
        Result := ParseBlock([tkEnd]);
        TBlockStmt(Result).ClearLo := N;
        TBlockStmt(Result).ClearHi := FS.NSlots;
        CloseScope;
        ExpectMatch(tkEnd, tkDo, L);
      end;
    tkFor: Result := ParseFor;
    tkRepeat: Result := ParseRepeat;
    tkFunction: Result := ParseFunctionStat;
    tkLocal: Result := ParseLocal;
    tkDColon:
      begin
        Advance;
        Nm := ExpectName;
        Expect(tkDColon);
        N := Length(Blk.LabelNames);
        SetLength(Blk.LabelNames, N + 1);
        SetLength(Blk.LabelPos, N + 1);
        Blk.LabelNames[N] := Nm;
        Blk.LabelPos[N] := Length(Blk.Stmts);
        Result := nil;
      end;
    tkBreak:
      begin
        if FS.LoopDepth = 0 then ErrAt('break outside a loop at line ' + IntToStr(L), L);
        Advance;
        Result := TBreakStmt.Create;
      end;
    tkGoto:
      begin
        Advance;
        G := TGotoStmt.Create;
        G.LabelName := ExpectName;
        Result := G;
      end;
  else
    Result := ParseExprStat;
  end;
  if Result <> nil then Result.Line := L;
end;

function TParser.ParseIf: TStmt;
var
  S: TIfStmt;
  L, N: Integer;
begin
  L := Tok.Line;
  S := TIfStmt.Create;
  Result := S;
  repeat
    Advance;      // if / elseif
    N := Length(S.Conds);
    SetLength(S.Conds, N + 1);
    SetLength(S.Blocks, N + 1);
    S.Conds[N] := ParseExpr;
    Expect(tkThen);
    OpenScope;
    S.Blocks[N] := ParseBlock([tkElseif, tkElse, tkEnd]);
    CloseScope;
  until Tok.Kind <> tkElseif;
  if Tok.Kind = tkElse then
  begin
    Advance;
    OpenScope;
    S.ElseBlock := ParseBlock([tkEnd]);
    CloseScope;
  end;
  ExpectMatch(tkEnd, tkIf, L);
end;

function TParser.ParseWhile: TStmt;
var
  S: TWhileStmt;
  L: Integer;
begin
  L := Tok.Line;
  Advance;
  S := TWhileStmt.Create;
  S.Cond := ParseExpr;
  Expect(tkDo);
  OpenScope;
  Inc(FS.LoopDepth);
  S.Body := ParseBlock([tkEnd]);
  Dec(FS.LoopDepth);
  CloseScope;
  ExpectMatch(tkEnd, tkWhile, L);
  Result := S;
end;

function TParser.ParseRepeat: TStmt;
var
  S: TRepeatStmt;
  L: Integer;
begin
  L := Tok.Line;
  Advance;
  S := TRepeatStmt.Create;
  OpenScope;
  Inc(FS.LoopDepth);
  S.Body := ParseBlock([tkUntil]);
  Dec(FS.LoopDepth);
  ExpectMatch(tkUntil, tkRepeat, L);
  S.Cond := ParseExpr;      // sees the locals of the body
  CloseScope;
  Result := S;
end;

function TParser.ParseFor: TStmt;
var
  L, N: Integer;
  N1: string;
  NF: TNumForStmt;
  GF: TGenForStmt;
  Names: array of string;
  I: Integer;
begin
  L := Tok.Line;
  Advance;
  N1 := ExpectName;
  if Tok.Kind = tkAssign then
  begin
    Advance;
    NF := TNumForStmt.Create;
    NF.Start := ParseExpr;
    Expect(tkComma);
    NF.Stop := ParseExpr;
    if Accept(tkComma) then NF.Step := ParseExpr;
    Expect(tkDo);
    OpenScope;
    NF.Var_ := Declare(N1);
    Inc(FS.LoopDepth);
    NF.Body := ParseBlock([tkEnd]);
    Dec(FS.LoopDepth);
    CloseScope;
    ExpectMatch(tkEnd, tkFor, L);
    Result := NF;
    Exit;
  end;
  SetLength(Names, 1);
  Names[0] := N1;
  while Accept(tkComma) do
  begin
    N := Length(Names);
    SetLength(Names, N + 1);
    Names[N] := ExpectName;
  end;
  Expect(tkIn);
  GF := TGenForStmt.Create;
  GF.Exprs := ParseExprList;
  Expect(tkDo);
  OpenScope;
  SetLength(GF.Vars, Length(Names));
  for I := 0 to High(Names) do GF.Vars[I] := Declare(Names[I]);
  Inc(FS.LoopDepth);
  GF.Body := ParseBlock([tkEnd]);
  Dec(FS.LoopDepth);
  CloseScope;
  ExpectMatch(tkEnd, tkFor, L);
  Result := GF;
end;

function TParser.ParseFunctionStat: TStmt;
var
  L: Integer;
  Nm: string;
  Full: string;
  Target: TExpr;
  IsMeth: Boolean;
  Fn: TFuncExpr;
  A: TAssignStmt;
  IE: TIndexExpr;
  KeyName: string;
  KL: Integer;
begin
  L := Tok.Line;
  Advance;
  Nm := ExpectName;
  Full := Nm;
  Target := NameExpr(Nm, L);
  IsMeth := False;
  while Tok.Kind in [tkDot, tkColon] do
  begin
    IsMeth := Tok.Kind = tkColon;
    Advance;
    KL := Tok.Line;
    KeyName := ExpectName;
    IE := TIndexExpr.Create;
    IE.Line := KL;
    IE.Obj := Target;
    IE.Key := StrConst(KeyName, KL);
    Target := IE;
    if IsMeth then Full := Full + ':' + KeyName else Full := Full + '.' + KeyName;
    if IsMeth then Break;
  end;
  Fn := ParseFuncBody(Full, IsMeth, L);
  A := TAssignStmt.Create;
  SetLength(A.Targets, 1);
  SetLength(A.Exprs, 1);
  A.Targets[0] := Target;
  A.Exprs[0] := Fn;
  Result := A;
end;

function TParser.ParseLocal: TStmt;
var
  L, N: Integer;
  Nm, Attr: string;
  LF: TLocalFuncStmt;
  LS: TLocalStmt;
  Names: array of string;
  Attrs: array of string;
  I: Integer;
begin
  L := Tok.Line;
  Advance;
  if Tok.Kind = tkFunction then
  begin
    Advance;
    Nm := ExpectName;
    LF := TLocalFuncStmt.Create;
    LF.Info := Declare(Nm);
    LF.Fn := ParseFuncBody(Nm, False, L);
    Result := LF;
    Exit;
  end;
  LS := TLocalStmt.Create;
  repeat
    Nm := ExpectName;
    Attr := '';
    if Accept(tkLt) then
    begin
      Attr := ExpectName;
      if (Attr <> 'const') and (Attr <> 'close') then ErrAt('unknown attribute ''' + Attr + '''', Tok.Line);
      Expect(tkGt);
    end;
    N := Length(Names);
    SetLength(Names, N + 1);
    SetLength(Attrs, N + 1);
    Names[N] := Nm;
    Attrs[N] := Attr;
  until not Accept(tkComma);
  if Accept(tkAssign) then LS.Exprs := ParseExprList;
  { the new locals come into scope after the expressions }
  SetLength(LS.Vars, Length(Names));
  for I := 0 to High(Names) do
  begin
    LS.Vars[I] := Declare(Names[I]);
    LS.Vars[I].IsConst := Attrs[I] <> '';
    if Attrs[I] = 'close' then
    begin
      if LS.CloseVar <> nil then ErrAt('multiple to-be-closed variables in local list', L);
      LS.CloseVar := LS.Vars[I];
    end;
  end;
  Result := LS;
end;

function TParser.ParseReturn: TStmt;
var
  R: TReturnStmt;
begin
  R := TReturnStmt.Create;
  R.Line := Tok.Line;
  Advance;
  if not (BlockOrEnd([tkEnd, tkElse, tkElseif, tkUntil]) or (Tok.Kind in [tkEOF, tkSemi])) then
    R.Exprs := ParseExprList;
  Accept(tkSemi);
  if not (BlockOrEnd([tkEnd, tkElse, tkElseif, tkUntil]) or (Tok.Kind = tkEOF)) then
    ErrNear('<eof> expected');
  Result := R;
end;

function TParser.ParseExprStat: TStmt;
var
  E: TExpr;
  A: TAssignStmt;
  ES: TExprStmt;
  N: Integer;
  V: TVarInfo;

  procedure CheckTarget(T: TExpr);
  begin
    if not ((T is TLocalExpr) or (T is TUpExpr) or (T is TGlobalExpr) or (T is TIndexExpr)) then
      ErrNear('syntax error');
    if T is TLocalExpr then
    begin
      if TLocalExpr(T).Info.IsConst then
        ErrAt('attempt to assign to const variable ''' + TLocalExpr(T).Info.Name + '''', Tok.Line);
    end
    else if T is TUpExpr then
    begin
      ResolveUp(FS, TUpExpr(T).Name, V);
      if (V <> nil) and V.IsConst then
        ErrAt('attempt to assign to const variable ''' + TUpExpr(T).Name + '''', Tok.Line);
    end;
  end;

begin
  E := ParseSuffixed;
  if (Tok.Kind = tkAssign) or (Tok.Kind = tkComma) then
  begin
    A := TAssignStmt.Create;
    SetLength(A.Targets, 1);
    A.Targets[0] := E;
    CheckTarget(E);
    while Accept(tkComma) do
    begin
      E := ParseSuffixed;
      CheckTarget(E);
      N := Length(A.Targets);
      SetLength(A.Targets, N + 1);
      A.Targets[N] := E;
    end;
    Expect(tkAssign);
    A.Exprs := ParseExprList;
    Result := A;
    Exit;
  end;
  if not (E is TCallExpr) then ErrNear('syntax error');
  ES := TExprStmt.Create;
  ES.E := E;
  Result := ES;
end;

{ ---------------- functions ---------------- }

function TParser.ParseFuncBody(const Name: string; IsMethod: Boolean; ALine: Integer): TFuncExpr;
var
  NS: TFuncState;
  P: TFuncProto;
  Params: array of TVarInfo;
  N: Integer;
  Saved: TFuncState;
  Body: TBlockStmt;
begin
  P := TFuncProto.Create;
  P.Name := Name;
  P.Chunk := Chunk;
  P.Line := ALine;
  NS := TFuncState.Create;
  NS.Proto := P;
  NS.Parent := FS;
  Saved := FS;
  FS := NS;
  try
    OpenScope;
    if IsMethod then
    begin
      SetLength(Params, 1);
      Params[0] := Declare('self');
    end;
    Expect(tkLParen);
    if Tok.Kind <> tkRParen then
    begin
      repeat
        if Tok.Kind = tkEllipsis then
        begin
          Advance;
          P.IsVararg := True;
          Break;
        end;
        N := Length(Params);
        SetLength(Params, N + 1);
        Params[N] := Declare(ExpectName);
      until not Accept(tkComma);
    end;
    Expect(tkRParen);
    SetLength(P.Params, Length(Params));
    for N := 0 to High(Params) do P.Params[N] := Params[N];
    Body := ParseBlock([tkEnd]);
    ExpectMatch(tkEnd, tkFunction, ALine);
    CloseScope;
    P.Body := Body;
    P.NSlots := NS.NSlots;
  finally
    FS := Saved;
    NS.Free;
  end;
  Result := TFuncExpr.Create;
  Result.Line := ALine;
  Result.Proto := P;
end;

{ ---------------- expressions ---------------- }

type
  TBinInfo = record
    Tok: TTok;
    Op: Integer;
    Left, Right: Integer;
  end;

const
  BinOps: array[0..20] of TBinInfo = (
    (Tok: tkOr; Op: OpOr; Left: 1; Right: 1),
    (Tok: tkAnd; Op: OpAnd; Left: 2; Right: 2),
    (Tok: tkLt; Op: OpLt; Left: 3; Right: 3),
    (Tok: tkGt; Op: OpGt; Left: 3; Right: 3),
    (Tok: tkLe; Op: OpLe; Left: 3; Right: 3),
    (Tok: tkGe; Op: OpGe; Left: 3; Right: 3),
    (Tok: tkNe; Op: OpNe; Left: 3; Right: 3),
    (Tok: tkEq; Op: OpEq; Left: 3; Right: 3),
    (Tok: tkPipe; Op: OpBor; Left: 4; Right: 4),
    (Tok: tkTilde; Op: OpBxor; Left: 5; Right: 5),
    (Tok: tkAmp; Op: OpBand; Left: 6; Right: 6),
    (Tok: tkShl; Op: OpShl; Left: 7; Right: 7),
    (Tok: tkShr; Op: OpShr; Left: 7; Right: 7),
    (Tok: tkConcat; Op: OpConcat; Left: 9; Right: 8),
    (Tok: tkPlus; Op: OpAdd; Left: 10; Right: 10),
    (Tok: tkMinus; Op: OpSub; Left: 10; Right: 10),
    (Tok: tkStar; Op: OpMul; Left: 11; Right: 11),
    (Tok: tkSlash; Op: OpDiv; Left: 11; Right: 11),
    (Tok: tkDSlash; Op: OpIDiv; Left: 11; Right: 11),
    (Tok: tkPercent; Op: OpMod; Left: 11; Right: 11),
    (Tok: tkCaret; Op: OpPow; Left: 14; Right: 13));

const
  UnaryPriority = 12;

function TParser.ParseExprList: TExprList;
var
  N: Integer;
begin
  SetLength(Result, 0);
  repeat
    N := Length(Result);
    SetLength(Result, N + 1);
    Result[N] := ParseExpr;
  until not Accept(tkComma);
end;

function TParser.ParseExpr(Limit: Integer): TExpr;
var
  Chain: Integer;
  I, L: Integer;
  Found: Boolean;
  B: TBinExpr;
  LG: TLogicExpr;
  U: TUnExpr;
  Op: Integer;
  Sub, Rhs: TExpr;
  C: TConstExpr;
  UOp: Integer;
  Info: TBinInfo;
begin
  Enter;
  Chain := 0;
  L := Tok.Line;
  UOp := -1;
  case Tok.Kind of
    tkNot: UOp := OpNot;
    tkMinus: UOp := OpNeg;
    tkHash: UOp := OpLen;
    tkTilde: UOp := OpBnot;
  end;
  if UOp >= 0 then
  begin
    Advance;
    Sub := ParseExpr(UnaryPriority);
    if (UOp = OpNeg) and (Sub is TConstExpr) and (TConstExpr(Sub).V.K = vkInt) then
    begin
      C := TConstExpr(Sub);
      C.V := MkInt(-C.V.I);
      Result := C;
    end
    else if (UOp = OpNeg) and (Sub is TConstExpr) and (TConstExpr(Sub).V.K = vkFloat) then
    begin
      C := TConstExpr(Sub);
      C.V := MkFloat(-C.V.N);
      Result := C;
    end
    else
    begin
      U := TUnExpr.Create;
      U.Line := L;
      U.Op := UOp;
      U.E := Sub;
      Result := U;
    end;
  end
  else
    Result := ParseSimple;
  while True do
  begin
    Found := False;
    for I := 0 to High(BinOps) do
      if BinOps[I].Tok = Tok.Kind then begin Info := BinOps[I]; Found := True; Break; end;
    if not Found or (Info.Left <= Limit) then Break;
    Inc(Chain);
    if Chain > MaxChain then ErrNear('chunk has too many syntax levels');
    Op := Info.Op;
    L := Tok.Line;
    Advance;
    Rhs := ParseExpr(Info.Right);
    if (Op = OpAnd) or (Op = OpOr) then
    begin
      LG := TLogicExpr.Create;
      LG.Line := L;
      LG.IsAnd := Op = OpAnd;
      LG.L := Result;
      LG.R := Rhs;
      Result := LG;
    end
    else
    begin
      B := TBinExpr.Create;
      B.Line := L;
      B.Op := Op;
      B.L := Result;
      B.R := Rhs;
      Result := B;
    end;
  end;
  Dec(Nest);
end;

function TParser.ParseSimple: TExpr;
var
  C: TConstExpr;
  V: TVarargExpr;
begin
  case Tok.Kind of
    tkInt: begin C := TConstExpr.Create; C.Line := Tok.Line; C.V := MkInt(Tok.IntVal); Advance; Result := C; end;
    tkFloat: begin C := TConstExpr.Create; C.Line := Tok.Line; C.V := MkFloat(Tok.FloatVal); Advance; Result := C; end;
    tkString: begin Result := StrConst(Tok.Text, Tok.Line); Advance; end;
    tkNil: begin C := TConstExpr.Create; C.Line := Tok.Line; C.V := NilValue; Advance; Result := C; end;
    tkTrue: begin C := TConstExpr.Create; C.Line := Tok.Line; C.V := MkBool(True); Advance; Result := C; end;
    tkFalse: begin C := TConstExpr.Create; C.Line := Tok.Line; C.V := MkBool(False); Advance; Result := C; end;
    tkEllipsis:
      begin
        if not FS.Proto.IsVararg then ErrNear('cannot use ''...'' outside a vararg function');
        V := TVarargExpr.Create;
        V.Line := Tok.Line;
        Advance;
        Result := V;
      end;
    tkLBrace: Result := ParseTable;
    tkFunction:
      begin
        C := nil;
        Result := nil;
        Advance;
        Result := ParseFuncBody('anonymous', False, Tok.Line);
      end;
  else
    Result := ParseSuffixed;
  end;
end;

function TParser.ParsePrimary: TExpr;
var
  L: Integer;
  P: TParenExpr;
  E: TExpr;
begin
  L := Tok.Line;
  case Tok.Kind of
    tkName:
      begin
        Result := NameExpr(Tok.Text, L);
        Advance;
      end;
    tkLParen:
      begin
        Advance;
        E := ParseExpr;
        ExpectMatch(tkRParen, tkLParen, L);
        if E.IsMulti then
        begin
          P := TParenExpr.Create;
          P.Line := L;
          P.E := E;
          Result := P;
        end
        else if (E is TLocalExpr) or (E is TUpExpr) or (E is TGlobalExpr) or (E is TIndexExpr) then
        begin
          { keep the parentheses: (a) is not assignable }
          P := TParenExpr.Create;
          P.Line := L;
          P.E := E;
          Result := P;
        end
        else
          Result := E;
      end;
  else
    ErrNear('unexpected symbol');
  end;
end;

function TParser.ParseSuffixed: TExpr;
var
  Chain: Integer;
  L: Integer;
  IE: TIndexExpr;
  K: TExpr;
  Nm: string;
begin
  Result := ParsePrimary;
  Chain := 0;
  while True do
  begin
    Inc(Chain);
    if Chain > MaxChain then ErrNear('chunk has too many syntax levels');   // a.b.c.d... and f()()(): the same recursion as a+b+c
    L := Tok.Line;
    case Tok.Kind of
      tkDot:
        begin
          Advance;
          Nm := ExpectName;
          IE := TIndexExpr.Create;
          IE.Line := L;
          IE.Obj := Result;
          IE.Key := StrConst(Nm, L);
          Result := IE;
        end;
      tkLBracket:
        begin
          Advance;
          K := ParseExpr;
          Expect(tkRBracket);
          IE := TIndexExpr.Create;
          IE.Line := L;
          IE.Obj := Result;
          IE.Key := K;
          Result := IE;
        end;
      tkColon:
        begin
          Advance;
          Nm := ExpectName;
          Result := ParseArgs(Result, True, Nm, L);
        end;
      tkLParen, tkString, tkLBrace:
        Result := ParseArgs(Result, False, '', L);
    else
      Exit;
    end;
  end;
end;

function TParser.ParseArgs(Fn: TExpr; IsMeth: Boolean; const MName: RawByteString; ALine: Integer): TExpr;
var
  C: TCallExpr;
  L: Integer;
  T: TExpr;
begin
  C := TCallExpr.Create;
  C.Line := ALine;
  C.Fn := Fn;
  C.IsMethod := IsMeth;
  if IsMeth then C.MethName := Ip.NewStr(MName);
  case Tok.Kind of
    tkString:
      begin
        SetLength(C.Args, 1);
        C.Args[0] := StrConst(Tok.Text, Tok.Line);
        Advance;
      end;
    tkLBrace:
      begin
        SetLength(C.Args, 1);
        C.Args[0] := ParseTable;
      end;
    tkLParen:
      begin
        L := Tok.Line;
        Advance;
        if Tok.Kind <> tkRParen then C.Args := ParseExprList;
        ExpectMatch(tkRParen, tkLParen, L);
      end;
  else
    ErrNear('function arguments expected');
  end;
  T := C;
  Result := T;
end;

function TParser.ParseTable: TExpr;
var
  T: TTableExpr;
  L, N: Integer;
  Item: TTableItem;
  Nm: string;
begin
  L := Tok.Line;
  Expect(tkLBrace);
  T := TTableExpr.Create;
  T.Line := L;
  while Tok.Kind <> tkRBrace do
  begin
    Item.Key := nil;
    if (Tok.Kind = tkName) and (PeekTok.Kind = tkAssign) then
    begin
      Nm := Tok.Text;
      Item.Key := StrConst(Nm, Tok.Line);
      Advance;
      Advance;
      Item.Val := ParseExpr;
    end
    else if Tok.Kind = tkLBracket then
    begin
      Advance;
      Item.Key := ParseExpr;
      Expect(tkRBracket);
      Expect(tkAssign);
      Item.Val := ParseExpr;
    end
    else
      Item.Val := ParseExpr;
    N := Length(T.Items);
    SetLength(T.Items, N + 1);
    T.Items[N] := Item;
    if not (Accept(tkComma) or Accept(tkSemi)) then Break;
  end;
  ExpectMatch(tkRBrace, tkLBrace, L);
  Result := T;
end;

function TParser.ParseMain(HasEnv: Boolean): TLClosure;
var
  P: TFuncProto;
  NS: TFuncState;
  Body: TBlockStmt;
begin
  P := TFuncProto.Create;
  P.Name := 'main chunk';
  P.Chunk := Chunk;
  P.IsVararg := True;
  NS := TFuncState.Create;
  NS.Proto := P;
  if HasEnv then
  begin
    NS.EnvVar := TVarInfo.Create;
    NS.EnvVar.Name := '_ENV';
    SetLength(P.Ups, 1);
    P.Ups[0].Name := '_ENV';
    NS.UpVars.Add(NS.EnvVar);
  end;
  FS := NS;
  try
    OpenScope;
    Body := ParseBlock([]);
    if Tok.Kind <> tkEOF then ErrNear('<eof> expected');
    CloseScope;
    P.Body := Body;
    P.NSlots := NS.NSlots;
  finally
    FS := nil;
    NS.Free;
  end;
  Result := TLClosure.Create;
  Result.Proto := P;
  Result.Name := 'main chunk';
  Ip.Heap.Add(Result, 64);
  if HasEnv then
  begin
    SetLength(Result.Ups, 1);
    Result.Ups[0] := TLCell.Create;
    Ip.Heap.Add(Result.Ups[0], 32);
  end;
end;

function CompileChunk(Interp: TLuaInterp; const Source: RawByteString; const ChunkName: string; HasEnv: Boolean): TLClosure;
var
  P: TParser;
begin
  P := nil;
  CurPool := Interp.Pool;
  Interp.Heap.Pinning := True;        // constants of the code live as long as the code (which is never freed early)
  try
    P := TParser.Create(Interp, Source, ChunkName);
    Result := P.ParseMain(HasEnv);
  finally
    Interp.Heap.Pinning := False;
    CurPool := nil;
    P.Free;
  end;
end;

end.
