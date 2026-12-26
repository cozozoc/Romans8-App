#!/usr/bin/env python3
"""Automated release gate for Romans8-App.

Checks repository files for:
1. Broken encoding / mojibake / replacement chars / zero-width & BiDi control chars
2. Lone Hangul jamo or unexpected CJK/Kana garbling in UI/assets
3. High-precision Korean UI/documentation typos
4. Bundled Bible JSON asset integrity (1961 KRV 66/1189/31102 & memorize JSON)
5. Git conflict markers and obvious hardcoded secret patterns
6. pubspec.yaml SemVer validity and optional release tag match
"""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import subprocess
import sys
from dataclasses import dataclass
from typing import Iterable

BINARY_EXTENSIONS = {
    ".png",
    ".jpg",
    ".jpeg",
    ".gif",
    ".ico",
    ".webp",
    ".bmp",
    ".ttf",
    ".otf",
    ".woff",
    ".woff2",
    ".jar",
    ".zip",
    ".tar",
    ".gz",
    ".bz2",
    ".exe",
    ".dll",
    ".so",
    ".dylib",
    ".bin",
    ".onnx",
    ".pdf",
    ".wav",
    ".mp3",
    ".lock",
    ".keystore",
    ".jks",
}

BOM_ALLOWED_EXTENSIONS = {".rc", ".sln", ".vcxproj", ".ps1", ".bat", ".cmd"}

# Intentional lone-jamo files (Korean choseong/phonetic matching logic & tests).
LONE_JAMO_ALLOWED_PREFIXES = (
    "lib/core/services/blank_engine.dart",
    "lib/core/services/karaoke_engine.dart",
    "test/",
    "scripts/test_release_gate.py",
    "scripts/release_gate.py",
)

# Zero-width, BiDi Trojan-Source, and invisible formatting codepoints.
INVISIBLE_RE = re.compile(r"[\u200b-\u200f\u202a-\u202e\u2060-\u206f]")
CONTROL_OR_PUA_RE = re.compile(
    r"[\u0001-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f\ue000-\uf8ff]"
)
LONE_JAMO_RE = re.compile(
    r"[\u1100-\u11ff\u3130-\u318f\ua960-\ua97f\ud7b0-\ud7ff]"
)
CJK_OR_KANA_RE = re.compile(r"[\u3040-\u30ff\u4e00-\u9fff]")

# Common UTF-8-decoded-as-Latin1 / CP1252 / CP949 mojibake sequences.
MOJIBAKE_RE = re.compile(
    r"(?:\u00c2[\u0080-\u00bf]"
    r"|\u00c3[\u0080-\u00bf]"
    r"|\u00ec[\u0080-\u00bf]"
    r"|\u00ed[\u0080-\u00bf]"
    r"|\u00eb[\u0080-\u00bf]"
    r"|\u00ea[\u0080-\u00bf]"
    r"|\u00e2[\u0080\u0098-\u009f\u20ac]"
    r"|\u00ef\u00bb\u00bf"
    r"|\u5360\uc3d9\uc619"
    r"|\ubdc1)"
)

# High-confidence, zero-false-positive Korean typos (never applied to 1961 KRV assets).
KOREAN_TYPO_RULES: tuple[tuple[str, str], ...] = (
    ("할께", "할게"),
    ("갈께", "갈게"),
    ("볼께", "볼게"),
    ("줄께", "줄게"),
    ("올께", "올게"),
    ("되요", "돼요"),
    ("안되요", "안 돼요"),
    ("않되", "안 되"),
    ("몇일", "며칠"),
    ("웬지", "왠지"),
    ("어떻해", "어떡해"),
    ("금새", "금세"),
    ("역활", "역할"),
    ("설레임", "설렘"),
    ("뵈요", "봬요"),
    ("체점", "채점"),
    ("인식율", "인식률"),
    ("정확율", "정확률"),
    ("성공율", "성공률"),
    ("진행율", "진행률"),
    ("달성율", "달성률"),
    ("십시요", "십시오"),
    ("갯수", "개수"),
    ("희안", "희한"),
    ("깨끗히", "깨끗이"),
    ("어의없", "어이없"),
    ("되였습니다", "되었습니다"),
    ("읍니다", "습니다"),
    ("임니다", "입니다"),
    ("달 안들", "잘 안 들"),
    ("달안들", "잘 안 들"),
)

