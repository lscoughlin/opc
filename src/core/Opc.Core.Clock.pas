{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: clock
notes:
  - this provides the clock seam used by deterministic service tests
---
}
unit Opc.Core.Clock;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  SysUtils;

type
  IOpcClock = interface
    ['{EB8A26BC-BB6E-4F2E-9BF4-8C48A6477B6B}']
    function UtcNow: TDateTime;
    function MonotonicMilliseconds: QWord;
  end;

  TOpcSystemClock = class(TInterfacedObject, IOpcClock)
  public
    function UtcNow: TDateTime;
    function MonotonicMilliseconds: QWord;
  end;

implementation

uses
  DateUtils;

function TOpcSystemClock.UtcNow: TDateTime;
begin
  Result := LocalTimeToUniversal(Now);
end;

function TOpcSystemClock.MonotonicMilliseconds: QWord;
begin
  Result := GetTickCount64;
end;

end.
