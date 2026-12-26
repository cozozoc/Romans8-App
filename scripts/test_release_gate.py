#!/usr/bin/env python3
"""Unit tests for scripts/release_gate.py."""

from __future__ import annotations

import json
import pathlib
import tempfile
import unittest

import release_gate


class ReleaseGateTests(unittest.TestCase):
    def _write(self, root: pathlib.Path, rel: str, content: str | bytes) -> pathlib.Path:
        full = root / rel
        full.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(content, bytes):
            full.write_bytes(content)
        else:
            full.write_text(content, encoding="utf-8")
        return pathlib.Path(rel)

    def test_detects_replacement_char_and_mojibake(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            bad = self._write(
                root,
                "lib/sample.dart",
                "const a = '깨진\ufffd문자';\nconst b = '\u00c3\u00a9';\nconst c = '\u5360\uc3d9\uc619 \ubdc1';\n",
            )
            issues = release_gate.check_text_file(root, bad)
            codes = {i.code for i in issues}
            self.assertIn("REPLACEMENT_CHAR", codes)
            self.assertEqual(len([i for i in issues if i.code == "MOJIBAKE"]), 2)

    def test_detects_invalid_utf8_and_bom(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            bad_utf8 = self._write(root, "lib/bad.dart", b"\xff\xfe\x00\x00")
            self.assertIn("NULL_BYTE", {i.code for i in release_gate.check_text_file(root, bad_utf8)})

            bad_enc = self._write(root, "lib/latin.dart", b"\xb0\xa1\xb3\xaa")
            self.assertIn("INVALID_UTF8", {i.code for i in release_gate.check_text_file(root, bad_enc)})

            bom = self._write(root, "lib/bom.dart", "\ufeffvoid main() {}\n")
            self.assertIn("UTF8_BOM", {i.code for i in release_gate.check_text_file(root, bom)})

    def test_detects_zero_width_and_lone_jamo_respecting_allowlist(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            ui = self._write(root, "lib/features/home.dart", "const t = '안녕\u200b하세요 ㄱㄴ';\n")
            codes = {i.code for i in release_gate.check_text_file(root, ui)}
            self.assertIn("INVISIBLE_CHAR", codes)
            self.assertIn("LONE_JAMO", codes)

            allowed = self._write(root, "lib/core/services/blank_engine.dart", "const c = 'ㄱㄴ';\n")
            self.assertEqual(release_gate.check_text_file(root, allowed), [])

    def test_detects_korean_typos_and_skips_bible_assets(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            ui = self._write(root, "lib/ui.dart", "const msg = '인식율 체점 할께요';\n")
            issues = release_gate.check_text_file(root, ui)
            self.assertEqual(len([i for i in issues if i.code == "KO_TYPO"]), 3)

            asset = self._write(root, "assets/data/bible_krv_1961.json", json.dumps({"t": "읍니다"}, ensure_ascii=False))
            self.assertEqual(release_gate.check_text_file(root, asset), [])

    def test_detects_cjk_garbling_in_ui_and_assets(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            ui = self._write(root, "lib/ui.dart", "const msg = '음성 识别';\n")
            codes = {i.code for i in release_gate.check_text_file(root, ui)}
            self.assertIn("UNEXPECTED_CJK", codes)

    def test_detects_conflict_markers_and_secrets(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            fake_token = "ghp_" + "A" * 36
            f = self._write(root, "lib/a.dart", f"<<<<<<< HEAD\nconst k = '{fake_token}';\n")
            codes = {i.code for i in release_gate.check_text_file(root, f)}
            self.assertIn("CONFLICT_MARKER", codes)
            self.assertIn("SECRET_PATTERN", codes)

    def test_checks_semver_and_tag_matching(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            self._write(root, "pubspec.yaml", "name: x\nversion: 1.2.3+4\n")
            self.assertEqual(release_gate.check_version(root, None), [])
            self.assertEqual(release_gate.check_version(root, "v1.2.3"), [])
            self.assertEqual(release_gate.check_version(root, "v1.2.3-rc.1"), [])
            self.assertIn("VERSION_MISMATCH", {i.code for i in release_gate.check_version(root, "v1.2.4")})
            self.assertIn("TAG_INVALID", {i.code for i in release_gate.check_version(root, "1.2.3")})

    def test_real_repository_passes_gate(self) -> None:
        repo_root = pathlib.Path(__file__).resolve().parent.parent
        issues = release_gate.run_gate(repo_root)
        self.assertEqual([i.format() for i in issues], [])


if __name__ == "__main__":
    unittest.main()
