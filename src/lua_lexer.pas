{ SPDX-License-Identifier: GPL-3.0-or-later }
unit lua_lexer;
{ Lua 5.4 tokenizer: names, keywords, numbers (decimal, hex, floats), short and long strings with escapes, comments. }
{$mode objfpc}{$H+}

interface

uses
  SysUtils, StrUtils, lua_value;

type
  TTok = (
    tkEOF, tkName, tkString, tkInt, tkFloat,
    // keywords
    tkAnd, tkBreak, tkDo, tkElse, tkElseif, tkEnd, tkFalse, tkFor, tkFunction, tkGoto, tkIf, tkIn,
    tkLocal, tkNil, tkNot, tkOr, tkRepeat, tkReturn, tkThen, tkTrue, tkUntil, tkWhile,
    // operators
    tkPlus, tkMinus, tkStar, tkSlash, tkDSlash, tkPercent, tkCaret, tkHash,
    tkAmp, tkTilde, tkPipe, tkShl, tkShr,
    tkEq, tkNe, tkLe, tkGe, tkLt, tkGt, tkAssign,
    tkLParen, tkRParen, tkLBrace, tkRBrace, tkLBracket, tkRBracket, tkDColon,
    tkSemi, tkColon, tkComma, tkDot, tkConcat, tkEllipsis);

  TToken = record
    Kind: TTok;
    Text: RawByteString;   // names and strings
    IntVal: Int64;
    FloatVal: Double;
    Line: Integer;
  end;

  ELuaSyntax = class(Exception)
  public
    Line: Integer;
    constructor CreateAt(const Chunk, Msg: string; ALine: Integer);
  end;

  TLexer = class
  private
    FSrc: RawByteString;
    FPos: Integer;
    FLine: Integer;
    FChunk: string;
    procedure Err(const Msg: string);
    function Peek(Off: Integer = 0): Char; inline;
    function LongBracketLevel: Integer;     // at '[': level of [==[ or -1
    function ReadLong(Level: Integer): RawByteString;
    function ReadString(Q: Char): RawByteString;
    procedure ReadNumber(var T: TToken);
    procedure Utf8Append(var S: RawByteString; Code: Int64);
  public
    constructor Create(const Source: RawByteString; const AChunk: string);
    function Next: TToken;
    property Line: Integer read FLine;
  end;

function TokenText(K: TTok): string;

implementation

const
  KeywordNames: array[tkAnd..tkWhile] of string = (
    'and', 'break', 'do', 'else', 'elseif', 'end', 'false', 'for', 'function', 'goto', 'if', 'in',
    'local', 'nil', 'not', 'or', 'repeat', 'return', 'then', 'true', 'until', 'while');

function TokenText(K: TTok): string;
begin
  case K of
    tkEOF: Result := '<eof>';
    tkName: Result := '<name>';
    tkString: Result := '<string>';
    tkInt: Result := '<integer>';
    tkFloat: Result := '<number>';
    tkAnd..tkWhile: Result := KeywordNames[K];
    tkPlus: Result := '+'; tkMinus: Result := '-'; tkStar: Result := '*'; tkSlash: Result := '/';
    tkDSlash: Result := '//'; tkPercent: Result := '%'; tkCaret: Result := '^'; tkHash: Result := '#';
    tkAmp: Result := '&'; tkTilde: Result := '~'; tkPipe: Result := '|'; tkShl: Result := '<<'; tkShr: Result := '>>';
    tkEq: Result := '=='; tkNe: Result := '~='; tkLe: Result := '<='; tkGe: Result := '>=';
    tkLt: Result := '<'; tkGt: Result := '>'; tkAssign: Result := '=';
    tkLParen: Result := '('; tkRParen: Result := ')'; tkLBrace: Result := '{'; tkRBrace: Result := '}';
    tkLBracket: Result := '['; tkRBracket: Result := ']'; tkDColon: Result := '::';
    tkSemi: Result := ';'; tkColon: Result := ':'; tkComma: Result := ','; tkDot: Result := '.';
    tkConcat: Result := '..'; tkEllipsis: Result := '...';
  else
    Result := '?';
  end;
end;

constructor ELuaSyntax.CreateAt(const Chunk, Msg: string; ALine: Integer);
begin
  inherited Create(Chunk + ':' + IntToStr(ALine) + ': ' + Msg);
  Line := ALine;
