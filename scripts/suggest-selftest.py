#!/usr/bin/env python3
"""Runs the self-test of "when to recommend an action" inside a Debug build
(Sources/App/SuggestSelfTest.swift): your default AI model writes conditions for
made-up actions, each rule is asked about texts the model never saw, and the
editor and the Actions page are drawn to pictures.

It runs isolated, like scripts/plugin-selftest.sh: with a copy of your config
(for the AI model settings) holding only the actions below, and a history of its
own. Your config file, your history and a running QDuo are not touched; the script
checks the config file afterwards.

With --button it checks the Recommended button instead: with YOUR actions and a
copy of your history, what made-up selections bring up, and pictures of every
style. --jev-key-file <file> also asks Jev, with the TYPESAFE_API_KEY in it.

Usage: scripts/suggest-selftest.py <QDuo-Debug.app> [report folder] [--button] [--jev-key-file <file>]
"""
import hashlib
import json
import os
import pathlib
import plistlib
import shutil
import sqlite3
import subprocess
import sys
import tempfile

TIME_LIMIT_SECONDS = 150
CONFIG_FILE = pathlib.Path.home() / ".config/qduo/config.json"
HISTORY_FILE = next(iter((pathlib.Path.home() / "Library/Application Support").glob("*.qduo/history.sqlite")), None)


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
            {"id": "t6", "title": "英文单词", "iconSymbol": "textformat", "kind": "ai", "prompt": "Explain the word.",
             "suggest": {"text": "选中的是一个英文单词", "source": "ai",
                         "rule": {"lang": "en", "length": {"max": 30}, "regex": "^[A-Za-z][A-Za-z'-]*( [a-z]+)?$"}}},
            {"id": "t7", "title": "豆瓣电影", "iconSymbol": "film", "kind": "openURL", "url": "https://search.example.com/?q={text}",
             "suggest": {"text": "选中的是一部电影的名字", "source": "ai"}},
            {"id": "t8", "title": "思辨", "iconSymbol": "brain", "kind": "ai", "prompt": "Think about it.",
             "suggest": {"source": "ai", "madeFrom": "x"}},
        ]},
    ]
    return config_doc


def key_in(file_path: pathlib.Path) -> str:
    for file_line in file_path.read_text().splitlines():
        name, _, value = file_line.partition("=")
        if name.replace("export", "").strip() == "TYPESAFE_API_KEY":
            return value.strip().strip("\"'")
    return ""


def main() -> int:
    arguments = sys.argv[1:]
    jev_key = ""
    if "--jev-key-file" in arguments:
        key_index = arguments.index("--jev-key-file")
        jev_key = key_in(pathlib.Path(arguments[key_index + 1]).expanduser())
        del arguments[key_index:key_index + 2]
    is_button = "--button" in arguments
    arguments = [argument for argument in arguments if argument != "--button"]
    if not arguments:
        print(__doc__)
        return 2
    app_path = pathlib.Path(arguments[0]).resolve()
    report_dir = pathlib.Path(arguments[1] if len(arguments) > 1 else tempfile.mkdtemp()).resolve()
    report_dir.mkdir(parents=True, exist_ok=True)
    info_plist = plistlib.loads((app_path / "Contents/Info.plist").read_bytes())
    executable_path = app_path / "Contents/MacOS" / info_plist["CFBundleExecutable"]
    digest_before = file_digest(CONFIG_FILE)
    root_dir = pathlib.Path(tempfile.mkdtemp())
    try:
        (root_dir / "config").mkdir()
        config_doc = isolated_config()
        if is_button:
            config_doc["actions"] = json.loads(CONFIG_FILE.read_text())["actions"]
            config_doc["suggest"] = {"jev": bool(jev_key)}
            with sqlite3.connect(f"file:{HISTORY_FILE}?mode=ro", uri=True) as source, sqlite3.connect(root_dir / "history.sqlite") as copy:
                source.backup(copy)
        (root_dir / "config/config.json").write_text(json.dumps(config_doc, ensure_ascii=False, indent=2))
        finished_run = subprocess.run([str(executable_path), "--suggest-selftest", str(report_dir)],
                                      env={**os.environ, "QDUO_SELFTEST_ROOT": str(root_dir),
                                           "QDUO_SUGGEST_PART": "button" if is_button else "",
                                           "QDUO_HISTORY_DB": str(root_dir / "history.sqlite")},
                                      input=jev_key + "\n",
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
