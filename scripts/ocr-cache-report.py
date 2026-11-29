#!/usr/bin/env python3
"""Vision 编译缓存监测报告（docs/ocr-cache-monitor-plan.md）。

读 ~/Library/Logs/<App>/ocr-cache-monitor*.jsonl 里的原始事件，统计出：
数据是否完整、监测是否按计划运行、编译缓存失效了几次、预热有没有修好、
文件检查准不准、用户识别有没有等编译、有没有卡住。

用法：
  python3 -I scripts/ocr-cache-report.py                    # Debug 版，从最后一条「不算数」备注之后开始统计
                                                           # （指定了 --since 或 --hours 时以指定的为准）
  python3 -I scripts/ocr-cache-report.py --hours 24         # 最近 24 小时
  python3 -I scripts/ocr-cache-report.py --since "2026-11-28 09:00"
  python3 -I scripts/ocr-cache-report.py --all              # 全部数据，包括备注说不算数的
  python3 -I scripts/ocr-cache-report.py --html /path/report.html   # 另外生成 HTML（含全部原始数据）
  python3 -I scripts/ocr-cache-report.py --html /path/report.html --refresh 300   # 页面每 5 分钟自动重新加载
  python3 -I scripts/ocr-cache-report.py --logs ~/Library/Logs/QDuo # 看正式版的数据
"""
import argparse
import datetime as dt
import glob
import html
import json
import os
import statistics
import sys

VERDICT = {
    "normal": ("正常", "good", "✓"),
    "coldFirstEver": ("首次编译", "warning", "↻"),
    "coldAfterOSUpdate": ("macOS 更新后首次编译", "warning", "↻"),
    "coldAfterNewBuild": ("新构建后首次编译", "warning", "↻"),
    "invalidatedFixed": ("失效，已修复", "serious", "⚠"),
    "invalidatedNotFixed": ("失效，没修复", "critical", "✕"),
}
TRIGGER = {"launch": "App 启动", "enabled": "打开 Screenshot Text", "wake": "睡眠唤醒",
           "timer": "定时", "fileCheckAlarm": "文件检查报警", "userFailure": "用户识别失败"}
STATE = {"complete": "完整", "missingModels": "缺了模型", "noBuildDirectory": "目录不存在",
         "emptyFiles": "有空文件", "noBaseline": "还没有基准"}
PROBE = {"warm": "热", "cold": "冷", "abnormal": "异常"}
CAUSE = {"crashed": "崩溃（有崩溃报告）", "killedOrForceQuit": "被 kill 或强制退出（没有崩溃报告）",
         "stillRunning": "当时还在运行", "quit": "正常退出"}
TYPE_NAME = {
    "session_start": "进程启动", "session_end": "进程正常退出", "previous_session": "上一个进程的结局",
    "monitor_start": "监测开始", "monitor_stop": "监测停止", "round_start": "一轮开始", "round_end": "一轮结束",
    "round_skipped": "一轮被跳过", "file_check": "文件检查", "user_ocr": "用户识别", "stall": "识别卡住",
    "stall_end": "卡住后返回", "system_sleep": "电脑睡眠", "system_wake": "电脑唤醒", "screens_sleep": "屏幕关闭",
    "screens_wake": "屏幕打开", "user_session_inactive": "切走用户", "user_session_active": "切回用户",
    "tick_gap": "定时器被推迟", "note": "手动备注",
}


def fmt_t(t, with_date=True):
    d = dt.datetime.fromtimestamp(t)
    return d.strftime("%m-%d %H:%M:%S" if with_date else "%H:%M:%S")


def fmt_dur(sec):
    if sec is None:
        return "-"
    sec = abs(sec)
    if sec < 90:
        return f"{sec:.0f} 秒"
    if sec < 5400:
        return f"{sec / 60:.1f} 分钟"
    return f"{sec / 3600:.1f} 小时"


def pct(values, p):
    if not values:
        return None
    s = sorted(values)
    k = min(len(s) - 1, max(0, int(round(p / 100 * (len(s) - 1)))))
    return s[k]


def load(logdir):
    files = sorted(glob.glob(os.path.join(logdir, "ocr-cache-monitor-*.jsonl")))
    current = os.path.join(logdir, "ocr-cache-monitor.jsonl")
    if os.path.exists(current):
        files.append(current)
    events, bad = [], []
    for f in files:
        with open(f, "rb") as fh:
            for n, raw in enumerate(fh, 1):
                line = raw.decode("utf-8", "replace").strip()
                if not line:
                    continue
                try:
                    e = json.loads(line)
                    e["_file"] = os.path.basename(f)
                    e["_line"] = n
                    events.append(e)
                except Exception:
                    bad.append((os.path.basename(f), n, line[:120]))
    events.sort(key=lambda e: (e.get("t", 0), e.get("seq", 0)))
    return files, events, bad


def pid_alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except Exception:
        return False


