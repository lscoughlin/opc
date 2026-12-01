{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: streaming_vector_matrix_writer
notes:
  - this writes one canonical vector row at a time with bounded row memory
  - SQLite and bundle verification own passage identifier uniqueness checks
---
}
unit Opc.Vector.Matrix.Writer;

{$mode delphi}{$H+}

interface

uses
  SysUtils, Opc.Core.Types;

type
  TCanonicalVectorMatrixWriter = class
  private
    FPath: UTF8String;
    FDimensions: QWord;
    FExpectedRows: QWord;
    FRowsWritten: QWord;
    FFileDescriptor: LongInt;
    FOwnsFile: Boolean;
    FFinalized: Boolean;
    FFailed: Boolean;
    FFileIdentityKnown: Boolean;
    FFileDevice: QWord;
    FFileInode: QWord;
    FRowBuffer: TBytes;
    procedure RequireOpen;
    procedure CloseAndRemovePartial;
  public
    constructor Create(const APath: UTF8String; ADimensions,
      AExpectedRows: QWord);
    destructor Destroy; override;
    procedure AppendRow(const AVector: TSingleVector);
    procedure FinalizeMatrix;
    property RowsWritten: QWord read FRowsWritten;
    property ExpectedRows: QWord read FExpectedRows;
    property Dimensions: QWord read FDimensions;
  end;

implementation

uses
  BaseUnix, Math, Opc.Core.Checked, Opc.Core.Errors, Opc.Vector.Matrix;

function PosixFsync(AFileDescriptor: LongInt): LongInt; cdecl;
  external 'c' name 'fsync';

procedure RaiseInput(const AMessage: string);
begin
  raise EOpcCoreError.Create(cekInvalidArgument, AMessage);
end;

procedure EncodeSingleLE(AValue: Single; var ABytes: TBytes; AOffset: SizeInt);
var
  Bits: LongWord;
begin
  Move(AValue, Bits, SizeOf(Bits));
  ABytes[AOffset] := Byte(Bits and $ff);
  ABytes[AOffset + 1] := Byte((Bits shr 8) and $ff);
  ABytes[AOffset + 2] := Byte((Bits shr 16) and $ff);
  ABytes[AOffset + 3] := Byte((Bits shr 24) and $ff);
end;

constructor TCanonicalVectorMatrixWriter.Create(const APath: UTF8String;
  ADimensions, AExpectedRows: QWord);
var
  RowByteCount, TotalBytes: QWord;
  FileStat: Stat;
