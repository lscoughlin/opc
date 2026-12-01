"""Check version 1 contract schemas and examples, with optional full validation."""
import argparse
import copy
import json
import hashlib
import re
import sys
from urllib.parse import unquote
import posixpath
import unicodedata
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MAX_IJSON_INTEGER = (1 << 53) - 1
JSONSCHEMA_VERSION = "4.26.0"

def load(path):
    return json.loads(path.read_text(encoding="utf-8"))

def canonical_json_bytes(value):
    """Encode the supported manifest subset of RFC 8785 JSON canonically."""
    if value is None: return b"null"
    if value is True: return b"true"
    if value is False: return b"false"
    if isinstance(value, int):
        if abs(value) > MAX_IJSON_INTEGER: raise ValueError("integer is outside the I-JSON safe range")
        return str(value).encode("ascii")
    if isinstance(value, float): raise ValueError("manifest numbers must be integers")
    if isinstance(value, str):
        value.encode("utf-8", errors="strict")
        return json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    if isinstance(value, list):
        return b"[" + b",".join(canonical_json_bytes(item) for item in value) + b"]"
    if isinstance(value, dict):
        if not all(isinstance(key, str) for key in value): raise ValueError("object keys must be strings")
        ordered = sorted(value, key=lambda key: key.encode("utf-16be", errors="strict"))
        return b"{" + b",".join(canonical_json_bytes(key) + b":" + canonical_json_bytes(value[key]) for key in ordered) + b"}"
    raise ValueError(f"unsupported JSON value: {type(value).__name__}")

def normalize_text(value):
    return unicodedata.normalize("NFC", value.replace("\r\n", "\n").replace("\r", "\n"))

def chunk_identity(source_id, policy, position, text):
    encoded_position = canonical_json_bytes(position)
    content_digest = hashlib.sha256(normalize_text(text).encode("utf-8")).digest()
    preimage = (b"opc.chunk/1\0" + source_id.encode("ascii") + b"\0" + policy.encode("utf-8")
                + b"\0" + encoded_position + b"\0" + content_digest)
    return hashlib.sha256(preimage).hexdigest()

def type_ok(value, expected):
    types = expected if isinstance(expected, list) else [expected]
    return any({
        "object": lambda: isinstance(value, dict),
        "array": lambda: isinstance(value, list),
        "string": lambda: isinstance(value, str),
        "integer": lambda: isinstance(value, int) and not isinstance(value, bool),
        "number": lambda: isinstance(value, (int, float)) and not isinstance(value, bool),
        "boolean": lambda: isinstance(value, bool),
        "null": lambda: value is None,
    }[t]() for t in types)

def normalize_name(value):
    if not isinstance(value, str) or not value or "\\" in value or "\0" in value or "?" in value:
        raise ValueError("invalid name")
    try:
        value.encode("utf-8", errors="strict")
    except UnicodeEncodeError as error:
        raise ValueError("name is not valid UTF-8") from error
    if value.startswith("//"):
        raise ValueError("repeated leading slash")
    if re.search(r"%(?![0-9A-Fa-f]{2})", value): raise ValueError("bad escape")
    try:
        value = unquote(value, errors="strict")
    except UnicodeDecodeError as error:
        raise ValueError("percent escapes are not valid UTF-8") from error
    if "\\" in value or "\0" in value or "?" in value: raise ValueError("invalid decoded name")
    if not value or value.startswith("//"):
        raise ValueError("empty name or repeated decoded leading slash")
    trailing = value.endswith("/")
    value = value[1:] if value.startswith("/") else value
    normalized = posixpath.normpath(value)
    if normalized == ".." or normalized.startswith("../"): raise ValueError("root escape")
    if normalized == ".": normalized = ""
    return "/" if not normalized and trailing else normalized + ("/" if trailing and normalized else "")

def resolve_default(name, available):
    canonical = normalize_name(name)
    base = "" if canonical == "/" else canonical
    if canonical != "/" and not canonical.endswith("/"): return None
    for leaf in ("README.md", "llm.txt"):
        candidate = f"{base}{leaf}"
        if candidate in available: return candidate
    return None