CONFLICT_MARKER_RE = re.compile(r"^(?:<{7}\s|={7}$|>{7}\s)")
SECRET_PATTERNS: tuple[tuple[str, re.Pattern[str]], ...] = (
    ("GitHub classic token", re.compile(r"\bgh[pousr]_[A-Za-z0-9]{36,}\b")),
    ("GitHub fine-grained token", re.compile(r"\bgithub_pat_[A-Za-z0-9_]{22,}\b")),
    ("OpenAI-style API key", re.compile(r"\bsk-[A-Za-z0-9]{24,}\b")),
    ("Google API key", re.compile(r"\bAIza[0-9A-Za-z\-_]{35}\b")),
    ("AWS Access Key ID", re.compile(r"\bAKIA[0-9A-Z]{16}\b")),
)
SEMVER_RE = re.compile(
    r"^(\d+\.\d+\.\d+)(?:-([0-9A-Za-z.\-]+))?(?:\+(\d+))?$"
)


@dataclass(frozen=True)
class GateIssue:
    code: str
    path: str
    line: int
    message: str

    def format(self) -> str:
        loc = f"{self.path}:{self.line}" if self.line > 0 else self.path
        return f"[{self.code}] {loc} — {self.message}"


def _list_tracked_files(root: pathlib.Path) -> list[pathlib.Path]:
    out = subprocess.check_output(
        ["git", "ls-files"],
        cwd=root,
        text=True,
    )
    return [pathlib.Path(line) for line in out.splitlines() if line.strip()]


def _is_lone_jamo_allowed(rel: str) -> bool:
    return any(rel == p or rel.startswith(p) for p in LONE_JAMO_ALLOWED_PREFIXES)


def _should_check_korean_typos(rel: str) -> bool:
    if rel.startswith("assets/"):
        return False
    if rel in {"scripts/release_gate.py", "scripts/test_release_gate.py"}:
        return False
    return rel.endswith((".dart", ".md", ".yaml", ".yml"))


def _should_check_cjk(rel: str) -> bool:
    if rel in {"scripts/release_gate.py", "scripts/test_release_gate.py"}:
        return False
    return rel.startswith("assets/") or rel.endswith(".dart")


def _should_check_conflicts_and_secrets(rel: str) -> bool:
    if rel in {"scripts/release_gate.py", "scripts/test_release_gate.py"}:
        return False
    return not rel.startswith("assets/data/bible_")


