import Foundation

/// What QDuo works out about a selection before handing it to a plugin, so a
/// plugin does not have to guess (docs/plugin-system.html, section 5).
enum PluginContextFacts {

    /// The web addresses for `links.inText`, complete (`example.com` becomes
    /// `https://example.com`: written without a scheme means https, since
    /// plugins may only fetch over https; `http://` stays only when the text
    /// says so), http and https only, no duplicates, at most 50:
    ///
    ///     the whole selection, if it is one address (URLTemplate.webAddress)
    ///     then every web address the system's link detector finds in the text
    ///     then the links the selection carried (rich text: a link's target)
    static func webAddresses(in text: String, linked: [URL]) -> [String] {
        var out: [String] = []
        func add(_ found: URL?, written: Substring? = nil) {
            guard var url = found, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  !(url.host ?? "").isEmpty, url.user == nil else { return }
            if scheme == "http", let written, !written.lowercased().hasPrefix("http://"),
               var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                parts.scheme = "https"
                url = parts.url ?? url
            }
            let address = url.absoluteString
            if !out.contains(address), out.count < 50 { out.append(address) }
        }
        add(URLTemplate.webAddress(in: text), written: Substring(URLTemplate.unwrapped(text)))
        if text.utf16.count <= 1_000_000,
           let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for match in detector.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text)) {
                add(match.url, written: Range(match.range, in: text).map { text[$0] })
            }
        }
        linked.forEach { add($0) }
        return out
    }

    /// The page a browser shows around the selection: from the selected
    /// element up through its parents to the web area (`AXWebArea`), whose URL
    /// is the page's. The lookups are closures so the tests can give a tree;
    /// the app gives accessibility calls. At most `maxDepth` steps up.
    static func browserPage<Element>(from element: Element, parent: (Element) -> Element?, role: (Element) -> String?,
                                     url: (Element) -> URL?, title: (Element) -> String?,
                                     maxDepth: Int = 40) -> (url: String, title: String?)? {
        var current: Element? = element
        var steps = 0
        while let node = current, steps <= maxDepth {
            if role(node) == "AXWebArea" {
                guard let page = url(node), let scheme = page.scheme?.lowercased(),
                      scheme == "http" || scheme == "https", !(page.host ?? "").isEmpty else { return nil }
                let name = title(node).flatMap { $0.isEmpty ? nil : $0 }
                return (page.absoluteString, name)
            }
            current = parent(node)
            steps += 1
        }
        return nil
    }
}