def check_build_semantics(config):
    profile_ids = [profile["id"] for profile in config["embedding_profiles"]]
    corpus_names = [corpus["name"] for corpus in config["corpora"]]
    assert len(profile_ids) == len(set(profile_ids)), "embedding profile IDs must be unique"
    assert len(corpus_names) == len(set(corpus_names)), "corpus names must be unique"
    for corpus in config["corpora"]:
        assert corpus["embedding_profile_id"] in profile_ids, "corpus references an unknown embedding profile"
        index = corpus["vector_index"]
        if index["profile"] == "hnsw":
            construction = index["construction"]
            assert construction["expansion_add"] >= construction["connectivity"], "HNSW expansion_add must be at least connectivity"
        prefixes = [root["logical_prefix"].strip("/") for root in corpus["source_roots"]]
        for prefix in prefixes:
            if prefix: assert normalize_name(prefix) == prefix, "source root logical prefix is not canonical"

def check_aliases(aliases, publishable_names):
    """Validate the corpus-dependent rules that JSON Schema cannot express."""
    published = set(publishable_names)
    alias_names = set(aliases)
    if len(alias_names) != len(aliases): raise ValueError("duplicate alias name")
    if alias_names & published: raise ValueError("alias conflicts with a published document name")
    for alias, target in aliases.items():
        if normalize_name(alias) != alias or alias.endswith("/"):
            raise ValueError("alias name is not a canonical file name")
        if normalize_name(target) != target or target.endswith("/"):
            raise ValueError("alias target is not a canonical file name")
        leaf = alias.rsplit("/", 1)[-1]
        if leaf in ("README.md", "llm.txt"):
            raise ValueError("an alias cannot shadow a directory default")
        if target in alias_names: raise ValueError("alias chains are not allowed")
        if target not in published: raise ValueError("alias target is not publishable")

def check_search_subset(documents, searchable):
    if not set(searchable) <= set(documents): raise ValueError("search set is not a subset of published documents")

def deduplicate_logical_sources(sources):
    by_name = {}
    for source in sources:
        name, digest = source["name"], source["sha256"]
        if name in by_name and by_name[name] != digest: raise ValueError("duplicate logical path has different source bytes")
        by_name[name] = digest
    return by_name

def check_runtime_semantics(config):
    if config["limits"]["max_detached_sse"] > 0:
        assert config["limits"]["max_sse_queue_bytes"] >= 8388640, "SSE queue cannot hold the maximum response"
    names = [index["name"] for index in config["indexes"]]
    assert len(names) == len(set(names)), "runtime index names must be unique"
    assert any(index.get("allowed", True) for index in config["indexes"]), "runtime config needs an allowed index"
    pairs = [(model["model_sha256"], model["tokenizer_sha256"]) for model in config["models"]]
    assert len(pairs) == len(set(pairs)), "runtime model mappings must be unique"
    if config["semantic_readiness"] == "required":
        assert config["models"], "semantic readiness requires at least one model mapping"
    if config["access_policy"]["mode"] == "trusted_ingress":
        assert config["access_policy"]["trusted_ingress_cidrs"] and config["access_policy"]["identity_header"]
    if config["access_policy"]["mode"] == "mutual_tls":
        assert config["transport"] in ("http", "both") and "tls" in config["http"]
        assert config["access_policy"]["allowed_identities"], "mutual TLS needs an identity allow-list"

def check_bundle_semantics(manifest):
    files = manifest["files"]
    paths = [item["path"] for item in files]
    assert len(paths) == len(set(paths)), "bundle payload paths must be unique"
    by_path = {item["path"]: item for item in files}
    layout = manifest["vector_layout"]
    assert layout["format_version"] == 1, "unsupported vector matrix format version"
    assert layout["path"] in by_path, "vector layout path is absent"
    assert layout["rows"] == manifest["counts"]["vectors"], "vector row count differs from manifest count"
    assert layout["dimensions"] == manifest["embedding"]["dimensions"], "vector and model dimensions differ"
    assert by_path[layout["path"]]["size_bytes"] == layout["rows"] * layout["dimensions"] * 4, "float32 matrix byte size differs"
    assert manifest["provenance"]["source_count"] == manifest["counts"]["packaged_documents"], "provenance source count differs"
    assert manifest["provenance"]["source_identity_policy"] == "opc.source/1"
    if manifest["search_profile"] == "hnsw":
        assert manifest["ann"]["path"] == "vectors.usearch" and "vectors.usearch" in by_path, "ANN declaration and payload differ"
        ann = manifest["ann"]
        assert ann["engine"] == "usearch" and ann["version"] == "2.21.0"
        assert ann["serialization_compatibility"] == "usearch-c-api-2.21.0-f32-cosine-v1"
        assert ann["metric"] == "cosine" and ann["scalar_type"] == "float32"
        assert ann["construction"]["expansion_add"] >= ann["construction"]["connectivity"]

