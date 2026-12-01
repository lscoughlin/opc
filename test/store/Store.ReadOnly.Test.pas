{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: sqlite_readonly_tests
notes:
  - this tests read-only enforcement and finalized sidecar cleanup
---
}
unit Store.ReadOnly.Test;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}
{$codepage utf8}

interface

uses
  fpcunit, testregistry;

type
  TStoreReadOnlyTests = class(TTestCase)
  published
    procedure TestReaderConnectionRejectsWrites;
    procedure TestFinalizedStoreHasNoSidecars;
  end;

implementation

uses
  SysUtils, Core.TestDoubles, Store.TestDoubles, Opc.Core.Types,
  Opc.Store.SQLite.API, Opc.Store.SQLite.Reader;

procedure TStoreReadOnlyTests.TestReaderConnectionRejectsWrites;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Document: TDocument;
  Chunks: TTestChunkArray;
  Passages: TPassageArray;
  Path: UTF8String;
  Database: ISQLiteDatabase;
  Raised: Boolean;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'readonly.sqlite');
    BuildSampleStore(SqlLib, Path, Document, Chunks, Passages);
    Database := OpenSQLiteDatabase(SqlLib, Path,
      SQLITE_OPEN_READONLY or SQLITE_OPEN_FULLMUTEX);
    Raised := False;
    try
      Database.Execute('UPDATE metadata SET value=''changed'' WHERE key=''schema_version''');
    except
      on E: ESQLiteError do Raised := E.ResultCode = 8;
    end;
    AssertTrue('SQLite denies writes through a read-only handle', Raised);
    Database.Close;
    Database := nil;
    AssertFalse(FileExists(string(Path + '-wal')));
    AssertFalse(FileExists(string(Path + '-shm')));
  finally
    Database := nil;
    Artifact.Free;
  end;
end;

procedure TStoreReadOnlyTests.TestFinalizedStoreHasNoSidecars;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Document: TDocument;
  Chunks: TTestChunkArray;
  Passages: TPassageArray;
  Path: UTF8String;
  Reader: TSQLiteStoreReader;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'final.sqlite');
    BuildSampleStore(SqlLib, Path, Document, Chunks, Passages);
    AssertFalse(FileExists(string(Path + '-wal')));
    AssertFalse(FileExists(string(Path + '-shm')));
    AssertFalse(FileExists(string(Path + '-journal')));
    Reader := TSQLiteStoreReader.Create(SqlLib, Path);
    try
      AssertEquals('1', string(Reader.Metadata('schema_version')));
    finally
      Reader.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

initialization
  RegisterTest(TStoreReadOnlyTests);

end.
