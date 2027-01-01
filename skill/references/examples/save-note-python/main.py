#!/usr/bin/env python3
"""A QDuo process plugin that asks with a text box and a pop-up menu.

QDuo and the plugin talk JSON-RPC 2.0, one JSON object per line, over standard
input and output. Both sides send requests: QDuo sends `action.run`, and while
working on it the plugin sends `ui.input` and waits for QDuo's reply. So every
call runs on a thread of its own while the main thread keeps reading.

Logs go to standard error; standard output is for messages only.
"""
import itertools
import json
import os
import queue
import sys
import threading

USER_CANCELLED = -32002
NOTES_FOLDER = os.environ.get("QDUO_PLUGIN_DATA_DIR", ".")  # a folder of this plugin's own

output_lock = threading.Lock()
request_ids = itertools.count(1)
waiting_replies = {}  # id of a request of ours -> queue its reply is put in


class QDuoError(Exception):
    def __init__(self, error):
        super().__init__(error.get("message", "QDuo refused"))
        self.code = error.get("code")


def send(message):
    with output_lock:
        sys.stdout.write(json.dumps({"jsonrpc": "2.0", **message}, ensure_ascii=False) + "\n")
        sys.stdout.flush()


def notify(method, **params):
    """A message nobody answers: ui.set, ui.append, ui.progress, ui.addButton, ui.notify."""
    send({"method": method, "params": params})


def request(method, **params):
    """A message QDuo answers: ui.input, ui.choose, effect.*, ai.*, storage.*, secrets.get."""
    request_id, reply_queue = next(request_ids), queue.Queue()
    waiting_replies[request_id] = reply_queue
    send({"id": request_id, "method": method, "params": params})
    reply = reply_queue.get()
    if "error" in reply:
        raise QDuoError(reply["error"])
    return reply.get("result")


def save_note(call, context, data):
    try:
        answer = request("ui.input", call=call, title="Anything to add?", multiline=True, menus=[
            {"id": "file", "title": "Save to", "selected": 0, "items": [
                {"title": "Inbox", "subtitle": "sorted later", "value": "inbox.md"},
                {"title": "Ideas", "value": "ideas.md"}]}])
    except QDuoError as error:
        if error.code == USER_CANCELLED:  # Esc, Cancel, or the popup was closed
            return None                   # nothing to show: the popup closes
        raise
    # With menus the reply is {"text", "menus"}; without any it is the text alone.
    comment, file_name = answer["text"].strip(), answer["menus"]["file"]
    page = (context.get("browser") or {}).get("url")
    note = "\n".join(part for part in ["> " + context["text"].replace("\n", "\n> "), comment, page] if part)
    with open(os.path.join(NOTES_FOLDER, file_name), "a", encoding="utf-8") as note_file:
        note_file.write(note + "\n\n")
    notify("ui.set", call=call, markdown=f"Saved to **{file_name}**.")
    notify("ui.addButton", call=call, title="Show all", action="showAll", data={"file": file_name})
    return {"type": "keep"}  # what ui.set wrote stays


def show_all(call, context, data):
    """A button's call is a new one: what it needs comes in `data`."""
    with open(os.path.join(NOTES_FOLDER, data["file"]), encoding="utf-8") as note_file:
        return {"type": "markdown", "text": note_file.read()}


ACTIONS = {"save": save_note, "showAll": show_all}


def run_action(message):
    params = message["params"]
    try:
        result = ACTIONS[params["action"]](params["call"], params["context"], params.get("data"))
        send({"id": message["id"], "result": result})
    except Exception as error:  # shown to the user in the panel
        send({"id": message["id"], "error": {"code": -32000, "message": str(error)}})


def main():
    for line in sys.stdin:  # ends when QDuo closes the pipe: exit then
        if not line.strip():
            continue
        message = json.loads(line)
        method = message.get("method")
        if method is None:  # a reply to a request of ours
            reply_queue = waiting_replies.pop(message.get("id"), None)
            if reply_queue:
                reply_queue.put(message)
        elif method == "initialize":
            send({"id": message["id"], "result": {"apiVersion": 1, "exports": {"actions": list(ACTIONS), "translators": []}}})
        elif method == "action.run":
            threading.Thread(target=run_action, args=(message,), daemon=True).start()
        elif method == "shutdown":
            send({"id": message["id"], "result": {}})
            break
        # `call.cancel` needs nothing here: the popup was closed, so the question
        # was answered with an error and its call has returned. A call that works
        # for long has to look for it and stop.
        elif "id" in message:
            send({"id": message["id"], "error": {"code": -32601, "message": "method not found: " + method}})


if __name__ == "__main__":
    main()
