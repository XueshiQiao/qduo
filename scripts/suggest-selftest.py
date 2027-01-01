#!/usr/bin/env python3
"""Runs the self-test of "when to recommend an action" inside a Debug build
(Sources/App/SuggestSelfTest.swift): your default AI model writes conditions for
made-up actions, each rule is asked about texts the model never saw, and the
editor and the Actions page are drawn to pictures.

It runs isolated, like scripts/plugin-selftest.sh: with a copy of your config
(for the AI model settings) holding only the actions below, and a history of its
own. Your config file, your history and a running QDuo are not touched; the script
checks the config file afterwards.

Usage: scripts/suggest-selftest.py <QDuo-Debug.app> [report folder]
"""
import hashlib
import json
import os
import pathlib
import plistlib
import shutil
import subprocess
import sys
import tempfile

TIME_LIMIT_SECONDS = 150
CONFIG_FILE = pathlib.Path.home() / ".config/qduo/config.json"


def file_digest(file_path: pathlib.Path) -> str:
    return hashlib.sha256(file_path.read_bytes()).hexdigest()


def isolated_config() -> dict:
    """Your settings, with a small ring of made-up actions instead of yours."""
    config_doc = json.loads(CONFIG_FILE.read_text())
    config_doc.pop("plugins", None)
    config_doc["actions"] = [
        {"id": "t1", "title": "翻译", "iconSymbol": "character.bubble", "kind": "ai", "prompt": "Translate the text into Chinese."},
        {"id": "t2", "title": "搜索", "iconSymbol": "magnifyingglass", "kind": "openURL", "url": "https://www.google.com/search?q={text}"},
        {"id": "t3", "title": "工具", "iconSymbol": "wrench", "kind": "group", "children": [
            {"id": "t4", "title": "单词讲解", "iconSymbol": "book", "kind": "ai", "prompt": "Explain the word."},
            {"id": "t5", "title": "格式化 JSON", "iconSymbol": "curlybraces", "kind": "transform", "op": "jsonPretty"},
        ]},
    ]
    return config_doc


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    app_path = pathlib.Path(sys.argv[1]).resolve()
    report_dir = pathlib.Path(sys.argv[2] if len(sys.argv) > 2 else tempfile.mkdtemp()).resolve()
    report_dir.mkdir(parents=True, exist_ok=True)
    info_plist = plistlib.loads((app_path / "Contents/Info.plist").read_bytes())
    executable_path = app_path / "Contents/MacOS" / info_plist["CFBundleExecutable"]
    digest_before = file_digest(CONFIG_FILE)
    root_dir = pathlib.Path(tempfile.mkdtemp())
    try:
        (root_dir / "config").mkdir()
        (root_dir / "config/config.json").write_text(json.dumps(isolated_config(), ensure_ascii=False, indent=2))
        finished_run = subprocess.run([str(executable_path), "--suggest-selftest", str(report_dir)],
                                      env={**os.environ, "QDUO_SELFTEST_ROOT": str(root_dir),
                                           "QDUO_HISTORY_DB": str(root_dir / "history.sqlite")},
                                      stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=TIME_LIMIT_SECONDS)
    finally:
        shutil.rmtree(root_dir, ignore_errors=True)
    wanted_starts = ("PASS", "FAIL", "note", "ALL PASSED", "     ")
    print("\n".join(line for line in finished_run.stdout.splitlines() if line.startswith(wanted_starts)))
    is_untouched = file_digest(CONFIG_FILE) == digest_before
    print("your config:", "untouched" if is_untouched else "CHANGED")
    print("report:", report_dir)
    return finished_run.returncode if is_untouched else 2


if __name__ == "__main__":
    sys.exit(main())
