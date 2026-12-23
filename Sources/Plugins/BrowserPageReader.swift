import ApplicationServices
import Foundation

/// Reads the address of the web page around a selection through
/// accessibility (`PluginContextFacts.browserPage`). Blocking calls into
/// another app: never on the main thread; each call gives up after 0.25 s.
enum BrowserPageReader {
    static func page(around element: AXUIElement) -> (url: String, title: String?)? {
        func attribute(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
            AXUIElementSetMessagingTimeout(node, 0.25)
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(node, name as CFString, &value) == .success ? value : nil
        }
        return PluginContextFacts.browserPage(
            from: element,
            parent: { node in attribute(node, kAXParentAttribute).map { $0 as! AXUIElement } },
            role: { attribute($0, kAXRoleAttribute) as? String },
            url: { node in
                let value = attribute(node, kAXURLAttribute)
                if let url = value as? URL { return url }
                return (value as? String).flatMap(URL.init(string:))
            },
            title: { attribute($0, kAXTitleAttribute) as? String })
    }
}
