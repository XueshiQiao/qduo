#!/usr/bin/env python3
"""往 Vision 编译缓存监测的原始数据里追加一条手动备注（docs/ocr-cache-monitor-plan.md）。

  python3 -I scripts/ocr-cache-note.py "备注内容"
  python3 -I scripts/ocr-cache-note.py --manual-invalidation "把编译缓存目录挪走了"   # 之后 30 分钟内的失效算「人为制造」
  python3 -I scripts/ocr-cache-note.py --exclude-before "之前的数据不算数，因为……"     # 报告默认从这条之后开始统计
  加 --logs ~/Library/Logs/QDuo 写到正式版的数据里（默认 Debug 版）。
只追加一行（O_APPEND），不改已有的数据。
"""
import argparse, datetime, json, os, sys, time

ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
ap.add_argument("text")
ap.add_argument("--manual-invalidation", action="store_true")
ap.add_argument("--exclude-before", action="store_true")
ap.add_argument("--logs", default=os.path.expanduser("~/Library/Logs/QDuo-Debug"))
a = ap.parse_args()
now = time.time()
e = {"type": "note", "t": round(now, 3), "time": datetime.datetime.now().astimezone().isoformat(timespec="milliseconds"),
     "session": "manual", "pid": os.getpid(), "seq": 0, "text": a.text}
if a.manual_invalidation:
    e["kind"] = "manualInvalidation"
if a.exclude_before:
    e["excludeBefore"] = True
line = (json.dumps(e, ensure_ascii=False) + "\n").encode()
fd = os.open(os.path.join(a.logs, "ocr-cache-monitor.jsonl"), os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644)
os.write(fd, line); os.fsync(fd); os.close(fd)
print("已追加：", e["time"], e["text"])