end;

constructor TLexer.Create(const Source: RawByteString; const AChunk: string);
begin
  inherited Create;
  FSrc := Source;
  FPos := 1;
  FLine := 1;
  FChunk := AChunk;
  { a first line starting with # is skipped (shebang) }
  if (Length(FSrc) > 0) and (FSrc[1] = '#') then
    while (FPos <= Length(FSrc)) and (FSrc[FPos] <> #10) do Inc(FPos);
end;

procedure TLexer.Err(const Msg: string);
begin
  raise ELuaSyntax.CreateAt(FChunk, Msg, FLine);
end;

function TLexer.Peek(Off: Integer): Char;
begin
  if FPos + Off <= Length(FSrc) then Result := FSrc[FPos + Off] else Result := #0;
end;

function TLexer.LongBracketLevel: Integer;
var
  P: Integer;
begin
  Result := -1;
  P := FPos + 1;
  Result := 0;
  while (P <= Length(FSrc)) and (FSrc[P] = '=') do begin Inc(Result); Inc(P); end;
  if (P > Length(FSrc)) or (FSrc[P] <> '[') then Result := -1;
end;

function TLexer.ReadLong(Level: Integer): RawByteString;
var
  Start, I: Integer;
  Closing: RawByteString;
  P: Integer;
begin
  { FPos at the first '[' }
  Inc(FPos, Level + 2);
  if Peek = #13 then begin Inc(FPos); if Peek = #10 then Inc(FPos); Inc(FLine); end
  else if Peek = #10 then begin Inc(FPos); if Peek = #13 then Inc(FPos); Inc(FLine); end;
  Closing := ']' + StringOfChar('=', Level) + ']';
  P := PosEx(Closing, FSrc, FPos);
  if P = 0 then Err('unfinished long string/comment');
  Start := FPos;
  Result := Copy(FSrc, Start, P - Start);
  for I := 1 to Length(Result) do if Result[I] = #10 then Inc(FLine);
  // normalise CRLF to LF
  if Pos(#13, Result) > 0 then
  begin
    Result := StringReplace(Result, #13#10, #10, [rfReplaceAll]);
    Result := StringReplace(Result, #13, #10, [rfReplaceAll]);
  end;
  FPos := P + Length(Closing);
end;

procedure TLexer.Utf8Append(var S: RawByteString; Code: Int64);
begin
  if Code < $80 then S := S + Chr(Code)
  else if Code < $800 then S := S + Chr($C0 or (Code shr 6)) + Chr($80 or (Code and $3F))
  else if Code < $10000 then S := S + Chr($E0 or (Code shr 12)) + Chr($80 or ((Code shr 6) and $3F)) + Chr($80 or (Code and $3F))
  else if Code < $200000 then S := S + Chr($F0 or (Code shr 18)) + Chr($80 or ((Code shr 12) and $3F)) + Chr($80 or ((Code shr 6) and $3F)) + Chr($80 or (Code and $3F))
  else if Code < $4000000 then S := S + Chr($F8 or (Code shr 24)) + Chr($80 or ((Code shr 18) and $3F)) + Chr($80 or ((Code shr 12) and $3F)) + Chr($80 or ((Code shr 6) and $3F)) + Chr($80 or (Code and $3F))
  else S := S + Chr($FC or (Code shr 30)) + Chr($80 or ((Code shr 24) and $3F)) + Chr($80 or ((Code shr 18) and $3F)) + Chr($80 or ((Code shr 12) and $3F)) + Chr($80 or ((Code shr 6) and $3F)) + Chr($80 or (Code and $3F));
end;

function TLexer.ReadString(Q: Char): RawByteString;
var
  C: Char;
  N, I, D: Integer;
  Code: Int64;
begin
  Result := '';
  Inc(FPos);
  while True do
  begin
    if FPos > Length(FSrc) then Err('unfinished string');
    C := FSrc[FPos];
    if C = Q then begin Inc(FPos); Exit; end;
    if C in [#10, #13] then Err('unfinished string');
    if C <> '\' then begin Result := Result + C; Inc(FPos); Continue; end;
    Inc(FPos);
    if FPos > Length(FSrc) then Err('unfinished string');
    C := FSrc[FPos];
    case C of
      'n': begin Result := Result + #10; Inc(FPos); end;
      't': begin Result := Result + #9; Inc(FPos); end;
      'r': begin Result := Result + #13; Inc(FPos); end;
      'a': begin Result := Result + #7; Inc(FPos); end;
      'b': begin Result := Result + #8; Inc(FPos); end;
      'f': begin Result := Result + #12; Inc(FPos); end;
      'v': begin Result := Result + #11; Inc(FPos); end;
      '\', '"', '''': begin Result := Result + C; Inc(FPos); end;
      #10, #13:
        begin
          Result := Result + #10;
          Inc(FPos);
          if (Peek in [#10, #13]) and (Peek <> C) then Inc(FPos);
          Inc(FLine);
        end;
      'x':
        begin
          Inc(FPos);
          N := 0;
          for I := 1 to 2 do
          begin
            D := Pos(UpCase(Peek), '0123456789ABCDEF') - 1;
            if (D < 0) or (Peek = #0) then Err('hexadecimal digit expected');
            N := N * 16 + D;
            Inc(FPos);
          end;
          Result := Result + Chr(N);
        end;
      'z':
        begin
          Inc(FPos);
          while (FPos <= Length(FSrc)) and (FSrc[FPos] in [' ', #9, #10, #11, #12, #13]) do
          begin
            if FSrc[FPos] = #10 then Inc(FLine);
            Inc(FPos);
          end;
        end;
      '0'..'9':
        begin
          N := 0;
          I := 0;
          while (I < 3) and (Peek in ['0'..'9']) do
          begin
            N := N * 10 + Ord(Peek) - 48;
            Inc(FPos); Inc(I);
          end;
          if N > 255 then Err('decimal escape too large');
          Result := Result + Chr(N);
        end;
      'u':
        begin
          Inc(FPos);
          if Peek <> '{' then Err('missing { in \u{xxxx}');
          Inc(FPos);
          Code := 0;
          while Peek <> '}' do
          begin
            D := Pos(UpCase(Peek), '0123456789ABCDEF') - 1;
            if (D < 0) or (Peek = #0) then Err('hexadecimal digit expected');
            Code := Code * 16 + D;
            if Code > $7FFFFFFF then Err('UTF-8 value too large');
            Inc(FPos);
          end;
          Inc(FPos);
          Utf8Append(Result, Code);
        end;
    else
      Err('invalid escape sequence ''\' + C + '''');
    end;
  end;
end;

procedure TLexer.ReadNumber(var T: TToken);
var
  Start: Integer;
  S: RawByteString;
  V: TValue;
  C: Char;
begin
  Start := FPos;
  if (Peek = '0') and (Peek(1) in ['x', 'X']) then
  begin
    Inc(FPos, 2);
    while True do
    begin
      C := Peek;
      if C in ['0'..'9', 'a'..'f', 'A'..'F', '.'] then Inc(FPos)
      else if C in ['p', 'P'] then
      begin
        Inc(FPos);
        if Peek in ['+', '-'] then Inc(FPos);
      end
      else Break;
    end;
  end
  else
  begin
    while True do
    begin
      C := Peek;
      if C in ['0'..'9', '.'] then Inc(FPos)
      else if C in ['e', 'E'] then
      begin
        Inc(FPos);
        if Peek in ['+', '-'] then Inc(FPos);
      end
      else Break;
    end;
  end;
  if Peek in ['a'..'z', 'A'..'Z', '_', '0'..'9'] then Err('malformed number near ''' + Copy(FSrc, Start, FPos - Start + 1) + '''');
  S := Copy(FSrc, Start, FPos - Start);
  if not StrToNumber(S, V) then Err('malformed number near ''' + S + '''');
  if V.K = vkInt then begin T.Kind := tkInt; T.IntVal := V.I; end
  else begin T.Kind := tkFloat; T.FloatVal := V.N; end;
end;

function TLexer.Next: TToken;
var
  C: Char;
  Start, L: Integer;
  Name: RawByteString;
  K: TTok;
begin
  Result.Text := '';
  Result.IntVal := 0;
  Result.FloatVal := 0;
  while True do
  begin
    C := Peek;
    if FPos > Length(FSrc) then begin Result.Kind := tkEOF; Result.Line := FLine; Exit; end;
    case C of
      #10: begin Inc(FLine); Inc(FPos); if Peek = #13 then Inc(FPos); end;
      #13: begin Inc(FLine); Inc(FPos); if Peek = #10 then Inc(FPos); end;
      ' ', #9, #11, #12: Inc(FPos);
      '-':
        if Peek(1) = '-' then
        begin
          Inc(FPos, 2);
          if Peek = '[' then
          begin
            L := LongBracketLevel;
            if L >= 0 then begin ReadLong(L); Continue; end;
          end;
          while (FPos <= Length(FSrc)) and not (FSrc[FPos] in [#10, #13]) do Inc(FPos);
        end
        else Break;
    else
      Break;
    end;
  end;
  Result.Line := FLine;
  C := Peek;
  case C of
    'a'..'z', 'A'..'Z', '_':
      begin
        Start := FPos;
        while Peek in ['a'..'z', 'A'..'Z', '_', '0'..'9'] do Inc(FPos);
        Name := Copy(FSrc, Start, FPos - Start);
        Result.Kind := tkName;
        Result.Text := Name;
        for K := Low(KeywordNames) to High(KeywordNames) do
          if KeywordNames[K] = Name then begin Result.Kind := K; Break; end;
      end;
    '0'..'9': ReadNumber(Result);
    '"', '''': begin Result.Kind := tkString; Result.Text := ReadString(C); end;
    '[':
      begin
        L := LongBracketLevel;
        if L >= 0 then begin Result.Kind := tkString; Result.Text := ReadLong(L); end
        else begin Result.Kind := tkLBracket; Inc(FPos); end;
      end;
    '+': begin Result.Kind := tkPlus; Inc(FPos); end;
    '-': begin Result.Kind := tkMinus; Inc(FPos); end;
    '*': begin Result.Kind := tkStar; Inc(FPos); end;
    '/': if Peek(1) = '/' then begin Result.Kind := tkDSlash; Inc(FPos, 2); end else begin Result.Kind := tkSlash; Inc(FPos); end;
    '%': begin Result.Kind := tkPercent; Inc(FPos); end;
    '^': begin Result.Kind := tkCaret; Inc(FPos); end;
    '#': begin Result.Kind := tkHash; Inc(FPos); end;
    '&': begin Result.Kind := tkAmp; Inc(FPos); end;
    '~': if Peek(1) = '=' then begin Result.Kind := tkNe; Inc(FPos, 2); end else begin Result.Kind := tkTilde; Inc(FPos); end;
    '|': begin Result.Kind := tkPipe; Inc(FPos); end;
    '<':
      if Peek(1) = '<' then begin Result.Kind := tkShl; Inc(FPos, 2); end
      else if Peek(1) = '=' then begin Result.Kind := tkLe; Inc(FPos, 2); end
      else begin Result.Kind := tkLt; Inc(FPos); end;
    '>':
      if Peek(1) = '>' then begin Result.Kind := tkShr; Inc(FPos, 2); end
      else if Peek(1) = '=' then begin Result.Kind := tkGe; Inc(FPos, 2); end
      else begin Result.Kind := tkGt; Inc(FPos); end;
    '=': if Peek(1) = '=' then begin Result.Kind := tkEq; Inc(FPos, 2); end else begin Result.Kind := tkAssign; Inc(FPos); end;
    '(': begin Result.Kind := tkLParen; Inc(FPos); end;
    ')': begin Result.Kind := tkRParen; Inc(FPos); end;
    '{': begin Result.Kind := tkLBrace; Inc(FPos); end;
    '}': begin Result.Kind := tkRBrace; Inc(FPos); end;
    ']': begin Result.Kind := tkRBracket; Inc(FPos); end;
    ';': begin Result.Kind := tkSemi; Inc(FPos); end;
    ':': if Peek(1) = ':' then begin Result.Kind := tkDColon; Inc(FPos, 2); end else begin Result.Kind := tkColon; Inc(FPos); end;
    ',': begin Result.Kind := tkComma; Inc(FPos); end;
    '.':
      if Peek(1) = '.' then
      begin
        if Peek(2) = '.' then begin Result.Kind := tkEllipsis; Inc(FPos, 3); end
        else begin Result.Kind := tkConcat; Inc(FPos, 2); end;
      end
      else if Peek(1) in ['0'..'9'] then ReadNumber(Result)
      else begin Result.Kind := tkDot; Inc(FPos); end;
  else
    Err('unexpected symbol near ''' + C + '''');
  end;
end;

end.