def check_text_file(root: pathlib.Path, rel_path: pathlib.Path) -> list[GateIssue]:
    rel = rel_path.as_posix()
    full = root / rel_path
    if not full.is_file():
        return []
    if rel_path.suffix.lower() in BINARY_EXTENSIONS:
        return []

    raw = full.read_bytes()
    issues: list[GateIssue] = []

    if b"\x00" in raw:
        issues.append(GateIssue("NULL_BYTE", rel, 0, "Null byte detected in text file"))
        return issues

    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        issues.append(GateIssue("INVALID_UTF8", rel, 0, f"Invalid UTF-8 encoding: {exc}"))
        return issues

    if text.startswith("\ufeff") and rel_path.suffix.lower() not in BOM_ALLOWED_EXTENSIONS:
        issues.append(GateIssue("UTF8_BOM", rel, 1, "Unexpected UTF-8 BOM at start of file"))

    check_jamo = not _is_lone_jamo_allowed(rel)
    check_cjk = _should_check_cjk(rel)
    check_ko = _should_check_korean_typos(rel)
    check_sec = _should_check_conflicts_and_secrets(rel)

    for line_no, line in enumerate(text.splitlines(), 1):
        if "\ufffd" in line:
            issues.append(
                GateIssue("REPLACEMENT_CHAR", rel, line_no, "Unicode replacement char (U+FFFD) found")
            )
        if CONTROL_OR_PUA_RE.search(line):
            issues.append(
                GateIssue("CONTROL_OR_PUA", rel, line_no, "Control or Private Use Area character found")
            )
        if INVISIBLE_RE.search(line):
            issues.append(
                GateIssue("INVISIBLE_CHAR", rel, line_no, "Zero-width or BiDi formatting character found")
            )
        if MOJIBAKE_RE.search(line):
            issues.append(
                GateIssue("MOJIBAKE", rel, line_no, "Possible garbled encoding (mojibake) sequence found")
            )
        if check_jamo and LONE_JAMO_RE.search(line):
            issues.append(
                GateIssue("LONE_JAMO", rel, line_no, f"Standalone Hangul jamo found: {line.strip()[:60]}")
            )
        if check_cjk and CJK_OR_KANA_RE.search(line):
            issues.append(
                GateIssue("UNEXPECTED_CJK", rel, line_no, "Unexpected CJK/Kana character in UI or Bible asset")
            )
        if check_ko:
            for bad, good in KOREAN_TYPO_RULES:
                if bad in line:
                    issues.append(
                        GateIssue("KO_TYPO", rel, line_no, f"Korean typo '{bad}' (expected '{good}')")
                    )
        if check_sec:
            if CONFLICT_MARKER_RE.match(line):
                issues.append(
                    GateIssue("CONFLICT_MARKER", rel, line_no, "Git merge conflict marker found")
                )
            for label, pattern in SECRET_PATTERNS:
                if pattern.search(line):
                    issues.append(
                        GateIssue("SECRET_PATTERN", rel, line_no, f"Possible hardcoded secret: {label}")
                    )

    return issues


def check_bible_assets(root: pathlib.Path) -> list[GateIssue]:
    issues: list[GateIssue] = []

    mem_path = root / "assets/data/bible_memorize.json"
    if not mem_path.is_file():
        issues.append(GateIssue("ASSET_MISSING", "assets/data/bible_memorize.json", 0, "Missing asset"))
    else:
        try:
            mem_data = json.loads(mem_path.read_text(encoding="utf-8"))
            books = mem_data.get("books") if isinstance(mem_data, dict) else None
            if not isinstance(books, (list, dict)) or not books:
                issues.append(
                    GateIssue(
                        "ASSET_INVALID",
                        "assets/data/bible_memorize.json",
                        0,
                        "Expected object with non-empty 'books'",
                    )
                )
        except Exception as exc:
            issues.append(
                GateIssue("ASSET_INVALID", "assets/data/bible_memorize.json", 0, f"JSON parse failed: {exc}")
            )

    krv_path = root / "assets/data/bible_krv_1961.json"
    if not krv_path.is_file():
        issues.append(GateIssue("ASSET_MISSING", "assets/data/bible_krv_1961.json", 0, "Missing asset"))
    else:
        try:
            raw = krv_path.read_text(encoding="utf-8")
            krv_data = json.loads(raw)
            if "대한성서공회" not in json.dumps(krv_data.get("source", ""), ensure_ascii=False):
                issues.append(
                    GateIssue(
                        "ASSET_ATTRIBUTION",
                        "assets/data/bible_krv_1961.json",
                        0,
                        "Missing 대한성서공회 source attribution",
                    )
                )
            books = krv_data.get("books", [])
            if len(books) != 66:
                issues.append(
                    GateIssue(
                        "ASSET_COUNT",
                        "assets/data/bible_krv_1961.json",
                        0,
                        f"Expected 66 books, got {len(books)}",
                    )
                )
            chapter_count = 0
            verse_count = 0
            empty_verses = 0
            for book in books:
                chapters = book[4] if isinstance(book, list) and len(book) >= 5 else []
                chapter_count += len(chapters)
                for chapter in chapters:
                    verse_count += len(chapter)
                    for verse in chapter:
                        if not isinstance(verse, str) or not verse.strip():
                            empty_verses += 1
            if chapter_count != 1189 or verse_count != 31102:
                issues.append(
                    GateIssue(
                        "ASSET_COUNT",
                        "assets/data/bible_krv_1961.json",
                        0,
                        f"Expected 1189 chapters / 31102 verses, got {chapter_count} / {verse_count}",
                    )
                )
            if empty_verses > 0:
                issues.append(
                    GateIssue(
                        "ASSET_EMPTY_VERSE",
                        "assets/data/bible_krv_1961.json",
                        0,
                        f"Found {empty_verses} empty verses",
                    )
                )
        except Exception as exc:
            issues.append(
                GateIssue("ASSET_INVALID", "assets/data/bible_krv_1961.json", 0, f"JSON parse failed: {exc}")
            )

    return issues


