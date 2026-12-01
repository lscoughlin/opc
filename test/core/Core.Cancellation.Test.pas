{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: cancellation_tests
notes:
  - this tests shared and thread-safe cancellation state
---
}
unit Core.Cancellation.Test;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  fpcunit, testregistry;

type
  TCancellationCoreTests = class(TTestCase)
  published
    procedure TestTokenObservesCancellation;
    procedure TestCancellationRaisesTypedException;
  end;

implementation

uses
  Opc.Core.Cancellation, Opc.Core.Errors;

procedure TCancellationCoreTests.TestTokenObservesCancellation;
var
  Source: IOpcCancellationSource;
  Token, SameToken: IOpcCancellationToken;
begin
  CreateCancellationSource(Source, Token);
  SameToken := Source.Token;
  AssertFalse(Token.IsCancelled);
  AssertFalse(SameToken.IsCancelled);
  Source.Cancel;
  AssertTrue(Token.IsCancelled);
  AssertTrue(SameToken.IsCancelled);
end;

procedure TCancellationCoreTests.TestCancellationRaisesTypedException;
var
  Source: IOpcCancellationSource;
  Token: IOpcCancellationToken;
  Raised: Boolean;
begin
  CreateCancellationSource(Source, Token);
  Source.Cancel;
  Raised := False;
  try
    Token.ThrowIfCancelled;
  except
    on E: EOpcCancelled do Raised := True;
  end;
  AssertTrue('Cancelled work raises a typed exception', Raised);
end;

initialization
  RegisterTest(TCancellationCoreTests);

end.
