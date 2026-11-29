import Cocoa

// `<executable> cli …` is the command line for AI agents and scripts
// (`AgentCLI`). It must branch off before NSApplication exists: no menu bar
// icon, no window, no input monitors — it does its job and exits.
if AgentCLI.shouldHandle(CommandLine.arguments) {
    exit(AgentCLI.run(CommandLine.arguments, env: .live))
}

// `<executable> --ocr-warm-helper` is the child process that repairs Vision's compile
// cache for the running app (see `OCRWarmHelper`). Also no UI: recognize once, exit.
if OCRWarmHelper.shouldRun(CommandLine.arguments) {
    exit(OCRWarmHelper.run())
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