def check_version(root: pathlib.Path, tag: str | None) -> list[GateIssue]:
    issues: list[GateIssue] = []
    pubspec = root / "pubspec.yaml"
    if not pubspec.is_file():
        return [GateIssue("VERSION_MISSING", "pubspec.yaml", 0, "pubspec.yaml not found")]

    version_val = ""
    line_no = 0
    for idx, line in enumerate(pubspec.read_text(encoding="utf-8").splitlines(), 1):
        match = re.match(r"^version:\s*([^\s#]+)", line)
        if match:
            version_val = match.group(1)
            line_no = idx
            break

    if not version_val:
        return [GateIssue("VERSION_MISSING", "pubspec.yaml", 0, "No version field in pubspec.yaml")]

    parsed = SEMVER_RE.match(version_val)
    if not parsed:
        return [
            GateIssue(
                "VERSION_INVALID",
                "pubspec.yaml",
                line_no,
                f"Invalid SemVer version '{version_val}' (expected X.Y.Z+N)",
            )
        ]

    pubspec_core = parsed.group(1)
    if tag:
        clean_tag = tag.strip()
        if not clean_tag.startswith("v"):
            issues.append(
                GateIssue("TAG_INVALID", "tag", 0, f"Release tag '{clean_tag}' must start with 'v'")
            )
            return issues
        tag_parsed = SEMVER_RE.match(clean_tag[1:])
        if not tag_parsed:
            issues.append(
                GateIssue("TAG_INVALID", "tag", 0, f"Release tag '{clean_tag}' is not valid SemVer")
            )
            return issues
        tag_core = tag_parsed.group(1)
        if tag_core != pubspec_core:
            issues.append(
                GateIssue(
                    "VERSION_MISMATCH",
                    "pubspec.yaml",
                    line_no,
                    f"Tag '{clean_tag}' ({tag_core}) does not match pubspec.yaml version ({pubspec_core})",
                )
            )
    return issues


def run_gate(
    root: pathlib.Path,
    *,
    tag: str | None = None,
    files: Iterable[pathlib.Path] | None = None,
) -> list[GateIssue]:
    tracked = list(files) if files is not None else _list_tracked_files(root)
    issues: list[GateIssue] = []
    for rel in tracked:
        issues.extend(check_text_file(root, rel))
    issues.extend(check_bible_assets(root))
    issues.extend(check_version(root, tag))
    return issues


def main() -> int:
    parser = argparse.ArgumentParser(description="Run Romans8-App release gate checks.")
    parser.add_argument("--root", default=".", help="Repository root path")
    parser.add_argument("--tag", default=None, help="Release tag to verify (e.g. v1.0.0)")
    args = parser.parse_args()

    root = pathlib.Path(args.root).resolve()
    issues = run_gate(root, tag=args.tag)

    if issues:
        print(f"RELEASE GATE FAILED ({len(issues)} issue(s)):")
        for issue in issues:
            print("  -", issue.format())
        return 1

    tag_info = f", tag={args.tag}" if args.tag else ""
    print(f"RELEASE GATE PASSED (encoding, mojibake, jamo, ko-typos, bible assets, version{tag_info})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
