{ SPDX-License-Identifier: GPL-3.0-or-later }
unit lua_pack;
{ string.pack, string.unpack, string.packsize (port of the format handling of lstrlib.c). Native byte order is little endian. }
{$mode objfpc}{$H+}

interface

uses
  SysUtils, lua_value, lua_interp, lua_args;

procedure RegisterPack(L: TLuaInterp; T: TLTable);

implementation

type
  TKOption = (kInt, kUint, kFloat, kNumber, kDouble, kChar, kString, kZstr, kPadding, kPaddAlign, kNop);

  TFmt = record
    S: RawByteString;
    Pos: Integer;            // 1-based index of the next character
    Little: Boolean;
    MaxAlign: Integer;
    L: TLuaState;
    FnName: string;
  end;

const
  MaxIntSize = 16;

function Digit(C: Char): Boolean;
begin
  Result := (C >= '0') and (C <= '9');
end;

function GetNum(var H: TFmt; Df: Integer): Integer;
var
  A: Int64;
begin
  if (H.Pos > Length(H.S)) or not Digit(H.S[H.Pos]) then begin Result := Df; Exit; end;
  A := 0;
  repeat
    A := A * 10 + Ord(H.S[H.Pos]) - Ord('0');
    Inc(H.Pos);
  until (H.Pos > Length(H.S)) or not Digit(H.S[H.Pos]) or (A > (High(Integer) - 9) div 10);
  Result := A;
end;

function GetNumLimit(var H: TFmt; Df: Integer): Integer;
begin
  Result := GetNum(H, Df);
  if (Result > MaxIntSize) or (Result <= 0) then
    H.L.RuntimeError(Format('integral size (%d) out of limits [1,%d]', [Result, MaxIntSize]));
end;

function GetOption(var H: TFmt; out Size: Integer): TKOption;
var
  Opt: Char;
begin
  Opt := H.S[H.Pos];
  Inc(H.Pos);
  Size := 0;
  Result := kNop;
  case Opt of
    'b': begin Size := 1; Result := kInt; end;
    'B': begin Size := 1; Result := kUint; end;
    'h': begin Size := 2; Result := kInt; end;
    'H': begin Size := 2; Result := kUint; end;
    'l', 'j': begin Size := 8; Result := kInt; end;
    'L', 'J', 'T': begin Size := 8; Result := kUint; end;
    'f': begin Size := 4; Result := kFloat; end;
    'n': begin Size := 8; Result := kNumber; end;
    'd': begin Size := 8; Result := kDouble; end;
    'i': begin Size := GetNumLimit(H, 4); Result := kInt; end;
    'I': begin Size := GetNumLimit(H, 4); Result := kUint; end;
    's': begin Size := GetNumLimit(H, 8); Result := kString; end;
    'c':
      begin
        Size := GetNum(H, -1);
        if Size = -1 then H.L.RuntimeError('missing size for format option ''c''');
        Result := kChar;
      end;
    'z': Result := kZstr;
    'x': begin Size := 1; Result := kPadding; end;
    'X': Result := kPaddAlign;
    ' ': ;
    '<': H.Little := True;
    '>': H.Little := False;
    '=': H.Little := True;
    '!': H.MaxAlign := GetNumLimit(H, 8);
  else
    H.L.RuntimeError('invalid format option ''' + Opt + '''');
  end;
end;

function GetDetails(var H: TFmt; TotalSize: Int64; out Size, NToAlign: Integer; ArgNo: Integer): TKOption;
var
  Align: Integer;
begin
  Result := GetOption(H, Size);
  Align := Size;
  if Result = kPaddAlign then
  begin
    if H.Pos > Length(H.S) then ArgError(H.L, ArgNo, H.FnName, 'invalid next option for option ''X''');
    if (GetOption(H, Align) = kChar) or (Align = 0) then ArgError(H.L, ArgNo, H.FnName, 'invalid next option for option ''X''');
  end;
  if (Align <= 1) or (Result = kChar) then NToAlign := 0
  else
  begin
    if Align > H.MaxAlign then Align := H.MaxAlign;
    if (Align and (Align - 1)) <> 0 then ArgError(H.L, ArgNo, H.FnName, 'format asks for alignment not power of 2');
    NToAlign := (Align - Integer(TotalSize and (Align - 1))) and (Align - 1);
  end;
end;

procedure PackInt(var Buf: RawByteString; N: QWord; Size: Integer; Little, Neg: Boolean);
var
  I: Integer;
  B: Byte;
  Tmp: RawByteString;
