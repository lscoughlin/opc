{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: retrieval_scope
notes:
  - authored prefixes normalize once before intersection
  - canonical stored names compare without percent decoding
---
}
unit Opc.Retrieval.Scope;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Opc.Core.Interfaces, Opc.Core.Types;

type
  TEffectiveDocumentScope = record
    Scope: TDocumentScope;
    IsEmpty: Boolean;
  end;

function IntersectDocumentScope(const AAuthorization: TDocumentScope;
  const ARequestPathPrefix: TOpcOptionalString): TEffectiveDocumentScope;
function IsCanonicalNameInScope(const AScope: TEffectiveDocumentScope;
  const ACanonicalName: UTF8String): Boolean;
function IsReferenceNameInScope(const AScope: TEffectiveDocumentScope;
  const AReferenceName: UTF8String): Boolean;
function ResolveNameInScope(const AResolver: IDocumentResolver;
  const AScope: TEffectiveDocumentScope; const ARawName: UTF8String;
  out AResolved: TResolvedDocumentName): Boolean;
function BuildPassageScope(const AReader: IBundleReader;
  const AScope: TEffectiveDocumentScope;
  AMaximumPassageCount: QWord): TPassageScope;

implementation

uses
  SysUtils, Opc.Core.Errors, Opc.Core.Paths, Opc.Core.Utf8;

function CanonicalPrefix(const AValue: UTF8String): UTF8String;
var
  I, StartAt: SizeInt;
  Part: UTF8String;
