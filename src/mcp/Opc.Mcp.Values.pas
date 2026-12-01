{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: mcp_result_values
notes:
  - this converts service records to tool result objects
---
}
unit Opc.Mcp.Values;
{$mode delphi}{$H+}
interface
uses fpjson, Opc.Core.Types, Opc.Core.Errors;
function SearchValue(const AValue: TSearchResult): TJSONObject;
function ChunkValue(const AValue: TSearchHit): TJSONObject;
function DocumentValue(const AValue: TDocumentResult): TJSONObject;
function FrontMatterValue(const AValue: TFrontMatterResult): TJSONObject;
function IndexesValue(const AValue: TIndexSummaryArray): TJSONObject;
function ErrorValue(AError: EOpcServiceError): TJSONObject;
implementation
uses Opc.Core.ResultJson;
function SearchValue(const AValue: TSearchResult): TJSONObject;
begin
  Result := Opc.Core.ResultJson.SearchValue(AValue);
end;
function ChunkValue(const AValue: TSearchHit): TJSONObject;
begin
  Result := Opc.Core.ResultJson.ChunkValue(AValue);
end;
function DocumentValue(const AValue: TDocumentResult): TJSONObject;
begin
  Result := Opc.Core.ResultJson.DocumentValue(AValue);
end;
function FrontMatterValue(const AValue: TFrontMatterResult): TJSONObject;
begin
  Result := Opc.Core.ResultJson.FrontMatterValue(AValue);
end;
function IndexesValue(const AValue: TIndexSummaryArray): TJSONObject;
begin
  Result := Opc.Core.ResultJson.IndexesValue(AValue);
end;
function ErrorValue(AError: EOpcServiceError): TJSONObject;
begin
  Result := Opc.Core.ResultJson.ErrorValue(AError);
end;
end.