begin
  SetLength(Tmp, Size);
  for I := 0 to Size - 1 do
  begin
    if I < 8 then B := Byte(N shr (8 * I))
    else if Neg then B := $FF
    else B := 0;
    if Little then Tmp[I + 1] := Char(B) else Tmp[Size - I] := Char(B);
  end;
  Buf := Buf + Tmp;
end;

function UnpackInt(L: TLuaState; const S: RawByteString; P, Size: Integer; Little, Signed: Boolean): Int64;
var
  I, Limit: Integer;
  Res: QWord;
  B: Byte;
  Mask: QWord;
begin
  Res := 0;
  if Size <= 8 then Limit := Size else Limit := 8;
  for I := Limit - 1 downto 0 do
  begin
    if Little then B := Byte(S[P + I]) else B := Byte(S[P + Size - 1 - I]);
    Res := (Res shl 8) or B;
  end;
  if Size < 8 then
  begin
    if Signed then
    begin
      Mask := QWord(1) shl (Size * 8 - 1);
      Res := (Res xor Mask) - Mask;
    end;
  end
  else if Size > 8 then
  begin
    if Signed and (Int64(Res) < 0) then Mask := $FF else Mask := 0;
    for I := Limit to Size - 1 do
    begin
      if Little then B := Byte(S[P + I]) else B := Byte(S[P + Size - 1 - I]);
      if B <> Mask then L.RuntimeError(Format('%d-byte integer does not fit into Lua Integer', [Size]));
    end;
  end;
  Result := Int64(Res);
end;

function StrPack(L: TLuaState; const A: TValArr): TValArr;
var
  H: TFmt;
  Buf, S: RawByteString;
  ArgNo, Size, NTo, I: Integer;
  Total: Int64;
  Opt: TKOption;
  N: Int64;
  D: Double;
  F: Single;
  Lim: Int64;
