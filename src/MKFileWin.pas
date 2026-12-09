{ SPDX-License-Identifier: GPL-3.0-or-later }
Unit MKFileWin;
{ MKFileWin - the Windows side of the low-level file calls of MKFile (mfFpOpen, mfFpStat, mfFpRename, ...).

  Only MKFile uses this unit, and only in a Windows build: on Linux MKFile calls BaseUnix directly and this unit is not compiled.
  It is a separate unit so that the Windows unit's names (DeleteFile, MoveFile, ...) do not hide the ones of SysUtils in MKFile.

  The routines keep the result convention of the Unix calls (0 = done, -1 = failed, handle >= 0), so the callers do not change.
  What Windows has no equivalent for is documented at the routine: modes and owners are not kept, links are not made. }

{$MODE OBJFPC}
{$H-}

Interface

{$IFNDEF WINDOWS}
{$ERROR MKFileWin is the Windows side of MKFile}
{$ENDIF}

Function wfOpen(Const N: String; Flags: LongInt): LongInt;
  { Flags are the Unix ones (O_RDONLY = 0, O_WRONLY = 1, O_RDWR = 2, O_CREAT = $40, O_EXCL = $80, O_TRUNC = $200, O_APPEND = $400);
    the others (O_NONBLOCK, O_NOCTTY) mean nothing here.  Shares reading and writing with other processes, as a Unix open does.
    O_APPEND positions at the end when opened, it is not atomic.  Returns the handle, or -1. }

Function wfStat(Const N: String; Var Mode: LongInt; Var Size, MTime: Int64; Var MTimeNs: LongInt): LongInt;
Function wfFileId(Const N: String; Var Dev, Ino: Int64): Boolean;
  { Mode = $4000 (folder) or $8000 (file), plus 0666 or 0444 (read-only), 0111 for a folder; MTime in seconds since 1970 (UTC) }

Function wfUnlink(Const N: String): LongInt;
Function wfRename(Const Old, New: String): LongInt;       { replaces an existing New, as rename does on Unix }
Function wfAccess(Const N: String; Mode: LongInt): LongInt;  { 0 = F_OK, 1 = X_OK, 2 = W_OK, 4 = R_OK }
Function wfMkDir(Const N: String): LongInt;
Function wfRmDir(Const N: String): LongInt;
Function wfChDir(Const N: String): LongInt;
Function wfChmod(Const N: String; Mode: LongInt): LongInt;   { only the owner-write bit is kept: it clears or sets the read-only attribute }
Function wfUtime(Const N: String; ATime, MTime: Int64): LongInt;

Implementation

Uses Windows;

Const
  UnixFirst = 116444736000000000;     { 1970-01-01 as a FILETIME (100 ns steps since 1601) }


Function ToWide(Const N: String): UnicodeString;
  Begin
  ToWide := UnicodeString(N);
  End;


Function wfOpen(Const N: String; Flags: LongInt): LongInt;
  Var
    Acc: DWORD;
    Disp: DWORD;
    H: THandle;

  Begin
  Case Flags And 3 Of
    1: Acc := GENERIC_WRITE;
    2: Acc := GENERIC_READ Or GENERIC_WRITE;
    Else Acc := GENERIC_READ;
    End;
  If (Flags And $40) <> 0 Then
    Begin
    If (Flags And $80) <> 0 Then
      Disp := CREATE_NEW
    Else If (Flags And $200) <> 0 Then
      Disp := CREATE_ALWAYS
    Else
      Disp := OPEN_ALWAYS;
    End
  Else If (Flags And $200) <> 0 Then
    Disp := TRUNCATE_EXISTING
  Else
    Disp := OPEN_EXISTING;
  H := CreateFileW(PWideChar(ToWide(N)), Acc, FILE_SHARE_READ Or FILE_SHARE_WRITE Or FILE_SHARE_DELETE, Nil, Disp, FILE_ATTRIBUTE_NORMAL, 0);
  If H = INVALID_HANDLE_VALUE Then
    wfOpen := -1
  Else
    Begin
    If (Flags And $400) <> 0 Then
      SetFilePointer(H, 0, Nil, FILE_END);
    wfOpen := LongInt(H);
    End;
  End;


Function wfFileId(Const N: String; Var Dev, Ino: Int64): Boolean;
  Var
    H: THandle;
    BI: BY_HANDLE_FILE_INFORMATION;

  Begin
  wfFileId := False;
  H := CreateFileW(PWideChar(ToWide(N)), 0, FILE_SHARE_READ Or FILE_SHARE_WRITE Or FILE_SHARE_DELETE, Nil, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, 0);
  If H = INVALID_HANDLE_VALUE Then
    Exit;
  If GetFileInformationByHandle(H, BI) Then
    Begin
    Dev := BI.dwVolumeSerialNumber;
    Ino := (Int64(BI.nFileIndexHigh) Shl 32) Or BI.nFileIndexLow;
    wfFileId := True;
    End;
  CloseHandle(H);
  End;


