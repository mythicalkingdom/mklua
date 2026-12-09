{ SPDX-License-Identifier: GPL-3.0-or-later }
unit HostReg;
{ A registry of host commands for the embedded interpreters mkbasic (HOST$) and mkpascal (HostCall), shared by both.

  A script asks the program it runs in with one string: a command and its arguments.  Both languages keep strings to 255 characters, so a command
  does not hand back its answer: the registry keeps it and returns the NUMBER OF LINES it has; the script then asks for the lines:

     n = Call('msg.list 3 20')       the number of lines (records) of the answer
     Call('line 0')                  line 0 of a table: the names of the fields, separated by TAB;  'line 1' ... the records
     Call('field 1 from')            one value of record 1, by the name of the field
     Call('meta next')               a value of the whole answer
     Call('=user.get 0')             with = in front the first record (or the one value) comes back directly
     Call('arg 1') Call('argc')      the arguments of the script (the host fills ScriptArgs)
     Call('help')                    every command of every provider;  Call('host.list') the providers

  Providers (the program that embeds the interpreter, or any unit it uses) add commands with Add('weather', ...): the commands whose first word starts
  with "weather." go to that handler.  The handler fills a THostResult (Table / Row / Text / SetMeta) and says whether it worked; the registry does the rest, so
  every provider answers in the same way and a script reads them all with the same few calls.  Commands that no prefix matches go to the default
  provider (SetDefault), if there is one.  A prefix can be added once: a second Add for it is refused.

  The unit knows nothing of any BBS.  No dependency but the RTL. }

{$mode objfpc}{$H+}

interface

uses Classes, SysUtils, Math;

const
  HostLineMax = 250;                    { the longest line of a text answer; longer lines are cut into pieces }

type
  { the answer of the last command }
  THostResult = class
  private
    FLines: TStringList;                { line 0: the names of the fields of a table, or '' for text }
    FMeta: TStringList;
    FTable: Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Clear;
    { a table: the names of the fields, then one Row for each record }
    procedure Table(const Names: array of string);
    procedure Row(const Values: array of string);
    procedure TableTab(const Names: string);      { the same with the names (or values) already joined with TAB }
    procedure RowTab(const Values: string);
    { text: lines (a line end starts a new line, long lines are cut) }
    procedure Text(const S: string);
    procedure SetMeta(const Name, Value: string);
    function Count: Integer;                      { the lines, not counting line 0 }
    function Line(N: Integer; out Found: Boolean): string;
    function Field(N: Integer; const Name: string; out Err: string): string;
    function Meta(const Name: string): string;
    property IsTable: Boolean read FTable;
  end;

  { a handler of the commands with its prefix.  Verb is the first word of the command in lower case (weather.now), Args the other words (a word in double quotes is one
    word).  Fill Res and return True, or return False with the text of the error in Err. }
  THostHandler = function(const Verb: string; Args: TStrings; Res: THostResult; out Err: string): Boolean of object;

  THostRegistry = class
  private
    FProv: TStringList;                 { prefix -> THostProvider }
    FDefault: TObject;
    FRes: THostResult;
    FArgs: TStringList;
    function Run(const Verb: string; Args: TStrings; out Err: string): Boolean;
    procedure FillHelp;
  public
    constructor Create;
    destructor Destroy; override;
    { Prefix: lower case letters, digits and _ ; Desc: a line for host.list; Commands: the names of the commands (without the prefix, separated by blanks) for help }
    function Add(const Prefix, Desc, Commands: string; H: THostHandler): Boolean;
    procedure SetDefault(const Desc, Commands: string; H: THostHandler);
    function Has(const Prefix: string): Boolean;
    { run a command: Err = '' and the number of lines as text (or, with = in front, the first line), or Err = the text of the error }
    function Call(const Cmd: AnsiString; out Err: AnsiString): AnsiString;
    property Result: THostResult read FRes;
    property ScriptArgs: TStringList read FArgs;   { arg 0 is the name of the script, then its arguments }
  end;

{ the words of a command: the first (lower case) is the verb, a word in double quotes is one word }
procedure HostSplit(const S: string; out Verb: string; Args: TStrings);
{ a value for an answer: no TAB, no line end }
function HostPlain(const S: string): string;
function HostValidPrefix(const P: string): Boolean;

implementation

type
  THostProvider = class
    Prefix, Desc, Commands: string;
    Handler: THostHandler;
  end;

function HostPlain(const S: string): string;
var
  i: Integer;
