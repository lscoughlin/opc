"""Focused tests for the repository source-rule checker."""

from __future__ import annotations

import importlib.util
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "check_source_rules", ROOT / "tools" / "check-source-rules.py"
)
CHECKER = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(CHECKER)


LICENSE = "LGPL-2.1-only WITH Independent-modules-exception"
COPYRIGHT = "Copyright 2026 Liam Seamus Coughlin"


class SourceRulesTests(unittest.TestCase):
    def check_header(self, text: str, pascal: bool = False) -> list[str]:
        errors: list[str] = []
        CHECKER.check_front_matter(Path("fixture"), text, errors, pascal)
        return errors

    def test_invalid_header_is_rejected(self) -> None:
        errors = self.check_header(f"title: invalid\nlicense: {LICENSE}\n")
        self.assertTrue(any("start with ---" in error for error in errors))

    def test_quoted_license_and_tab_in_scalar_are_valid_yaml(self) -> None:
        text = (
            "---\n"
            f'license: "{LICENSE}"\n'
            f'copyright: "{COPYRIGHT}"\n'
            'notes:\n  - "quoted\tvalue"\n'
            "---\n"
            "Body.\n"
        )
        self.assertEqual([], self.check_header(text))

    def test_front_matter_must_be_a_mapping(self) -> None:
        text = (
            "---\n"
            f"- license: {LICENSE}\n"
            f"  copyright: {COPYRIGHT}\n"
            "---\n"
        )
        errors = self.check_header(text)
        self.assertTrue(any("YAML mapping" in error for error in errors))

    def test_required_values_must_be_strings(self) -> None:
        text = f"---\nlicense: {LICENSE}\ncopyright: 2026\n---\n"
        errors = self.check_header(text)
        self.assertTrue(any("copyright must be a YAML string" in error for error in errors))

    def test_yaml_parser_rejects_tabs_used_for_indentation(self) -> None:
        text = f"---\nlicense: {LICENSE}\ncopyright: {COPYRIGHT}\nnotes:\n\t- note\n---\n"
        errors = self.check_header(text)
        self.assertTrue(any("not valid YAML" in error for error in errors))

    def test_plan_link_is_rejected_in_document(self) -> None:
        text = f"---\nlicense: {LICENSE}\ncopyright: {COPYRIGHT}\n---\nSee ../plan/opc.md.\n"
        errors: list[str] = []
        CHECKER.check_document(Path("doc/example.md"), text, errors)
        self.assertTrue(any("must not refer to plan/" in error for error in errors))

    def test_pascal_file_at_1000_lines_is_rejected(self) -> None:
        header = (
            "{**\n---\n"
            f"license: {LICENSE}\n"
            f"copyright: {COPYRIGHT}\n"
            "---\n}\nunit Example;\n"
        )
        text = header + "// line\n" * (1000 - len(header.splitlines()))
        errors: list[str] = []
        CHECKER.check_pascal_source(Path("example.pas"), text, errors)
        self.assertTrue(any("shorter than 1000 lines" in error for error in errors))

    def test_inc_is_selected_only_when_it_has_pascal_syntax(self) -> None:
        self.assertTrue(CHECKER.is_pascal_include("{ include note }\nprocedure Add;\n"))
        self.assertTrue(CHECKER.is_pascal_include("{$define OPC_FEATURE}\n"))
        self.assertTrue(CHECKER.is_pascal_include("{**\n---\nlicense: value\n"))
        self.assertFalse(CHECKER.is_pascal_include("plain fixture text\n"))

    def test_store_writer_import_is_restricted_to_pack_and_store_tests(self) -> None:
        from tempfile import TemporaryDirectory

        with TemporaryDirectory() as temporary:
            root = Path(temporary)
            allowed = root / "test/store/Store.Test.pas"
            allowed.parent.mkdir(parents=True)
            allowed.write_text("unit Store.Test; interface uses Opc.Store.SQLite.Writer; implementation end.")
            errors: list[str] = []
            CHECKER.check_store_writer_imports(root, errors)
            self.assertEqual([], errors)

            denied = root / "src/runtime/Runtime.pas"
            denied.parent.mkdir(parents=True)
            denied.write_text("unit Runtime; interface uses Opc.Store.SQLite.Writer; implementation end.")
            errors = []
            CHECKER.check_store_writer_imports(root, errors)
            self.assertEqual(1, len(errors))
            self.assertIn("restricted", errors[0])

    def test_mcp_runtime_boundary_rejects_store_and_allows_core(self) -> None:
        from tempfile import TemporaryDirectory

        with TemporaryDirectory() as temporary:
            root = Path(temporary)
            allowed = root / "src/mcp/Mcp.Core.pas"
            allowed.parent.mkdir(parents=True)
            allowed.write_text(
                "unit Mcp.Core; interface uses Opc.Core.Types; implementation end."
            )
            errors: list[str] = []
            CHECKER.check_architecture_imports(root, errors)
            self.assertEqual([], errors)

            denied = root / "src/mcp/Mcp.Storage.pas"
            denied.write_text(
                "unit Mcp.Storage; interface uses Opc.Store.SQLite.Reader; implementation end."
            )
            errors = []
            CHECKER.check_architecture_imports(root, errors)
            self.assertEqual(1, len(errors))
            self.assertIn("runtime dependency boundary", errors[0])

    def test_core_cannot_import_private_http_unit(self) -> None:
        from tempfile import TemporaryDirectory

        with TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "src/core/Opc.Core.Service.pas"
            source.parent.mkdir(parents=True)
            source.write_text(
                "unit Opc.Core.Service; interface uses Opc.Core.Http.Private.Client; "
                "implementation end."
            )
            errors: list[str] = []
            CHECKER.check_architecture_imports(root, errors)
            self.assertEqual(1, len(errors))
            self.assertIn("Http.Private", errors[0])

    def test_serving_units_cannot_import_build_pipeline(self) -> None:
        from tempfile import TemporaryDirectory

        with TemporaryDirectory() as temporary:
            root = Path(temporary)
            for component in ("runtime", "bundle", "retrieval", "transport"):
                source = root / "src" / component / "Service.pas"
                source.parent.mkdir(parents=True)
                source.write_text(
                    "unit Service; interface uses Opc.Ingest.Markdown, "
                    "Opc.Pack.Builder; implementation end."
                )
            errors: list[str] = []
            CHECKER.check_architecture_imports(root, errors)
            self.assertEqual(8, len(errors))
            self.assertTrue(all("runtime dependency boundary" in error for error in errors))


if __name__ == "__main__":
    unittest.main()
