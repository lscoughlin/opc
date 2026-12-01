{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: mcp_schema_validation
notes:
  - this checks the schema features used by the six tool contracts
---
}
unit Opc.Mcp.Schema;
{$mode delphi}{$H+}
interface
uses fpjson;
function ValidateToolValue(AValue, ASchema: TJSONData; out AError: UTF8String): Boolean;
implementation
uses SysUtils, Math, Opc.Core.Utf8;

function MatchesType(V: TJSONData; const Name: string): Boolean;
begin
  Result := False;
  if V = nil then Exit;
  if Name = 'object' then Result := V.JSONType = jtObject
  else if Name = 'array' then Result := V.JSONType = jtArray
  else if Name = 'string' then Result := V.JSONType = jtString
  else if Name = 'boolean' then Result := V.JSONType = jtBoolean
  else if Name = 'null' then Result := V.JSONType = jtNull
  else if Name = 'number' then Result := V.JSONType = jtNumber
  else if Name = 'integer' then
    Result := (V.JSONType = jtNumber) and
      ((not (V is TJSONFloatNumber)) or (Frac(V.AsFloat) = 0));
end;

function Check(V, S, Root: TJSONData; const Path: UTF8String;
  Depth: Integer; out Error: UTF8String): Boolean;
var
  O, Props: TJSONObject;
  X, T, Sub: TJSONData;
  I, J, Count, Matches: Integer;
  Name, Ref, BranchError: UTF8String;
  Allowed: Boolean;
  N: Double;

  function Fail(const Reason: UTF8String): Boolean;
  begin
    Error := Path + ': ' + Reason;
    Result := False;
  end;
begin
  Result := False;
  if Depth > 128 then Exit(Fail('schema nesting exceeds the limit'));
  if (S = nil) or (S.JSONType <> jtObject) then Exit(Fail('schema is not an object'));
  if V = nil then Exit(Fail('value is missing'));
  O := TJSONObject(S);
  X := O.Find('$ref');
  if X <> nil then begin
    Ref := X.AsString;
    if Copy(Ref, 1, 8) <> '#/$defs/' then Exit(Fail('unsupported schema reference'));
    T := TJSONObject(Root).Find('$defs');
    if (T = nil) or (T.JSONType <> jtObject) then Exit(Fail('missing schema definitions'));
    Sub := TJSONObject(T).Find(Copy(Ref, 9, MaxInt));
    if not Check(V, Sub, Root, Path, Depth + 1, Error) then Exit;
  end;
  for Name in ['anyOf', 'oneOf', 'allOf'] do begin
    X := O.Find(Name);
    if X <> nil then begin
      Matches := 0;
      for I := 0 to X.Count - 1 do
        if Check(V, X.Items[I], Root, Path, Depth + 1, BranchError) then Inc(Matches);
      if ((Name = 'anyOf') and (Matches = 0)) or
        ((Name = 'oneOf') and (Matches <> 1)) or
        ((Name = 'allOf') and (Matches <> X.Count)) then
          Exit(Fail('value does not match ' + Name));
    end;
  end;
  X := O.Find('type');
  if X <> nil then begin
    Allowed := False;
    if X.JSONType = jtString then Allowed := MatchesType(V, X.AsString)
    else for I := 0 to X.Count - 1 do
      Allowed := Allowed or MatchesType(V, X.Items[I].AsString);
    if not Allowed then Exit(Fail('value has the wrong type'));
  end;
  X := O.Find('const');
  if (X <> nil) and (X.AsJSON <> V.AsJSON) then Exit(Fail('value differs from the required constant'));
  X := O.Find('enum');
  if X <> nil then begin
    Allowed := False;
    for I := 0 to X.Count - 1 do Allowed := Allowed or (X.Items[I].AsJSON = V.AsJSON);
    if not Allowed then Exit(Fail('value is not in the allowed list'));
  end;
  if V.JSONType = jtObject then begin
    X := O.Find('required');
    if X <> nil then
      for I := 0 to X.Count - 1 do
        if TJSONObject(V).Find(X.Items[I].AsString) = nil then
          Exit(Fail('missing ' + UTF8String(X.Items[I].AsString)));
    T := O.Find('properties');
    Props := nil;
    if T <> nil then Props := TJSONObject(T);
    for I := 0 to V.Count - 1 do begin
      Name := TJSONObject(V).Names[I];
      Sub := nil;
      if Props <> nil then Sub := Props.Find(Name);
      if Sub <> nil then begin
        if not Check(V.Items[I], Sub, Root, Path + '.' + Name, Depth + 1, Error) then Exit;
      end else begin
        X := O.Find('additionalProperties');
        if X <> nil then begin
          if (X.JSONType = jtBoolean) and not X.AsBoolean then Exit(Fail('unknown member ' + Name));
          if X.JSONType = jtObject then
            if not Check(V.Items[I], X, Root, Path + '.' + Name, Depth + 1, Error) then Exit;
        end;
      end;
    end;
  end;
  if V.JSONType = jtArray then begin
    X := O.Find('items');
    if X <> nil then
      for I := 0 to V.Count - 1 do
        if not Check(V.Items[I], X, Root, Path + '[' + IntToStr(I) + ']', Depth + 1, Error) then Exit;
  end;
  if V.JSONType = jtString then begin
    Name := V.AsString;
    Count := 0;
    for J := 1 to Length(Name) do
      if (Byte(Name[J]) and $C0) <> $80 then Inc(Count);
    X := O.Find('minLength');
    if (X <> nil) and (Count < X.AsInt64) then Exit(Fail('text is too short'));
    X := O.Find('maxLength');
    if (X <> nil) and (Count > X.AsInt64) then Exit(Fail('text is too long'));
    X := O.Find('pattern');
    if X <> nil then begin
      if X.AsString <> '^[0-9a-f]{64}$' then Exit(Fail('unsupported schema pattern'));
      if Length(Name) <> 64 then Exit(Fail('digest must have 64 lowercase hexadecimal digits'));
      for J := 1 to Length(Name) do
        if not (Name[J] in ['0'..'9', 'a'..'f']) then Exit(Fail('digest has an invalid digit'));
    end;
  end;
  if V.JSONType = jtNumber then begin
    N := V.AsFloat;
    if IsNan(N) or IsInfinite(N) then Exit(Fail('number is not finite'));
    X := O.Find('minimum');
    if (X <> nil) and (N < X.AsFloat) then Exit(Fail('number is below the minimum'));
    X := O.Find('maximum');
    if (X <> nil) and (N > X.AsFloat) then Exit(Fail('number exceeds the maximum'));
  end;
  Error := '';
  Result := True;
end;

function ValidateToolValue(AValue, ASchema: TJSONData; out AError: UTF8String): Boolean;
begin
  Result := Check(AValue, ASchema, ASchema, '$', 0, AError);
end;
end.