def validate(value, schema, root, path="$", depth=0):
    if depth > 64:
        raise AssertionError(f"{path}: schema reference depth exceeds 64")
    if "$ref" in schema:
        target = schema["$ref"]
        assert target.startswith("#/$defs/"), f"{path}: external ref is forbidden: {target}"
        key = target.rsplit("/", 1)[1]
        validate(value, root["$defs"][key], root, path, depth + 1)
    if "allOf" in schema:
        for child in schema["allOf"]: validate(value, child, root, path, depth + 1)
    if "anyOf" in schema:
        successes = 0
        for child in schema["anyOf"]:
            try: validate(value, child, root, path, depth + 1)
            except AssertionError: continue
            successes += 1
        assert successes > 0, f"{path}: no anyOf branch matched"
    if "oneOf" in schema:
        successes = 0
        for child in schema["oneOf"]:
            try: validate(value, child, root, path, depth + 1)
            except AssertionError: continue
            successes += 1
        assert successes == 1, f"{path}: oneOf matched {successes} branches"
    if "if" in schema:
        try:
            validate(value, schema["if"], root, path, depth + 1)
            branch = schema.get("then", {})
        except AssertionError:
            branch = schema.get("else", {})
        if branch: validate(value, branch, root, path, depth + 1)
    if "not" in schema:
        try:
            validate(value, schema["not"], root, path, depth + 1)
        except AssertionError:
            pass
        else:
            raise AssertionError(f"{path}: forbidden schema matched")
    if "type" in schema:
        assert type_ok(value, schema["type"]), f"{path}: wrong type, expected {schema['type']}"
    if "const" in schema:
        assert value == schema["const"], f"{path}: expected {schema['const']!r}"
    if "enum" in schema:
        assert value in schema["enum"], f"{path}: value is outside enum"
    if isinstance(value, dict):
        for key in schema.get("required", []): assert key in value, f"{path}: missing {key}"
        props = schema.get("properties", {})
        if schema.get("additionalProperties") is False:
            assert set(value) <= set(props), f"{path}: unknown properties {set(value)-set(props)}"
        for key, item in value.items():
            if key in props: validate(item, props[key], root, f"{path}.{key}", depth + 1)
            elif isinstance(schema.get("additionalProperties"), dict):
                validate(item, schema["additionalProperties"], root, f"{path}.{key}", depth + 1)
    if isinstance(value, list):
        assert len(value) >= schema.get("minItems", 0), f"{path}: too few items"
        assert len(value) <= schema.get("maxItems", sys.maxsize), f"{path}: too many items"
        if schema.get("uniqueItems"):
            assert len({json.dumps(x, sort_keys=True) for x in value}) == len(value), f"{path}: duplicate items"
        if "contains" in schema:
            count = 0
            for i, item in enumerate(value):
                try: validate(item, schema["contains"], root, f"{path}[{i}]", depth + 1)
                except AssertionError: continue
                count += 1
            assert count >= schema.get("minContains", 1), f"{path}: contains matches too few items"
            assert count <= schema.get("maxContains", sys.maxsize), f"{path}: contains matches too many items"
        if "items" in schema:
            for i, item in enumerate(value): validate(item, schema["items"], root, f"{path}[{i}]", depth + 1)
    if isinstance(value, str):
        assert len(value) >= schema.get("minLength", 0), f"{path}: string is too short"
        assert len(value) <= schema.get("maxLength", sys.maxsize), f"{path}: string is too long"
        if "pattern" in schema: assert re.search(schema["pattern"], value), f"{path}: pattern mismatch"
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        assert value >= schema.get("minimum", -float("inf")), f"{path}: below minimum"
        assert value <= schema.get("maximum", float("inf")), f"{path}: above maximum"

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--full", action="store_true", help="require full Draft 2020-12 validation with the pinned jsonschema version")
    args = parser.parse_args()
    schemas = sorted((ROOT / "schemas").rglob("*.json"))
    assert schemas, "no schemas found"
    for path in schemas: load(path)
    try:
        from jsonschema import Draft202012Validator
        from importlib.metadata import version as package_version
        installed_jsonschema_version = package_version("jsonschema")
    except ImportError:
        Draft202012Validator = None
        installed_jsonschema_version = None
    if args.full and Draft202012Validator is None:
        raise SystemExit("full validation requires test/contracts/requirements.txt; install it with python -m pip install -r test/contracts/requirements.txt")
    if args.full and installed_jsonschema_version != JSONSCHEMA_VERSION:
        raise SystemExit(f"full validation requires jsonschema {JSONSCHEMA_VERSION}; found {installed_jsonschema_version}")
    upstream_lock = load(ROOT / "schemas/mcp/upstream.lock.json")
    for entry in upstream_lock["revisions"]:
        source = (ROOT / "schemas/mcp" / entry["protocol_version"] / "upstream.schema.json").read_bytes()
        assert len(source) == entry["schema_size_bytes"]
        assert hashlib.sha256(source).hexdigest() == entry["schema_sha256"]
        assert hashlib.sha1(b"blob " + str(len(source)).encode() + b"\0" + source).hexdigest() == entry["git_blob_sha1"]
    if Draft202012Validator:
        for path in (p for p in schemas if p.name.endswith(".schema.json")):
            Draft202012Validator.check_schema(load(path))
        for revision in ("2025-11-25", "2026-07-28"):
            upstream = ROOT / f"schemas/mcp/{revision}/upstream.schema.json"
            full = load(upstream)
            Draft202012Validator.check_schema(full)

    # Shared tool definitions are generated once; this check prevents drift.
    tool_schemas = [load(p) for p in sorted((ROOT / "schemas/tools/v1").glob("*.input.schema.json"))]
    baseline_defs = tool_schemas[0]["$defs"]
    assert all(schema["$defs"] == baseline_defs for schema in tool_schemas), "shared tool definitions differ"

    for kind, fixture in (("search", "search-result.json"), ("list_indexes", "list-indexes.json"),
                          ("get_chunk", "get-chunk.json"), ("fetch_document", "fetch-linked-document.json"),
                          ("fetch_root_document", "root-document.json"), ("front_matter", "front-matter.json")):
        schema = load(ROOT / f"schemas/tools/v1/{kind}.output.schema.json")
        validate(load(ROOT / "test/fixtures/contracts/navigation" / fixture), schema, schema)
    nav_schema = load(ROOT / "schemas/tools/v1/search.output.schema.json")
    validate(load(ROOT / "test/fixtures/contracts/navigation/search-directory-navigation.json"), nav_schema, nav_schema)
    name_cases = load(ROOT / "test/fixtures/contracts/navigation/name-cases.json")
    for case in name_cases["normalization"]:
        assert normalize_name(case["input"]) == case["canonical"]
    for name in name_cases["rejected"]:
        try: normalize_name(name)
        except ValueError: pass
        else: raise AssertionError(f"unsafe name was accepted: {name}")
    for case in name_cases["defaults"]:
        assert resolve_default(case["name"], case["available"]) == case["expected"]

    # Bundle, build, and runtime examples exercise every versioned schema.
    config_cases = (("config/manifest-v1.json", "schemas/bundle/v1/manifest.schema.json"),
                    ("config/manifest-hnsw-v1.json", "schemas/bundle/v1/manifest.schema.json"),
                    ("config/build-v1.json", "schemas/build/v1/config.schema.json"),
                    ("config/build-exact-v1.json", "schemas/build/v1/config.schema.json"),
                    ("config/runtime-v1.json", "schemas/runtime/v1/config.schema.json"),
                    ("config/runtime-http-mtls-v1.json", "schemas/runtime/v1/config.schema.json"))
    for path, schema_path in config_cases:
        schema = load(ROOT / schema_path)
        value = load(ROOT / "test/fixtures/contracts" / path)
        validate(value, schema, schema)
        if Draft202012Validator:
            Draft202012Validator(schema).validate(value)
        if path.startswith("config/manifest-"): check_bundle_semantics(value)
        if path.startswith("config/build-"): check_build_semantics(value)
        if path.startswith("config/runtime-"): check_runtime_semantics(value)
    runtime_schema = load(ROOT / "schemas/runtime/v1/config.schema.json")
    runtime_http = load(ROOT / "test/fixtures/contracts/config/runtime-http-mtls-v1.json")
    empty_mtls_identities = copy.deepcopy(runtime_http)
    empty_mtls_identities["access_policy"]["allowed_identities"] = []
    if Draft202012Validator:
        assert not Draft202012Validator(runtime_schema).is_valid(empty_mtls_identities)
    empty_allowed_indexes = copy.deepcopy(runtime_http)
    empty_allowed_indexes["indexes"][0]["allowed"] = False
    if Draft202012Validator:
        assert not Draft202012Validator(runtime_schema).is_valid(empty_allowed_indexes)
    provenance_schema = load(ROOT / "schemas/bundle/v1/provenance.schema.json")
    provenance = load(ROOT / "test/fixtures/contracts/config/provenance.json")
    validate(provenance, provenance_schema, provenance_schema)
    provenance_bytes = (ROOT / "test/fixtures/contracts/config/provenance.json").read_bytes()
    manifest = load(ROOT / "test/fixtures/contracts/config/manifest-v1.json")
    provenance_file = next(f for f in manifest["files"] if f["path"] == "provenance.json")
    assert provenance_file["size_bytes"] == len(provenance_bytes)
    assert provenance_file["sha256"] == hashlib.sha256(provenance_bytes).hexdigest()
    if Draft202012Validator: Draft202012Validator(provenance_schema).validate(provenance)
    manifest = load(ROOT / "test/fixtures/contracts/config/manifest-v1.json")
    digest_payload = {key: value for key, value in manifest.items() if key != "bundle_digest"}
    digest_bytes = canonical_json_bytes(digest_payload)
    assert hashlib.sha256(digest_bytes).hexdigest() == manifest["bundle_digest"], "manifest digest mismatch"
    canonical_case = load(ROOT / "test/fixtures/contracts/canonical-utf16.json")
    canonical_bytes = canonical_json_bytes(canonical_case["value"])
    assert canonical_bytes.hex() == canonical_case["canonical_utf8_hex"]
    assert canonical_bytes.decode("utf-8") == canonical_case["canonical"]
    for rejected in (9007199254740992, 1.25, "\ud800"):
        try: canonical_json_bytes(rejected)
        except (ValueError, UnicodeError): pass
        else: raise AssertionError(f"non-I-JSON manifest value was accepted: {rejected!r}")

    # Rejection cases cover schema validation and resolver/parser semantics.
    search_schema = load(ROOT / "schemas/tools/v1/search.input.schema.json")
    too_many = load(ROOT / "test/fixtures/contracts/rejections/search-top-n-too-high.json")
    try: validate(too_many["arguments"], search_schema, search_schema)
    except AssertionError: pass
    else: raise AssertionError("top_n=51 was accepted")
    if Draft202012Validator: assert not Draft202012Validator(search_schema).is_valid(too_many["arguments"])
    bad_name = load(ROOT / "test/fixtures/contracts/rejections/name-escapes-root.json")
    assert bad_name["expected_error"] == "invalid_arguments"
    try: normalize_name(bad_name["arguments"]["name"])
    except ValueError: pass
    else: raise AssertionError("path escape was accepted")
    bad_front = load(ROOT / "test/fixtures/contracts/rejections/invalid-frontmatter.json")
    error_schema = load(ROOT / "schemas/tools/v1/error.schema.json")
    bad_error = load(ROOT / "test/fixtures/contracts/rejections/error-unknown-code.json")
    try: validate(bad_error, error_schema, error_schema)
    except AssertionError: pass
    else: raise AssertionError("unknown service error code was accepted")
    if Draft202012Validator: assert not Draft202012Validator(error_schema).is_valid(bad_error)
    error = bad_front["expected_error_object"]
    validate(error, error_schema, error_schema)
    assert error["code"] == bad_front["expected_error"]
    assert error["details"]["status"] == bad_front["expected_status"] == "invalid"
    assert "BODY SENTINEL" not in json.dumps(error) and "text" not in bad_front["returned_fields"]
    if Draft202012Validator: Draft202012Validator(error_schema).validate(error)
    for path in ("bundle-hnsw-missing-ann.json", "bundle-hnsw-missing-file.json",
                 "bundle-hnsw-version-unsupported.json", "bundle-hnsw-missing-search-expansion.json"):
        bad_manifest = load(ROOT / "test/fixtures/contracts/rejections" / path)
        schema = load(ROOT / "schemas/bundle/v1/manifest.schema.json")
        try: validate(bad_manifest, schema, schema)
        except AssertionError: pass
        else: raise AssertionError(f"invalid bundle fixture was accepted: {path}")
        if Draft202012Validator:
            assert not Draft202012Validator(schema).is_valid(bad_manifest), f"invalid bundle fixture was accepted: {path}"
    semantic_bundle = load(ROOT / "test/fixtures/contracts/rejections/bundle-vector-layout-mismatch.json")
    check_bundle_schema = load(ROOT / "schemas/bundle/v1/manifest.schema.json")
    validate(semantic_bundle, check_bundle_schema, check_bundle_schema)
    try: check_bundle_semantics(semantic_bundle)
    except AssertionError: pass
    else: raise AssertionError("bundle with mismatched vector row count was accepted")
    if Draft202012Validator: Draft202012Validator(check_bundle_schema).validate(semantic_bundle)
    invalid_hnsw_semantics = load(ROOT / "test/fixtures/contracts/rejections/bundle-hnsw-expansion-too-small.json")
    validate(invalid_hnsw_semantics, check_bundle_schema, check_bundle_schema)
    if Draft202012Validator: Draft202012Validator(check_bundle_schema).validate(invalid_hnsw_semantics)
    try: check_bundle_semantics(invalid_hnsw_semantics)
    except AssertionError: pass
    else: raise AssertionError("HNSW expansion_add below connectivity was accepted")

    bad_build = load(ROOT / "test/fixtures/contracts/rejections/build-unknown-profile.json")
    build_schema = load(ROOT / "schemas/build/v1/config.schema.json")
    validate(bad_build["config"], build_schema, build_schema)
    try: check_build_semantics(bad_build["config"])
    except AssertionError: pass
    else: raise AssertionError("unknown embedding profile was accepted")
    build_schema = load(ROOT / "schemas/build/v1/config.schema.json")
    for path in ("build-hnsw-missing-construction.json", "build-hnsw-zero-connectivity.json"):
        bad = load(ROOT / "test/fixtures/contracts/rejections" / path)
        try: validate(bad["config"], build_schema, build_schema)
        except AssertionError: pass
        else: raise AssertionError(f"invalid HNSW build config was accepted: {path}")
        if Draft202012Validator:
            assert not Draft202012Validator(build_schema).is_valid(bad["config"]), path
    bad_hnsw = load(ROOT / "test/fixtures/contracts/rejections/build-hnsw-expansion-too-small.json")
    validate(bad_hnsw["config"], build_schema, build_schema)
    try: check_build_semantics(bad_hnsw["config"])
    except AssertionError: pass
    else: raise AssertionError("HNSW expansion_add below connectivity was accepted")
    for path in ("build-alias-shadow.json", "build-alias-default.json", "build-alias-chain.json", "build-alias-missing-target.json"):
        bad = load(ROOT / "test/fixtures/contracts/rejections" / path)
        try: check_aliases(bad["aliases"], bad["publishable_names"])
        except ValueError: pass
        else: raise AssertionError(f"invalid corpus alias was accepted: {path}")
    check_aliases({"quickstart.md": "guide.md"}, ["guide.md"])
    bad_sets = load(ROOT / "test/fixtures/contracts/rejections/search-set-outside-documents.json")
    try: check_search_subset(bad_sets["documents"], bad_sets["search"])
    except ValueError: pass
    else: raise AssertionError("search set outside document set was accepted")
    duplicate_paths = load(ROOT / "test/fixtures/contracts/rejections/duplicate-logical-name-conflict.json")
    try: deduplicate_logical_sources(duplicate_paths["sources"])
    except ValueError: pass
    else: raise AssertionError("conflicting logical source path was accepted")
    same_sources = [{"name":"guide.md","sha256":"1"*64},{"name":"guide.md","sha256":"1"*64}]
    assert len(deduplicate_logical_sources(same_sources)) == 1
    bad_tls = load(ROOT / "test/fixtures/contracts/rejections/runtime-mtls-no-tls.json")
    runtime_schema = load(ROOT / "schemas/runtime/v1/config.schema.json")
    try: validate(bad_tls["config"], runtime_schema, runtime_schema)
    except AssertionError: pass
    else: raise AssertionError("mutual TLS config without TLS files was accepted")
    if Draft202012Validator:
        assert not Draft202012Validator(runtime_schema).is_valid(bad_tls["config"])
    manifest_schema = load(ROOT / "schemas/bundle/v1/manifest.schema.json")
    for path in ("bundle-number-outside-safe-range.json", "bundle-float-number.json"):
        bad = load(ROOT / "test/fixtures/contracts/rejections" / path)
        try: validate(bad, manifest_schema, manifest_schema)
        except AssertionError: pass
        else: raise AssertionError(f"manifest accepted a forbidden JSON number: {path}")
        if Draft202012Validator: assert not Draft202012Validator(manifest_schema).is_valid(bad)
    for path, schema_path in (("bundle-unknown-version.json", "schemas/bundle/v1/manifest.schema.json"),
                              ("bundle-vector-format-unsupported.json", "schemas/bundle/v1/manifest.schema.json"),
                              ("build-unknown-field.json", "schemas/build/v1/config.schema.json")):
        bad = load(ROOT / "test/fixtures/contracts/rejections" / path)
        schema = load(ROOT / schema_path)
        try: validate(bad, schema, schema)
        except AssertionError: pass
        else: raise AssertionError(f"closed v1 contract accepted incompatible input: {path}")
        if Draft202012Validator: assert not Draft202012Validator(schema).is_valid(bad)
    for path, value_key, schema_path in (
        ("build-missing-wordpiece-rule.json", "config", "schemas/build/v1/config.schema.json"),
        ("bundle-missing-wordpiece-rule.json", "manifest", "schemas/bundle/v1/manifest.schema.json"),
    ):
        bad = load(ROOT / "test/fixtures/contracts/rejections" / path)[value_key]
        schema = load(ROOT / schema_path)
        try: validate(bad, schema, schema)
        except AssertionError: pass
        else: raise AssertionError(f"WordPiece behavior fields are not mandatory: {path}")
        if Draft202012Validator: assert not Draft202012Validator(schema).is_valid(bad)

    ids = load(ROOT / "test/fixtures/contracts/id-examples.json")
    for item in ids["sources"]:
        raw_digest = bytes.fromhex(item["raw_sha256"])
        # The fixture stores the source bytes and the source-byte digest.
        raw = bytes.fromhex(item["source_hex"])
        assert hashlib.sha256(raw).hexdigest() == item["raw_sha256"]
        expected = hashlib.sha256(b"opc.source/1\0" + item["name"].encode() + b"\0" + raw_digest).hexdigest()
        assert expected == item["source_id"]
    assert len({item["source_id"] for item in ids["sources"]}) == len(ids["sources"]), "same bytes at different names need different IDs"
    for item in ids["documents"]:
        raw = item["text"].encode("utf-8")
        source_id = hashlib.sha256(b"opc.source/1\0" + item["name"].encode("utf-8") + b"\0" + hashlib.sha256(raw).digest()).hexdigest()
        chunk_id = chunk_identity(source_id, "md-1", item["position"], item["chunk_text"])
        assert item["source_id"] == source_id and item["chunk_id"] == chunk_id
        fixture_name = {"guide.md":"search-result.json","details.md":"fetch-linked-document.json","README.md":"root-document.json","guides/README.md":"directory-default.json"}[item["name"]]
        fixture = load(ROOT / "test/fixtures/contracts/navigation" / fixture_name)
        if fixture_name == "search-result.json":
            assert fixture["hits"][0]["source_id"] == source_id and fixture["hits"][0]["chunk_id"] == chunk_id
        else: assert fixture["source_id"] == source_id
    assert len({item["passage_id"] for item in ids["passages"]}) == len(ids["passages"])
    assert len({item["chunk_id"] for item in ids["passages"]}) == 1, "one chunk can map to more than one passage"
    for item in ids["passages"]:
        digest = hashlib.sha256(normalize_text(item["text"]).encode()).digest()
        preimage = b"opc.passage/1\0" + item["chunk_id"].encode() + b"\0" + str(item["ordinal"]).encode() + b"\0" + digest
        expected = int.from_bytes(hashlib.sha256(preimage).digest()[:8], "big") & ((1 << 63) - 1)
        assert expected == item["passage_id"]

    for revision in ("2025-11-25", "2026-07-28"):
        profile = load(ROOT / f"schemas/mcp/{revision}/profile.schema.json")
        transcript = load(ROOT / f"test/fixtures/contracts/protocol/{revision}.json")
        assert transcript["protocol_version"] == revision
        calls = [frame for frame in transcript["frames"] if frame.get("tool")]
        assert {frame["tool"] for frame in calls} == {"search", "list_indexes", "get_chunk", "fetch_document", "fetch_root_document", "front_matter"}
        for frame in transcript["frames"]:
            request = frame["request"]
            if revision == "2025-11-25" and request["method"] == "initialize":
                validate(request, {"$defs":profile["$defs"], **profile["$defs"]["initialize"]}, profile)
            elif revision == "2025-11-25" and not frame.get("notification"):
                validate(request, {"$defs":profile["$defs"], **profile["$defs"]["request"]}, profile)
            if revision == "2026-07-28":
                validate(request, {"$defs":profile["$defs"], **profile["$defs"]["request"]}, profile)
            if "response" in frame:
                response = frame["response"]
                assert response["jsonrpc"] == "2.0" and response["id"] == request["id"], "response ID mismatch"
                assert ("result" in response) != ("error" in response), "response must have result or error"
                if frame.get("error_case") == "jsonrpc_method_not_found":
                    assert response["error"]["code"] == -32601
                elif frame.get("error_case"):
                    result = response["result"]
                    assert result["isError"] is True
                    error_schema = load(ROOT / "schemas/tools/v1/error.schema.json")
                    validate(result["structuredContent"], error_schema, error_schema)
                    assert result["content"][0]["text"] == json.dumps(result["structuredContent"], separators=(",", ":"))
                    if revision == "2026-07-28": assert result["resultType"] == "complete"
                    else: assert "resultType" not in result
                elif request["method"] == "initialize":
                    assert response["result"]["protocolVersion"] == "2025-11-25"
                elif request["method"] == "server/discover":
                    assert "supportedVersions" in response["result"]
        for frame in calls:
            tool_schema = load(ROOT / f"schemas/tools/v1/{frame['tool']}.input.schema.json")
            validate(frame["request"]["params"]["arguments"], tool_schema, tool_schema)
            output_schema = load(ROOT / f"schemas/tools/v1/{frame['tool']}.output.schema.json")
            response = frame["response"]
            assert response["id"] == frame["request"]["id"], "request ID did not round trip"
            result = response["result"]
            assert result["isError"] is False
            if revision == "2026-07-28": assert result["resultType"] == "complete"
            validate(result["structuredContent"], output_schema, output_schema)
            if Draft202012Validator:
                Draft202012Validator(tool_schema).validate(frame["request"]["params"]["arguments"])
                Draft202012Validator(output_schema).validate(result["structuredContent"])
            decoded_text = json.loads(result["content"][0]["text"])
            assert decoded_text == result["structuredContent"], "text and structured tool results differ"
    lock = load(ROOT / "schemas/mcp/upstream.lock.json")
    assert {entry["protocol_version"] for entry in lock["revisions"]} == {"2025-11-25", "2026-07-28"}
    for entry in lock["revisions"]:
        assert entry["release_tag"] in entry["immutable_url"] and len(entry["release_commit"]) >= 7
    if Draft202012Validator:
        for revision in ("2025-11-25", "2026-07-28"):
            profile = load(ROOT / f"schemas/mcp/{revision}/profile.schema.json")
            upstream = load(ROOT / f"schemas/mcp/{revision}/upstream.schema.json")
            defs = upstream["$defs"]
            transcript = load(ROOT / f"test/fixtures/contracts/protocol/{revision}.json")
            for frame in transcript["frames"]:
                request = frame["request"]
                method = request["method"]
                request_def = None
                if revision == "2025-11-25":
                    request_def = {"initialize":"InitializeRequest","tools/list":"ListToolsRequest","tools/call":"CallToolRequest","notifications/initialized":"InitializedNotification"}.get(method)
                else:
                    request_def = {"server/discover":"DiscoverRequest","tools/list":"ListToolsRequest","tools/call":"CallToolRequest"}.get(method)
                if request_def:
                    schema = {"$schema":upstream["$schema"],"$defs":defs,"$ref":f"#/$defs/{request_def}"}
                    Draft202012Validator(schema).validate(request)
                response = frame.get("response")
                if not response: continue
                if "error" in response:
                    schema = {"$schema":upstream["$schema"],"$defs":defs,"$ref":"#/$defs/JSONRPCErrorResponse"}
                    Draft202012Validator(schema).validate(response)
                elif revision == "2026-07-28":
                    result_name = {"server/discover":"DiscoverResultResponse","tools/list":"ListToolsResultResponse","tools/call":"CallToolResultResponse"}.get(method)
                    if result_name:
                        schema = {"$schema":upstream["$schema"],"$defs":defs,"$ref":f"#/$defs/{result_name}"}
                        Draft202012Validator(schema).validate(response)
                else:
                    result_name = {"initialize":"InitializeResult","tools/list":"ListToolsResult","tools/call":"CallToolResult"}.get(method)
                    if result_name:
                        schema = {
                            "$schema": upstream["$schema"],
                            "$defs": defs,
                            "allOf": [
                                {"$ref": "#/$defs/JSONRPCResultResponse"},
                                {"properties": {"result": {"$ref": f"#/$defs/{result_name}"}}},
                            ],
                        }
                        Draft202012Validator(schema).validate(response)
    fixture_count = sum(1 for _ in (ROOT / "test/fixtures/contracts").rglob("*.json"))
    schema_count = sum(1 for path in schemas if path.name.endswith(".schema.json"))
    print(f"checked {schema_count} schemas, {fixture_count} fixtures, and both protocol transcripts")
    if Draft202012Validator:
        print(f"full JSON Schema validation: PASS (jsonschema {installed_jsonschema_version})")
    else:
        print("full JSON Schema validation: SKIPPED (jsonschema is not installed)")

if __name__ == "__main__": main()