begin
  if AValue = '/' then Exit('/');
  if (AValue = '') or (AValue[1] = '/') or (Pos(#0, AValue) > 0) or
     (Pos('\', AValue) > 0) or (Pos('?', AValue) > 0) then
    raise EOpcCoreError.Create(cekInvalidName,
      'Canonical scope prefix is invalid');
  RequireValidUtf8(AValue, 'Canonical scope prefix');
  Result := AValue;
  if (Result <> '') and (Result[Length(Result)] = '/') then
    Delete(Result, Length(Result), 1);
  if Result = '' then Exit('/');
  StartAt := 1;
  for I := 1 to Length(Result) + 1 do
    if (I > Length(Result)) or (Result[I] = '/') then begin
      Part := Copy(Result, StartAt, I - StartAt);
      if (Part = '') or (Part = '.') or (Part = '..') then
        raise EOpcCoreError.Create(cekInvalidName,
          'Canonical scope prefix has an invalid path component');
      StartAt := I + 1;
    end;
end;

function PrefixContains(const APrefix, AName: UTF8String): Boolean;
begin
  if APrefix = '/' then Exit(True);
  Result := (AName = APrefix) or
    ((Length(AName) > Length(APrefix)) and
     (Copy(AName, 1, Length(APrefix) + 1) = APrefix + '/'));
end;

function NarrowerPrefix(const ALeft, ARight: UTF8String;
  out AResult: UTF8String): Boolean;
begin
  if PrefixContains(ALeft, ARight) then begin
    AResult := ARight;
    Exit(True);
  end;
  if PrefixContains(ARight, ALeft) then begin
    AResult := ALeft;
    Exit(True);
  end;
  AResult := '';
  Result := False;
end;

function IntersectDocumentScope(const AAuthorization: TDocumentScope;
  const ARequestPathPrefix: TOpcOptionalString): TEffectiveDocumentScope;
var
  AuthPrefix, RequestPrefix, ChosenPrefix: UTF8String;
  HasAuthPrefix, HasRequestPrefix, HasChosenPrefix: Boolean;
  AuthNamesPresent: Boolean;
  IsDirectory: Boolean;
  I, Kept: SizeInt;
begin
  Result := Default(TEffectiveDocumentScope);
  Result.Scope := Default(TDocumentScope);
  Result.Scope.IsRestricted := AAuthorization.IsRestricted;
  Result.Scope.AuthorizedNames := Copy(AAuthorization.AuthorizedNames);
  AuthNamesPresent := Length(AAuthorization.AuthorizedNames) > 0;
  HasAuthPrefix := AAuthorization.PathPrefix.HasValue;
  HasRequestPrefix := ARequestPathPrefix.HasValue;
  AuthPrefix := '';
  RequestPrefix := '';
  if HasAuthPrefix then
    AuthPrefix := CanonicalPrefix(AAuthorization.PathPrefix.Value);
  if HasRequestPrefix then begin
    RequestPrefix := NormalizeDocumentName(ARequestPathPrefix.Value,
      IsDirectory);
    RequestPrefix := CanonicalPrefix(RequestPrefix);
  end;

  if AAuthorization.IsRestricted and not AuthNamesPresent and
     not HasAuthPrefix then begin
    Result.IsEmpty := True;
    Result.Scope.IsRestricted := True;
    Result.Scope.AuthorizedNames := nil;
    Result.Scope.PathPrefix := TOpcOptionalString.None;
    Exit;
  end;

  HasChosenPrefix := False;
  ChosenPrefix := '';
  if HasAuthPrefix and HasRequestPrefix then begin
    if not NarrowerPrefix(AuthPrefix, RequestPrefix, ChosenPrefix) then begin
      Result.IsEmpty := True;
      Result.Scope.IsRestricted := True;
      Result.Scope.AuthorizedNames := nil;
      Result.Scope.PathPrefix := TOpcOptionalString.None;
      Exit;
    end;
    HasChosenPrefix := True;
  end else if HasAuthPrefix then begin
    ChosenPrefix := AuthPrefix;
    HasChosenPrefix := True;
  end else if HasRequestPrefix then begin
    ChosenPrefix := RequestPrefix;
    HasChosenPrefix := True;
  end;
  if HasChosenPrefix then
    Result.Scope.PathPrefix := TOpcOptionalString.Some(ChosenPrefix)
  else
    Result.Scope.PathPrefix := TOpcOptionalString.None;
  Result.Scope.IsRestricted := Result.Scope.IsRestricted or AuthNamesPresent or
    HasChosenPrefix;

  if AuthNamesPresent then begin
    Kept := 0;
    for I := 0 to High(AAuthorization.AuthorizedNames) do begin
      RequireCanonicalDocumentName(AAuthorization.AuthorizedNames[I]);
      if HasChosenPrefix and
         not PrefixContains(ChosenPrefix,
           AAuthorization.AuthorizedNames[I]) then Continue;
      Result.Scope.AuthorizedNames[Kept] :=
        AAuthorization.AuthorizedNames[I];
      Inc(Kept);
    end;
    SetLength(Result.Scope.AuthorizedNames, Kept);
    if Kept = 0 then begin
      Result.IsEmpty := True;
      Result.Scope.IsRestricted := True;
      Result.Scope.PathPrefix := TOpcOptionalString.None;
    end;
  end;
end;

function IsCanonicalNameInScope(const AScope: TEffectiveDocumentScope;
  const ACanonicalName: UTF8String): Boolean;
var
  I: SizeInt;
  NameAllowed: Boolean;
begin
  Result := False;
  if AScope.IsEmpty then Exit;
  RequireCanonicalDocumentName(ACanonicalName);
  if AScope.Scope.IsRestricted and
     (Length(AScope.Scope.AuthorizedNames) = 0) and
     not AScope.Scope.PathPrefix.HasValue then Exit;
  NameAllowed := Length(AScope.Scope.AuthorizedNames) = 0;
  for I := 0 to High(AScope.Scope.AuthorizedNames) do
    if AScope.Scope.AuthorizedNames[I] = ACanonicalName then begin
      NameAllowed := True;
      Break;
    end;
  if not NameAllowed then Exit;
  if AScope.Scope.PathPrefix.HasValue and
     not PrefixContains(AScope.Scope.PathPrefix.Value, ACanonicalName) then Exit;
  Result := True;
end;

function IsReferenceNameInScope(const AScope: TEffectiveDocumentScope;
  const AReferenceName: UTF8String): Boolean;
begin
  try
    Result := IsCanonicalNameInScope(AScope, AReferenceName);
  except
    on E: EOpcCoreError do
      if E.Kind in [cekInvalidName, cekInvalidUtf8, cekInvalidArgument] then
        Result := not AScope.Scope.IsRestricted and
          (Length(AScope.Scope.AuthorizedNames) = 0) and
          not AScope.Scope.PathPrefix.HasValue
      else raise;
  end;
end;

function ResolveNameInScope(const AResolver: IDocumentResolver;
  const AScope: TEffectiveDocumentScope; const ARawName: UTF8String;
  out AResolved: TResolvedDocumentName): Boolean;
begin
  AResolved := Default(TResolvedDocumentName);
  if AScope.IsEmpty then Exit(False);
  try
    AResolved := AResolver.ResolveName(ARawName);
  except
    on E: EOpcServiceError do
      if E.Code = secDocumentNotFound then Exit(False) else raise;
  end;
  Result := IsCanonicalNameInScope(AScope, AResolved.Name);
  if not Result then AResolved := Default(TResolvedDocumentName);
end;

function BuildPassageScope(const AReader: IBundleReader;
  const AScope: TEffectiveDocumentScope;
  AMaximumPassageCount: QWord): TPassageScope;
begin
  if AScope.IsEmpty then begin
    Result := Default(TPassageScope);
    Result.IsRestricted := True;
    Exit;
  end;
  Result := AReader.PassageScope(AScope.Scope, AMaximumPassageCount);
end;

end.
