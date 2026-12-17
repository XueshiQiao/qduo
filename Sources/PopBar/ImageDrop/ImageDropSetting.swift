import Foundation

/// The switch for the image-drop experiment: start dragging an image anywhere
/// (a browser, a chat, a mail) and a small circle appears beside the pointer;
/// drop the image on it and QDuo receives that image.
///
/// Still in development — what QDuo then does with an image, and what its ring
/// looks like, is undecided — so users must not see it:
/// - kept in UserDefaults, not in `config.json`, so it is in no file, schema
///   or settings page a user looks at;
/// - Debug builds: on by default, with a switch under Settings → Advanced →
///   Diagnostics;
/// - Release builds: off, with no switch. To try it in a release build:
///   `defaults write <bundle id> experimental.imageDrop -bool true`
///   (it takes effect at once; `defaults delete` turns it back off).
///
/// Measurements and decisions behind the design: `docs/image-input.md`.
enum ImageDropSetting {
    static let key = "experimental.imageDrop"

    #if DEBUG
    static let defaultValue = true
    #else
    static let defaultValue = false
    #endif

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? defaultValue
    }
}
