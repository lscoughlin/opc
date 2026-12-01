#!/usr/bin/env python3
"""Create a relocatable OPC builder or runtime artifact directory."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
from typing import NoReturn


ROOT = Path(__file__).resolve().parent.parent
NOTICE_NAMES = (
    "NodePusher-LICENSE",
    "http2components-LICENSE", "mORMot2-LICENCE.md", "openssl-LICENSE.txt",
    "sqlite-blessing.txt", "libyaml-LICENSE", "cmark-COPYING",
    "onnxruntime-LICENSE", "USearch-LICENSE", "utf8proc-LICENSE.md",
    "model-Apache-2.0.txt",
)


def fail(message: str) -> "NoReturn":
    print(f"package-artifact: {message}", file=sys.stderr)
    raise SystemExit(2)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def read_model_manifest(manifest_path: Path, lock_path: Path) -> dict:
    try:
        data = manifest_path.read_bytes()
        lock_text = lock_path.read_text(encoding="utf-8")
    except OSError as error:
        fail(f"cannot read model asset pins: {error}")
    match = re.search(r"(?m)^embedding_model:\n((?:^  .*\n)*)", lock_text)
    digest_match = re.search(r"(?m)^  manifest_sha256: ([0-9a-f]{64})$",
                             match.group(1) if match else "")
    if digest_match is None or hashlib.sha256(data).hexdigest() != digest_match.group(1):
        fail("model asset manifest does not match deps.lock")
    try:
        manifest = json.loads(data)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        fail(f"model asset manifest is invalid JSON: {error}")
    if (not isinstance(manifest, dict) or manifest.get("schema") != 1 or
            not isinstance(manifest.get("model"), dict) or
            not isinstance(manifest.get("tokenizer"), dict) or
            not isinstance(manifest.get("model_id"), str) or
            not isinstance(manifest.get("license"), str)):
        fail("model asset manifest has an invalid profile")
    for key in ("model", "tokenizer"):
        entry = manifest[key]
        if not {"path", "size_bytes", "sha256"}.issubset(entry):
            fail(f"model asset manifest has an invalid {key} record")
        validate_pin(entry, "model", f"{key} asset")
    return manifest


def run(command: list[str]) -> str:
    try:
        return subprocess.run(command, check=True, text=True,
                              stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE).stdout
    except (OSError, subprocess.CalledProcessError) as error:
        fail(f"command failed: {' '.join(command)} ({error})")


def copy_file(source: Path, destination: Path) -> None:
    if not source.is_file():
        fail(f"required artifact is missing: {source}")
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, destination)


def validate_pin(entry: dict, target: str, label: str) -> dict:
    if not isinstance(entry, dict):
        fail(f"invalid {label} pin for {target}")
    name = entry.get("path")
    size = entry.get("size_bytes")
    digest = entry.get("sha256")
    if (not isinstance(name, str) or Path(name).name != name or
            name in (".", "..") or "/" in name or "\\" in name or
            not isinstance(size, int) or isinstance(size, bool) or size <= 0 or
            not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest)):
        fail(f"invalid {label} pin values for {target}")
    return entry


def patch_darwin_bridge(binary: Path, bridge: Path) -> None:
    if not shutil.which("otool") or not shutil.which("install_name_tool"):
        fail("Darwin packaging requires otool and install_name_tool")
    load_info = run(["otool", "-L", str(binary)])
    old_names = []
    for line in load_info.splitlines()[1:]:
        name = line.strip().split(" (compatibility version", 1)[0]
        if Path(name).name == bridge.name:
            old_names.append(name)
    if not old_names:
        fail(f"{binary.name} has no ONNX bridge load command")
    for old_name in old_names:
        run(["install_name_tool", "-change", old_name,
             "@loader_path/" + bridge.name, str(binary)])
    run(["install_name_tool", "-id", "@loader_path/" + bridge.name,
         str(bridge)])
    checked = run(["otool", "-L", str(binary)])
    if "@loader_path/" + bridge.name not in checked:
        fail(f"{binary.name} still lacks a relocatable bridge reference")


def target_platform(value: str) -> tuple[str, str]:
    if value == "host":
        system = platform.system().lower()
        machine = platform.machine().lower()
        if machine in ("arm64", "aarch64"):
            cpu = "aarch64"
        elif machine in ("x86_64", "amd64"):
            cpu = "x86_64"
        else:
            fail(f"unsupported host CPU: {machine}")
        if system == "darwin":
            os_name = "darwin"
        elif system == "linux":
            os_name = "linux"
        else:
            fail(f"unsupported host operating system: {system}")
        return cpu, os_name
    parts = value.split("-")
    if len(parts) != 2 or parts[0] not in ("aarch64", "x86_64") or \
            parts[1] not in ("darwin", "linux"):
        fail("target must be host, aarch64-darwin, x86_64-darwin, aarch64-linux, or x86_64-linux")
    return parts[0], parts[1]


def make_launcher(path: Path, executable: str, binary: str,
                  onnx_name: str, usearch_name: str | None,
                  target_os: str) -> None:
    lines = [
        "#!/bin/sh", "set -eu",
        'base=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)',
        'export OPC_MODEL_ASSETS_MANIFEST_PATH="${OPC_MODEL_ASSETS_MANIFEST_PATH:-$base/share/opc/model-assets.json}"',
        f'export OPC_ONNXRUNTIME_LIBRARY_PATH="${{OPC_ONNXRUNTIME_LIBRARY_PATH:-$base/lib/{onnx_name}}}"',
    ]
    if usearch_name:
        lines.append(f'export OPC_USEARCH_LIBRARY_PATH="${{OPC_USEARCH_LIBRARY_PATH:-$base/lib/{usearch_name}}}"')
    if target_os == "darwin":
        lines.append('export OPC_SQLITE_LIBRARY_PATH="${OPC_SQLITE_LIBRARY_PATH:-$base/lib/libsqlite3.dylib}"')
        lines.append('export OPENSSL_LIBPATH="${OPENSSL_LIBPATH:-$base/lib/}"')
    else:
        lines.append('export LD_LIBRARY_PATH="$base/bin:$base/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"')
    lines.extend([f'exec "$base/bin/{binary}" "$@"', ""])
    path.write_text("\n".join(lines), encoding="utf-8")
    path.chmod(0o755)


def inventory(directory: Path, profile: str, target: str) -> dict:
    entries = []
    for path in sorted(directory.rglob("*")):
        if not path.is_file() or path.name in ("inventory.json", "SHA256SUMS"):
            continue
        relative = path.relative_to(directory).as_posix()
        entries.append({"path": relative, "size_bytes": path.stat().st_size,
                        "sha256": sha256(path)})
    payload = {"schema": 1, "profile": profile, "target": target,
               "files": entries}
    (directory / "inventory.json").write_text(
        json.dumps(payload, sort_keys=True, indent=2) + "\n", encoding="utf-8")
    checksum_lines = []
    for path in sorted(directory.rglob("*")):
        if path.is_file() and path.name != "SHA256SUMS":
            checksum_lines.append(f"{sha256(path)}  {path.relative_to(directory).as_posix()}")
    (directory / "SHA256SUMS").write_text("\n".join(checksum_lines) + "\n",
                                           encoding="utf-8")
    return payload


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("profile", choices=("builder", "runtime"))
    parser.add_argument("--target", default="host")
    parser.add_argument("--build-dir", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    cpu, os_name = target_platform(args.target)
    target = f"{cpu}-{os_name}"
    output = args.output.resolve()
    if output.exists():
        fail(f"output already exists: {output}")
    output.parent.mkdir(parents=True, exist_ok=True)
    build = args.build_dir or ROOT / "out" / "fpc" / target / "Release"
    build = build.resolve()
    executable = "opc-pack" if args.profile == "builder" else "opc-mcp"
    dependency_manifest = ROOT / "build" / "dependencies" / "model-assets.json"
    model_manifest = read_model_manifest(dependency_manifest, ROOT / "deps.lock")
    runtime_entry = dependency_runtime_entry(target)
    onnx_name = runtime_entry["path"]
    onnx_source = ROOT / "third_party" / "onnxruntime" / "lib" / onnx_name
    if not onnx_source.is_file():
        fail(f"no pinned ONNX Runtime binary for {target}; required {onnx_name} is not present")
    expected_size = runtime_entry["size_bytes"]
    expected_hash = runtime_entry["sha256"]
    if onnx_source.stat().st_size != expected_size or sha256(onnx_source) != expected_hash:
        fail(f"ONNX Runtime binary does not match the {target} pin")
    binary_source = build / executable
    bridge_source = ROOT / "out" / "native-bridges" / (
        "libopc_onnx_bridge.dylib" if os_name == "darwin" else "libopc_onnx_bridge.so")
    if not binary_source.is_file():
        fail(f"built {executable} is missing: {binary_source}")
    if os_name == "darwin":
        archs = set(run(["lipo", "-archs", str(binary_source)]).split())
        expected_arch = "arm64" if cpu == "aarch64" else "x86_64"
        if expected_arch not in archs:
            fail(f"{executable} does not contain the target architecture {expected_arch}")
    if not bridge_source.is_file():
        fail(f"ONNX bridge is missing: {bridge_source}")

    output.mkdir(parents=True)
    bin_dir = output / "bin"
    lib_dir = output / "lib"
    share = output / "share" / "opc"
    bin_dir.mkdir()
    lib_dir.mkdir()
    share.mkdir(parents=True)
    binary_name = executable + ".bin"
    copy_file(binary_source, bin_dir / binary_name)
    bridge_name = bridge_source.name
    copy_file(bridge_source, bin_dir / bridge_name)
    copy_file(onnx_source, lib_dir / onnx_name)
    usearch_source = ROOT / "out" / "usearch-build" / (
        "libusearch.dylib" if os_name == "darwin" else "libusearch.so")
    usearch_name = usearch_source.name if usearch_source.is_file() else None
    if usearch_name:
        copy_file(usearch_source, lib_dir / usearch_name)

    copy_file(dependency_manifest, share / "model-assets.json")
    copy_file(ROOT / "deps.lock", share / "deps.lock")
    schemas = ROOT / "schemas"
    if schemas.is_dir():
        shutil.copytree(schemas, share / "schemas")
    notice_dir = share / "notices"
    notice_dir.mkdir()
    copy_file(ROOT / "LICENSE", share / "LICENSE")
    copy_file(ROOT / "LICENSE", notice_dir / "OPC-LICENSE")
    for notice in NOTICE_NAMES:
        copy_file(ROOT / "build" / "dependencies" / "notices" / notice,
                  notice_dir / notice)
    shutil.copytree(ROOT / "doc", share / "doc")
    shutil.copytree(ROOT / "examples", share / "examples")

    if os_name == "darwin":
        patch_darwin_bridge(bin_dir / binary_name, bin_dir / bridge_name)
        host_libraries = platform_runtime_libraries(target)
        for library in host_libraries:
            source = Path(library["source_path"])
            if not source.is_file():
                fail(f"pinned {library['name']} library is missing: {source}")
            if source.stat().st_size != library["size_bytes"] or sha256(source) != library["sha256"]:
                fail(f"pinned {library['name']} library does not match its digest")
            copy_file(source, lib_dir / library["path"])
        patch_darwin_openssl(lib_dir / "libssl.3.dylib")
    else:
        host_libraries = []
    launcher = bin_dir / executable
    make_launcher(launcher, executable, binary_name, onnx_name, usearch_name,
                  target_os=os_name)
    deps = {
        "schema": 1, "profile": args.profile, "target": target,
        "runtime_libraries": [
            {"name": item["name"], "path": f"lib/{item['path']}",
             "size_bytes": (lib_dir / item["path"]).stat().st_size,
             "source_sha256": item["sha256"],
             "sha256": sha256(lib_dir / item["path"])}
            for item in host_libraries
        ] + [
            {"name": "ONNX Runtime", "path": f"lib/{onnx_name}",
             "size_bytes": (lib_dir / onnx_name).stat().st_size,
             "source_sha256": expected_hash,
             "sha256": sha256(lib_dir / onnx_name)},
            {"name": "USearch", "path": f"lib/{usearch_name}" if usearch_name else None,
             "optional": True},
        ],
        "external_model_assets": [
            {"path": item["path"], "size_bytes": item["size_bytes"],
             "sha256": item["sha256"], "source_revision": item.get("revision")}
            for item in (model_manifest["model"], model_manifest["tokenizer"])
        ],
        "model_id": model_manifest["model_id"],
        "model_license": model_manifest["license"],
        "model_manifest": "share/opc/model-assets.json",
        "source_dependency_lock": "share/opc/deps.lock",
    }
    (output / "dependencies.json").write_text(
        json.dumps(deps, sort_keys=True, indent=2) + "\n", encoding="utf-8")
    inventory(output, args.profile, target)
    print(f"Created {args.profile} artifact: {output}")


def dependency_runtime_entry(target: str) -> dict:
    artifacts_path = ROOT / "build" / "dependencies" / "platform-libraries.json"
    try:
        manifest = json.loads(artifacts_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        fail(f"cannot read platform library pins: {error}")
    artifacts = manifest.get("artifacts", {})
    entry = artifacts.get(target)
    if not isinstance(entry, dict):
        fail(f"no ONNX Runtime artifact pin for {target}; Linux packages need a verified platform binary and SHA-256 pin")
    if set(entry) != {"path", "size_bytes", "sha256"}:
        fail(f"invalid ONNX Runtime artifact pin for {target}")
    return validate_pin(entry, target, "ONNX Runtime artifact")


def platform_runtime_libraries(target: str) -> list[dict]:
    path = ROOT / "build" / "dependencies" / "platform-libraries.json"
    try:
        manifest = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        fail(f"cannot read platform library pins: {error}")
    libraries = manifest.get("host_runtime_libraries", {}).get(target)
    if not isinstance(libraries, list):
        fail(f"no pinned SQLite/OpenSSL runtime library set for {target}")
    for entry in libraries:
        if not isinstance(entry, dict) or set(entry) != {
                "name", "source_path", "path", "size_bytes", "sha256"}:
            fail(f"invalid host runtime library pin for {target}")
        validate_pin(entry, target, str(entry.get("name", "host library")))
        if not isinstance(entry["source_path"], str) or not Path(entry["source_path"]).is_absolute():
            fail(f"invalid host library source path for {target}")
    return libraries


def patch_darwin_openssl(ssl_path: Path) -> None:
    output = run(["otool", "-L", str(ssl_path)])
    crypto_names = []
    for line in output.splitlines()[1:]:
        name = line.strip().split(" (compatibility version", 1)[0]
        if Path(name).name == "libcrypto.3.dylib":
            crypto_names.append(name)
    if not crypto_names:
        fail("pinned libssl.3.dylib has no libcrypto.3.dylib dependency")
    for old_name in crypto_names:
        run(["install_name_tool", "-change", old_name,
             "@loader_path/libcrypto.3.dylib", str(ssl_path)])
    checked = run(["otool", "-L", str(ssl_path)])
    if "@loader_path/libcrypto.3.dylib" not in checked:
        fail("packaged OpenSSL still has an external libcrypto path")
    run(["codesign", "--force", "--sign", "-", "--timestamp=none",
         str(ssl_path)])
    run(["codesign", "--verify", "--strict", str(ssl_path)])


if __name__ == "__main__":
    main()
