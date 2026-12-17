import AppKit
import ApplicationServices
import UniformTypeIdentifiers

/// ⌃⌥I: look at the accessibility element under the pointer and report whether
/// it is (or contains) an image, where it is on screen, and what URL it
/// exposes; then try to download that URL to see whether the original image is
/// reachable without the browser's cookies.
///
/// Every accessibility call is a round trip to the target app and can hang, so
/// all of it runs on a background queue.
enum PointProbe {
    private static let queue = DispatchQueue(label: "probe.point")
    private static var serial = 0

    /// Main thread: sample the pointer and screen geometry, then hand off.
    static func trigger() {
        let p = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? 0
        let scale = NSScreen.screens.first(where: { $0.frame.contains(p) })?.backingScaleFactor ?? 0
        queue.async { run(cocoaPoint: p, primaryHeight: primaryHeight, scale: scale) }
    }

    private static func run(cocoaPoint p: CGPoint, primaryHeight: CGFloat, scale: CGFloat) {
        serial += 1
        let n = serial
        let started = Date()
        let axPoint = CGPoint(x: p.x, y: primaryHeight - p.y)
        log("point", "════ POINT PROBE #\(n) (⌃⌥I) pointer Cocoa (\(Int(p.x)),\(Int(p.y))) = AX (\(Int(axPoint.x)),\(Int(axPoint.y))), screen scale \(scale)x")
        log("point", "  frontmost: \(Shared.shared.front); window under pointer: \(windowOwner(at: p, primaryHeight: primaryHeight))")

        var found = probe(axPoint, round: "first try")
        if found == nil, let pid = hitPID(axPoint) {
            // Chrome and Electron build their web accessibility tree only when
            // asked; QDuo's AccessibilityStrategy sets these same two flags.
            let app = AXUIElementCreateApplication(pid)
            let r1 = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            let r2 = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            log("point", "  no image found — set AXManualAccessibility (\(r1.rawValue)) and AXEnhancedUserInterface (\(r2.rawValue)) on pid \(pid), waiting 400ms and trying again")
            Thread.sleep(forTimeInterval: 0.4)
            found = probe(axPoint, round: "after enabling accessibility")
        }

        guard let image = found else {
            log("point", "  RESULT #\(n): no image element under the pointer (\(ms(since: started)))")
            return
        }
        let frame = AX.frame(image)
        log("point", "  RESULT #\(n): image element found in \(ms(since: started)); frame \(frame.map(AX.fmt) ?? "?") → a screen capture would be about \(frame.map { "\(Int($0.width * scale))x\(Int($0.height * scale))px" } ?? "?")")
        if let url = AX.url(image) {
            download(url, probe: n)
        } else {
            log("point", "  no AXURL on the image element — the only way to get its pixels would be a screen capture of the frame")
        }
    }

