{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: build_test
notes:
  - this checks the selected shared compiler mode
---
}
unit Build.Config.Test;

{$mode delphi}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TBuildConfigTests = class(TTestCase)
  published
    procedure TestBuildModeIsSelected;
  end;

implementation

{$IFDEF OPC_BUILD_MODE_DEBUG}
  {$IFDEF OPC_BUILD_MODE_RELEASE}
    {$FATAL Exactly one shared build mode define is required}
  {$ENDIF}
const
  CExpectedBuildMode = 'Debug';
{$ELSE}
  {$IFDEF OPC_BUILD_MODE_RELEASE}
const
  CExpectedBuildMode = 'Release';
  {$ELSE}
    {$FATAL A shared build mode define is required}
  {$ENDIF}
{$ENDIF}

function ActualBuildMode: string;
begin
  Result := ExtractFileName(ExcludeTrailingPathDelimiter(
    ExtractFileDir(ExpandFileName(ParamStr(0)))));
end;

procedure TBuildConfigTests.TestBuildModeIsSelected;
begin
  AssertEquals('The executable path must match the shared compiler mode',
    CExpectedBuildMode, ActualBuildMode);
end;

initialization
  RegisterTest(TBuildConfigTests);

end.
