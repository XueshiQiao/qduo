import Foundation

/// The hidden switch for the clipboard-input experiment: pressing the popup
/// hotkey with nothing selected opens the ring on what was copied last, with a
/// card above the ring showing it (`docs/clipboard-input-options.html`, option B).
///
/// Off by default, on by default in Debug builds, and not in the settings UI of a
/// release build: the design is not settled. On a release build:
/// `defaults write <bundle id> experimental.clipboardInput -bool true`.
enum ClipboardInputSetting {
    static let key = "experimental.clipboardInput"
    #if DEBUG
    static let defaultValue = true
    #else
    static let defaultValue = false
    #endif
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? defaultValue }
}
