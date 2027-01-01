import Foundation
import PluginModel

/// The text of the files `plugin new` writes.
enum TemplateText {
    static func pretty(_ value: JSONValue) -> String {
        let object = try! JSONSerialization.jsonObject(with: value.serialized(), options: [])
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    static let javascript = """
    // A QDuo plugin: one CommonJS file, no build step. Types: ./qduo.d.ts
    // Try it:  <QDuo> cli plugin run . run --text "hello"

    /** @type {import("./qduo").Plugin} */
    module.exports = {
      actions: {
        /** @type {import("./qduo").ActionFunction} */
        run: async (input, qduo) => {
          // input.text is the selection. Return a string to show it, or write to
          // the panel as you go with qduo.ui.append / qduo.ui.set.
          return input.text.toUpperCase()
        }
      }
    }

    """

    static let typescript = """
    // Build:  npm install && npm run build   (writes main.js next to qduo-plugin.json)
    import type { Plugin } from "../qduo"

    const plugin: Plugin = {
      actions: {
        run: async (input, qduo) => {
          return input.text.toUpperCase()
        }
      }
    }

    module.exports = plugin

    """

    static func packageJSON(name: String) -> String {
        """
        {
          "name": "\(name)",
          "private": true,
          "scripts": {
            "build": "esbuild src/main.ts --bundle --format=cjs --platform=neutral --target=es2020 --outfile=main.js"
          },
          "devDependencies": {
            "esbuild": "^0.24.0",
            "typescript": "^5.0.0"
          }
        }

        """
    }

    static let tsconfig = """
    {
      "compilerOptions": {
        "target": "ES2020",
        "module": "CommonJS",
        "strict": true,
        "noEmit": true,
        "lib": ["ES2020"]
      },
      "include": ["src", "qduo.d.ts"]
    }

    """

    /// A process plugin: JSON-RPC 2.0, one message per line, exits at end of input.
    static let python = """
    #!/usr/bin/env python3
    # A QDuo process plugin. QDuo talks JSON-RPC 2.0 over standard input and
    # output, one message per line. It runs with your full permissions, so it
    # can do anything a script can. Print logs to standard error, never stdout.
    # To ask the user something first (a text box, menus: `ui.input`), start from
    # references/examples/save-note-python in QDuo's skill instead: waiting for
    # an answer takes a thread per call.
    import json
    import sys


    def send(message):
        message["jsonrpc"] = "2.0"
        sys.stdout.write(json.dumps(message, ensure_ascii=False) + "\\n")
        sys.stdout.flush()


    def run_action(action, context, data):
        # context["text"] is the selection. Return a string to show it.
        if action == "run":
            return {"type": "text", "text": context["text"].upper()}
        raise ValueError("unknown action " + action)


    def handle(request):
        method, params = request.get("method"), request.get("params") or {}
        if method == "initialize":
            return {"apiVersion": 1, "exports": {"actions": ["run"], "translators": []}}
        if method == "action.run":
            return run_action(params["action"], params["context"], params.get("data"))
        if method == "shutdown":
            return {}
        raise LookupError(method)


    def main():
        for line in sys.stdin:  # ends when QDuo closes the pipe: exit then
            if not line.strip():
                continue
            request = json.loads(line)
            if "id" not in request or "method" not in request:
                continue  # notifications (call.cancel…) and replies
            try:
                send({"id": request["id"], "result": handle(request)})
            except LookupError as e:
                send({"id": request["id"], "error": {"code": -32601, "message": "method not found: " + str(e)}})
            except Exception as e:  # the plugin's own failure
                send({"id": request["id"], "error": {"code": -32000, "message": str(e)}})
            if request.get("method") == "shutdown":
                break


    if __name__ == "__main__":
        main()

    """

    static func readme(id: PluginID, runtime: PluginCommand.NewRuntime) -> String {
        """
        # \(id.rawValue)

        A QDuo \(runtime == .js ? "JS" : "process") plugin.

        - Check it: `<QDuo> cli plugin validate .`
        - Try it: `<QDuo> cli plugin run . run --text "hello"`
        - Use it in QDuo while you work on it: `<QDuo> cli plugin dev .`

        """
    }
}
