{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: logical_path_tests
notes:
  - this tests canonical logical names without filesystem access
---
}
unit Core.Paths.Test;

{$mode delphi}{$H+}
{$codepage utf8}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  fpcunit, testregistry;

type
  TPathCoreTests = class(TTestCase)
  private
    procedure AssertInvalid(const AName: UTF8String);
  published
    procedure TestCanonicalNames;
    procedure TestDirectoryMarker;
    procedure TestRejectedNames;
  end;

implementation

uses
  Opc.Core.Errors, Opc.Core.Paths;

procedure TPathCoreTests.AssertInvalid(const AName: UTF8String);
begin
  try
    NormalizeDocumentName(AName);
    Fail('Invalid document name was accepted: ' + string(AName));
  except
    on E: EOpcCoreError do AssertEquals(Ord(cekInvalidName), Ord(E.Kind));
  end;
end;

procedure TPathCoreTests.TestCanonicalNames;
begin
  AssertEquals('foo/guide name.md', string(NormalizeDocumentName('/foo/./bar/../guide%20name.md')));
  AssertEquals('foo/%2e%2e/file.md', string(NormalizeDocumentName('foo/%252e%252e/file.md')));
  AssertEquals('foo/bar.md', string(NormalizeDocumentName('foo//bar.md')));
  AssertEquals('foo/bar/baz.md', string(NormalizeDocumentName('foo///bar/./baz.md')));
  AssertEquals('manuals/space ü.md', string(NormalizeDocumentName('manuals/space%20%C3%BC.md')));
end;

procedure TPathCoreTests.TestDirectoryMarker;
var
  IsDirectory: Boolean;
begin
  AssertEquals('/', string(NormalizeDocumentName('/', IsDirectory)));
  AssertTrue('Root path is a directory', IsDirectory);
  AssertEquals('foo/bar/', string(NormalizeDocumentName('/foo/bar/', IsDirectory)));
  AssertTrue('Trailing slash marks a directory', IsDirectory);
  AssertEquals('guide.md', string(NormalizeDocumentName('guide.md', IsDirectory)));
  AssertFalse('File path has no directory marker', IsDirectory);
end;

procedure TPathCoreTests.TestRejectedNames;
begin
  AssertInvalid('');
  AssertInvalid('//../secret');
  AssertInvalid('/%2f../secret');
  AssertInvalid('//guide.md');
  AssertInvalid('../../escape.md');
  AssertInvalid('%2e%2e/escape.md');
  AssertInvalid('bad%escape.md');
  AssertInvalid('foo\bar.md');
  AssertInvalid('foo/%00bar.md');
  AssertInvalid('foo/bar.md?mode=raw');
  AssertInvalid('foo/%ff.md');
  AssertInvalid('foo/..');
end;

initialization
  RegisterTest(TPathCoreTests);

end.
