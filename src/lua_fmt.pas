{ SPDX-License-Identifier: GPL-3.0-or-later }
unit lua_fmt;
{ Exact conversion of a Double to decimal text, like the C library's printf: the digits come from the exact binary
  value and are rounded half to even, so %.0f of 0.5 is "0" and %.14g of 0.1 is "0.1".  All routines take the absolute
  value; the caller handles the sign, nan and inf. }
{$mode objfpc}{$H+}

interface

function FmtFixed(N: Double; Prec: Integer): string;                       // %.{Prec}f
function FmtExp(N: Double; Prec: Integer; Upper: Boolean): string;           // %.{Prec}e
function FmtGen(N: Double; Prec: Integer; Alt, Upper: Boolean): string;      // %.{Prec}g
function FmtHexFloat(N: Double; Upper: Boolean): string;                     // %a

implementation

uses
  SysUtils;

type
  TDec = record
    D: string;        // significant digits, no leading zeros ('' for zero)
    E: Integer;       // value = 0.D * 10^E
  end;

procedure MulSmall(var A: array of Byte; var Len: Integer; M: Integer);
var
  I, C, V: Integer;
begin
  C := 0;
  for I := 0 to Len - 1 do
  begin
    V := A[I] * M + C;
    A[I] := V mod 10;
    C := V div 10;
  end;
  while C > 0 do begin A[Len] := C mod 10; C := C div 10; Inc(Len); end;
end;

function Exact(N: Double): TDec;
var
  Bits: QWord;
  Mant: QWord;
  Ex, I, Len, Shift: Integer;
  A: array of Byte;
  S: string;
begin
  Bits := PQWord(@N)^;
  Ex := Integer((Bits shr 52) and $7FF);
  Mant := Bits and QWord($FFFFFFFFFFFFF);
  if Ex = 0 then Ex := 1 else Mant := Mant or (QWord(1) shl 52);
  Ex := Ex - 1075;                       // value = Mant * 2^Ex
  if Mant = 0 then begin Result.D := ''; Result.E := 0; Exit; end;
  SetLength(A, 1500);
  FillChar(A[0], Length(A), 0);
  Len := 0;
  while Mant > 0 do begin A[Len] := Mant mod 10; Mant := Mant div 10; Inc(Len); end;
  Shift := 0;
  if Ex >= 0 then
    for I := 1 to Ex do MulSmall(A, Len, 2)
  else
  begin
    { Mant / 2^k = Mant * 5^k / 10^k }
    for I := 1 to -Ex do MulSmall(A, Len, 5);
    Shift := -Ex;
  end;
  SetLength(S, Len);
  for I := 0 to Len - 1 do S[Len - I] := Chr(48 + A[I]);
  { strip trailing zeros of the digit string, keeping track of the exponent }
  Result.E := Len - Shift;
  I := Length(S);
  while (I > 0) and (S[I] = '0') do Dec(I);
  Result.D := Copy(S, 1, I);
end;

{ keep the first Keep digits of V (Keep may be <= 0), rounding half to even }
procedure RoundTo(var V: TDec; Keep: Integer);
var
  Up: Boolean;
  I, C: Integer;
  Rest: string;
begin
  if V.D = '' then Exit;
  if Keep >= Length(V.D) then Exit;
  if Keep < 0 then begin V.D := ''; V.E := 0; Exit; end;
  Rest := Copy(V.D, Keep + 1, MaxInt);
  if Rest[1] > '5' then Up := True
  else if Rest[1] < '5' then Up := False
  else if Length(Rest) > 1 then Up := True                   // more than half
  else if Keep = 0 then Up := False                          // exactly half of one unit and the kept part is zero (even)
  else Up := Odd(Ord(V.D[Keep]) - 48);
  V.D := Copy(V.D, 1, Keep);
  if Up then
  begin
    I := Keep;
    C := 1;
    while (I >= 1) and (C = 1) do
    begin
      if V.D[I] = '9' then begin V.D[I] := '0'; Dec(I); end
      else begin V.D[I] := Chr(Ord(V.D[I]) + 1); C := 0; end;
    end;
    if C = 1 then begin V.D := '1' + V.D; Inc(V.E); if Keep = 0 then Keep := 1; end;
  end;
  if V.D = '' then begin V.E := 0; Exit; end;
  I := Length(V.D);
  while (I > 0) and (V.D[I] = '0') do Dec(I);
  V.D := Copy(V.D, 1, I);
  if V.D = '' then V.E := 0;