    /// Hit-tests the point, logs the element, its ancestors and the image
    /// elements under it, and returns the best image element.
    private static func probe(_ axPoint: CGPoint, round: String) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 2.0)
        var hit: AXUIElement?
        let t = Date()
        let err = AXUIElementCopyElementAtPosition(system, Float(axPoint.x), Float(axPoint.y), &hit)
        log("point", "  [\(round)] hit-test returned \(err.rawValue) in \(ms(since: t))")
        guard err == .success, let hit else { return nil }

        log("point", "  [\(round)] element under pointer: \(AX.describe(hit))")
        log("point", "  [\(round)]   its attributes: \(AX.attributeNames(hit).joined(separator: ","))")
        log("point", "  [\(round)]   its parameterized attributes: \(AX.parameterizedNames(hit).joined(separator: ","))")

        var candidate: AXUIElement? = AX.isImage(hit) ? hit : nil
        var node: AXUIElement? = AX.parent(hit)
        var depth = 1
        while let e = node, depth <= 20 {
            log("point", "  [\(round)]   ancestor \(depth): \(AX.describe(e))")
            if candidate == nil, AX.isImage(e) { candidate = e }
            if AX.role(e) == "AXApplication" { break }
            node = AX.parent(e)
            depth += 1
        }

        // The hit element can be a wrapper (a link or group around the <img>):
        // look a few levels down for image elements whose frame holds the point.
        var queue: [(AXUIElement, Int)] = [(hit, 0)]
        var visited = 0
        var images: [AXUIElement] = []
        while !queue.isEmpty, visited < 400 {
            let (e, d) = queue.removeFirst()
            visited += 1
            if d > 0, AX.isImage(e) { images.append(e) }
            if d < 4 { queue += AX.children(e).map { ($0, d + 1) } }
        }
        log("point", "  [\(round)]   looked at \(visited) descendants, \(images.count) image element(s) among them")
        for (i, img) in images.prefix(10).enumerated() {
            let contains = AX.frame(img)?.contains(axPoint) ?? false
            log("point", "  [\(round)]   descendant image \(i)\(contains ? " ★ contains pointer" : ""): \(AX.describe(img))")
            if candidate == nil, contains { candidate = img }
        }
        if let candidate {
            log("point", "  [\(round)]   chosen image element: \(AX.describe(candidate))")
            log("point", "  [\(round)]   its attributes: \(AX.attributeNames(candidate).joined(separator: ","))")
        }
        return candidate
    }

    private static func hitPID(_ axPoint: CGPoint) -> pid_t? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(axPoint.x), Float(axPoint.y), &hit) == .success,
              let hit else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(hit, &pid) == .success ? pid : nil
    }

    // MARK: - Download

    private static func download(_ raw: String, probe n: Int) {
        log("point", "  image URL: \(Redact.url(raw))")
        if raw.lowercased().hasPrefix("data:") {
            guard let comma = raw.firstIndex(of: ","), raw[..<comma].contains(";base64"),
                  let data = Data(base64Encoded: String(raw[raw.index(after: comma)...])) else {
                log("point", "  data: URL that is not base64 — not decoded")
                return
            }
            log("point", "  decoded data: URL, \(data.count) bytes — \(Dumper.imageInfo(data: data) ?? "ImageIO cannot decode it")")
            return
        }
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            log("point", "  scheme is not http/https/data — cannot fetch it outside the browser")
            return
        }
        // No cookies: this is exactly what QDuo could do, and shows whether an
        // image behind a login or hotlink protection still downloads.
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        req.httpShouldHandleCookies = false
        let started = Date()
        log("point", "  downloading (no cookies, 8s timeout)…")
        URLSession.shared.dataTask(with: req) { data, response, error in
            if let error {
                log("point", "  download #\(n) FAILED after \(ms(since: started)): \(error.localizedDescription)")
                return
            }
            let http = response as? HTTPURLResponse
            let mime = http?.mimeType ?? "?"
            let bytes = data?.count ?? 0
            let info = data.flatMap(Dumper.imageInfo(data:)) ?? "ImageIO cannot decode it"
            log("point", "  download #\(n) done in \(ms(since: started)): HTTP \(http?.statusCode ?? -1), \(mime), \(bytes) bytes — \(info)")
            if let data, http?.statusCode == 200, info.hasPrefix("image") {
                let ext = UTType(mimeType: mime)?.preferredFilenameExtension ?? "bin"
                if let saved = Dumper.save(data, name: "point\(n)-download.\(ext)") { log("point", "  saved as files/\(saved)") }
            }
        }.resume()
    }
}

/// Small accessibility helpers. Text attributes are reported only as lengths.
enum AX {
    static func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    static func role(_ e: AXUIElement) -> String { attr(e, "AXRole") as? String ?? "?" }
    static func parent(_ e: AXUIElement) -> AXUIElement? {
        guard let v = attr(e, "AXParent"), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    static func children(_ e: AXUIElement) -> [AXUIElement] { attr(e, "AXChildren") as? [AXUIElement] ?? [] }
    static func isImage(_ e: AXUIElement) -> Bool { role(e) == "AXImage" }

    static func url(_ e: AXUIElement) -> String? {
        guard let v = attr(e, "AXURL") else { return nil }
        if let u = v as? URL { return u.absoluteString }
        return v as? String
    }

    static func frame(_ e: AXUIElement) -> CGRect? {
        if let v = attr(e, "AXFrame"), CFGetTypeID(v) == AXValueGetTypeID() {
            var r = CGRect.zero
            if AXValueGetValue(v as! AXValue, .cgRect, &r) { return r }
        }
        var origin = CGPoint.zero, size = CGSize.zero
        guard let p = attr(e, "AXPosition"), let s = attr(e, "AXSize"),
              AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func fmt(_ r: CGRect) -> String { "(\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height)))" }

    static func attributeNames(_ e: AXUIElement) -> [String] {
        var names: CFArray?
        AXUIElementCopyAttributeNames(e, &names)
        return (names as? [String]) ?? []
    }

    static func parameterizedNames(_ e: AXUIElement) -> [String] {
        var names: CFArray?
        AXUIElementCopyParameterizedAttributeNames(e, &names)
        return (names as? [String]) ?? []
    }

    /// role/subrole/role description, text lengths, URL (redacted), frame, pid.
    static func describe(_ e: AXUIElement) -> String {
        func len(_ name: String) -> String {
            guard let v = attr(e, name) else { return "-" }
            if let s = v as? String { return "<\(s.count)>" }
            return "<\(CFCopyTypeIDDescription(CFGetTypeID(v)) as String? ?? "?")>"
        }
        var pid: pid_t = 0
        AXUIElementGetPid(e, &pid)
        let app = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "?"
        return "role=\(role(e)) subrole=\(attr(e, "AXSubrole") as? String ?? "-") "
            + "roleDesc='\(attr(e, "AXRoleDescription") as? String ?? "-")' "
            + "title=\(len("AXTitle")) desc=\(len("AXDescription")) value=\(len("AXValue")) help=\(len("AXHelp")) "
            + "url=\(url(e).map(Redact.url) ?? "-") frame=\(frame(e).map(fmt) ?? "-") app=\(app)(\(pid))"
    }
}