begin
  Result := S;
  for i := 1 to Length(Result) do
    if Result[i] in [#9, #10, #13] then
      Result[i] := ' ';
end;

function HostValidPrefix(const P: string): Boolean;
var
  i: Integer;
begin
  Result := P <> '';
  for i := 1 to Length(P) do
    if not (P[i] in ['a'..'z', '0'..'9', '_']) then
      Result := False;
end;

procedure HostSplit(const S: string; out Verb: string; Args: TStrings);
var
  i: Integer;
  W: string;
  Quoted, Have: Boolean;
begin
  Verb := '';
  Args.Clear;
  W := '';
  Quoted := False;
  Have := False;
  for i := 1 to Length(S) + 1 do
  begin
    if (i > Length(S)) or ((S[i] = ' ') and not Quoted) then
    begin
      if Have then
      begin
        if Verb = '' then Verb := LowerCase(W) else Args.Add(W);
      end;
      W := '';
      Have := False;
    end
    else if S[i] = '"' then
    begin
      Quoted := not Quoted;
      Have := True;
    end
    else
    begin
      W := W + S[i];
      Have := True;
    end;
  end;
end;

function JoinTab(const V: array of string): string;
var
  i: Integer;
begin
  Result := '';
  for i := 0 to High(V) do
  begin
    if i > 0 then Result := Result + #9;
    Result := Result + HostPlain(V[i]);
  end;
end;

{ THostResult }

constructor THostResult.Create;
begin
  FLines := TStringList.Create;
  FMeta := TStringList.Create;
end;

destructor THostResult.Destroy;
begin
  FLines.Free;
  FMeta.Free;
  inherited Destroy;
end;

procedure THostResult.Clear;
begin
  FLines.Clear;
  FMeta.Clear;
  FTable := False;
end;

procedure THostResult.Table(const Names: array of string);
begin
  TableTab(JoinTab(Names));
end;

procedure THostResult.TableTab(const Names: string);
begin
  FLines.Clear;
  FTable := True;
  FLines.Add(Names);
end;

procedure THostResult.Row(const Values: array of string);
begin
  RowTab(JoinTab(Values));
end;

procedure THostResult.RowTab(const Values: string);
begin
  if FLines.Count = 0 then
    FLines.Add('');
  FLines.Add(Values);
end;

procedure THostResult.Text(const S: string);
var
  p, q: Integer;
  One: string;
begin
  FLines.Clear;
  FTable := False;
  FLines.Add('');
  p := 1;
  while p <= Length(S) do
  begin
    q := Pos(#10, Copy(S, p, Length(S)));
    if q = 0 then q := Length(S) - p + 2;
    One := HostPlain(Copy(S, p, q - 1));
    Inc(p, q);
    repeat
      FLines.Add(Copy(One, 1, HostLineMax));
      Delete(One, 1, HostLineMax);
    until One = '';
  end;
end;

procedure THostResult.SetMeta(const Name, Value: string);
begin
  FMeta.Values[Name] := HostPlain(Value);
end;

function THostResult.Count: Integer;
begin
  Result := FLines.Count - 1;
  if Result < 0 then Result := 0;
end;

function THostResult.Line(N: Integer; out Found: Boolean): string;
begin
  Found := (N >= 0) and (N < FLines.Count);
  if Found then Result := Copy(FLines[N], 1, 255) else Result := '';
end;

procedure SplitTab(const S: string; L: TStringList);
var
  i: Integer;
  W: string;
begin
  L.Clear;
  W := '';
  for i := 1 to Length(S) do
    if S[i] = #9 then
    begin
      L.Add(W);
      W := '';
    end
    else
      W := W + S[i];
  L.Add(W);
end;

function THostResult.Field(N: Integer; const Name: string; out Err: string): string;
var
  H, R: TStringList;
  i: Integer;
begin
  Result := '';
  Err := '';
  if (not FTable) or (N < 1) or (N >= FLines.Count) then
  begin
    Err := 'no such line';
    Exit;
  end;
  H := TStringList.Create;
  R := TStringList.Create;
  try
    SplitTab(FLines[0], H);
    SplitTab(FLines[N], R);
    for i := 0 to H.Count - 1 do
      if CompareText(H[i], Name) = 0 then
      begin
        if i < R.Count then Result := Copy(R[i], 1, 255);
        Exit;
      end;
    Err := 'no such field ' + Name;
  finally
    H.Free;
    R.Free;
  end;
end;

function THostResult.Meta(const Name: string): string;
begin
  Result := FMeta.Values[Name];
end;

{ THostRegistry }

constructor THostRegistry.Create;
begin
  FProv := TStringList.Create;
  FProv.CaseSensitive := True;
  FRes := THostResult.Create;
  FArgs := TStringList.Create;
end;

destructor THostRegistry.Destroy;
var
  i: Integer;
begin
  for i := 0 to FProv.Count - 1 do
    FProv.Objects[i].Free;
  FProv.Free;
  FDefault.Free;
  FRes.Free;
  FArgs.Free;
  inherited Destroy;
end;

function THostRegistry.Add(const Prefix, Desc, Commands: string; H: THostHandler): Boolean;
var
  P: THostProvider;
begin
  Result := False;
  if (not HostValidPrefix(Prefix)) or (Prefix = 'host') or (FProv.IndexOf(Prefix) >= 0) or (not Assigned(H)) then
    Exit;
  P := THostProvider.Create;
  P.Prefix := Prefix;
  P.Desc := Desc;
  P.Commands := Commands;
  P.Handler := H;
  FProv.AddObject(Prefix, P);
  Result := True;
end;

procedure THostRegistry.SetDefault(const Desc, Commands: string; H: THostHandler);
var
  P: THostProvider;
begin
  FDefault.Free;
  FDefault := nil;
  if not Assigned(H) then Exit;
  P := THostProvider.Create;
  P.Desc := Desc;
  P.Commands := Commands;
  P.Handler := H;
  FDefault := P;
end;

function THostRegistry.Has(const Prefix: string): Boolean;
begin
  Result := FProv.IndexOf(Prefix) >= 0;
end;

function THostRegistry.Run(const Verb: string; Args: TStrings; out Err: string): Boolean;
{ a command of a provider: its answer is kept in FRes }
var
  p, i: Integer;
  Prov: THostProvider;
begin
  Err := '';
  Prov := nil;
  p := Pos('.', Verb);
  if p > 1 then
  begin
    i := FProv.IndexOf(Copy(Verb, 1, p - 1));
    if i >= 0 then Prov := THostProvider(FProv.Objects[i]);
  end;
  if Prov = nil then Prov := THostProvider(FDefault);
  if Prov = nil then
  begin
    Err := 'unknown command ' + Verb;
    Exit(False);
  end;
  FRes.Clear;
  Result := Prov.Handler(Verb, Args, FRes, Err);
  if Result then
    Err := ''
  else
  begin
    if Err = '' then Err := 'the command ' + Verb + ' failed';
    FRes.Clear;
  end;
end;

procedure THostRegistry.FillHelp;
var
  i, k: Integer;
  P: THostProvider;
  W, All: string;
  L: TStringList;
begin
  L := TStringList.Create;
  try
    P := THostProvider(FDefault);
    for k := 0 to FProv.Count do
    begin
      if k = FProv.Count then
      begin
        P := THostProvider(FDefault);
        if P = nil then Break;
      end
      else
        P := THostProvider(FProv.Objects[k]);
      All := P.Commands;
      i := 1;
      while i <= Length(All) do
      begin
        W := '';
        while (i <= Length(All)) and (All[i] <> ' ') do
        begin
          W := W + All[i];
          Inc(i);
        end;
        Inc(i);
        if W <> '' then
          if (k < FProv.Count) and (Copy(W, 1, Length(P.Prefix) + 1) <> P.Prefix + '.') then
            L.Add(P.Prefix + '.' + W)
          else
            L.Add(W);
      end;
    end;
    FRes.Clear;
    FRes.Text(L.Text);
  finally
    L.Free;
  end;
end;

function THostRegistry.Call(const Cmd: AnsiString; out Err: AnsiString): AnsiString;
var
  C, Verb, E: string;
  Args: TStringList;
  Direct, Found: Boolean;
  n, k: Integer;
  P: THostProvider;

  function Count_: string;
  begin
    Result := IntToStr(FRes.Count);
  end;

begin
  Result := '';
  Err := '';
  C := Trim(Cmd);
  Direct := (C <> '') and (C[1] = '=');
  if Direct then C := Trim(Copy(C, 2, Length(C)));
  Args := TStringList.Create;
  try
    HostSplit(C, Verb, Args);
    if Verb = '' then
      Err := 'empty command'
    else if Verb = 'line' then
    begin
      if Args.Count < 1 then n := -1 else n := StrToIntDef(Args[0], -1);
      Result := FRes.Line(n, Found);
      if not Found then Err := 'no such line';
    end
    else if Verb = 'count' then
      Result := Count_
    else if Verb = 'field' then
    begin
      if Args.Count < 2 then
        Err := 'field needs a line number and a name'
      else
      begin
        Result := FRes.Field(StrToIntDef(Args[0], -1), Args[1], E);
        Err := E;
      end;
    end
    else if Verb = 'meta' then
    begin
      if Args.Count > 0 then Result := FRes.Meta(Args[0]);
    end
    else if Verb = 'argc' then
      Result := IntToStr(Max(0, FArgs.Count - 1))
    else if Verb = 'arg' then
    begin
      n := -1;
      if Args.Count > 0 then n := StrToIntDef(Args[0], -1);
      if (n >= 0) and (n < FArgs.Count) then Result := Copy(FArgs[n], 1, 255);
    end
    else if Verb = 'help' then
    begin
      FillHelp;
      Result := Count_;
    end
    else if Verb = 'host.list' then
    begin
      FRes.Clear;
      FRes.Table(['prefix', 'description', 'commands']);
      for k := 0 to FProv.Count - 1 do
      begin
        P := THostProvider(FProv.Objects[k]);
        FRes.Row([P.Prefix, P.Desc, P.Commands]);
      end;
      if FDefault <> nil then
        FRes.Row(['', THostProvider(FDefault).Desc, THostProvider(FDefault).Commands]);
      Result := Count_;
    end
    else
    begin
      if Run(Verb, Args, E) then
      begin
        if Direct then
        begin
          Result := FRes.Line(1, Found);
          if not Found then Result := '';
        end
        else
          Result := Count_;
      end
      else
        Err := E;
    end;
  finally
    Args.Free;
  end;
end;

end.
