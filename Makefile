SHELL := /bin/sh
FPC ?= fpc
LAZBUILD ?= lazbuild
PYTHON ?= python3
FPC_PATH := $(shell command -v "$(FPC)" 2>/dev/null)
SQLITE_PREFIX ?=
SQLITE_LIBRARY_PATH ?= $(shell SQLITE_PREFIX="$(SQLITE_PREFIX)" tools/native-library-path.sh sqlite 2>/dev/null)
USEARCH_LIBRARY_PATH ?= $(shell tools/native-library-path.sh usearch 2>/dev/null)
OPENSSL_LIBPATH ?= $(shell tools/native-library-path.sh openssl 2>/dev/null)
export OPENSSL_LIBPATH
LIBYAML_PREFIX ?= $(shell if command -v brew >/dev/null 2>&1; then brew --prefix libyaml; else printf /usr; fi)
BUILD_MODE ?= Debug
TARGET_CPU := $(shell "$(FPC)" -iTP 2>/dev/null)
TARGET_OS := $(shell "$(FPC)" -iTO 2>/dev/null)
OUT := out/fpc/$(TARGET_CPU)-$(TARGET_OS)/$(BUILD_MODE)
ifeq ($(BUILD_MODE),Debug)
MODE_CONFIG := debug.cfg
else ifeq ($(BUILD_MODE),Release)
MODE_CONFIG := release.cfg
else
$(error BUILD_MODE must be Debug or Release)
endif
COMPILER_CONFIG := @build/common.cfg @build/$(MODE_CONFIG)
HTTP_UNIT_PATHS := -Fu"third_party/http2components/common/src" -Fu"third_party/http2components/server/src" -Fu"third_party/http2components/tls/openssl/src" -Fu"third_party/mORMot2/src/core" -Fu"third_party/mORMot2/src/lib" -Fu"third_party/mORMot2/src/net" -Fu"third_party/mORMot2/src/crypt"
TRANSPORT_UNITS := $(wildcard src/transport/*.pas)
TRANSPORT_TEST_UNITS := $(wildcard test/transport/*.pas)
INGEST_UNITS := $(wildcard src/ingest/*.pas)
INGEST_TEST_UNITS := $(wildcard test/ingest/*.pas)
RETRIEVAL_UNITS := $(wildcard src/retrieval/*.pas)
RETRIEVAL_TEST_UNITS := $(wildcard test/retrieval/*.pas)
RUNTIME_UNITS := $(wildcard src/runtime/*.pas)
RUNTIME_TEST_UNITS := $(wildcard test/runtime/*.pas)
BUNDLE_UNITS := $(wildcard src/bundle/*.pas)
NODEPUSHER_UNITS := $(wildcard third_party/nodepusher/src/*.pas)
NODEPUSHER_PATH := -Fu"third_party/nodepusher/src"
PACK_UNITS := $(wildcard src/pack/*.pas)
BUNDLE_TEST_UNITS := $(wildcard test/bundle/*.pas)
PACK_TEST_UNITS := $(wildcard test/pack/*.pas)
CORE_UNITS := $(wildcard src/core/*.pas)
TEST_UNITS := $(wildcard test/core/*.pas)
STORE_UNITS := $(wildcard src/store/*.pas)
STORE_TEST_UNITS := $(wildcard test/store/*.pas)
TEXT_UNITS := $(wildcard src/text/*.pas)
TEXT_TEST_UNITS := $(wildcard test/text/*.pas)
VECTOR_UNITS := $(wildcard src/vector/*.pas)
VECTOR_TEST_UNITS := $(wildcard test/vector/*.pas)
EMBED_UNITS := $(wildcard src/embed/*.pas)
EMBED_TEST_UNITS := $(wildcard test/embed/*.pas)
MCP_UNITS := $(wildcard src/mcp/*.pas)
MCP_TEST_UNITS := $(wildcard test/mcp/*.pas)

.PHONY: all build test test-contracts test-contracts-full test-mcp-wire check-source check-tooling check-toolchain build-lazarus test-lazarus probe-native deps deps-check model-assets model-assets-check native-test-libs clean
all: build

.PHONY: build-evaluation
build-evaluation: check-toolchain native-test-libs $(OUT)/opc-retrieval-evaluation

$(OUT)/opc-retrieval-evaluation: test/evaluation/opc-retrieval-evaluation.lpr $(CORE_UNITS) $(RUNTIME_UNITS) $(RETRIEVAL_UNITS) $(BUNDLE_UNITS) $(STORE_UNITS) $(TEXT_UNITS) $(VECTOR_UNITS) $(EMBED_UNITS) build/common.cfg build/debug.cfg build/release.cfg | $(OUT)
	"$(FPC)" $(COMPILER_CONFIG) -Fu"src/core" -Fu"src/runtime" -Fu"src/retrieval" -Fu"src/bundle" -Fu"src/store" -Fu"src/text" -Fu"src/vector" -Fu"src/embed" -Fl"out/utf8proc-build/prefix/lib" -Fl"out/native-bridges" -FU"$(OUT)/units" -FE"$(OUT)" -o"$@" "$<"
build: check-toolchain native-test-libs $(CORE_UNITS) $(BUNDLE_UNITS) $(STORE_UNITS) $(TEXT_UNITS) $(INGEST_UNITS) $(PACK_UNITS) $(NODEPUSHER_UNITS) $(VECTOR_UNITS) $(EMBED_UNITS) $(MCP_UNITS) $(TRANSPORT_UNITS) $(OUT)/opc-pack $(OUT)/opc-mcp $(RUNTIME_UNITS) $(RETRIEVAL_UNITS)

$(OUT):
	mkdir -p "$@/units"

$(OUT)/opc-pack: apps/opc-pack.lpr $(CORE_UNITS) $(BUNDLE_UNITS) $(STORE_UNITS) $(TEXT_UNITS) $(INGEST_UNITS) $(PACK_UNITS) $(NODEPUSHER_UNITS) $(VECTOR_UNITS) $(EMBED_UNITS) build/common.cfg build/debug.cfg build/release.cfg | $(OUT)
	"$(FPC)" $(COMPILER_CONFIG) $(HTTP_UNIT_PATHS) $(NODEPUSHER_PATH) -Fu"src/core" -Fu"src/runtime" -Fu"src/retrieval" -Fu"src/bundle" -Fu"src/store" -Fu"src/text" -Fu"src/ingest" -Fu"src/pack" -Fu"src/vector" -Fu"src/embed" -Fl"out/utf8proc-build/prefix/lib" -Fl"out/native-bridges" -Fl"out/cmark-build/prefix/lib" -Fl"$(LIBYAML_PREFIX)/lib" -FU"$(OUT)/units" -FE"$(OUT)" -o"$@" "$<"

$(OUT)/opc-mcp: apps/opc-mcp.lpr $(CORE_UNITS) $(BUNDLE_UNITS) $(STORE_UNITS) $(TEXT_UNITS) $(VECTOR_UNITS) $(EMBED_UNITS) $(MCP_UNITS) $(TRANSPORT_UNITS) build/common.cfg build/debug.cfg build/release.cfg $(RUNTIME_UNITS) $(RETRIEVAL_UNITS) | $(OUT)
	"$(FPC)" $(COMPILER_CONFIG) $(HTTP_UNIT_PATHS) -Fu"src/core" -Fu"src/runtime" -Fu"src/retrieval" -Fu"src/bundle" -Fu"src/store" -Fu"src/text" -Fu"src/vector" -Fu"src/embed" -Fu"src/mcp" -Fu"src/transport" -Fl"out/utf8proc-build/prefix/lib" -Fl"out/native-bridges" -FU"$(OUT)/units" -FE"$(OUT)" -o"$@" "$<"

test: check-toolchain native-test-libs $(CORE_UNITS) $(BUNDLE_UNITS) $(TEST_UNITS) $(BUNDLE_TEST_UNITS) $(PACK_TEST_UNITS) $(STORE_UNITS) $(STORE_TEST_UNITS) $(TEXT_UNITS) $(INGEST_UNITS) $(PACK_UNITS) $(NODEPUSHER_UNITS) $(TEXT_TEST_UNITS) $(INGEST_TEST_UNITS) $(VECTOR_UNITS) $(VECTOR_TEST_UNITS) $(EMBED_UNITS) $(EMBED_TEST_UNITS) $(MCP_UNITS) $(TRANSPORT_UNITS) $(MCP_TEST_UNITS) $(TRANSPORT_TEST_UNITS) $(OUT)/opc-tests $(RUNTIME_UNITS) $(RETRIEVAL_UNITS) $(RUNTIME_TEST_UNITS) $(RETRIEVAL_TEST_UNITS)
	SQLITE_LIBRARY_PATH="$(SQLITE_LIBRARY_PATH)" USEARCH_LIBRARY_PATH="$(USEARCH_LIBRARY_PATH)" "$(OUT)/opc-tests" --all

$(OUT)/opc-tests: test/opc-tests.lpr test/Build.Config.Test.pas $(CORE_UNITS) $(BUNDLE_UNITS) $(TEST_UNITS) $(BUNDLE_TEST_UNITS) $(PACK_TEST_UNITS) $(STORE_UNITS) $(STORE_TEST_UNITS) $(TEXT_UNITS) $(INGEST_UNITS) $(PACK_UNITS) $(NODEPUSHER_UNITS) $(TEXT_TEST_UNITS) $(INGEST_TEST_UNITS) $(VECTOR_UNITS) $(VECTOR_TEST_UNITS) $(EMBED_UNITS) $(EMBED_TEST_UNITS) $(MCP_UNITS) $(TRANSPORT_UNITS) $(MCP_TEST_UNITS) $(TRANSPORT_TEST_UNITS) build/common.cfg build/debug.cfg build/release.cfg $(RUNTIME_UNITS) $(RETRIEVAL_UNITS) $(RUNTIME_TEST_UNITS) $(RETRIEVAL_TEST_UNITS) | $(OUT)
	"$(FPC)" $(COMPILER_CONFIG) $(HTTP_UNIT_PATHS) $(NODEPUSHER_PATH) -Fu"src/core" -Fu"src/runtime" -Fu"src/retrieval" -Fu"src/bundle" -Fu"test/core" -Fu"test/runtime" -Fu"test/retrieval" -Fu"test/bundle" -Fu"test/pack" -Fu"src/store" -Fu"test/store" -Fu"src/text" -Fu"src/ingest" -Fu"src/pack" -Fu"test/text" -Fu"test/ingest" -Fu"src/vector" -Fu"test/vector" -Fu"src/embed" -Fu"test/embed" -Fu"src/mcp" -Fu"src/transport" -Fu"test/mcp" -Fu"test/transport" -Fl"out/utf8proc-build/prefix/lib" -Fl"out/native-probes" -Fl"out/native-bridges" -Fl"out/cmark-build/prefix/lib" -Fl"$(LIBYAML_PREFIX)/lib" -FU"$(OUT)/units" -FE"$(OUT)" -o"$@" "$<"

test-contracts:
	$(PYTHON) test/contracts/check_contracts.py

test-contracts-full:
	$(PYTHON) test/contracts/check_contracts.py --full

test-mcp-wire: test
	$(PYTHON) test/mcp/check_wire.py

check-source:
	$(PYTHON) tools/check-source-rules.py

check-tooling:
	$(PYTHON) -m unittest discover -s test/tooling -v

build-lazarus: native-test-libs $(CORE_UNITS) $(BUNDLE_UNITS) $(STORE_UNITS) $(TEXT_UNITS) $(INGEST_UNITS) $(PACK_UNITS) $(NODEPUSHER_UNITS) $(VECTOR_UNITS) $(EMBED_UNITS) $(MCP_UNITS) $(TRANSPORT_UNITS) $(RUNTIME_UNITS) $(RETRIEVAL_UNITS)
	FPC="$(FPC)" LAZBUILD="$(LAZBUILD)" tools/check-toolchain.sh lazarus
	LIBYAML_PREFIX="$(LIBYAML_PREFIX)" "$(LAZBUILD)" --compiler="$(FPC_PATH)" --build-mode=$(BUILD_MODE) apps/opc-pack.lpi
	LIBYAML_PREFIX="$(LIBYAML_PREFIX)" "$(LAZBUILD)" --compiler="$(FPC_PATH)" --build-mode=$(BUILD_MODE) apps/opc-mcp.lpi

test-lazarus: $(CORE_UNITS) $(BUNDLE_UNITS) $(TEST_UNITS) $(BUNDLE_TEST_UNITS) $(PACK_TEST_UNITS) $(STORE_UNITS) $(STORE_TEST_UNITS) $(TEXT_UNITS) $(INGEST_UNITS) $(PACK_UNITS) $(NODEPUSHER_UNITS) $(TEXT_TEST_UNITS) $(INGEST_TEST_UNITS) $(VECTOR_UNITS) $(VECTOR_TEST_UNITS) $(EMBED_UNITS) $(EMBED_TEST_UNITS) $(MCP_UNITS) $(TRANSPORT_UNITS) $(MCP_TEST_UNITS) $(TRANSPORT_TEST_UNITS) native-test-libs $(RUNTIME_UNITS) $(RETRIEVAL_UNITS) $(RUNTIME_TEST_UNITS) $(RETRIEVAL_TEST_UNITS)
	FPC="$(FPC)" LAZBUILD="$(LAZBUILD)" tools/check-toolchain.sh lazarus
	LIBYAML_PREFIX="$(LIBYAML_PREFIX)" "$(LAZBUILD)" --compiler="$(FPC_PATH)" --build-mode=$(BUILD_MODE) test/opc-tests.lpi
	SQLITE_LIBRARY_PATH="$(SQLITE_LIBRARY_PATH)" USEARCH_LIBRARY_PATH="$(USEARCH_LIBRARY_PATH)" "out/lazarus/$(TARGET_CPU)-$(TARGET_OS)/$(BUILD_MODE)/opc-tests" --all

deps:
	tools/deps.sh prepare

probe-native:
	tools/build-probes.sh

deps-check:
	tools/deps.sh check

native-test-libs:
	tools/build-probes.sh usearch
	tools/build-cmark.sh
	LIBYAML_PREFIX="$(LIBYAML_PREFIX)" tools/build-yaml-bridge.sh
	tools/build-onnx-bridge.sh

model-assets:
	$(PYTHON) tools/model-assets.py prepare

model-assets-check:
	$(PYTHON) tools/model-assets.py check

check-toolchain:
	FPC="$(FPC)" tools/check-toolchain.sh fpc

clean:
	rm -rf out

.PHONY: build-stdio-fixture test-stdio build-stdio-fixture-lazarus test-stdio-lazarus
build-stdio-fixture: check-toolchain $(OUT)/opc-stdio-fixture

$(OUT)/opc-stdio-fixture: test/transport/opc-stdio-fixture.lpr $(CORE_UNITS) $(BUNDLE_UNITS) $(MCP_UNITS) $(TRANSPORT_UNITS) $(MCP_TEST_UNITS) build/common.cfg build/debug.cfg build/release.cfg | $(OUT)
	"$(FPC)" $(COMPILER_CONFIG) $(HTTP_UNIT_PATHS) -Fu"src/core" -Fu"src/runtime" -Fu"src/retrieval" -Fu"src/bundle" -Fu"src/mcp" -Fu"src/transport" -Fu"test/mcp" -FU"$(OUT)/units" -FE"$(OUT)" -o"$@" "$<"

test-stdio: build-stdio-fixture
	OPC_STDIO_FIXTURE="$(abspath $(OUT)/opc-stdio-fixture)" $(PYTHON) test/transport/test_stdio.py -v

build-stdio-fixture-lazarus:
	FPC="$(FPC)" LAZBUILD="$(LAZBUILD)" tools/check-toolchain.sh lazarus
	LIBYAML_PREFIX="$(LIBYAML_PREFIX)" "$(LAZBUILD)" --compiler="$(FPC_PATH)" --build-mode=$(BUILD_MODE) test/transport/opc-stdio-fixture.lpi

test-stdio-lazarus: build-stdio-fixture-lazarus
	OPC_STDIO_FIXTURE="$(abspath out/lazarus/$(TARGET_CPU)-$(TARGET_OS)/$(BUILD_MODE)/opc-stdio-fixture)" $(PYTHON) test/transport/test_stdio.py -v

.PHONY: native-embedding test-model test-model-lazarus
native-embedding:
	tools/build-utf8proc.sh
	tools/build-onnx-bridge.sh

test-model: check-toolchain native-embedding | $(OUT)
	"$(FPC)" $(COMPILER_CONFIG) $(HTTP_UNIT_PATHS) -Fu"src/core" -Fu"src/runtime" -Fu"src/retrieval" -Fu"src/bundle" -Fu"src/text" -Fu"src/embed" -Fu"test/model" -Fl"out/utf8proc-build/prefix/lib" -Fl"out/native-bridges" -FU"$(OUT)/units" -FE"$(OUT)" test/model/opc-model-tests.lpr
	LD_LIBRARY_PATH="$(abspath out/native-bridges):$${LD_LIBRARY_PATH:-}" "$(OUT)/opc-model-tests" --all

test-model-lazarus: native-embedding
	FPC="$(FPC)" LAZBUILD="$(LAZBUILD)" tools/check-toolchain.sh lazarus
	"$(LAZBUILD)" --compiler="$(FPC_PATH)" --build-mode=$(BUILD_MODE) test/model/opc-model-tests.lpi
	LD_LIBRARY_PATH="$(abspath out/native-bridges):$${LD_LIBRARY_PATH:-}" "out/lazarus/$(TARGET_CPU)-$(TARGET_OS)/$(BUILD_MODE)/opc-model-tests" --all

.PHONY: build-http-fixture test-http-live
build-http-fixture: check-toolchain $(OUT)/opc-http-fixture

$(OUT)/opc-http-fixture: test/transport/opc-http-fixture.lpr $(CORE_UNITS) $(BUNDLE_UNITS) $(MCP_UNITS) $(TRANSPORT_UNITS) $(MCP_TEST_UNITS) build/common.cfg build/debug.cfg build/release.cfg | $(OUT)
	"$(FPC)" $(COMPILER_CONFIG) $(HTTP_UNIT_PATHS) -Fu"src/core" -Fu"src/runtime" -Fu"src/retrieval" -Fu"src/bundle" -Fu"src/mcp" -Fu"src/transport" -Fu"test/mcp" -FU"$(OUT)/units" -FE"$(OUT)" -o"$@" "$<"

test-http-live: build-http-fixture
	OPC_HTTP_FIXTURE="$(abspath $(OUT)/opc-http-fixture)" $(PYTHON) test/transport/test_http_live.py -v

.PHONY: build-http-fixture-lazarus test-http-live-lazarus
build-http-fixture-lazarus:
	FPC="$(FPC)" LAZBUILD="$(LAZBUILD)" tools/check-toolchain.sh lazarus
	"$(LAZBUILD)" --compiler="$(FPC_PATH)" --build-mode=$(BUILD_MODE) test/transport/opc-http-fixture.lpi

test-http-live-lazarus: build-http-fixture-lazarus
	OPC_HTTP_FIXTURE="$(abspath out/lazarus/$(TARGET_CPU)-$(TARGET_OS)/$(BUILD_MODE)/opc-http-fixture)" $(PYTHON) test/transport/test_http_live.py -v