Function wfStat(Const N: String; Var Mode: LongInt; Var Size, MTime: Int64; Var MTimeNs: LongInt): LongInt;
  Var
    D: WIN32_FILE_ATTRIBUTE_DATA;
    T: Int64;

  Begin
  wfStat := -1;
  If Not GetFileAttributesExW(PWideChar(ToWide(N)), GetFileExInfoStandard, @D) Then
    Exit;
  If (D.dwFileAttributes And FILE_ATTRIBUTE_DIRECTORY) <> 0 Then
    Begin
    Mode := $4000 Or &755;
    Size := 0;
    End
  Else
    Begin
    If (D.dwFileAttributes And FILE_ATTRIBUTE_READONLY) <> 0 Then
      Mode := $8000 Or &444
    Else
      Mode := $8000 Or &666;
    Size := (Int64(D.nFileSizeHigh) Shl 32) Or D.nFileSizeLow;
    End;
  T := (Int64(D.ftLastWriteTime.dwHighDateTime) Shl 32) Or D.ftLastWriteTime.dwLowDateTime;
  If T < UnixFirst Then
    T := UnixFirst;
  MTime := (T - UnixFirst) Div 10000000;
  MTimeNs := LongInt(((T - UnixFirst) Mod 10000000) * 100);
  wfStat := 0;
  End;


Function Done(Ok: Boolean): LongInt;
  Begin
  If Ok Then
    Done := 0
  Else
    Done := -1;
  End;


Function wfUnlink(Const N: String): LongInt;
  Begin
  wfUnlink := Done(Windows.DeleteFileW(PWideChar(ToWide(N))));
  End;


Function wfRename(Const Old, New: String): LongInt;
  Begin
  wfRename := Done(MoveFileExW(PWideChar(ToWide(Old)), PWideChar(ToWide(New)), MOVEFILE_REPLACE_EXISTING Or MOVEFILE_COPY_ALLOWED));
  End;


Function wfAccess(Const N: String; Mode: LongInt): LongInt;
  Var
    A: DWORD;

  Begin
  wfAccess := -1;
  A := GetFileAttributesW(PWideChar(ToWide(N)));
  If A = INVALID_FILE_ATTRIBUTES Then
    Exit;
  If ((Mode And 2) <> 0) And ((A And FILE_ATTRIBUTE_READONLY) <> 0) And ((A And FILE_ATTRIBUTE_DIRECTORY) = 0) Then
    Exit;
  wfAccess := 0;
  End;


Function wfMkDir(Const N: String): LongInt;
  Begin
  wfMkDir := Done(CreateDirectoryW(PWideChar(ToWide(N)), Nil));
  End;


Function wfRmDir(Const N: String): LongInt;
  Begin
  wfRmDir := Done(RemoveDirectoryW(PWideChar(ToWide(N))));
  End;


Function wfChDir(Const N: String): LongInt;
  Begin
  wfChDir := Done(SetCurrentDirectoryW(PWideChar(ToWide(N))));
  End;


Function wfChmod(Const N: String; Mode: LongInt): LongInt;
  Var
    A: DWORD;

  Begin
  wfChmod := -1;
  A := GetFileAttributesW(PWideChar(ToWide(N)));
  If A = INVALID_FILE_ATTRIBUTES Then
    Exit;
  If (Mode And &200) = 0 Then
    A := A Or FILE_ATTRIBUTE_READONLY
  Else
    A := A And Not FILE_ATTRIBUTE_READONLY;
  If A = 0 Then
    A := FILE_ATTRIBUTE_NORMAL;
  wfChmod := Done(SetFileAttributesW(PWideChar(ToWide(N)), A));
  End;


Function wfUtime(Const N: String; ATime, MTime: Int64): LongInt;
  Var
    H: THandle;
    FA, FM: Int64;

  Begin
  wfUtime := -1;
  H := CreateFileW(PWideChar(ToWide(N)), FILE_WRITE_ATTRIBUTES, FILE_SHARE_READ Or FILE_SHARE_WRITE Or FILE_SHARE_DELETE, Nil, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, 0);
  If H = INVALID_HANDLE_VALUE Then
    Exit;
  FA := ATime * 10000000 + UnixFirst;
  FM := MTime * 10000000 + UnixFirst;
  wfUtime := Done(SetFileTime(H, Nil, PFileTime(@FA), PFileTime(@FM)));
  CloseHandle(H);
  End;


End.
