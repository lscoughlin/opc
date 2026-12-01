{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: streaming_vector_matrix_writer_tests
notes:
  - this checks bounded row writes and partial-file cleanup
---
}
unit Vector.Matrix.Writer.Test;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  fpcunit, testregistry;

type
  TStreamingVectorMatrixTests = class(TTestCase)
  published
    procedure TestRowsWriteCanonicalLittleEndianAndOpen;
    procedure TestFinalizeRequiresExactRowCount;
    procedure TestExcessRowFailsAndRemovesPartialFile;
    procedure TestInvalidVectorFailsAndRemovesPartialFile;
    procedure TestExistingPathIsPreserved;
    procedure TestZeroRowsProduceAnEmptyMatrix;
    procedure TestFinalizeRejectsRenamedOutputAndPreservesReplacement;
  end;

implementation

uses
  Classes, SysUtils, Core.TestDoubles, Opc.Core.Errors, Opc.Core.Types,
  Opc.Vector.Matrix, Opc.Vector.Matrix.Writer;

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
    Result := Result + Digits[(ABytes[I] shr 4) + 1] +
      Digits[(ABytes[I] and $0f) + 1];
end;

function BytesAsText(const ABytes: TBytes): UTF8String;
var
  I: SizeInt;
begin
  SetLength(Result, Length(ABytes));
  for I := 0 to High(ABytes) do Result[I + 1] := AnsiChar(ABytes[I]);
end;

procedure TStreamingVectorMatrixTests.TestRowsWriteCanonicalLittleEndianAndOpen;
var
  Artifact: TTemporaryArtifact;
  Writer: TCanonicalVectorMatrixWriter;
  IDs: TPassageIDArray;
  Matrix: IVectorMatrix;
  Vector: TSingleVector;
  Path: string;
  Bytes: TBytes;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Path := IncludeTrailingPathDelimiter(Artifact.Directory) + 'stream.f32';
    Writer := TCanonicalVectorMatrixWriter.Create(UTF8String(Path), 2, 2);
    try
      AssertEquals(QWord(0), Writer.RowsWritten);
      Writer.AppendRow([1.0, 0.0]);
      Writer.AppendRow([0.0, 1.0]);
      AssertEquals(QWord(2), Writer.RowsWritten);
      Writer.FinalizeMatrix;
    finally
      Writer.Free;
    end;
    Bytes := ReadBytes(Path);
    AssertEquals('0000803f00000000000000000000803f', HexBytes(Bytes));
    SetLength(IDs, 2);
    IDs[0] := 42;
    IDs[1] := 7;
    Matrix := OpenVectorMatrix(UTF8String(Path), 2, IDs);
    AssertEquals(QWord(2), Matrix.Rows);
    AssertEquals(QWord(0), Matrix.RowForPassageID(42));
    AssertEquals(QWord(1), Matrix.RowForPassageID(7));
    Matrix.ReadRowInto(1, Vector);
    AssertEquals(0.0, Vector[0], 0.000001);
    AssertEquals(1.0, Vector[1], 0.000001);
  finally
    Artifact.Free;
  end;
end;

procedure TStreamingVectorMatrixTests.TestFinalizeRequiresExactRowCount;
var
  Artifact: TTemporaryArtifact;
  Writer: TCanonicalVectorMatrixWriter;
  Path: string;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Path := IncludeTrailingPathDelimiter(Artifact.Directory) + 'short.f32';
    Writer := TCanonicalVectorMatrixWriter.Create(UTF8String(Path), 2, 1);
    try
      Raised := False;
      try Writer.FinalizeMatrix;
      except on E: EOpcCoreError do Raised := True; end;
      AssertTrue('missing row is rejected', Raised);
      AssertFalse('failed finalization removes only its partial file',
        FileExists(Path));
    finally
      Writer.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