class Report:
    def __init__(self, events, bad, files, start_t, end_t, start_reason):
        self.all = events
        self.bad = bad
        self.files = files
        self.start_t, self.end_t, self.start_reason = start_t, end_t, start_reason
        self.ev = [e for e in events if start_t <= e.get("t", 0) <= end_t and e.get("type") != "note"]
        self.notes = [e for e in events if e.get("type") == "note"]
        self.build()

    def of(self, *types):
        return [e for e in self.ev if e.get("type") in types]

    def build(self):
        ev = self.ev
        self.file_checks = self.of("file_check")
        # ---- sessions (processes)
        reports = {e.get("about"): e for e in self.all if e.get("type") == "previous_session"}
        self.sessions = []
        # Every process that left a line inside the period, even if it started before it.
        active = {e.get("session") for e in ev}
        starts_all = [e for e in self.all if e.get("type") == "session_start" and e.get("session") in active]
        latest_sid = max(starts_all, key=lambda e: e["t"])["session"] if starts_all else None
        for s in starts_all:
            sid = s["session"]
            mine = [e for e in self.all if e.get("session") == sid]
            end = next((e for e in mine if e["type"] == "session_end"), None)
            last = mine[-1]
            mon = next((e for e in mine if e["type"] == "monitor_start"), None)
            rep = reports.get(sid)
            if end:
                cause = "quit"
            elif rep:
                cause = rep.get("cause")
            elif pid_alive(s.get("pid", -1)) and sid == latest_sid:
                cause = "running"
            else:
                cause = "unknown"
            seqs = sorted(e["seq"] for e in mine if isinstance(e.get("seq"), int))
            missing = sorted(set(range(1, seqs[-1] + 1)) - set(seqs)) if seqs else []
            last_t = self.end_t if cause == "running" else last["t"]
            self.sessions.append(dict(
                id=sid, pid=s.get("pid"), start=s["t"], last=last_t, end=end["t"] if end else None,
                cause=cause, report=rep, version=s.get("appVersion"), build=s.get("appBuild"),
                binary=s.get("binaryID"), fast="--ocr-monitor-fast" in (s.get("args") or []),
                round_interval=(mon or {}).get("roundIntervalSec", 1800),
                file_interval=(mon or {}).get("fileCheckIntervalSec", 300),
                events=len(mine), missing_seq=missing, os=s.get("osVersion"), osBuild=s.get("osBuild")))
        sess = {s["id"]: s for s in self.sessions}
        self.sess = sess

        # ---- rounds
        starts = {(e["session"], e["round"]): e for e in self.of("round_start")}
        ends = {(e["session"], e["round"]): e for e in self.of("round_end")}
        self.rounds = []
        for key, st in sorted(starts.items(), key=lambda kv: kv[1]["t"]):
            en = ends.get(key)
            self.rounds.append(dict(start=st, end=en, session=key[0], round=key[1], t=st["t"],
                                    trigger=st.get("trigger"), verdict=en.get("verdict") if en else None))
        self.open_rounds = [r for r in self.rounds if r["end"] is None and sess.get(r["session"], {}).get("cause") != "running"]
        self.running_rounds = [r for r in self.rounds if r["end"] is None and sess.get(r["session"], {}).get("cause") == "running"]
        done = [r for r in self.rounds if r["end"]]
        self.done_rounds = done

        # ---- sleep periods
        # A sleep runs from `system_sleep` to the first sign of the user being back
        # (system_wake, screens_wake, user_session_active). Maintenance wakes (DarkWake)
        # post no wake notification, so `system_wake` alone is not enough.
        sleeps, wakes = self.of("system_sleep"), self.of("system_wake")
        backs = sorted(e["t"] for e in self.all if e.get("type") in ("system_wake", "screens_wake", "user_session_active"))
        self.sleeps = []
        for sl in [e for e in self.all if e.get("type") == "system_sleep"]:
            end = next((t for t in backs if t > sl["t"]), self.end_t)
            self.sleeps.append((sl["t"], end))
        self.sleeps = sorted(set(self.sleeps))
        # Times the app itself saw its timer stand still (the system had suspended it).
        self.pauses = [(e["t"] - e.get("gapSec", 0), e["t"]) for e in self.all if e.get("type") == "tick_gap"]

        def slept_between(a, b):
            return any(s < b and w > a for s, w in self.sleeps + self.pauses)

        # ---- cadence per session
        self.round_gaps, self.file_gaps = [], []
        # Gaps are measured over the whole process (so a gap that crosses the start of the
        # period counts too), and kept if they end inside the period.
        for s in self.sessions:
            mine = [e for e in self.all if e.get("session") == s["id"] and e.get("t", 0) <= self.end_t]
            rs = sorted(e["t"] for e in mine if e["type"] == "round_start")
            for a, b in zip(rs, rs[1:]):
                if b >= self.start_t:
                    self.round_gaps.append(dict(session=s["id"], a=a, b=b, gap=b - a, slept=slept_between(a, b),
                                                limit=s["round_interval"] * 1.1 + 90))
            fc = sorted(e["t"] for e in mine if e["type"] in ("file_check", "round_start"))
            for a, b in zip(fc, fc[1:]):
                if b >= self.start_t:
                    self.file_gaps.append(dict(session=s["id"], a=a, b=b, gap=b - a, slept=slept_between(a, b),
                                               limit=s["file_interval"] * 1.1 + 60))
        self.round_late = [g for g in self.round_gaps if not g["slept"] and g["gap"] > g["limit"]]
        self.file_late = [g for g in self.file_gaps if not g["slept"] and g["gap"] > g["limit"]]

        # ---- uncovered time between processes
        self.downtime = []
        ordered = sorted(self.sessions, key=lambda s: s["start"])
        for p, n in zip(ordered, ordered[1:]):
            gap = n["start"] - p["last"]
            if gap > 0:
                self.downtime.append(dict(prev=p, next=n, gap=gap))

        # ---- wakes answered
        self.wakes = []
        for w in wakes:
            ans = [r for r in self.rounds if r["session"] == w.get("session") and r["trigger"] == "wake" and 0 <= r["t"] - w["t"] < 120]
            skip = [e for e in self.of("round_skipped") if e.get("session") == w.get("session") and e.get("trigger") == "wake" and 0 <= e["t"] - w["t"] < 120]
            mon_running = self.monitor_running(w.get("session"), w["t"])
            self.wakes.append(dict(e=w, round=ans[0] if ans else None, skipped=bool(skip), monitoring=mon_running))

        # ---- verdicts
        self.invalid = [r for r in done if r["verdict"] in ("invalidatedFixed", "invalidatedNotFixed")]
        self.first_compiles = [r for r in done if r["verdict"] in ("coldFirstEver", "coldAfterOSUpdate", "coldAfterNewBuild")]
        self.needed_warmup = [r for r in done if r["end"]["probe1"]["result"] != "warm"]
        self.manual_notes = [n for n in self.notes if n.get("kind") == "manualInvalidation"]
        for r in self.invalid + self.first_compiles:
            r["last_good"] = self.last_good_before(r["t"])
            r["manual"] = any(0 <= r["t"] - n["t"] < 1800 for n in self.manual_notes)
            lg = r["last_good"]["t"] if r["last_good"] else self.start_t
            r["user_hit"] = [u for u in self.of("user_ocr") if lg < u["t"] < r["t"] and u.get("recognizeMs", 0) >= 1000]

        # ---- file check accuracy matrix (from the check right before each probe)
        self.matrix = {}
        for r in done:
            b = r["end"].get("beforeState")
            claim = {"complete": "complete", "noBaseline": "unknown"}.get(b, "incomplete")
            res = r["end"]["probe1"]["result"]
            self.matrix[(claim, res)] = self.matrix.get((claim, res), 0) + 1
        self.acc = {}
        for r in done:
            a = r["end"].get("fileCheckAccuracy")
            self.acc[a] = self.acc.get(a, 0) + 1

        # ---- file checks
        self.file_checks = self.of("file_check")
        self.file_states = {}
        for f in self.file_checks:
            self.file_states[f["state"]] = self.file_states.get(f["state"], 0) + 1

        # ---- user recognitions
        self.user = self.of("user_ocr")
        self.user_slow = [u for u in self.user if u.get("recognizeMs", 0) >= 1000 or u.get("waitMs", 0) >= 1000]
        self.user_waited = [u for u in self.user if u.get("waitMs", 0) >= 1000]
        self.user_empty = [u for u in self.user if u.get("firstEmpty")]

        self.stalls = self.of("stall")
        self.stall_ends = self.of("stall_end")
        self.tick_gaps = self.of("tick_gap")
        self.skipped = self.of("round_skipped")

    def monitor_running(self, sid, t):
        state = False
        for e in self.all:
            if e.get("session") != sid or e["t"] > t:
                continue
            if e["type"] == "monitor_start":
                state = True
            elif e["type"] == "monitor_stop":
                state = False
        return state

    def last_good_before(self, t):
        cands = []
        for r in self.done_rounds:
            if r["end"]["t"] < t and (r["end"].get("probe2") or r["end"]["probe1"])["result"] == "warm":
                cands.append(dict(t=r["end"]["t"], what=f"第 {r['round']} 轮探测是热的"))
        for f in self.file_checks:
            if f["t"] < t and f["state"] == "complete":
                cands.append(dict(t=f["t"], what="文件检查完整"))
        return max(cands, key=lambda c: c["t"]) if cands else None

    # ---------------------------------------------------------------- conclusions
    def conclusions(self):
        out = []

        def add(status, title, evidence):
            out.append(dict(status=status, title=title, evidence=evidence))

        gaps = sum(len(s["missing_seq"]) for s in self.sessions)
        if self.bad or gaps:
            add("bad", "原始数据完整", f"有 {len(self.bad)} 行读不出来，{gaps} 个序号缺失（详见「数据完整性」）")
        else:
            add("ok", "原始数据完整", f"{len(self.all)} 行全部能读，{len(self.sessions)} 个进程的序号都是连续的")

        unexplained = [s for s in self.sessions if s["cause"] == "unknown"]
        causes = {}
        for s in self.sessions:
            causes[s["cause"]] = causes.get(s["cause"], 0) + 1
        cause_text = "，".join(f"{CAUSE.get(k, '还在运行' if k == 'running' else '不明')} {v} 个" for k, v in causes.items())
        add("bad" if unexplained else "ok", "每个进程怎么结束的都有记录",
            f"{len(self.sessions)} 个进程：{cause_text}" + (f"；{len(unexplained)} 个还不知道（要等下一个进程启动才会补记）" if unexplained else ""))

        if self.open_rounds:
            add("warn", "每一轮都做完了", f"{len(self.open_rounds)} 轮做到一半进程就没了：" +
                "，".join(f"{fmt_t(r['t'])} 第 {r['round']} 轮" for r in self.open_rounds[:5]))
        else:
            add("ok", "每一轮都做完了", f"{len(self.done_rounds)} 轮全部做完" +
                (f"（另有 {len(self.running_rounds)} 轮正在做）" if self.running_rounds else ""))

        awake_round = [g for g in self.round_gaps if not g["slept"]]
        if not awake_round:
            add("na", "最多 30 分钟一定做一轮", "数据还不够：还没有两轮之间醒着的间隔")
        else:
            mx = max(awake_round, key=lambda g: g["gap"])
            add("bad" if self.round_late else "ok", "最多 30 分钟一定做一轮",
                f"醒着时两轮之间最长 {fmt_dur(mx['gap'])}（{fmt_t(mx['a'])} → {fmt_t(mx['b'], False)}）" +
                (f"；{len(self.round_late)} 次超时" if self.round_late else ""))
        awake_file = [g for g in self.file_gaps if not g["slept"]]
        if awake_file:
            mx = max(awake_file, key=lambda g: g["gap"])
            add("bad" if self.file_late else "ok", "每 5 分钟做一次文件检查",
                f"{len(self.file_checks)} 次文件检查；醒着时两次之间最长 {fmt_dur(mx['gap'])}" +
                (f"；{len(self.file_late)} 次超时" if self.file_late else ""))
        else:
            add("na", "每 5 分钟做一次文件检查", "数据还不够")

        relevant = [w for w in self.wakes if w["monitoring"]]
        if not relevant:
            n_sleep = len(self.of("system_sleep"))
            add("na", "每次睡眠唤醒都补了一轮",
                f"电脑睡眠过 {n_sleep} 次，但还没有真正唤醒过（只有屏幕不亮的维护性醒来，系统不发唤醒通知）" if n_sleep
                else "这段时间电脑没有睡眠唤醒过")
        else:
            missed = [w for w in relevant if not w["round"] and not w["skipped"]]
            add("bad" if missed else "ok", "每次睡眠唤醒都补了一轮",
                f"唤醒 {len(relevant)} 次，补了 {len(relevant) - len(missed)} 次" + (f"，漏了 {len(missed)} 次" if missed else ""))

        natural = [r for r in self.invalid if not r["manual"]]
        manual = [r for r in self.invalid if r["manual"]]
        txt = f"自然发生 {len(natural)} 次，人为制造 {len(manual)} 次"
        if self.first_compiles:
            txt += f"；另有首次编译（新构建 / 新系统，不算失效）{len(self.first_compiles)} 次"
        add("info" if not natural else "warn", "编译缓存失效了几次", txt)

        if not self.needed_warmup:
            add("na", "失效之后预热能修好", "这段时间没有需要预热的情况")
        else:
            fixed = [r for r in self.needed_warmup if (r["end"].get("probe2") or {}).get("result") == "warm"]
            fresh = [r for r in self.needed_warmup if r["end"].get("repair")]
            own = [r for r in self.needed_warmup if not r["end"].get("repair") and r["end"]["probe1"]["result"] == "cold"]
            none = [r for r in self.needed_warmup if not r["end"].get("repair") and r["end"]["probe1"]["result"] != "cold"]
            detail = []
            if none:
                detail.append(f"探测异常、但那时还没有新进程修复功能 {len(none)} 次")
            if own:
                detail.append("这个进程自己重新编译 %d 次（%s）" % (len(own), " / ".join(f"{r['end']['probe1']['recognizeMs'] / 1000:.1f} 秒" for r in own)))
            if fresh:
                detail.append("靠新进程修复 %d 次（%s）" % (len(fresh), " / ".join(f"{r['end']['repair']['durationMs'] / 1000:.1f} 秒" for r in fresh)))
            add("ok" if len(fixed) == len(self.needed_warmup) else "bad", "失效之后预热能修好",
                f"需要预热 {len(self.needed_warmup)} 次，修好 {len(fixed)} 次；" + "；".join(detail))

        decided = {k: v for k, v in self.acc.items() if k != "unknown"}
        if not decided:
            add("na", "文件检查准不准", "数据还不够：还没有能判断的轮次")
        else:
            c, m, f = decided.get("correct", 0), decided.get("missed", 0), decided.get("falseAlarm", 0)
            add("ok" if m == 0 and f == 0 else "warn", "文件检查准不准",
                f"能判断的 {c + m + f} 轮：猜对 {c}，漏报 {m}（文件都在但其实要重新编译），误报 {f}" +
                (f"；还没有基准、没法判断的 {self.acc.get('unknown', 0)} 轮" if self.acc.get("unknown") else ""))

        if not self.user:
            add("na", "用户截图识别没有等编译", "这段时间没有截图识别")
        else:
            rec = [u["recognizeMs"] for u in self.user]
            add("warn" if self.user_slow else "ok", "用户截图识别没有等编译",
                f"{len(self.user)} 次：识别本身中位数 {pct(rec, 50)} 毫秒、最长 {max(rec)} 毫秒；"
                f"超过 1 秒的 {len(self.user_slow)} 次（其中排队等后台检查 {len(self.user_waited)} 次）")

        add("bad" if self.stalls else "ok", "识别没有卡住",
            f"卡住（10 秒以上没返回）{len({(s['session'], s['watch']) for s in self.stalls})} 次" if self.stalls else "没有一次识别超过 10 秒没返回")
        return out

    # ---------------------------------------------------------------- text
    def text(self):
        L = []
        p = L.append
        p("════════ Vision 编译缓存监测报告 ════════")
        p(f"统计时间段：{fmt_t(self.start_t)} → {fmt_t(self.end_t)}（{fmt_dur(self.end_t - self.start_t)}）  起点：{self.start_reason}")
        p(f"原始数据：{len(self.all)} 行，来自 {', '.join(os.path.basename(f) for f in self.files)}；统计时间段内 {len(self.ev)} 行")
        p("")
        p("── 结论核对 ──")
        icon = {"ok": "✓", "bad": "✕", "warn": "⚠", "info": "•", "na": "–"}
        for c in self.conclusions():
            p(f"  {icon[c['status']]} {c['title']}：{c['evidence']}")
        p("")
        p("── 进程 ──")
        for s in self.sessions:
            end = s["end"] or s["last"]
            p(f"  {s['id']} pid {s['pid']}  v{s['version']} (build {s['build']}){' 快速模式' if s['fast'] else ''}  "
              f"{fmt_t(s['start'])} → {fmt_t(end, False)}（{fmt_dur(end - s['start'])}）  结局：{CAUSE.get(s['cause'], '还在运行' if s['cause'] == 'running' else '不明')}"
              + (f"  缺序号 {s['missing_seq'][:10]}" if s["missing_seq"] else ""))
        if self.downtime:
            tot = sum(d["gap"] for d in self.downtime)
            p(f"  进程之间没有监测的时间：{len(self.downtime)} 段，一共 {fmt_dur(tot)}，最长 {fmt_dur(max(d['gap'] for d in self.downtime))}")
        p("")
        p("── 完整的一轮 ──")
        by_trigger = {}
        for r in self.rounds:
            by_trigger[r["trigger"]] = by_trigger.get(r["trigger"], 0) + 1
        p(f"  一共 {len(self.rounds)} 轮：" + "，".join(f"{TRIGGER.get(k, k)} {v}" for k, v in by_trigger.items()))
        by_verdict = {}
        for r in self.done_rounds:
            by_verdict[r["verdict"]] = by_verdict.get(r["verdict"], 0) + 1
        p("  结论：" + "，".join(f"{VERDICT[k][0]} {v}" for k, v in by_verdict.items()))
        warm = [r["end"]["probe1"]["recognizeMs"] for r in self.done_rounds if r["end"]["probe1"]["result"] == "warm"]
        if warm:
            p(f"  热的时候探测识别用时：中位数 {pct(warm, 50)} 毫秒，最长 {max(warm)} 毫秒")
        if self.skipped:
            p(f"  因为上一轮没做完而跳过：{len(self.skipped)} 次")
        p("")
        p("── 编译缓存失效和首次编译 ──")
        if not (self.invalid or self.first_compiles):
            p("  没有")
        for r in self.invalid + self.first_compiles:
            e = r["end"]
            p(f"  {fmt_t(r['t'])}  第 {r['round']} 轮（{TRIGGER.get(r['trigger'], r['trigger'])}）{VERDICT[r['verdict']][0]}{'（人为制造）' if r['manual'] else ''}")
            p(f"      预热前文件检查：{STATE.get(e['beforeState'])}；探测 {PROBE[e['probe1']['result']]} {e['probe1']['recognizeMs']} 毫秒"
              + (f" → 再探测 {PROBE[e['probe2']['result']]} {e['probe2']['recognizeMs']} 毫秒" if e.get("probe2") else ""))
            lg = r["last_good"]
            p(f"      上次确认正常：{fmt_t(lg['t']) + '（' + lg['what'] + '，隔了 ' + fmt_dur(r['t'] - lg['t']) + '）' if lg else '没有'}")
            env = e.get("env") or {}
            wake = "这个进程启动后没唤醒过" if env.get("sinceWakeMin") is None else f"距离上次唤醒 {env.get('sinceWakeMin')} 分钟"
            p(f"      当时：磁盘剩余 {env.get('freeDiskGB')} GB；{wake}；App 已运行 {env.get('appUptimeMin')} 分钟")
            if e.get("repair"):
                rp = e["repair"]
                p(f"      新进程修复：用了 {rp['durationMs']} 毫秒，退出码 {rp.get('exitCode')}{'，超时' if rp.get('timedOut') else ''}，"
                  f"新进程自己识别 {rp.get('childRecognizeMs')} 毫秒、文字{'正确' if rp.get('childTextOK') else '不对'}")
            if r["user_hit"]:
                p(f"      在这之前用户已经撞上了 {len(r['user_hit'])} 次慢识别")
        p("")
        p("── 文件检查准不准（预热前的文件检查 × 第一次探测）──")
        p("                     探测：热   探测：冷   探测：异常")
        for claim, name in (("complete", "文件检查：完整  "), ("incomplete", "文件检查：不完整"), ("unknown", "还没有基准    ")):
            row = [self.matrix.get((claim, r), 0) for r in ("warm", "cold", "abnormal")]
            p(f"  {name}    {row[0]:>6}   {row[1]:>6}   {row[2]:>8}")
        p("  每 5 分钟的文件检查：" + "，".join(f"{STATE.get(k, k)} {v}" for k, v in self.file_states.items()))
        p("")
        p("── 用户截图识别 ──")
        if not self.user:
            p("  没有")
        else:
            rec = [u["recognizeMs"] for u in self.user]
            p(f"  {len(self.user)} 次：识别本身中位数 {pct(rec, 50)} 毫秒，90% 在 {pct(rec, 90)} 毫秒以内，最长 {max(rec)} 毫秒")
            p(f"  排队等后台检查超过 1 秒：{len(self.user_waited)} 次；第一次结果为空、重试了：{len(self.user_empty)} 次")
            for u in self.user_slow:
                p(f"    {fmt_t(u['t'])}  {u['width']}x{u['height']} px  排队 {u['waitMs']} 毫秒 + 识别 {u['recognizeMs']} 毫秒")
        p("")
        p("── 异常 ──")
        p(f"  卡住：{len(self.stalls)} 条记录；定时器被推迟（超过 3 个间隔没走）：{len(self.tick_gaps)} 次")
        for s in self.stalls:
            p(f"    {fmt_t(s['t'])}  {s['kind']} 已经 {s['elapsedSec']} 秒没返回")
        if self.bad:
            p(f"  读不出来的行：{len(self.bad)}")
            for f, n, l in self.bad[:5]:
                p(f"    {f}:{n}  {l}")
        return "\n".join(L)

    # ---------------------------------------------------------------- html
    def html(self):
        H = html.escape
        concl = self.conclusions()
        status_label = {"ok": ("✓", "通过", "good"), "bad": ("✕", "有问题", "critical"), "warn": ("⚠", "要注意", "serious"),
                        "info": ("•", "数据", "neutral"), "na": ("–", "数据不够", "neutral")}
        cards = "".join(
            f'<div class="card {status_label[c["status"]][2]}"><div class="badge">{status_label[c["status"]][0]} {status_label[c["status"]][1]}</div>'
            f'<div class="ct">{H(c["title"])}</div><div class="ce">{H(c["evidence"])}</div></div>' for c in concl)

        svg = self.timeline_svg()

        def table(head, rows):
            return ("<table><thead><tr>" + "".join(f"<th>{H(h)}</th>" for h in head) + "</tr></thead><tbody>" +
                    "".join("<tr>" + "".join(f"<td>{c}</td>" for c in r) + "</tr>" for r in rows) + "</tbody></table>")

        sess_rows = []
        for s in self.sessions:
            end = s["end"] or s["last"]
            cause = CAUSE.get(s["cause"], "还在运行" if s["cause"] == "running" else "不明")
            sess_rows.append([H(s["id"]), s["pid"], H(f"v{s['version']} ({s['build']})") + (" <span class='tag'>快速模式</span>" if s["fast"] else ""),
                              fmt_t(s["start"]), fmt_t(end), fmt_dur(end - s["start"]), H(cause), s["events"],
                              H(str(s["missing_seq"][:10])) if s["missing_seq"] else "无"])
        round_rows = []
        for r in self.rounds:
            e = r["end"]
            if e:
                v = VERDICT[e["verdict"]]
                p1 = e["probe1"]
                p2 = e.get("probe2")
                round_rows.append([fmt_t(r["t"]), H(r["session"]), r["round"], H(TRIGGER.get(r["trigger"], r["trigger"])),
                                   f'<span class="pill {v[1]}">{v[2]} {H(v[0])}</span>',
                                   H(STATE.get(e["beforeState"], "")), f"{PROBE[p1['result']]} {p1['recognizeMs']} ms" + (f"（排队 {p1['waitMs']}）" if p1["waitMs"] > 50 else ""),
                                   H(STATE.get(e["after"]["state"], "")),
                                   (f"新进程 {e['repair']['durationMs']} ms" if e.get("repair") else ("本进程" if e.get("repairedBy") == "thisProcess" else "")),
                                   f"{PROBE[p2['result']]} {p2['recognizeMs']} ms" if p2 else "",
                                   H({"correct": "对", "missed": "漏报", "falseAlarm": "误报", "unknown": "没法判断"}.get(e.get("fileCheckAccuracy"), "")),
                                   (e.get("env") or {}).get("freeDiskGB", "")])
            else:
                round_rows.append([fmt_t(r["t"]), H(r["session"]), r["round"], H(TRIGGER.get(r["trigger"], r["trigger"])),
                                   '<span class="pill critical">✕ 没做完</span>' if r in self.open_rounds else "进行中", "", "", "", "", "", "", ""])
        mat_rows = []
        for claim, name in (("complete", "文件检查：完整"), ("incomplete", "文件检查：不完整"), ("unknown", "还没有基准")):
            mat_rows.append([name] + [self.matrix.get((claim, r), 0) for r in ("warm", "cold", "abnormal")])
        user_rows = [[fmt_t(u["t"]), f"{u['width']}x{u['height']}", u["chars"], u["waitMs"], u["recognizeMs"],
                      "是" if u.get("firstEmpty") else "", (f"新进程 {u['repair']['durationMs']} ms" if u.get("repair") else ""),
                      H(VERDICT.get(u.get("lastRoundVerdict") or "", ("",))[0]),
                      u.get("sinceLastRoundMin", "")] for u in self.user]

        raw = []
        for e in self.all:
            d = {k: v for k, v in e.items() if not k.startswith("_")}
            raw.append(dict(t=e.get("t", 0), type=e.get("type"), session=e.get("session"), seq=e.get("seq"),
                            src=f"{e['_file']}:{e['_line']}", inRange=self.start_t <= e.get("t", 0) <= self.end_t,
                            summary=summarize(e), json=d))
        types = sorted({r["type"] for r in raw})
        type_boxes = "".join(f'<label><input type="checkbox" value="{H(t)}" checked> {H(TYPE_NAME.get(t, t))}</label>' for t in types)
        bad_html = "".join(f"<li>{H(f)}:{n} <code>{H(l)}</code></li>" for f, n, l in self.bad) or "<li>没有</li>"
        notes_html = "".join(f"<li>{fmt_t(n['t'])}：{H(n.get('text', ''))}</li>" for n in self.notes) or "<li>没有</li>"

        return HTML_TEMPLATE.format(
            title="Vision 编译缓存监测报告",
            period=f"{fmt_t(self.start_t)} → {fmt_t(self.end_t)}（{fmt_dur(self.end_t - self.start_t)}）",
            start_reason=H(self.start_reason), generated=dt.datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
            nraw=len(self.all), nrange=len(self.ev), files=H(", ".join(os.path.basename(f) for f in self.files)),
            cards=cards, svg=svg,
            sessions=table(["进程", "pid", "版本", "启动", "最后一条记录", "运行了", "结局", "事件数", "缺的序号"], sess_rows),
            rounds=table(["开始", "进程", "轮", "触发", "结论", "预热前文件检查", "第一次探测", "预热后文件检查", "修复", "第二次探测", "文件检查猜得", "磁盘剩余 GB"], round_rows),
            matrix=table(["", "探测：热", "探测：冷", "探测：异常"], mat_rows),
            users=table(["时间", "图片", "字数", "排队 ms", "识别 ms", "第一次为空", "修复", "最近一轮", "距最近一轮（分钟）"], user_rows) if user_rows else "<p>没有</p>",
            bad=bad_html, notes=notes_html, type_boxes=type_boxes,
            raw_json=json.dumps(raw, ensure_ascii=False).replace("</", "<\\/"),
            type_names=json.dumps(TYPE_NAME, ensure_ascii=False),
            refresh_meta=(f'<meta http-equiv="refresh" content="{self.refresh}">' if self.refresh else ""),
            text_report=H(self.text()))

    def timeline_svg(self):
        H = html.escape
        W, left, right = 1180, 110, 20
        rows = [("进程", 30), ("睡眠", 60), ("完整的一轮", 95), ("文件检查", 130), ("用户识别", 165), ("卡住", 200)]
        Hh = 240
        t0, t1 = self.start_t, max(self.end_t, self.start_t + 60)
        span = t1 - t0

        def x(t):
            return left + (W - left - right) * (min(max(t, t0), t1) - t0) / span

        parts = [f'<svg viewBox="0 0 {W} {Hh}" class="tl" role="img" aria-label="时间线">']
        for name, y in rows:
            parts.append(f'<text x="{left - 10}" y="{y + 4}" class="rowlabel" text-anchor="end">{name}</text>')
            parts.append(f'<line x1="{left}" x2="{W - right}" y1="{y}" y2="{y}" class="grid"/>')
        # time axis
        step = next(s for s in (60, 300, 600, 1800, 3600, 7200, 14400, 21600, 43200, 86400) if span / s <= 12)
        tick = (int(t0) // step + 1) * step
        while tick < t1:
            parts.append(f'<line x1="{x(tick):.1f}" x2="{x(tick):.1f}" y1="15" y2="{Hh - 22}" class="grid"/>')
            label = dt.datetime.fromtimestamp(tick).strftime("%H:%M" if step < 86400 else "%m-%d")
            if step >= 3600 and dt.datetime.fromtimestamp(tick).hour == 0:
                label = dt.datetime.fromtimestamp(tick).strftime("%m-%d")
            parts.append(f'<text x="{x(tick):.1f}" y="{Hh - 6}" class="axis" text-anchor="middle">{label}</text>')
            tick += step
        for s in self.sessions:
            a, b = x(s["start"]), x(s["end"] or s["last"])
            cls = {"crashed": "critical", "killedOrForceQuit": "serious", "quit": "neutral", "running": "good"}.get(s["cause"], "neutral")
            cause = CAUSE.get(s["cause"], "还在运行" if s["cause"] == "running" else "不明")
            parts.append(f'<rect x="{a:.1f}" y="24" width="{max(b - a, 2):.1f}" height="12" rx="3" class="bar {cls}"><title>进程 {s["id"]}（pid {s["pid"]}）\n{fmt_t(s["start"])} → {fmt_t(s["end"] or s["last"])}\n结局：{cause}</title></rect>')
        for a, b in self.sleeps:
            parts.append(f'<rect x="{x(a):.1f}" y="54" width="{max(x(b) - x(a), 2):.1f}" height="12" rx="3" class="bar sleep"><title>睡眠 {fmt_t(a)} → {fmt_t(b)}（{fmt_dur(b - a)}）</title></rect>')
        for r in self.rounds:
            e = r["end"]
            if e:
                v = VERDICT[e["verdict"]]
                tip = (f"第 {r['round']} 轮（{TRIGGER.get(r['trigger'], r['trigger'])}）{fmt_t(r['t'])}\n{v[2]} {v[0]}\n"
                       f"预热前文件检查：{STATE.get(e['beforeState'])}\n第一次探测：{PROBE[e['probe1']['result']]} {e['probe1']['recognizeMs']} ms"
                       + (f"\n第二次探测：{PROBE[e['probe2']['result']]} {e['probe2']['recognizeMs']} ms" if e.get("probe2") else ""))
                parts.append(f'<circle cx="{x(r["t"]):.1f}" cy="95" r="{5 if v[1] == "good" else 7}" class="dot {v[1]}"><title>{H(tip)}</title></circle>')
            else:
                parts.append(f'<circle cx="{x(r["t"]):.1f}" cy="95" r="7" class="dot hollow"><title>第 {r["round"]} 轮 {fmt_t(r["t"])}：没做完</title></circle>')
        for f in self.file_checks:
            ok = f["state"] in ("complete", "noBaseline")
            parts.append(f'<rect x="{x(f["t"]) - 1:.1f}" y="{124 if ok else 120}" width="2" height="{12 if ok else 20}" class="{"tickok" if ok else "tickbad"}"><title>{fmt_t(f["t"])} 文件检查：{STATE.get(f["state"])}</title></rect>')
        for u in self.user:
            slow = u.get("recognizeMs", 0) >= 1000 or u.get("waitMs", 0) >= 1000
            parts.append(f'<circle cx="{x(u["t"]):.1f}" cy="165" r="{7 if slow else 5}" class="dot {"serious" if slow else "good"}"><title>{fmt_t(u["t"])} 用户识别 {u["width"]}x{u["height"]}：排队 {u["waitMs"]} ms + 识别 {u["recognizeMs"]} ms</title></circle>')
        for a, b in self.pauses:
            parts.append(f'<rect x="{x(a):.1f}" y="58" width="{max(x(b) - x(a), 2):.1f}" height="4" rx="2" class="bar critical" opacity="0.5"><title>QDuo 被系统暂停 {fmt_t(a)} → {fmt_t(b)}（{fmt_dur(b - a)}）</title></rect>')
        for s in self.stalls:
            parts.append(f'<path d="M{x(s["t"]):.1f},193 l6,12 h-12 z" class="dot critical"><title>{fmt_t(s["t"])} {s["kind"]} 已经 {s["elapsedSec"]} 秒没返回</title></path>')
        parts.append("</svg>")
        return "".join(parts)


def summarize(e):
    t = e.get("type")
    if t == "round_end":
        v = VERDICT.get(e.get("verdict"), (e.get("verdict"),))[0]
        s = f"第 {e.get('round')} 轮 {v}：探测 {PROBE.get(e['probe1']['result'])} {e['probe1']['recognizeMs']}ms"
        if e.get("probe2"):
            s += f" → 再探测 {PROBE.get(e['probe2']['result'])} {e['probe2']['recognizeMs']}ms"
        return s
    if t == "round_start":
        return f"第 {e.get('round')} 轮开始（{TRIGGER.get(e.get('trigger'), e.get('trigger'))}），文件检查 {STATE.get(e['before']['state'])}"
    if t == "file_check":
        return f"文件检查 {STATE.get(e.get('state'))}"
    if t == "user_ocr":
        return f"{e.get('width')}x{e.get('height')} → {e.get('chars')} 字，排队 {e.get('waitMs')}ms + 识别 {e.get('recognizeMs')}ms"
    if t == "previous_session":
        return f"进程 {e.get('about')}（pid {e.get('aboutPid')}）：{CAUSE.get(e.get('cause'), e.get('cause'))}"
    if t == "session_start":
        return f"v{e.get('appVersion')} ({e.get('appBuild')})，macOS {e.get('osVersion')} ({e.get('osBuild')})"
    if t in ("stall", "stall_end"):
        return f"{e.get('kind')} {e.get('elapsedSec')} 秒"
    if t == "note":
        return e.get("text", "")
    if t == "tick_gap":
        return f"{e.get('gapSec')} 秒没走（应为 {e.get('expectedSec')} 秒）"
    if t == "round_skipped":
        return f"{TRIGGER.get(e.get('trigger'), e.get('trigger'))}：第 {e.get('busyRound')} 轮还没做完"
    return ""


HTML_TEMPLATE = """<!doctype html>
<html lang="zh-Hans"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title}</title>{refresh_meta}
<style>
:root{{--bg:#f7f7f5;--panel:#fff;--ink:#1b1b1b;--muted:#666;--line:#e7e7e7;--axis:#c2c2c2;
--good:#0aac23;--warning:#fbb315;--serious:#f18a59;--critical:#dc3c3d;--neutral:#8a8a8a;--sleep:#b9c3cf}}
@media (prefers-color-scheme: dark){{:root{{--bg:#111;--panel:#191919;--ink:#ececec;--muted:#a0a0a0;--line:#303030;--axis:#474747;--neutral:#8f8f8f;--sleep:#4a5563}}}}
body{{margin:0;background:var(--bg);color:var(--ink);font:14px/1.55 -apple-system,"PingFang SC",sans-serif}}
main{{max-width:1240px;margin:0 auto;padding:24px}}
h1{{font-size:22px;margin:0 0 4px}} h2{{font-size:17px;margin:28px 0 10px}}
.meta{{color:var(--muted);font-size:13px}}
.cards{{display:grid;grid-template-columns:repeat(auto-fill,minmax(270px,1fr));gap:10px;margin-top:14px}}
.card{{background:var(--panel);border:1px solid var(--line);border-left:5px solid var(--neutral);border-radius:8px;padding:10px 12px}}
.card.good{{border-left-color:var(--good)}} .card.critical{{border-left-color:var(--critical)}} .card.serious{{border-left-color:var(--serious)}}
.badge{{font-size:12px;color:var(--muted)}} .ct{{font-weight:600;margin:2px 0}} .ce{{font-size:13px}}
.panel{{background:var(--panel);border:1px solid var(--line);border-radius:8px;padding:12px;overflow-x:auto}}
.tl{{width:100%;height:auto}} .tl .grid{{stroke:var(--line);stroke-width:1}} .tl .rowlabel,.tl .axis{{fill:var(--muted);font-size:12px}}
.tl .bar.neutral{{fill:var(--neutral)}} .tl .bar.good{{fill:var(--good)}} .tl .bar.serious{{fill:var(--serious)}} .tl .bar.critical{{fill:var(--critical)}} .tl .bar.sleep{{fill:var(--sleep)}}
.tl .dot{{stroke:var(--panel);stroke-width:2}} .tl .dot.good{{fill:var(--good)}} .tl .dot.warning{{fill:var(--warning)}} .tl .dot.serious{{fill:var(--serious)}} .tl .dot.critical{{fill:var(--critical)}}
.tl .dot.hollow{{fill:none;stroke:var(--critical)}} .tl .tickok{{fill:var(--axis)}} .tl .tickbad{{fill:var(--critical)}}
.tl circle:hover,.tl rect:hover{{opacity:.7}}
.legend{{display:flex;flex-wrap:wrap;gap:14px;font-size:12px;color:var(--muted);margin-top:6px}}
.legend i{{display:inline-block;width:10px;height:10px;border-radius:50%;margin-right:4px;vertical-align:-1px}}
table{{border-collapse:collapse;width:100%;font-size:13px}} th,td{{border-bottom:1px solid var(--line);padding:5px 8px;text-align:left;white-space:nowrap}}
th{{color:var(--muted);font-weight:500;position:sticky;top:0;background:var(--panel)}}
.pill{{padding:1px 7px;border-radius:10px;font-size:12px;color:#fff}} .pill.good{{background:var(--good)}} .pill.warning{{background:var(--warning);color:#0b0b0b}}
.pill.serious{{background:var(--serious);color:#0b0b0b}} .pill.critical{{background:var(--critical)}}
.tag{{font-size:11px;border:1px solid var(--line);border-radius:4px;padding:0 4px;color:var(--muted)}}
.filters{{display:flex;flex-wrap:wrap;gap:4px 12px;font-size:12px;margin-bottom:8px}} .filters input[type=search]{{width:240px}}
#raw td.j{{white-space:normal}} #raw pre{{margin:4px 0;font-size:11px;white-space:pre-wrap;word-break:break-all}}
#raw tr.out td{{color:var(--muted)}} .rawwrap{{max-height:640px;overflow:auto}}
details summary{{cursor:pointer;color:var(--muted)}}
pre.text{{font-size:12px;white-space:pre-wrap}}
</style></head><body><main>
<h1>{title}</h1>
<div class="meta">统计时间段：{period}　起点：{start_reason}　·　原始数据 {nraw} 行（统计时间段内 {nrange} 行），文件：{files}　·　生成于 {generated}</div>

<h2>结论核对</h2>
<div class="cards">{cards}</div>

<h2>时间线</h2>
<div class="panel">{svg}
<div class="legend"><span><i style="background:var(--good)"></i>✓ 正常 / 识别快</span><span><i style="background:var(--warning)"></i>↻ 首次编译（新构建、新系统）</span>
<span><i style="background:var(--serious)"></i>⚠ 失效已修复 / 识别慢 / 被 kill</span><span><i style="background:var(--critical)"></i>✕ 没修复 / 卡住 / 崩溃 / 文件检查不完整</span>
<span><i style="background:var(--sleep)"></i>睡眠</span><span><i style="background:var(--neutral)"></i>进程（正常退出）</span><span>鼠标停在图形上可以看详情</span></div></div>

<h2>完整的每一轮</h2><div class="panel">{rounds}</div>
<h2>文件检查准不准（预热前的文件检查 × 第一次探测）</h2><div class="panel">{matrix}</div>
<h2>进程</h2><div class="panel">{sessions}</div>
<h2>用户截图识别</h2><div class="panel">{users}</div>
<h2>数据完整性</h2><div class="panel"><p>读不出来的行：</p><ul>{bad}</ul><p>手动备注：</p><ul>{notes}</ul></div>

<h2>全部原始数据</h2>
<div class="panel">
<div class="filters">{type_boxes}</div>
<div class="filters"><input type="search" id="q" placeholder="搜索（任意字段）"> <label><input type="checkbox" id="onlyRange"> 只看统计时间段内</label> <span id="count"></span></div>
<div class="rawwrap"><table id="raw"><thead><tr><th>时间</th><th>类型</th><th>进程</th><th>序号</th><th>摘要</th><th>来源</th><th>完整内容</th></tr></thead><tbody></tbody></table></div>
</div>

<h2>文字版报告</h2><div class="panel"><pre class="text">{text_report}</pre></div>
</main>
<script id="data" type="application/json">{raw_json}</script>
<script>
const RAW = JSON.parse(document.getElementById('data').textContent);
const NAMES = {type_names};
const tbody = document.querySelector('#raw tbody');
function fmt(t){{const d=new Date(t*1000);const p=n=>String(n).padStart(2,'0');return `${{p(d.getMonth()+1)}}-${{p(d.getDate())}} ${{p(d.getHours())}}:${{p(d.getMinutes())}}:${{p(d.getSeconds())}}.${{String(d.getMilliseconds()).padStart(3,'0')}}`}}
function render(){{
  const on = new Set([...document.querySelectorAll('.filters input[type=checkbox][value]')].filter(c=>c.checked).map(c=>c.value));
  const q = document.getElementById('q').value.trim().toLowerCase();
  const only = document.getElementById('onlyRange').checked;
  const rows = RAW.filter(r => on.has(r.type) && (!only || r.inRange) && (!q || JSON.stringify(r.json).toLowerCase().includes(q)));
  document.getElementById('count').textContent = `显示 ${{rows.length}} / ${{RAW.length}} 行`;
  tbody.innerHTML = '';
  const frag = document.createDocumentFragment();
  for (const r of rows) {{
    const tr = document.createElement('tr'); if (!r.inRange) tr.className = 'out';
    const cells = [fmt(r.t), NAMES[r.type]||r.type, r.session||'', r.seq??'', r.summary||'', r.src];
    for (const c of cells) {{ const td=document.createElement('td'); td.textContent=c; tr.appendChild(td); }}
    const td = document.createElement('td'); td.className='j';
    const det = document.createElement('details'); const sm=document.createElement('summary'); sm.textContent='展开';
    det.appendChild(sm); det.addEventListener('toggle', ()=>{{ if(det.open && det.children.length<2){{const pre=document.createElement('pre');pre.textContent=JSON.stringify(r.json,null,2);det.appendChild(pre);}} }});
    td.appendChild(det); tr.appendChild(td); frag.appendChild(tr);
  }}
  tbody.appendChild(frag);
}}
document.querySelectorAll('.filters input').forEach(i => i.addEventListener('input', render));
render();
</script></body></html>"""


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--logs", default=os.path.expanduser("~/Library/Logs/QDuo-Debug"))
    ap.add_argument("--hours", type=float)
    ap.add_argument("--since")
    ap.add_argument("--all", action="store_true")
    ap.add_argument("--html")
    ap.add_argument("--refresh", type=int, default=0, help="HTML 每隔多少秒自动重新加载（0 = 不自动）")
    a = ap.parse_args()
    files, events, bad = load(a.logs)
    if not events:
        print(f"没有找到原始数据：{a.logs}/ocr-cache-monitor.jsonl")
        return 1
    end_t = max(e.get("t", 0) for e in events)
    import time
    end_t = max(end_t, time.time())
    if a.since:
        start_t, why = dt.datetime.strptime(a.since, "%Y-%m-%d %H:%M").timestamp(), f"--since {a.since}"
    elif a.hours:
        start_t, why = end_t - a.hours * 3600, f"最近 {a.hours:g} 小时"
    else:
        start_t, why = min(e.get("t", 0) for e in events), "全部数据"
    if not a.all and not a.since and not a.hours:
        excl = [n for n in events if n.get("type") == "note" and n.get("excludeBefore") and n["t"] > start_t]
        if excl:
            start_t, why = excl[-1]["t"], f"{fmt_t(excl[-1]['t'])} 的备注说之前的数据不算数（加 --all 看全部）"
    r = Report(events, bad, files, start_t, end_t, why)
    r.refresh = a.refresh
    print(r.text())
    if a.html:
        page = r.html()
        with open(a.html, "w") as f:
            f.write(page)
        print(f"\nHTML：{a.html}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
