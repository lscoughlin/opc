{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: vector_matrix_tests
notes:
  - this checks little-endian rows and canonical matrix validation
---
}
unit Vector.Matrix.Test;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  fpcunit, testregistry;

type
  TVectorMatrixTests = class(TTestCase)
  published
    procedure TestCanonicalLittleEndianRowsAndPassageMapping;
    procedure TestWriterRejectsInvalidRowsAndIDs;
    procedure TestWriterDoesNotReplaceExistingPath;
    procedure TestReaderRejectsCorruptMatrix;
    procedure TestReaderRejectsUnsupportedFormatVersion;
  end;

implementation

uses
  BaseUnix, Classes, Math, SysUtils, Unix, Core.TestDoubles, Opc.Core.Errors,
  Opc.Core.Types, Opc.Vector.Matrix;

function ReadBytes(const APath: string): TBytes;
var
  Stream: TFileStream;
begin
  Result := nil;
  Stream := TFileStream.Create(APath, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then Stream.ReadBuffer(Result[0], Length(Result));
  finally
    Stream.Free;
  end;
end;

function HexBytes(const ABytes: TBytes): string;
const
  Digits = '0123456789abcdef';
var
  I: SizeInt;
begin
  Result := '';
  for I := 0 to High(ABytes) do
    Result := Result + Digits[(ABytes[I] shr 4) + 1] + Digits[(ABytes[I] and $0f) + 1];
end;

procedure TVectorMatrixTests.TestCanonicalLittleEndianRowsAndPassageMapping;
var
  Artifact: TTemporaryArtifact;
  IDs: TPassageIDArray;
  Vectors: TEmbeddingBatch;
  Matrix: IVectorMatrix;
  Vector: TSingleVector;
  Bytes: TBytes;
  Path: string;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Path := Artifact.WriteUtf8('unused.txt', 'temporary');
    DeleteFile(Path);
    Path := IncludeTrailingPathDelimiter(Artifact.Directory) + 'vectors.f32';
    SetLength(IDs, 2);
    IDs[0] := 42;
    IDs[1] := 7;
    SetLength(Vectors, 2);
    SetLength(Vectors[0], 2);
    Vectors[0][0] := 1.0;
    Vectors[0][1] := 0.0;
    SetLength(Vectors[1], 2);
    Vectors[1][0] := 0.0;
    Vectors[1][1] := 1.0;
    WriteCanonicalVectorMatrix(UTF8String(Path), 2, IDs, Vectors);
    Bytes := ReadBytes(Path);
    AssertEquals('0000803f00000000000000000000803f', HexBytes(Bytes));
    Matrix := OpenVectorMatrix(UTF8String(Path), 2, IDs);
    AssertEquals(QWord(2), Matrix.Dimensions);
    AssertEquals(QWord(2), Matrix.Rows);
    AssertEquals(QWord(42), QWord(Matrix.PassageIDAt(0)));
    AssertEquals(QWord(1), Matrix.RowForPassageID(7));
    AssertEquals(QWord(0), Matrix.RowForPassageID(42));
    Matrix.ReadRowInto(1, Vector);
    AssertEquals(0.0, Vector[0], 0.000001);
    AssertEquals(1.0, Vector[1], 0.000001);
  finally
    Artifact.Free;
  end;
end;

procedure TVectorMatrixTests.TestWriterRejectsInvalidRowsAndIDs;
var
  Artifact: TTemporaryArtifact;
  IDs: TPassageIDArray;
  Vectors: TEmbeddingBatch;
  Path: string;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Path := IncludeTrailingPathDelimiter(Artifact.Directory) + 'invalid.f32';
    SetLength(IDs, 1);
    IDs[0] := 3;
    SetLength(Vectors, 1);
    SetLength(Vectors[0], 2);
    Vectors[0][0] := 1.0;
    Vectors[0][1] := 0.0;
    IDs[0] := 9;
    Vectors[0][0] := NaN;
    Raised := False;
    try WriteCanonicalVectorMatrix(UTF8String(Path), 2, IDs, Vectors);
    except on E: EOpcCoreError do Raised := True; end;
    AssertTrue('A non-finite vector is rejected', Raised);
    AssertFalse('A failed write removes its output', FileExists(Path));

    Vectors[0][0] := 1.0;
    Vectors[0][1] := 0.0;
    SetLength(IDs, 2);
    IDs[0] := 9;
    IDs[1] := 9;
    SetLength(Vectors, 2);
    Vectors[1] := Copy(Vectors[0]);
    Raised := False;
    try WriteCanonicalVectorMatrix(UTF8String(Path), 2, IDs, Vectors);
    except on E: EOpcCoreError do Raised := True; end;
    AssertTrue('Duplicate passage IDs are rejected', Raised);
  finally
    Artifact.Free;
  end;
end;

procedure TVectorMatrixTests.TestReaderRejectsCorruptMatrix;
var
  Artifact: TTemporaryArtifact;
  IDs: TPassageIDArray;
  Matrix: IVectorMatrix;
  Path: string;
  Stream: TFileStream;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Path := IncludeTrailingPathDelimiter(Artifact.Directory) + 'broken.f32';
    Stream := TFileStream.Create(Path, fmCreate);
    try
      Stream.WriteBuffer('bad', 3);
    finally
      Stream.Free;
    end;
    IDs := nil;
    SetLength(IDs, 1);
    IDs[0] := 10;
    Raised := False;
    try Matrix := OpenVectorMatrix(UTF8String(Path), 2, IDs);
    except on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt; end;
    AssertTrue('A truncated vector matrix is rejected as corrupt', Raised);
  finally
    Artifact.Free;
  end;
end;

procedure TVectorMatrixTests.TestWriterDoesNotReplaceExistingPath;
var
  Artifact: TTemporaryArtifact;
  IDs: TPassageIDArray;
  Vectors: TEmbeddingBatch;
  Path: string;
  Stream: TFileStream;
  Bytes: array[0..3] of Byte;
  Raised: Boolean;
  PathInfo: Stat;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Path := IncludeTrailingPathDelimiter(Artifact.Directory) + 'preserve.f32';
    Stream := TFileStream.Create(Path, fmCreate);
    try
      Bytes[0] := 1; Bytes[1] := 2; Bytes[2] := 3; Bytes[3] := 4;
      Stream.WriteBuffer(Bytes, SizeOf(Bytes));
    finally
      Stream.Free;
    end;
    SetLength(IDs, 1); IDs[0] := 1;
    SetLength(Vectors, 1); SetLength(Vectors[0], 2);
    Vectors[0][0] := 1.0; Vectors[0][1] := 0.0;
    Raised := False;
    try WriteCanonicalVectorMatrix(UTF8String(Path), 2, IDs, Vectors);
    except on E: EOpcCoreError do Raised := True; end;
    AssertTrue('The writer rejects an existing output path', Raised);
    AssertTrue('The existing file bytes remain unchanged',
      HexBytes(ReadBytes(Path)) = '01020304');
    DeleteFile(Path);
    AssertEquals(0, fpSymlink(PChar('missing-target'), PChar(Path)));
    Raised := False;
    try WriteCanonicalVectorMatrix(UTF8String(Path), 2, IDs, Vectors);
    except on E: EOpcCoreError do Raised := True; end;
    AssertTrue('The writer rejects a dangling symlink', Raised);
    AssertEquals(0, fpLStat(PChar(Path), PathInfo));
    DeleteFile(Path);
  finally
    Artifact.Free;
  end;
end;

procedure TVectorMatrixTests.TestReaderRejectsUnsupportedFormatVersion;
var
  Artifact: TTemporaryArtifact;
  IDs: TPassageIDArray;
  Vectors: TEmbeddingBatch;
  Matrix: IVectorMatrix;
  Path: string;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Path := IncludeTrailingPathDelimiter(Artifact.Directory) + 'version.f32';
    IDs := nil; Vectors := nil;
    WriteCanonicalVectorMatrix(UTF8String(Path), 2, IDs, Vectors);
    Raised := False;
    try Matrix := OpenVectorMatrix(UTF8String(Path), 2, IDs, nil, 2);
    except on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt; end;
    AssertTrue('Unsupported matrix versions fail as bundle corruption', Raised);
  finally
    Artifact.Free;
  end;
end;

initialization
  RegisterTest(TVectorMatrixTests);

end.
