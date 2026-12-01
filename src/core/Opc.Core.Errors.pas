{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: opc_core_errors
notes:
  - this defines typed errors for transport-independent core code
---
}
unit Opc.Core.Errors;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  SysUtils;

type
  TOpcCoreErrorKind = (
    cekInvalidArgument,
    cekInvalidUtf8,
    cekInvalidName,
    cekArithmeticOverflow,
    cekInvalidDigest,
    cekInvalidJson,
    cekUnsupportedCanonicalValue,
    cekInvariantViolation
  );

  TOpcServiceErrorCode = (
    secInvalidArguments,
    secDocumentNotFound,
    secChunkNotFound,
    secRootDocumentNotFound,
    secBundleVersionUnavailable,
    secUnsupportedBundleVersion,
    secIndexNotFound,
    secAccessDenied,
    secFrontMatterInvalid,
    secBundleCorrupt,
    secSemanticUnavailable,
    secCancelled,
    secDeadlineExceeded,
    secResourceLimitExceeded,
    secOverloaded,
    secQueryTooLong,
    secResponseTooLarge,
    secInternalError
  );

  EOpcCoreError = class(Exception)
  private
    FKind: TOpcCoreErrorKind;
  public
    constructor Create(AKind: TOpcCoreErrorKind; const AMessage: string);
    property Kind: TOpcCoreErrorKind read FKind;
  end;

  EOpcServiceError = class(Exception)
  private
    FCode: TOpcServiceErrorCode;
    FHasStatus: Boolean;
    FStatus: string;
    FHasDiagnostic: Boolean;
    FDiagnostic: string;
  public
    constructor Create(ACode: TOpcServiceErrorCode; const AMessage: string); overload;
    constructor Create(ACode: TOpcServiceErrorCode; const AMessage,
      AStatus, ADiagnostic: string); overload;
    property Code: TOpcServiceErrorCode read FCode;
    property HasStatus: Boolean read FHasStatus;
    property Status: string read FStatus;
    property HasDiagnostic: Boolean read FHasDiagnostic;
    property Diagnostic: string read FDiagnostic;
  end;

  EOpcCancelled = class(EOpcServiceError)
  public
    constructor Create;
  end;

function OpcServiceErrorCodeName(ACode: TOpcServiceErrorCode): string;

implementation

constructor EOpcCoreError.Create(AKind: TOpcCoreErrorKind; const AMessage: string);
begin
  inherited Create(AMessage);
  FKind := AKind;
end;

constructor EOpcServiceError.Create(ACode: TOpcServiceErrorCode; const AMessage: string);
begin
  if ACode = secFrontMatterInvalid then
    raise EOpcCoreError.Create(cekInvariantViolation,
      'Invalid front matter errors require status and diagnostic details');
  inherited Create(AMessage);
  FCode := ACode;
end;

constructor EOpcServiceError.Create(ACode: TOpcServiceErrorCode;
  const AMessage, AStatus, ADiagnostic: string);
begin
  inherited Create(AMessage);
  if (ACode = secFrontMatterInvalid) and
     ((AStatus <> 'invalid') or (ADiagnostic = '')) then
    raise EOpcCoreError.Create(cekInvariantViolation,
      'Invalid front matter errors require invalid status and a diagnostic');
  FCode := ACode;
  FHasStatus := AStatus <> '';
  FStatus := AStatus;
  FHasDiagnostic := ADiagnostic <> '';
  FDiagnostic := ADiagnostic;
end;

function OpcServiceErrorCodeName(ACode: TOpcServiceErrorCode): string;
begin
  case ACode of
    secInvalidArguments: Result := 'invalid_arguments';
    secDocumentNotFound: Result := 'document_not_found';
    secChunkNotFound: Result := 'chunk_not_found';
    secRootDocumentNotFound: Result := 'root_document_not_found';
    secBundleVersionUnavailable: Result := 'bundle_version_unavailable';
    secUnsupportedBundleVersion: Result := 'unsupported_bundle_version';
    secIndexNotFound: Result := 'index_not_found';
    secAccessDenied: Result := 'access_denied';
    secFrontMatterInvalid: Result := 'front_matter_invalid';
    secBundleCorrupt: Result := 'bundle_corrupt';
    secSemanticUnavailable: Result := 'semantic_unavailable';
    secCancelled: Result := 'cancelled';
    secDeadlineExceeded: Result := 'deadline_exceeded';
    secResourceLimitExceeded: Result := 'resource_limit_exceeded';
    secOverloaded: Result := 'overloaded';
    secQueryTooLong: Result := 'query_too_long';
    secResponseTooLarge: Result := 'response_too_large';
    secInternalError: Result := 'internal_error';
  else
    raise EOpcCoreError.Create(cekInvariantViolation, 'Unknown service error code');
  end;
end;

constructor EOpcCancelled.Create;
begin
  inherited Create(secCancelled, 'Operation was cancelled');
end;

end.
