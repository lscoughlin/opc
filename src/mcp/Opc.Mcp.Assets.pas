{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: mcp_contract_assets
notes:
  - this file is generated from the checked tool schemas
---
}
unit Opc.Mcp.Assets;
{$mode delphi}{$H+}
interface
function ToolAssetsJson: UTF8String;
implementation
function ToolAssetsJson: UTF8String;
begin
  Result :=
    '[{"name":"search","description":"Find passages in an authorized immutable index. The result includes the exact bundle digest and document references.","inputSchema":{"$defs":{"Chun' +
    'kID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Citation":{"additionalProperties":false,"properties":{"canonical_uri":{"format":"uri","type":["string","null"]},"heading_path":{"' +
    'items":{"type":"string"},"type":"array"},"line_end":{"minimum":1,"type":["integer","null"]},"line_start":{"minimum":1,"type":["integer","null"]},"name":{"$ref":"#/$defs/Name"},"sou' +
    'rce_id":{"$ref":"#/$defs/SourceID"}},"required":["source_id","name","canonical_uri","line_start","line_end","heading_path"],"type":"object"},"Digest":{"pattern":"^[0-9a-f]{64}$","t' +
    'ype":"string"},"Error":{"allOf":[{"additionalProperties":false,"properties":{"code":{"enum":["invalid_arguments","document_not_found","chunk_not_found","root_document_not_found","b' +
    'undle_version_unavailable","unsupported_bundle_version","index_not_found","access_denied","front_matter_invalid","bundle_corrupt","semantic_unavailable","cancelled","deadline_excee' +
    'ded","resource_limit_exceeded","overloaded","query_too_long","response_too_large","internal_error"]},"details":{"type":"object"},"message":{"type":"string"}},"required":["code","me' +
    'ssage"],"type":"object"},{"if":{"properties":{"code":{"const":"front_matter_invalid"}},"required":["code"]},"then":{"properties":{"details":{"properties":{"diagnostic":{"type":"str' +
    'ing"},"status":{"const":"invalid"}},"required":["status","diagnostic"]}}}}]},"FrontMatter":{"additionalProperties":true,"type":["object","null"]},"ManifestValue":{"oneOf":[{"type":' +
    '"string"},{"maximum":9007199254740991,"minimum":-9007199254740991,"type":"integer"},{"type":"boolean"},{"type":"null"},{"items":{"$ref":"#/$defs/ManifestValue"},"type":"array"},{"a' +
    'dditionalProperties":{"$ref":"#/$defs/ManifestValue"},"type":"object"}]},"Name":{"description":"Logical root-relative UTF-8 document name. A leading slash is optional. A trailing s' +
    'lash selects a directory default.","maxLength":4096,"minLength":1,"type":"string"},"Reference":{"additionalProperties":false,"properties":{"anchor":{"type":["string","null"]},"avai' +
    'lable":{"type":"boolean"},"external_uri":{"format":"uri","type":["string","null"]},"kind":{"enum":["markdown_link","related_doc","root_default"]},"label":{"type":["string","null"]}' +
    ',"name":{"type":"string"}},"required":["kind","name","label","anchor","available"],"type":"object"},"SourceID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Warning":{"additionalPr' +
    'operties":false,"properties":{"code":{"type":"string"},"message":{"type":"string"}},"required":["code","message"],"type":"object"}},"$schema":"https://json-schema.org/draft/2020-12' +
    '/schema","additionalProperties":false,"properties":{"full_text":{"default":false,"type":"boolean"},"index":{"type":"string"},"mode":{"default":"hybrid","enum":["text","vector","hyb' +
    'rid"]},"path_prefix":{"type":"string"},"query":{"maxLength":8192,"minLength":1,"type":"string"},"top_n":{"default":5,"maximum":50,"minimum":1,"type":"integer"}},"required":["index"' +
    ',"query"],"type":"object"},"outputSchema":{"$defs":{"ChunkID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Citation":{"additionalProperties":false,"properties":{"canonical_uri":{"' +
    'format":"uri","type":["string","null"]},"heading_path":{"items":{"type":"string"},"type":"array"},"line_end":{"minimum":1,"type":["integer","null"]},"line_start":{"minimum":1,"type' +
    '":["integer","null"]},"name":{"$ref":"#/$defs/Name"},"source_id":{"$ref":"#/$defs/SourceID"}},"required":["source_id","name","canonical_uri","line_start","line_end","heading_path"]' +
    ',"type":"object"},"Digest":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Error":{"allOf":[{"additionalProperties":false,"properties":{"code":{"enum":["invalid_arguments","document_' +
    'not_found","chunk_not_found","root_document_not_found","bundle_version_unavailable","unsupported_bundle_version","index_not_found","access_denied","front_matter_invalid","bundle_co' +
    'rrupt","semantic_unavailable","cancelled","deadline_exceeded","resource_limit_exceeded","overloaded","query_too_long","response_too_large","internal_error"]},"details":{"type":"obj' +
    'ect"},"message":{"type":"string"}},"required":["code","message"],"type":"object"},{"if":{"properties":{"code":{"const":"front_matter_invalid"}},"required":["code"]},"then":{"proper' +
    'ties":{"details":{"properties":{"diagnostic":{"type":"string"},"status":{"const":"invalid"}},"required":["status","diagnostic"]}}}}]},"FrontMatter":{"additionalProperties":true,"ty' +
    'pe":["object","null"]},"ManifestValue":{"oneOf":[{"type":"string"},{"maximum":9007199254740991,"minimum":-9007199254740991,"type":"integer"},{"type":"boolean"},{"type":"null"},{"it' +
    'ems":{"$ref":"#/$defs/ManifestValue"},"type":"array"},{"additionalProperties":{"$ref":"#/$defs/ManifestValue"},"type":"object"}]},"Name":{"description":"Logical root-relative UTF-8' +
    ' document name. A leading slash is optional. A trailing slash selects a directory default.","maxLength":4096,"minLength":1,"type":"string"},"Reference":{"additionalProperties":fals' +
    'e,"properties":{"anchor":{"type":["string","null"]},"available":{"type":"boolean"},"external_uri":{"format":"uri","type":["string","null"]},"kind":{"enum":["markdown_link","related' +
    '_doc","root_default"]},"label":{"type":["string","null"]},"name":{"type":"string"}},"required":["kind","name","label","anchor","available"],"type":"object"},"SourceID":{"pattern":"' +
    '^[0-9a-f]{64}$","type":"string"},"Warning":{"additionalProperties":false,"properties":{"code":{"type":"string"},"message":{"type":"string"}},"required":["code","message"],"type":"o' +
    'bject"}},"$schema":"https://json-schema.org/draft/2020-12/schema","additionalProperties":false,"properties":{"bundle_digest":{"$ref":"#/$defs/Digest"},"effective_mode":{"enum":["te' +
    'xt","vector","hybrid","navigation"]},"hits":{"items":{"additionalProperties":false,"properties":{"bundle_digest":{"$ref":"#/$defs/Digest"},"canonical_uri":{"format":"uri","type":["' +
    'string","null"]},"chunk_id":{"anyOf":[{"$ref":"#/$defs/ChunkID"},{"type":"null"}]},"front_matter":{"$ref":"#/$defs/FrontMatter"},"front_matter_status":{"enum":["present","absent","' +
    'invalid"]},"heading_path":{"items":{"type":"string"},"type":"array"},"index":{"type":"string"},"line_end":{"minimum":1,"type":["integer","null"]},"line_start":{"minimum":1,"type":[' +
    '"integer","null"]},"name":{"$ref":"#/$defs/Name"},"references":{"items":{"$ref":"#/$defs/Reference"},"type":"array"},"score":{"type":["number","null"]},"score_kind":{"enum":["text"' +
    ',"vector","rrf","navigation"]},"source_id":{"$ref":"#/$defs/SourceID"},"text":{"type":"string"},"truncated":{"type":"boolean"}},"required":["index","bundle_digest","chunk_id","sour' +
    'ce_id","name","heading_path","line_start","line_end","canonical_uri","text","truncated","front_matter_status","front_matter","score","score_kind","references"],"type":"object"},"ty' +
    'pe":"array"},"index":{"type":"string"},"warnings":{"items":{"$ref":"#/$defs/Warning"},"type":"array"}},"required":["index","bundle_digest","effective_mode","hits","warnings"],"type' +
    '":"object"}},{"name":"list_indexes","description":"List the indexes that the caller can access.","inputSchema":{"$defs":{"ChunkID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Cit' +
    'ation":{"additionalProperties":false,"properties":{"canonical_uri":{"format":"uri","type":["string","null"]},"heading_path":{"items":{"type":"string"},"type":"array"},"line_end":{"' +
    'minimum":1,"type":["integer","null"]},"line_start":{"minimum":1,"type":["integer","null"]},"name":{"$ref":"#/$defs/Name"},"source_id":{"$ref":"#/$defs/SourceID"}},"required":["sour' +
    'ce_id","name","canonical_uri","line_start","line_end","heading_path"],"type":"object"},"Digest":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Error":{"allOf":[{"additionalPropertie' +
    's":false,"properties":{"code":{"enum":["invalid_arguments","document_not_found","chunk_not_found","root_document_not_found","bundle_version_unavailable","unsupported_bundle_version' +
    '","index_not_found","access_denied","front_matter_invalid","bundle_corrupt","semantic_unavailable","cancelled","deadline_exceeded","resource_limit_exceeded","overloaded","query_too' +
    '_long","response_too_large","internal_error"]},"details":{"type":"object"},"message":{"type":"string"}},"required":["code","message"],"type":"object"},{"if":{"properties":{"code":{' +
    '"const":"front_matter_invalid"}},"required":["code"]},"then":{"properties":{"details":{"properties":{"diagnostic":{"type":"string"},"status":{"const":"invalid"}},"required":["statu' +
    's","diagnostic"]}}}}]},"FrontMatter":{"additionalProperties":true,"type":["object","null"]},"ManifestValue":{"oneOf":[{"type":"string"},{"maximum":9007199254740991,"minimum":-90071' +
    '99254740991,"type":"integer"},{"type":"boolean"},{"type":"null"},{"items":{"$ref":"#/$defs/ManifestValue"},"type":"array"},{"additionalProperties":{"$ref":"#/$defs/ManifestValue"},' +
    '"type":"object"}]},"Name":{"description":"Logical root-relative UTF-8 document name. A leading slash is optional. A trailing slash selects a directory default.","maxLength":4096,"m' +
    'inLength":1,"type":"string"},"Reference":{"additionalProperties":false,"properties":{"anchor":{"type":["string","null"]},"available":{"type":"boolean"},"external_uri":{"format":"ur' +
    'i","type":["string","null"]},"kind":{"enum":["markdown_link","related_doc","root_default"]},"label":{"type":["string","null"]},"name":{"type":"string"}},"required":["kind","name","' +
    'label","anchor","available"],"type":"object"},"SourceID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Warning":{"additionalProperties":false,"properties":{"code":{"type":"string"}' +
    ',"message":{"type":"string"}},"required":["code","message"],"type":"object"}},"$schema":"https://json-schema.org/draft/2020-12/schema","additionalProperties":false,"properties":{},' +
    '"required":[],"type":"object"},"outputSchema":{"$defs":{"ChunkID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Citation":{"additionalProperties":false,"properties":{"canonical_uri' +
    '":{"format":"uri","type":["string","null"]},"heading_path":{"items":{"type":"string"},"type":"array"},"line_end":{"minimum":1,"type":["integer","null"]},"line_start":{"minimum":1,"' +
    'type":["integer","null"]},"name":{"$ref":"#/$defs/Name"},"source_id":{"$ref":"#/$defs/SourceID"}},"required":["source_id","name","canonical_uri","line_start","line_end","heading_pa' +
    'th"],"type":"object"},"Digest":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Error":{"allOf":[{"additionalProperties":false,"properties":{"code":{"enum":["invalid_arguments","docum' +
    'ent_not_found","chunk_not_found","root_document_not_found","bundle_version_unavailable","unsupported_bundle_version","index_not_found","access_denied","front_matter_invalid","bundl' +
    'e_corrupt","semantic_unavailable","cancelled","deadline_exceeded","resource_limit_exceeded","overloaded","query_too_long","response_too_large","internal_error"]},"details":{"type":' +
    '"object"},"message":{"type":"string"}},"required":["code","message"],"type":"object"},{"if":{"properties":{"code":{"const":"front_matter_invalid"}},"required":["code"]},"then":{"pr' +
    'operties":{"details":{"properties":{"diagnostic":{"type":"string"},"status":{"const":"invalid"}},"required":["status","diagnostic"]}}}}]},"FrontMatter":{"additionalProperties":true' +
    ',"type":["object","null"]},"ManifestValue":{"oneOf":[{"type":"string"},{"maximum":9007199254740991,"minimum":-9007199254740991,"type":"integer"},{"type":"boolean"},{"type":"null"},' +
    '{"items":{"$ref":"#/$defs/ManifestValue"},"type":"array"},{"additionalProperties":{"$ref":"#/$defs/ManifestValue"},"type":"object"}]},"Name":{"description":"Logical root-relative U' +
    'TF-8 document name. A leading slash is optional. A trailing slash selects a directory default.","maxLength":4096,"minLength":1,"type":"string"},"Reference":{"additionalProperties":' +
    'false,"properties":{"anchor":{"type":["string","null"]},"available":{"type":"boolean"},"external_uri":{"format":"uri","type":["string","null"]},"kind":{"enum":["markdown_link","rel' +
    'ated_doc","root_default"]},"label":{"type":["string","null"]},"name":{"type":"string"}},"required":["kind","name","label","anchor","available"],"type":"object"},"SourceID":{"patter' +
    'n":"^[0-9a-f]{64}$","type":"string"},"Warning":{"additionalProperties":false,"properties":{"code":{"type":"string"},"message":{"type":"string"}},"required":["code","message"],"type' +
    '":"object"}},"$schema":"https://json-schema.org/draft/2020-12/schema","additionalProperties":false,"properties":{"indexes":{"items":{"additionalProperties":false,"properties":{"ava' +
    'ilable_modes":{"items":{"enum":["text","vector","hybrid"]},"type":"array"},"bundle_digest":{"$ref":"#/$defs/Digest"},"chunk_count":{"minimum":0,"type":"integer"},"description":{"ty' +
    'pe":["string","null"]},"document_count":{"minimum":0,"type":"integer"},"index":{"type":"string"},"revision":{"type":"string"}},"required":["index","description","revision","bundle_' +
    'digest","document_count","chunk_count","available_modes"],"type":"object"},"type":"array"}},"required":["indexes"],"type":"object"}},{"name":"get_chunk","description":"Fetch one co' +
    'mplete chunk by its stable ID and exact bundle digest.","inputSchema":{"$defs":{"ChunkID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Citation":{"additionalProperties":false,"pro' +
    'perties":{"canonical_uri":{"format":"uri","type":["string","null"]},"heading_path":{"items":{"type":"string"},"type":"array"},"line_end":{"minimum":1,"type":["integer","null"]},"li' +
    'ne_start":{"minimum":1,"type":["integer","null"]},"name":{"$ref":"#/$defs/Name"},"source_id":{"$ref":"#/$defs/SourceID"}},"required":["source_id","name","canonical_uri","line_start' +
    '","line_end","heading_path"],"type":"object"},"Digest":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Error":{"allOf":[{"additionalProperties":false,"properties":{"code":{"enum":["i' +
    'nvalid_arguments","document_not_found","chunk_not_found","root_document_not_found","bundle_version_unavailable","unsupported_bundle_version","index_not_found","access_denied","fron' +
    't_matter_invalid","bundle_corrupt","semantic_unavailable","cancelled","deadline_exceeded","resource_limit_exceeded","overloaded","query_too_long","response_too_large","internal_err' +
    'or"]},"details":{"type":"object"},"message":{"type":"string"}},"required":["code","message"],"type":"object"},{"if":{"properties":{"code":{"const":"front_matter_invalid"}},"require' +
    'd":["code"]},"then":{"properties":{"details":{"properties":{"diagnostic":{"type":"string"},"status":{"const":"invalid"}},"required":["status","diagnostic"]}}}}]},"FrontMatter":{"ad' +
    'ditionalProperties":true,"type":["object","null"]},"ManifestValue":{"oneOf":[{"type":"string"},{"maximum":9007199254740991,"minimum":-9007199254740991,"type":"integer"},{"type":"bo' +
    'olean"},{"type":"null"},{"items":{"$ref":"#/$defs/ManifestValue"},"type":"array"},{"additionalProperties":{"$ref":"#/$defs/ManifestValue"},"type":"object"}]},"Name":{"description":' +
    '"Logical root-relative UTF-8 document name. A leading slash is optional. A trailing slash selects a directory default.","maxLength":4096,"minLength":1,"type":"string"},"Reference":' +
    '{"additionalProperties":false,"properties":{"anchor":{"type":["string","null"]},"available":{"type":"boolean"},"external_uri":{"format":"uri","type":["string","null"]},"kind":{"enu' +
    'm":["markdown_link","related_doc","root_default"]},"label":{"type":["string","null"]},"name":{"type":"string"}},"required":["kind","name","label","anchor","available"],"type":"obje' +
    'ct"},"SourceID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Warning":{"additionalProperties":false,"properties":{"code":{"type":"string"},"message":{"type":"string"}},"required":' +
    '["code","message"],"type":"object"}},"$schema":"https://json-schema.org/draft/2020-12/schema","additionalProperties":false,"properties":{"bundle_digest":{"$ref":"#/$defs/Digest"},"' +
    'chunk_id":{"$ref":"#/$defs/ChunkID"},"index":{"type":"string"}},"required":["index","bundle_digest","chunk_id"],"type":"object"},"outputSchema":{"$defs":{"ChunkID":{"pattern":"^[0-' +
    '9a-f]{64}$","type":"string"},"Citation":{"additionalProperties":false,"properties":{"canonical_uri":{"format":"uri","type":["string","null"]},"heading_path":{"items":{"type":"strin' +
    'g"},"type":"array"},"line_end":{"minimum":1,"type":["integer","null"]},"line_start":{"minimum":1,"type":["integer","null"]},"name":{"$ref":"#/$defs/Name"},"source_id":{"$ref":"#/$d' +
    'efs/SourceID"}},"required":["source_id","name","canonical_uri","line_start","line_end","heading_path"],"type":"object"},"Digest":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Error' +
    '":{"allOf":[{"additionalProperties":false,"properties":{"code":{"enum":["invalid_arguments","document_not_found","chunk_not_found","root_document_not_found","bundle_version_unavail' +
    'able","unsupported_bundle_version","index_not_found","access_denied","front_matter_invalid","bundle_corrupt","semantic_unavailable","cancelled","deadline_exceeded","resource_limit_' +
    'exceeded","overloaded","query_too_long","response_too_large","internal_error"]},"details":{"type":"object"},"message":{"type":"string"}},"required":["code","message"],"type":"objec' +
    't"},{"if":{"properties":{"code":{"const":"front_matter_invalid"}},"required":["code"]},"then":{"properties":{"details":{"properties":{"diagnostic":{"type":"string"},"status":{"cons' +
    't":"invalid"}},"required":["status","diagnostic"]}}}}]},"FrontMatter":{"additionalProperties":true,"type":["object","null"]},"ManifestValue":{"oneOf":[{"type":"string"},{"maximum":' +
    '9007199254740991,"minimum":-9007199254740991,"type":"integer"},{"type":"boolean"},{"type":"null"},{"items":{"$ref":"#/$defs/ManifestValue"},"type":"array"},{"additionalProperties":' +
    '{"$ref":"#/$defs/ManifestValue"},"type":"object"}]},"Name":{"description":"Logical root-relative UTF-8 document name. A leading slash is optional. A trailing slash selects a direct' +
    'ory default.","maxLength":4096,"minLength":1,"type":"string"},"Reference":{"additionalProperties":false,"properties":{"anchor":{"type":["string","null"]},"available":{"type":"boole' +
    'an"},"external_uri":{"format":"uri","type":["string","null"]},"kind":{"enum":["markdown_link","related_doc","root_default"]},"label":{"type":["string","null"]},"name":{"type":"stri' +
    'ng"}},"required":["kind","name","label","anchor","available"],"type":"object"},"SourceID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Warning":{"additionalProperties":false,"prop' +
    'erties":{"code":{"type":"string"},"message":{"type":"string"}},"required":["code","message"],"type":"object"}},"$schema":"https://json-schema.org/draft/2020-12/schema","additionalP' +
    'roperties":false,"properties":{"bundle_digest":{"$ref":"#/$defs/Digest"},"canonical_uri":{"format":"uri","type":["string","null"]},"chunk_id":{"$ref":"#/$defs/ChunkID"},"heading_pa' +
    'th":{"items":{"type":"string"},"type":"array"},"index":{"type":"string"},"line_end":{"type":["integer","null"]},"line_start":{"type":["integer","null"]},"name":{"$ref":"#/$defs/Nam' +
    'e"},"references":{"items":{"$ref":"#/$defs/Reference"},"type":"array"},"source_id":{"$ref":"#/$defs/SourceID"},"text":{"type":"string"}},"required":["index","bundle_digest","chunk_' +
    'id","source_id","name","text","heading_path","line_start","line_end","canonical_uri","references"],"type":"object"}},{"name":"fetch_document","description":"Fetch one complete docu' +
    'ment by its logical name. A directory name selects README.md, then llm.txt.","inputSchema":{"$defs":{"ChunkID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Citation":{"additionalP' +
    'roperties":false,"properties":{"canonical_uri":{"format":"uri","type":["string","null"]},"heading_path":{"items":{"type":"string"},"type":"array"},"line_end":{"minimum":1,"type":["' +
    'integer","null"]},"line_start":{"minimum":1,"type":["integer","null"]},"name":{"$ref":"#/$defs/Name"},"source_id":{"$ref":"#/$defs/SourceID"}},"required":["source_id","name","canon' +
    'ical_uri","line_start","line_end","heading_path"],"type":"object"},"Digest":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Error":{"allOf":[{"additionalProperties":false,"properties' +
    '":{"code":{"enum":["invalid_arguments","document_not_found","chunk_not_found","root_document_not_found","bundle_version_unavailable","unsupported_bundle_version","index_not_found",' +
    '"access_denied","front_matter_invalid","bundle_corrupt","semantic_unavailable","cancelled","deadline_exceeded","resource_limit_exceeded","overloaded","query_too_long","response_too' +
    '_large","internal_error"]},"details":{"type":"object"},"message":{"type":"string"}},"required":["code","message"],"type":"object"},{"if":{"properties":{"code":{"const":"front_matte' +
    'r_invalid"}},"required":["code"]},"then":{"properties":{"details":{"properties":{"diagnostic":{"type":"string"},"status":{"const":"invalid"}},"required":["status","diagnostic"]}}}}' +
    ']},"FrontMatter":{"additionalProperties":true,"type":["object","null"]},"ManifestValue":{"oneOf":[{"type":"string"},{"maximum":9007199254740991,"minimum":-9007199254740991,"type":"' +
    'integer"},{"type":"boolean"},{"type":"null"},{"items":{"$ref":"#/$defs/ManifestValue"},"type":"array"},{"additionalProperties":{"$ref":"#/$defs/ManifestValue"},"type":"object"}]},"' +
    'Name":{"description":"Logical root-relative UTF-8 document name. A leading slash is optional. A trailing slash selects a directory default.","maxLength":4096,"minLength":1,"type":"' +
    'string"},"Reference":{"additionalProperties":false,"properties":{"anchor":{"type":["string","null"]},"available":{"type":"boolean"},"external_uri":{"format":"uri","type":["string",' +
    '"null"]},"kind":{"enum":["markdown_link","related_doc","root_default"]},"label":{"type":["string","null"]},"name":{"type":"string"}},"required":["kind","name","label","anchor","ava' +
    'ilable"],"type":"object"},"SourceID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Warning":{"additionalProperties":false,"properties":{"code":{"type":"string"},"message":{"type":"' +
    'string"}},"required":["code","message"],"type":"object"}},"$schema":"https://json-schema.org/draft/2020-12/schema","additionalProperties":false,"properties":{"bundle_digest":{"$ref' +
    '":"#/$defs/Digest"},"index":{"type":"string"},"name":{"$ref":"#/$defs/Name"}},"required":["index","name"],"type":"object"},"outputSchema":{"$defs":{"ChunkID":{"pattern":"^[0-9a-f]{' +
    '64}$","type":"string"},"Citation":{"additionalProperties":false,"properties":{"canonical_uri":{"format":"uri","type":["string","null"]},"heading_path":{"items":{"type":"string"},"t' +
    'ype":"array"},"line_end":{"minimum":1,"type":["integer","null"]},"line_start":{"minimum":1,"type":["integer","null"]},"name":{"$ref":"#/$defs/Name"},"source_id":{"$ref":"#/$defs/So' +
    'urceID"}},"required":["source_id","name","canonical_uri","line_start","line_end","heading_path"],"type":"object"},"Digest":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Error":{"al' +
    'lOf":[{"additionalProperties":false,"properties":{"code":{"enum":["invalid_arguments","document_not_found","chunk_not_found","root_document_not_found","bundle_version_unavailable",' +
    '"unsupported_bundle_version","index_not_found","access_denied","front_matter_invalid","bundle_corrupt","semantic_unavailable","cancelled","deadline_exceeded","resource_limit_exceed' +
    'ed","overloaded","query_too_long","response_too_large","internal_error"]},"details":{"type":"object"},"message":{"type":"string"}},"required":["code","message"],"type":"object"},{"' +
    'if":{"properties":{"code":{"const":"front_matter_invalid"}},"required":["code"]},"then":{"properties":{"details":{"properties":{"diagnostic":{"type":"string"},"status":{"const":"in' +
    'valid"}},"required":["status","diagnostic"]}}}}]},"FrontMatter":{"additionalProperties":true,"type":["object","null"]},"ManifestValue":{"oneOf":[{"type":"string"},{"maximum":900719' +
    '9254740991,"minimum":-9007199254740991,"type":"integer"},{"type":"boolean"},{"type":"null"},{"items":{"$ref":"#/$defs/ManifestValue"},"type":"array"},{"additionalProperties":{"$ref' +
    '":"#/$defs/ManifestValue"},"type":"object"}]},"Name":{"description":"Logical root-relative UTF-8 document name. A leading slash is optional. A trailing slash selects a directory de' +
    'fault.","maxLength":4096,"minLength":1,"type":"string"},"Reference":{"additionalProperties":false,"properties":{"anchor":{"type":["string","null"]},"available":{"type":"boolean"},"' +
    'external_uri":{"format":"uri","type":["string","null"]},"kind":{"enum":["markdown_link","related_doc","root_default"]},"label":{"type":["string","null"]},"name":{"type":"string"}},' +
    '"required":["kind","name","label","anchor","available"],"type":"object"},"SourceID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Warning":{"additionalProperties":false,"properties' +
    '":{"code":{"type":"string"},"message":{"type":"string"}},"required":["code","message"],"type":"object"}},"$schema":"https://json-schema.org/draft/2020-12/schema","additionalPropert' +
    'ies":false,"properties":{"bundle_digest":{"$ref":"#/$defs/Digest"},"canonical_uri":{"format":"uri","type":["string","null"]},"front_matter":{"$ref":"#/$defs/FrontMatter"},"front_ma' +
    'tter_status":{"enum":["present","absent","invalid"]},"index":{"type":"string"},"name":{"$ref":"#/$defs/Name"},"references":{"items":{"$ref":"#/$defs/Reference"},"type":"array"},"so' +
    'urce_id":{"$ref":"#/$defs/SourceID"},"text":{"type":"string"}},"required":["index","bundle_digest","name","text","front_matter_status","front_matter","references","source_id","cano' +
    'nical_uri"],"type":"object"}},{"name":"fetch_root_document","description":"Fetch the selected root document. README.md has priority over llm.txt.","inputSchema":{"$defs":{"ChunkID"' +
    ':{"pattern":"^[0-9a-f]{64}$","type":"string"},"Citation":{"additionalProperties":false,"properties":{"canonical_uri":{"format":"uri","type":["string","null"]},"heading_path":{"item' +
    's":{"type":"string"},"type":"array"},"line_end":{"minimum":1,"type":["integer","null"]},"line_start":{"minimum":1,"type":["integer","null"]},"name":{"$ref":"#/$defs/Name"},"source_' +
    'id":{"$ref":"#/$defs/SourceID"}},"required":["source_id","name","canonical_uri","line_start","line_end","heading_path"],"type":"object"},"Digest":{"pattern":"^[0-9a-f]{64}$","type"' +
    ':"string"},"Error":{"allOf":[{"additionalProperties":false,"properties":{"code":{"enum":["invalid_arguments","document_not_found","chunk_not_found","root_document_not_found","bundl' +
    'e_version_unavailable","unsupported_bundle_version","index_not_found","access_denied","front_matter_invalid","bundle_corrupt","semantic_unavailable","cancelled","deadline_exceeded"' +
    ',"resource_limit_exceeded","overloaded","query_too_long","response_too_large","internal_error"]},"details":{"type":"object"},"message":{"type":"string"}},"required":["code","messag' +
    'e"],"type":"object"},{"if":{"properties":{"code":{"const":"front_matter_invalid"}},"required":["code"]},"then":{"properties":{"details":{"properties":{"diagnostic":{"type":"string"' +
    '},"status":{"const":"invalid"}},"required":["status","diagnostic"]}}}}]},"FrontMatter":{"additionalProperties":true,"type":["object","null"]},"ManifestValue":{"oneOf":[{"type":"str' +
    'ing"},{"maximum":9007199254740991,"minimum":-9007199254740991,"type":"integer"},{"type":"boolean"},{"type":"null"},{"items":{"$ref":"#/$defs/ManifestValue"},"type":"array"},{"addit' +
    'ionalProperties":{"$ref":"#/$defs/ManifestValue"},"type":"object"}]},"Name":{"description":"Logical root-relative UTF-8 document name. A leading slash is optional. A trailing slash' +
    ' selects a directory default.","maxLength":4096,"minLength":1,"type":"string"},"Reference":{"additionalProperties":false,"properties":{"anchor":{"type":["string","null"]},"availabl' +
    'e":{"type":"boolean"},"external_uri":{"format":"uri","type":["string","null"]},"kind":{"enum":["markdown_link","related_doc","root_default"]},"label":{"type":["string","null"]},"na' +
    'me":{"type":"string"}},"required":["kind","name","label","anchor","available"],"type":"object"},"SourceID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Warning":{"additionalProper' +
    'ties":false,"properties":{"code":{"type":"string"},"message":{"type":"string"}},"required":["code","message"],"type":"object"}},"$schema":"https://json-schema.org/draft/2020-12/sch' +
    'ema","additionalProperties":false,"properties":{"bundle_digest":{"$ref":"#/$defs/Digest"},"index":{"type":"string"}},"required":["index"],"type":"object"},"outputSchema":{"$defs":{' +
    '"ChunkID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Citation":{"additionalProperties":false,"properties":{"canonical_uri":{"format":"uri","type":["string","null"]},"heading_pat' +
    'h":{"items":{"type":"string"},"type":"array"},"line_end":{"minimum":1,"type":["integer","null"]},"line_start":{"minimum":1,"type":["integer","null"]},"name":{"$ref":"#/$defs/Name"}' +
    ',"source_id":{"$ref":"#/$defs/SourceID"}},"required":["source_id","name","canonical_uri","line_start","line_end","heading_path"],"type":"object"},"Digest":{"pattern":"^[0-9a-f]{64}' +
    '$","type":"string"},"Error":{"allOf":[{"additionalProperties":false,"properties":{"code":{"enum":["invalid_arguments","document_not_found","chunk_not_found","root_document_not_foun' +
    'd","bundle_version_unavailable","unsupported_bundle_version","index_not_found","access_denied","front_matter_invalid","bundle_corrupt","semantic_unavailable","cancelled","deadline_' +
    'exceeded","resource_limit_exceeded","overloaded","query_too_long","response_too_large","internal_error"]},"details":{"type":"object"},"message":{"type":"string"}},"required":["code' +
    '","message"],"type":"object"},{"if":{"properties":{"code":{"const":"front_matter_invalid"}},"required":["code"]},"then":{"properties":{"details":{"properties":{"diagnostic":{"type"' +
    ':"string"},"status":{"const":"invalid"}},"required":["status","diagnostic"]}}}}]},"FrontMatter":{"additionalProperties":true,"type":["object","null"]},"ManifestValue":{"oneOf":[{"t' +
    'ype":"string"},{"maximum":9007199254740991,"minimum":-9007199254740991,"type":"integer"},{"type":"boolean"},{"type":"null"},{"items":{"$ref":"#/$defs/ManifestValue"},"type":"array"' +
    '},{"additionalProperties":{"$ref":"#/$defs/ManifestValue"},"type":"object"}]},"Name":{"description":"Logical root-relative UTF-8 document name. A leading slash is optional. A trail' +
    'ing slash selects a directory default.","maxLength":4096,"minLength":1,"type":"string"},"Reference":{"additionalProperties":false,"properties":{"anchor":{"type":["string","null"]},' +
    '"available":{"type":"boolean"},"external_uri":{"format":"uri","type":["string","null"]},"kind":{"enum":["markdown_link","related_doc","root_default"]},"label":{"type":["string","nu' +
    'll"]},"name":{"type":"string"}},"required":["kind","name","label","anchor","available"],"type":"object"},"SourceID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Warning":{"additio' +
    'nalProperties":false,"properties":{"code":{"type":"string"},"message":{"type":"string"}},"required":["code","message"],"type":"object"}},"$schema":"https://json-schema.org/draft/20' +
    '20-12/schema","additionalProperties":false,"properties":{"bundle_digest":{"$ref":"#/$defs/Digest"},"canonical_uri":{"format":"uri","type":["string","null"]},"front_matter":{"$ref":' +
    '"#/$defs/FrontMatter"},"front_matter_status":{"enum":["present","absent","invalid"]},"index":{"type":"string"},"name":{"$ref":"#/$defs/Name"},"references":{"items":{"$ref":"#/$defs' +
    '/Reference"},"type":"array"},"source_id":{"$ref":"#/$defs/SourceID"},"text":{"type":"string"}},"required":["index","bundle_digest","name","text","front_matter_status","front_matter' +
    '","references","source_id","canonical_uri"],"type":"object"}},{"name":"front_matter","description":"Fetch typed front matter without document or chunk text.","inputSchema":{"$defs"' +
    ':{"ChunkID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Citation":{"additionalProperties":false,"properties":{"canonical_uri":{"format":"uri","type":["string","null"]},"heading_p' +
    'ath":{"items":{"type":"string"},"type":"array"},"line_end":{"minimum":1,"type":["integer","null"]},"line_start":{"minimum":1,"type":["integer","null"]},"name":{"$ref":"#/$defs/Name' +
    '"},"source_id":{"$ref":"#/$defs/SourceID"}},"required":["source_id","name","canonical_uri","line_start","line_end","heading_path"],"type":"object"},"Digest":{"pattern":"^[0-9a-f]{6' +
    '4}$","type":"string"},"Error":{"allOf":[{"additionalProperties":false,"properties":{"code":{"enum":["invalid_arguments","document_not_found","chunk_not_found","root_document_not_fo' +
    'und","bundle_version_unavailable","unsupported_bundle_version","index_not_found","access_denied","front_matter_invalid","bundle_corrupt","semantic_unavailable","cancelled","deadlin' +
    'e_exceeded","resource_limit_exceeded","overloaded","query_too_long","response_too_large","internal_error"]},"details":{"type":"object"},"message":{"type":"string"}},"required":["co' +
    'de","message"],"type":"object"},{"if":{"properties":{"code":{"const":"front_matter_invalid"}},"required":["code"]},"then":{"properties":{"details":{"properties":{"diagnostic":{"typ' +
    'e":"string"},"status":{"const":"invalid"}},"required":["status","diagnostic"]}}}}]},"FrontMatter":{"additionalProperties":true,"type":["object","null"]},"ManifestValue":{"oneOf":[{' +
    '"type":"string"},{"maximum":9007199254740991,"minimum":-9007199254740991,"type":"integer"},{"type":"boolean"},{"type":"null"},{"items":{"$ref":"#/$defs/ManifestValue"},"type":"arra' +
    'y"},{"additionalProperties":{"$ref":"#/$defs/ManifestValue"},"type":"object"}]},"Name":{"description":"Logical root-relative UTF-8 document name. A leading slash is optional. A tra' +
    'iling slash selects a directory default.","maxLength":4096,"minLength":1,"type":"string"},"Reference":{"additionalProperties":false,"properties":{"anchor":{"type":["string","null"]' +
    '},"available":{"type":"boolean"},"external_uri":{"format":"uri","type":["string","null"]},"kind":{"enum":["markdown_link","related_doc","root_default"]},"label":{"type":["string","' +
    'null"]},"name":{"type":"string"}},"required":["kind","name","label","anchor","available"],"type":"object"},"SourceID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Warning":{"addit' +
    'ionalProperties":false,"properties":{"code":{"type":"string"},"message":{"type":"string"}},"required":["code","message"],"type":"object"}},"$schema":"https://json-schema.org/draft/' +
    '2020-12/schema","additionalProperties":false,"properties":{"bundle_digest":{"$ref":"#/$defs/Digest"},"index":{"type":"string"},"name":{"$ref":"#/$defs/Name"}},"required":["index","' +
    'name"],"type":"object"},"outputSchema":{"$defs":{"ChunkID":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Citation":{"additionalProperties":false,"properties":{"canonical_uri":{"for' +
    'mat":"uri","type":["string","null"]},"heading_path":{"items":{"type":"string"},"type":"array"},"line_end":{"minimum":1,"type":["integer","null"]},"line_start":{"minimum":1,"type":[' +
    '"integer","null"]},"name":{"$ref":"#/$defs/Name"},"source_id":{"$ref":"#/$defs/SourceID"}},"required":["source_id","name","canonical_uri","line_start","line_end","heading_path"],"t' +
    'ype":"object"},"Digest":{"pattern":"^[0-9a-f]{64}$","type":"string"},"Error":{"allOf":[{"additionalProperties":false,"properties":{"code":{"enum":["invalid_arguments","document_not' +
    '_found","chunk_not_found","root_document_not_found","bundle_version_unavailable","unsupported_bundle_version","index_not_found","access_denied","front_matter_invalid","bundle_corru' +
    'pt","semantic_unavailable","cancelled","deadline_exceeded","resource_limit_exceeded","overloaded","query_too_long","response_too_large","internal_error"]},"details":{"type":"object' +
    '"},"message":{"type":"string"}},"required":["code","message"],"type":"object"},{"if":{"properties":{"code":{"const":"front_matter_invalid"}},"required":["code"]},"then":{"propertie' +
    's":{"details":{"properties":{"diagnostic":{"type":"string"},"status":{"const":"invalid"}},"required":["status","diagnostic"]}}}}]},"FrontMatter":{"additionalProperties":true,"type"' +
    ':["object","null"]},"ManifestValue":{"oneOf":[{"type":"string"},{"maximum":9007199254740991,"minimum":-9007199254740991,"type":"integer"},{"type":"boolean"},{"type":"null"},{"items' +
    '":{"$ref":"#/$defs/ManifestValue"},"type":"array"},{"additionalProperties":{"$ref":"#/$defs/ManifestValue"},"type":"object"}]},"Name":{"description":"Logical root-relative UTF-8 do' +
    'cument name. A leading slash is optional. A trailing slash selects a directory default.","maxLength":4096,"minLength":1,"type":"string"},"Reference":{"additionalProperties":false,"' +
    'properties":{"anchor":{"type":["string","null"]},"available":{"type":"boolean"},"external_uri":{"format":"uri","type":["string","null"]},"kind":{"enum":["markdown_link","related_do' +
    'c","root_default"]},"label":{"type":["string","null"]},"name":{"type":"string"}},"required":["kind","name","label","anchor","available"],"type":"object"},"SourceID":{"pattern":"^[0' +
    '-9a-f]{64}$","type":"string"},"Warning":{"additionalProperties":false,"properties":{"code":{"type":"string"},"message":{"type":"string"}},"required":["code","message"],"type":"obje' +
    'ct"}},"$schema":"https://json-schema.org/draft/2020-12/schema","additionalProperties":false,"properties":{"bundle_digest":{"$ref":"#/$defs/Digest"},"front_matter":{"additionalPrope' +
    'rties":true,"properties":{},"required":[],"type":"object"},"index":{"type":"string"},"name":{"$ref":"#/$defs/Name"},"status":{"enum":["present","absent"]}},"required":["index","bun' +
    'dle_digest","name","status","front_matter"],"type":"object"}}]';
end;
end.
