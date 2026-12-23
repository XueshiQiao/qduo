#!/usr/bin/env python3
"""Hand the selection to Claude Code (`claude -p`).

A QDuo process plugin: JSON-RPC 2.0 over standard input and output, one
message per line. Shows a long task: ui.input to ask for an instruction,
output streamed into the panel as it arrives, a notification at the end, and
call.cancel stopping the work.

It runs with your full permissions (it is not sandboxed). Logs go to standard
error; standard output carries only protocol messages.
"""
import json
import queue
import subprocess
import sys
import threading

_lock = threading.Lock()
_next_id = 1000
_waiting = {}          # request id -> queue for its reply
_running = {}          # call id -> subprocess


def send(message):
    message["jsonrpc"] = "2.0"
    with _lock:
        sys.stdout.write(json.dumps(message, ensure_ascii=False) + "\n")
        sys.stdout.flush()


def ask_qduo(method, params):
    """Sends a request to QDuo and waits for its reply (on this call's thread)."""
    global _next_id
    with _lock:
        _next_id += 1
        request_id = _next_id
        reply = queue.Queue()
        _waiting[request_id] = reply
    send({"id": request_id, "method": method, "params": params})
    answer = reply.get()
    if "error" in answer:
        raise RuntimeError(answer["error"].get("message", "QDuo refused"), answer["error"].get("code"))
    return answer.get("result")


def notify(method, params):
    send({"method": method, "params": params})


def say(context, english, chinese):
    """Messages in QDuo's interface language (context["locale"])."""
    return chinese if context.get("locale", "").lower().startswith("zh") else english


def run_ask(call, context):
    try:
        instruction = ask_qduo("ui.input", {"call": call,
                                            "title": say(context, "What should Claude Code do with it?", "要 Claude Code 做什么？"),
                                            "placeholder": say(context, "Explain this, fix it, turn it into a script…",
                                                               "解释一下、修好它、写成脚本……"),
                                            "multiline": True})
    except RuntimeError as error:
        if len(error.args) > 1 and error.args[1] == -32002:   # the user closed the panel
            return None
        raise
    prompt = instruction + "\n\n---\n" + context["text"]
    page = context.get("browser") or {}
    if page.get("url"):
        prompt += "\n\n(From the web page " + page["url"] + ")"

    process = subprocess.Popen(["claude", "-p", prompt], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                               stdin=subprocess.DEVNULL, text=True, bufsize=1)
    _running[call] = process
    for line in process.stdout:
        notify("ui.append", {"call": call, "text": line})
    process.wait()
    _running.pop(call, None)
    if process.returncode != 0:
        raise RuntimeError(say(context, "claude exited with code %d: %s", "claude 退出了，返回码 %d：%s")
                           % (process.returncode, process.stderr.read().strip()[-500:]))
    notify("ui.notify", {"call": call, "title": say(context, "Claude Code is done", "Claude Code 做完了"),
                         "body": instruction[:80]})
    return {"type": "keep"}


def handle_call(request):
    params = request["params"]
    try:
        if params["action"] != "ask":
            raise RuntimeError("unknown action " + params["action"])
        send({"id": request["id"], "result": run_ask(params["call"], params["context"])})
    except Exception as error:  # the plugin's own failure, shown in the panel
        send({"id": request["id"], "error": {"code": -32000, "message": str(error.args[0] if error.args else error)}})


def main():
    for line in sys.stdin:  # ends when QDuo closes the pipe; then exit
        if not line.strip():
            continue
        message = json.loads(line)
        method = message.get("method")
        if method is None:                       # a reply to one of our requests
            waiting = _waiting.pop(message.get("id"), None)
            if waiting:
                waiting.put(message)
        elif method == "initialize":
            send({"id": message["id"], "result": {"apiVersion": 1, "exports": {"actions": ["ask"], "translators": []}}})
        elif method == "action.run":
            threading.Thread(target=handle_call, args=(message,), daemon=True).start()
        elif method == "call.cancel":
            process = _running.pop(message["params"]["call"], None)
            if process:
                process.terminate()
        elif method == "shutdown":
            send({"id": message["id"], "result": {}})
            break
        elif "id" in message:
            send({"id": message["id"], "error": {"code": -32601, "message": "method not found: " + method}})
    for process in list(_running.values()):
        process.terminate()


if __name__ == "__main__":
    main()