procedure TStreamingVectorMatrixTests.TestExcessRowFailsAndRemovesPartialFile;
var
  Artifact: TTemporaryArtifact;
  Writer: TCanonicalVectorMatrixWriter;
  Path: string;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Path := IncludeTrailingPathDelimiter(Artifact.Directory) + 'long.f32';
    Writer := TCanonicalVectorMatrixWriter.Create(UTF8String(Path), 2, 0);
    try
      Raised := False;
      try Writer.AppendRow([1.0, 0.0]);
      except on E: EOpcCoreError do Raised := True; end;
      AssertTrue('excess row is rejected', Raised);
      AssertFalse('failed append removes its partial file', FileExists(Path));
    finally
      Writer.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

procedure TStreamingVectorMatrixTests.TestInvalidVectorFailsAndRemovesPartialFile;
var
  Artifact: TTemporaryArtifact;
  Writer: TCanonicalVectorMatrixWriter;
  Path: string;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Path := IncludeTrailingPathDelimiter(Artifact.Directory) + 'invalid.f32';
    Writer := TCanonicalVectorMatrixWriter.Create(UTF8String(Path), 2, 1);
    try
      Raised := False;
      try Writer.AppendRow([1.0]);
      except on E: EOpcCoreError do Raised := True; end;
      AssertTrue('wrong vector dimension is rejected', Raised);
      AssertFalse('failed row removes its partial file', FileExists(Path));
    finally
      Writer.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

procedure TStreamingVectorMatrixTests.TestExistingPathIsPreserved;
var
  Artifact: TTemporaryArtifact;
  Writer: TCanonicalVectorMatrixWriter;
  Path: string;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Path := Artifact.WriteUtf8('keep.bin', 'old');
    Raised := False;
    try Writer := TCanonicalVectorMatrixWriter.Create(UTF8String(Path), 2, 0);
    except on E: EOpcCoreError do Raised := True; end;
    AssertTrue('existing output path is rejected', Raised);
    AssertEquals('existing output bytes remain unchanged', 'old',
      string(Artifact.ReadUtf8('keep.bin')));
  finally
    Artifact.Free;
  end;
end;

procedure TStreamingVectorMatrixTests.TestZeroRowsProduceAnEmptyMatrix;
var
  Artifact: TTemporaryArtifact;
  Writer: TCanonicalVectorMatrixWriter;
  Path: string;
  Bytes: TBytes;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Path := IncludeTrailingPathDelimiter(Artifact.Directory) + 'empty.f32';
    Writer := TCanonicalVectorMatrixWriter.Create(UTF8String(Path), 2, 0);
    try Writer.FinalizeMatrix;
    finally Writer.Free; end;
    Bytes := ReadBytes(Path);
    AssertEquals('empty matrix has zero bytes', 0, Length(Bytes));
  finally
    Artifact.Free;
  end;
end;

procedure TStreamingVectorMatrixTests.TestFinalizeRejectsRenamedOutputAndPreservesReplacement;
var
  Artifact: TTemporaryArtifact;
  Writer: TCanonicalVectorMatrixWriter;
  Path, MovedPath, ReplacementPath: string;
  Bytes: TBytes;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Path := IncludeTrailingPathDelimiter(Artifact.Directory) + 'replace.f32';
    MovedPath := IncludeTrailingPathDelimiter(Artifact.Directory) + 'moved.f32';
    ReplacementPath := Artifact.WriteUtf8('replacement.tmp', 'replacement');
    Writer := TCanonicalVectorMatrixWriter.Create(UTF8String(Path), 2, 1);
    try
      Writer.AppendRow([1.0, 0.0]);
      AssertTrue('reserved file is moved', RenameFile(Path, MovedPath));
      AssertTrue('replacement is installed', RenameFile(ReplacementPath, Path));
      Raised := False;
      try Writer.FinalizeMatrix;
      except on E: EOpcCoreError do Raised := True; end;
      AssertTrue('finalize rejects a changed output path', Raised);
      AssertTrue('replacement file remains present', FileExists(Path));
      Bytes := ReadBytes(Path);
      AssertEquals('replacement bytes remain unchanged', 'replacement',
        string(BytesAsText(Bytes)));
      AssertTrue('moved incomplete file is not reported as finalized',
        FileExists(MovedPath));
      DeleteFile(MovedPath);
    finally
      Writer.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

initialization
  RegisterTest(TStreamingVectorMatrixTests);

end.