end;

function FmtFixed(N: Double; Prec: Integer): string;
var
  V: TDec;
  IntPart, Frac: string;
  I: Integer;

  function DigitAt(Pos: Integer): Char;   // Pos 1 = first digit of V.D
  begin
    if (Pos >= 1) and (Pos <= Length(V.D)) then Result := V.D[Pos] else Result := '0';
  end;

begin
  V := Exact(N);
  RoundTo(V, V.E + Prec);
  IntPart := '';
  if V.E <= 0 then IntPart := '0'
  else for I := 1 to V.E do IntPart := IntPart + DigitAt(I);
  Frac := '';
  for I := 1 to Prec do Frac := Frac + DigitAt(V.E + I);
  if Prec > 0 then Result := IntPart + '.' + Frac else Result := IntPart;
end;

function FmtExp(N: Double; Prec: Integer; Upper: Boolean): string;
var
  V: TDec;
  X, I: Integer;
  M: string;
begin
  V := Exact(N);
  RoundTo(V, Prec + 1);
  if V.D = '' then X := 0 else X := V.E - 1;
  M := '';
  for I := 1 to Prec + 1 do
    if I <= Length(V.D) then M := M + V.D[I] else M := M + '0';
  Result := M[1];
  if Prec > 0 then Result := Result + '.' + Copy(M, 2, Prec);
  if X < 0 then Result := Result + 'e-' + Format('%.2d', [-X]) else Result := Result + 'e+' + Format('%.2d', [X]);
  if Upper then Result := UpperCase(Result);
end;

function StripZeros(const S: string): string;
var
  P, E: Integer;
  Mant, Tail: string;
begin
  P := Pos('e', LowerCase(S));
  if P > 0 then begin Mant := Copy(S, 1, P - 1); Tail := Copy(S, P, MaxInt); end
  else begin Mant := S; Tail := ''; end;
  if Pos('.', Mant) > 0 then
  begin
    E := Length(Mant);
    while Mant[E] = '0' do Dec(E);
    if Mant[E] = '.' then Dec(E);
    Mant := Copy(Mant, 1, E);
  end;
  Result := Mant + Tail;
end;

function FmtGen(N: Double; Prec: Integer; Alt, Upper: Boolean): string;
var
  V: TDec;
  X: Integer;
begin
  if Prec = 0 then Prec := 1;
  V := Exact(N);
  RoundTo(V, Prec);
  if V.D = '' then X := 0 else X := V.E - 1;
  if (X < -4) or (X >= Prec) then
  begin
    Result := FmtExp(N, Prec - 1, Upper);
    if not Alt then Result := StripZeros(Result);
  end
  else
  begin
    Result := FmtFixed(N, Prec - 1 - X);
    if not Alt then Result := StripZeros(Result)
    else if Pos('.', Result) = 0 then Result := Result + '.';
  end;
end;

function FmtHexFloat(N: Double; Upper: Boolean): string;
var
  Bits, Mant: QWord;
  Ex: Integer;
  M: string;
  Lead: Char;
begin
  Bits := PQWord(@N)^;
  Ex := Integer((Bits shr 52) and $7FF);
  Mant := Bits and QWord($FFFFFFFFFFFFF);
  if (Ex = 0) and (Mant = 0) then begin Result := '0x0p+0'; if Upper then Result := UpperCase(Result); Exit; end;
  if Ex = 0 then begin Lead := '0'; Ex := -1022; end
  else begin Lead := '1'; Ex := Ex - 1023; end;
  M := LowerCase(IntToHex(Mant, 13));
  while (M <> '') and (M[Length(M)] = '0') do Delete(M, Length(M), 1);
  Result := '0x' + Lead;
  if M <> '' then Result := Result + '.' + M;
  if Ex < 0 then Result := Result + 'p-' + IntToStr(-Ex) else Result := Result + 'p+' + IntToStr(Ex);
  if Upper then Result := UpperCase(Result);
end;

end.