begin
  inherited Create;
  FFileDescriptor := -1;
  FOwnsFile := False;
  FFinalized := False;
  FFailed := False;
  FFileIdentityKnown := False;
  FRowsWritten := 0;
  FPath := APath;
  FDimensions := ADimensions;
  FExpectedRows := AExpectedRows;
  if (FPath = '') or (Pos(#0, string(FPath)) <> 0) then
    RaiseInput('Vector matrix path is empty or contains NUL');
  if FDimensions = 0 then RaiseInput('Vector matrix dimensions are zero');
  if FDimensions > QWord(High(SizeInt)) then
    raise EOpcCoreError.Create(cekArithmeticOverflow,
      'Vector dimensions exceed the supported array size');
  RowByteCount := CheckedMultiplyUInt64(FDimensions, 4,
    'Vector row byte count');
  if RowByteCount > QWord(High(SizeInt)) then
    raise EOpcCoreError.Create(cekArithmeticOverflow,
      'Vector row exceeds the supported array size');
  TotalBytes := CheckedVectorBytes(FExpectedRows, FDimensions, 4);
  if TotalBytes > QWord(High(Int64)) then
    raise EOpcCoreError.Create(cekArithmeticOverflow,
      'Vector matrix exceeds the supported stream size');
  SetLength(FRowBuffer, SizeInt(RowByteCount));
  FFileDescriptor := fpOpen(PChar(string(FPath)), O_CREAT or O_EXCL or O_WRONLY,
    &600);
  if FFileDescriptor < 0 then
    RaiseInput('Cannot reserve a new vector matrix output path');
  FOwnsFile := True;
  try
    if fpFStat(FFileDescriptor, FileStat) <> 0 then
      RaiseInput('Cannot inspect the reserved vector matrix output path');
    FFileDevice := FileStat.st_dev;
    FFileInode := FileStat.st_ino;
    FFileIdentityKnown := True;
  except
    { If identity inspection fails, safe cleanup cannot distinguish the
      reserved file from a replacement at the same path. }
    CloseAndRemovePartial;
    raise;
  end;
end;

destructor TCanonicalVectorMatrixWriter.Destroy;
begin
  if not FFinalized then CloseAndRemovePartial;
  inherited Destroy;
end;

procedure TCanonicalVectorMatrixWriter.RequireOpen;
begin
  if FFinalized or FFailed or (FFileDescriptor < 0) then
    raise EOpcCoreError.Create(cekInvariantViolation,
      'Vector matrix writer is not active');
end;

procedure TCanonicalVectorMatrixWriter.CloseAndRemovePartial;
var
  PathStat: Stat;
begin
  FFailed := True;
  if FFileDescriptor >= 0 then begin
    fpClose(FFileDescriptor);
    FFileDescriptor := -1;
  end;
  if FOwnsFile and FFileIdentityKnown then begin
    if (fpLStat(PChar(string(FPath)), PathStat) = 0) and
       (PathStat.st_dev = FFileDevice) and (PathStat.st_ino = FFileInode) then
      fpUnlink(PChar(string(FPath)));
  end;
  FOwnsFile := False;
end;

procedure TCanonicalVectorMatrixWriter.AppendRow(const AVector: TSingleVector);
var
  I, Offset, Written: SizeInt;
begin
  RequireOpen;
  try
    if FRowsWritten >= FExpectedRows then
      RaiseInput('Vector matrix has more rows than declared');
    ValidateUnitVector(AVector, FDimensions,
      'Vector row ' + UIntToStr(FRowsWritten), False);
    for I := 0 to High(AVector) do EncodeSingleLE(AVector[I], FRowBuffer, I * 4);
    Offset := 0;
    while Offset < Length(FRowBuffer) do begin
      Written := fpWrite(FFileDescriptor, FRowBuffer[Offset],
        Length(FRowBuffer) - Offset);
      if Written < 0 then begin
        if fpgeterrno = ESysEINTR then Continue;
        RaiseInput('Cannot write vector matrix row');
      end;
      if Written = 0 then RaiseInput('Vector matrix write made no progress');
      Inc(Offset, Written);
    end;
    Inc(FRowsWritten);
  except
    CloseAndRemovePartial;
    raise;
  end;
end;

procedure TCanonicalVectorMatrixWriter.FinalizeMatrix;
var
  Rc: LongInt;
  PathStat: Stat;
begin
  RequireOpen;
  try
    if FRowsWritten <> FExpectedRows then
      RaiseInput('Vector matrix row count differs from its declaration');
    if (fpLStat(PChar(string(FPath)), PathStat) <> 0) or
       (PathStat.st_dev <> FFileDevice) or
       (PathStat.st_ino <> FFileInode) then
      raise EOpcCoreError.Create(cekInvariantViolation,
        'Vector matrix output path no longer names the reserved file');
    Rc := PosixFsync(FFileDescriptor);
    if Rc <> 0 then RaiseInput('Cannot sync vector matrix output');
    Rc := fpClose(FFileDescriptor);
    FFileDescriptor := -1;
    if Rc <> 0 then RaiseInput('Cannot close vector matrix output');
    FFinalized := True;
    FOwnsFile := False;
  except
    CloseAndRemovePartial;
    raise;
  end;
end;

end.