begin
  H.S := CheckStr(L, A, 0, 'pack');
  H.Pos := 1; H.Little := True; H.MaxAlign := 1; H.L := L; H.FnName := 'pack';
  Buf := '';
  ArgNo := 0;
  Total := 0;
  while H.Pos <= Length(H.S) do
  begin
    Opt := GetDetails(H, Total, Size, NTo, 0);
    Inc(Total, NTo + Size);
    for I := 1 to NTo do Buf := Buf + #0;
    Inc(ArgNo);
    case Opt of
      kInt:
        begin
          N := CheckInt(L, A, ArgNo, 'pack');
          if Size < 8 then
          begin
            Lim := Int64(1) shl (Size * 8 - 1);
            if not ((-Lim <= N) and (N < Lim)) then ArgError(L, ArgNo, 'pack', 'integer overflow');
          end;
          PackInt(Buf, QWord(N), Size, H.Little, N < 0);
        end;
      kUint:
        begin
          N := CheckInt(L, A, ArgNo, 'pack');
          if Size < 8 then
            if QWord(N) >= (QWord(1) shl (Size * 8)) then ArgError(L, ArgNo, 'pack', 'unsigned overflow');
          PackInt(Buf, QWord(N), Size, H.Little, False);
        end;
      kFloat:
        begin
          F := CheckNum(L, A, ArgNo, 'pack');
          PackInt(Buf, QWord(PCardinal(@F)^), 4, H.Little, False);
        end;
      kNumber, kDouble:
        begin
          D := CheckNum(L, A, ArgNo, 'pack');
          PackInt(Buf, PQWord(@D)^, 8, H.Little, False);
        end;
      kChar:
        begin
          S := CheckStr(L, A, ArgNo, 'pack');
          if Length(S) > Size then ArgError(L, ArgNo, 'pack', 'string longer than given size');
          Buf := Buf + S;
          for I := Length(S) + 1 to Size do Buf := Buf + #0;
        end;
      kString:
        begin
          S := CheckStr(L, A, ArgNo, 'pack');
          if (Size < 8) and (QWord(Length(S)) >= (QWord(1) shl (Size * 8))) then
            ArgError(L, ArgNo, 'pack', 'string length does not fit in given size');
          PackInt(Buf, QWord(Length(S)), Size, H.Little, False);
          Buf := Buf + S;
          Inc(Total, Length(S));
        end;
      kZstr:
        begin
          S := CheckStr(L, A, ArgNo, 'pack');
          if Pos(#0, S) > 0 then ArgError(L, ArgNo, 'pack', 'string contains zeros');
          Buf := Buf + S + #0;
          Inc(Total, Length(S) + 1);
        end;
      kPadding:
        begin
          Buf := Buf + #0;
          Dec(ArgNo);
        end;
      kPaddAlign, kNop: Dec(ArgNo);
    end;
  end;
  Result := [TLuaInterp(L).NewStr(Buf)];
end;

function StrPackSize(L: TLuaState; const A: TValArr): TValArr;
var
  H: TFmt;
  Size, NTo: Integer;
  Total: Int64;
  Opt: TKOption;
begin
  H.S := CheckStr(L, A, 0, 'packsize');
  H.Pos := 1; H.Little := True; H.MaxAlign := 1; H.L := L; H.FnName := 'packsize';
  Total := 0;
  while H.Pos <= Length(H.S) do
  begin
    Opt := GetDetails(H, Total, Size, NTo, 0);
    if (Opt = kString) or (Opt = kZstr) then ArgError(L, 0, 'packsize', 'variable-length format');
    Size := Size + NTo;
    if Total > $7FFFFFFF - Size then ArgError(L, 0, 'packsize', 'format result too large');
    Inc(Total, Size);
  end;
  Result := [MkInt(Total)];
end;

function StrUnpack(L: TLuaState; const A: TValArr): TValArr;
var
  H: TFmt;
  Data: RawByteString;
  Ld, Pos, Size, NTo, Len: Integer;
  Opt: TKOption;
  P: Int64;
  Res: TValArr;
  N: Integer;
  F: Single;
  D: Double;
  U: QWord;
  Ip: TLuaInterp;

  procedure Push(const V: TValue);
  begin
    SetLength(Res, N + 1);
    Res[N] := V;
    Inc(N);
  end;
begin
  Ip := TLuaInterp(L);
  H.S := CheckStr(L, A, 0, 'unpack');
  Data := CheckStr(L, A, 1, 'unpack');
  Ld := Length(Data);
  P := OptInt(L, A, 2, 1, 'unpack');
  if P < 0 then
  begin
    if -P > Ld then P := 1 else P := Ld + P + 1;
  end
  else if P = 0 then P := 1;
  Dec(P);
  if P > Ld then ArgError(L, 2, 'unpack', 'initial position out of string');
  Pos := Integer(P);
  H.Pos := 1; H.Little := True; H.MaxAlign := 1; H.L := L; H.FnName := 'unpack';
  N := 0;
  while H.Pos <= Length(H.S) do
  begin
    Opt := GetDetails(H, Pos, Size, NTo, 0);
    if Int64(NTo) + Size > Ld - Pos then ArgError(L, 1, 'unpack', 'data string too short');
    Inc(Pos, NTo);
    case Opt of
      kInt, kUint: Push(MkInt(UnpackInt(L, Data, Pos + 1, Size, H.Little, Opt = kInt)));
      kFloat:
        begin
          U := QWord(UnpackInt(L, Data, Pos + 1, 4, H.Little, False));
          PCardinal(@F)^ := Cardinal(U);
          Push(MkFloat(F));
        end;
      kNumber, kDouble:
        begin
          U := QWord(UnpackInt(L, Data, Pos + 1, 8, H.Little, False));
          PQWord(@D)^ := U;
          Push(MkFloat(D));
        end;
      kChar: Push(Ip.NewStr(Copy(Data, Pos + 1, Size)));
      kString:
        begin
          U := QWord(UnpackInt(L, Data, Pos + 1, Size, H.Little, False));
          if U > QWord(Ld - Pos - Size) then ArgError(L, 1, 'unpack', 'data string too short');
          Len := Integer(U);
          Push(Ip.NewStr(Copy(Data, Pos + Size + 1, Len)));
          Inc(Pos, Len);
        end;
      kZstr:
        begin
          Len := 0;
          while (Pos + Len < Ld) and (Data[Pos + Len + 1] <> #0) do Inc(Len);
          if Pos + Len >= Ld then ArgError(L, 1, 'unpack', 'unfinished string for format ''z''');
          Push(Ip.NewStr(Copy(Data, Pos + 1, Len)));
          Inc(Pos, Len + 1);
        end;
      kPaddAlign, kPadding, kNop: ;
    end;
    Inc(Pos, Size);
  end;
  Push(MkInt(Pos + 1));
  Result := Res;
end;

procedure RegisterPack(L: TLuaInterp; T: TLTable);
begin
  L.Reg(T, 'pack', @StrPack);
  L.Reg(T, 'unpack', @StrUnpack);
  L.Reg(T, 'packsize', @StrPackSize);
end;

end.
