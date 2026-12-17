import XCTest
@testable import PluginModel

final class NetworkAllowlistTests: XCTestCase {

    private func list(_ entries: [String]) -> NetworkAllowlist {
        let (l, issues) = NetworkAllowlist.parse(entries, path: "permissions.network")
        XCTAssertEqual(issues, [], "unexpected issues for \(entries)")
        return l
    }

    private func decide(_ entries: [String], _ url: String) -> NetworkDecision {
        list(entries).decision(for: URL(string: url)!)
    }

    // MARK: Parsing

    func testParsesEachForm() {
        let l = list(["api.deepl.com", "*.googleapis.com", "localhost:11434", "*", "203.0.113.7", "[2001:db8::1]:8443"])
        XCTAssertEqual(l.patterns, [
            .exact(host: "api.deepl.com", port: nil),
            .subdomains(of: "googleapis.com", port: nil),
            .exact(host: "localhost", port: 11434),
            .anyPublicHost,
            .ip(NormalizedIP(host: "203.0.113.7")!, port: nil),
            .ip(NormalizedIP(host: "[2001:db8::1]")!, port: 8443),
        ])
        XCTAssertTrue(l.allowsAnyPublicHost)
        XCTAssertFalse(list(["a.com"]).allowsAnyPublicHost)
    }

    func testHostsAreLowercasedAndTrailingDotRemoved() {
        XCTAssertEqual(list(["API.DeepL.com."]).patterns, [.exact(host: "api.deepl.com", port: nil)])
    }

    func testBadEntriesAreReportedWithSuggestion() {
        let cases: [(String, String)] = [
            ("https://api.x.com/v2", "api.x.com"),
            ("api.x.com/v2", "api.x.com"),
            ("http://localhost:11434", "localhost:11434"),
        ]
        for (bad, suggestion) in cases {
            let (_, issues) = NetworkAllowlist.parse([bad], path: "permissions.network")
            XCTAssertEqual(issues, [ValidationIssue(.error, "permissions.network[0]", .invalidHostPattern, [bad, suggestion])], bad)
        }
    }

    func testBadEntriesWithoutSuggestion() {
        for bad in ["", "*.", "*.com", "*.co", "**.x.com", "a.*.com", "x.com:0", "x.com:70000", "x.com:abc",
                    "user@x.com", "x .com", "*:443"] {
            let (_, issues) = NetworkAllowlist.parse([bad], path: "p")
            XCTAssertEqual(issues.count, 1, bad)
            XCTAssertEqual(issues.first?.code, .invalidHostPattern, bad)
            XCTAssertEqual(issues.first?.path, "p[0]", bad)
        }
    }

    func testGoodEntriesSurviveNextToBadOnes() {
        let (l, issues) = NetworkAllowlist.parse(["a.com", "https://b.com", "c.com"], path: "p")
        XCTAssertEqual(l.patterns, [.exact(host: "a.com", port: nil), .exact(host: "c.com", port: nil)])
        XCTAssertEqual(issues.map(\.path), ["p[1]"])
    }

    // MARK: Matching hosts

    func testExactHost() {
        XCTAssertEqual(decide(["api.deepl.com"], "https://api.deepl.com/v2/translate"), .allowed)
        XCTAssertEqual(decide(["api.deepl.com"], "https://API.DEEPL.COM./x"), .allowed)
        XCTAssertEqual(decide(["api.deepl.com"], "https://evil.api.deepl.com/"), .denied(.notInAllowlist))
        XCTAssertEqual(decide(["api.deepl.com"], "https://deepl.com/"), .denied(.notInAllowlist))
        XCTAssertEqual(decide(["api.deepl.com"], "https://api.deepl.com.evil.com/"), .denied(.notInAllowlist))
    }

    func testSubdomainWildcardDoesNotMatchBareDomain() {
        XCTAssertEqual(decide(["*.googleapis.com"], "https://translate.googleapis.com/"), .allowed)
        XCTAssertEqual(decide(["*.googleapis.com"], "https://a.b.googleapis.com/"), .allowed)
        XCTAssertEqual(decide(["*.googleapis.com"], "https://googleapis.com/"), .denied(.notInAllowlist))
        XCTAssertEqual(decide(["*.googleapis.com"], "https://evilgoogleapis.com/"), .denied(.notInAllowlist))
    }

    func testPorts() {
        XCTAssertEqual(decide(["api.x.com"], "https://api.x.com:443/"), .allowed)
        XCTAssertEqual(decide(["api.x.com"], "https://api.x.com:8443/"), .denied(.notInAllowlist))
        XCTAssertEqual(decide(["api.x.com:8443"], "https://api.x.com:8443/"), .allowed)
        XCTAssertEqual(decide(["api.x.com:8443"], "https://api.x.com/"), .denied(.notInAllowlist))
    }

    func testAnyPublicHost() {
        XCTAssertEqual(decide(["*"], "https://anything.example/"), .allowed)
        XCTAssertEqual(decide(["*"], "https://localhost/"), .denied(.notInAllowlist))
        XCTAssertEqual(decide(["*"], "https://printer.local/"), .denied(.notInAllowlist))
        XCTAssertEqual(decide(["*"], "https://app.localhost/"), .denied(.notInAllowlist))
        XCTAssertEqual(decide(["*"], "https://intranet/"), .denied(.notInAllowlist))     // single label = local name
        XCTAssertEqual(decide(["printer.local"], "https://printer.local/"), .allowed)   // listed explicitly
        XCTAssertEqual(decide(["*"], "https://198.51.100.4/"), .denied(.ipNotListed))
    }

    // MARK: Schemes

    func testOnlyHTTPS() {
        XCTAssertEqual(decide(["api.x.com"], "http://api.x.com/"), .denied(.insecureScheme))
        XCTAssertEqual(decide(["api.x.com"], "ftp://api.x.com/"), .denied(.unsupportedScheme))
        XCTAssertEqual(decide(["api.x.com"], "wss://api.x.com/"), .denied(.unsupportedScheme))
        XCTAssertEqual(decide(["api.x.com"], "file:///etc/passwd"), .denied(.unsupportedScheme))
    }

    func testHTTPOnlyToListedLoopback() {
        XCTAssertEqual(decide(["localhost:11434"], "http://localhost:11434/api"), .allowed)
        XCTAssertEqual(decide(["127.0.0.1:8080"], "http://127.0.0.1:8080/"), .allowed)
        XCTAssertEqual(decide(["[::1]:8080"], "http://[::1]:8080/"), .allowed)
        XCTAssertEqual(decide(["localhost:11434"], "http://localhost:9999/"), .denied(.notInAllowlist))
        XCTAssertEqual(decide(["*"], "http://localhost:11434/"), .denied(.insecureScheme))
    }

    // MARK: Things that must never slip through

    func testCredentialsInURLAreRefused() {
        XCTAssertEqual(decide(["api.x.com"], "https://user:pw@api.x.com/"), .denied(.credentialsInURL))
        XCTAssertEqual(decide(["api.x.com"], "https://api.x.com@evil.com/"), .denied(.credentialsInURL))
    }

    func testIPLiteralsNeedTheirOwnEntry() {
        XCTAssertEqual(decide(["api.x.com"], "https://203.0.113.7/"), .denied(.ipNotListed))
        XCTAssertEqual(decide(["203.0.113.7"], "https://203.0.113.7/"), .allowed)
    }

    func testIPSpellingsAreNormalized() {
        // All of these are 127.0.0.1.
        for spelling in ["127.0.0.1", "2130706433", "0x7f000001", "0x7f.0.0.1", "127.1", "0177.0.0.1", "[::ffff:127.0.0.1]"] {
            XCTAssertEqual(decide(["127.0.0.1:8080"], "http://\(spelling):8080/"), .allowed, spelling)
            XCTAssertEqual(decide(["*"], "https://\(spelling)/"), .denied(.ipNotListed), spelling)
        }
    }

    /// Spellings URL parsers accept for hosts (Fable 2026-12-17, measured on
    /// macOS 27; macOS 13's parser may differ, so each is pinned here).
    func testMoreHostSpellings() {
        XCTAssertEqual(decide(["*"], "https://127.0.0.1./"), .denied(.ipNotListed))          // IP with a trailing dot
        XCTAssertEqual(decide(["*"], "https://127%2E0%2E0%2E1/"), .denied(.ipNotListed))     // percent-encoded dots
        XCTAssertEqual(decide(["*"], "https://127\u{3002}0\u{3002}0\u{3002}1/"), .denied(.ipNotListed))   // ideographic full stops
        XCTAssertEqual(decide(["*"], "https://[::1]/"), .denied(.ipNotListed))
        XCTAssertEqual(decide(["*"], "https://@api.x.com/"), .denied(.credentialsInURL))       // empty user name
        XCTAssertEqual(decide(["api.x.com"], "https://API%2Ex%2Ecom/"), .allowed)            // decoded the same way URLSession will
    }

    /// A name whose last label is all digits but is not a valid IP (e.g. 1.2.3.999)
    /// must not pass as a public host name.
    func testNumericLastLabelIsNotAName() {
        XCTAssertEqual(decide(["*"], "https://1.2.3.999/"), .denied(.malformedURL))
        XCTAssertEqual(decide(["*"], "https://example.123/"), .denied(.malformedURL))
    }

    func testUnbracketedIPv6FromURLHost() {
        // URL.host returns IPv6 without brackets; NormalizedIP must accept both.
        XCTAssertEqual(NormalizedIP(host: "::1"), NormalizedIP(host: "[::1]"))
        XCTAssertEqual(NormalizedIP(host: "2001:db8::1"), NormalizedIP(host: "[2001:db8::1]"))
    }

    func testMalformed() {
        XCTAssertEqual(list(["a.com"]).decision(for: URL(string: "https:///nohost")!), .denied(.malformedURL))
        XCTAssertEqual(list(["a.com"]).decision(for: URL(string: "relative/path")!), .denied(.malformedURL))
    }

    func testEmptyListAllowsNothing() {
        XCTAssertEqual(NetworkAllowlist.none.decision(for: URL(string: "https://a.com/")!), .denied(.notInAllowlist))
    }

    func testDescriptions() {
        XCTAssertEqual(HostPattern.exact(host: "a.com", port: nil).description, "a.com")
        XCTAssertEqual(HostPattern.exact(host: "a.com", port: 8080).description, "a.com:8080")
        XCTAssertEqual(HostPattern.subdomains(of: "a.com", port: nil).description, "*.a.com")
        XCTAssertEqual(HostPattern.subdomains(of: "a.com", port: 1).description, "*.a.com:1")
        XCTAssertEqual(HostPattern.anyPublicHost.description, "*")
        XCTAssertEqual(HostPattern.ip(NormalizedIP(host: "10.0.0.1")!, port: nil).description, "10.0.0.1")
        XCTAssertEqual(HostPattern.ip(NormalizedIP(host: "[::1]")!, port: 80).description, "[::1]:80")
    }
}

final class NormalizedIPTests: XCTestCase {

    func testNamesAreNotIPs() {
        for name in ["localhost", "a.com", "1.2.3.com", "0x", "1.2.3.4.5", "256.1.1.1", "[zz::1]", ""] {
            XCTAssertNil(NormalizedIP(host: name), name)
        }
    }

    func testIPv4MappedIsStoredAsV4() {
        let ip = NormalizedIP(host: "[::ffff:10.1.2.3]")
        XCTAssertEqual(ip?.family, .v4)
        XCTAssertEqual(ip, NormalizedIP(host: "10.1.2.3"))
    }

    func testDescriptions() {
        XCTAssertEqual(NormalizedIP(host: "0x0a000001")?.description, "10.0.0.1")
        XCTAssertEqual(NormalizedIP(host: "[2001:DB8:0:0::1]")?.description, "2001:db8::1")
    }

    func testClassification() {
        XCTAssertTrue(NormalizedIP(host: "127.0.0.1")!.isLoopback)
        XCTAssertTrue(NormalizedIP(host: "127.9.9.9")!.isLoopback)
        XCTAssertTrue(NormalizedIP(host: "[::1]")!.isLoopback)
        XCTAssertFalse(NormalizedIP(host: "8.8.8.8")!.isLoopback)
        for local in ["10.0.0.1", "172.16.0.1", "172.31.255.255", "192.168.1.1", "169.254.1.1",
                      "100.64.0.1", "0.0.0.0", "[fc00::1]", "[fd12::1]", "[fe80::1]", "[::]"] {
            XCTAssertTrue(NormalizedIP(host: local)!.isPrivateOrLocal, local)
        }
        for global in ["8.8.8.8", "172.32.0.1", "100.128.0.1", "[2001:db8::1]"] {
            XCTAssertFalse(NormalizedIP(host: global)!.isPrivateOrLocal, global)
        }
    }
}

final class URLOpenPolicyTests: XCTestCase {

    let policy = URLOpenPolicy(grantedSchemes: ["https", "obsidian"], ownSchemes: ["qduo", "qduo-debug"])

    private func decide(_ s: String) -> URLOpenPolicy.Decision { policy.decision(for: URL(string: s)!) }

    func testGrantedSchemes() {
        XCTAssertEqual(decide("https://example.com/a?b=c"), .allowed)
        XCTAssertEqual(decide("HTTPS://example.com/"), .allowed)
        XCTAssertEqual(decide("obsidian://open?vault=x"), .allowed)
    }

    func testNotGranted() {
        XCTAssertEqual(decide("http://example.com/"), .denied(.schemeNotGranted))
        XCTAssertEqual(decide("shortcuts://run-shortcut?name=x"), .denied(.schemeNotGranted))
    }

    func testOwnSchemesAlwaysRefused() {
        let greedy = URLOpenPolicy(grantedSchemes: ["qduo", "https"], ownSchemes: ["qduo", "qduo-debug"])
        XCTAssertEqual(greedy.decision(for: URL(string: "qduo://run/translate")!), .denied(.ownScheme))
        XCTAssertEqual(greedy.decision(for: URL(string: "QDUO-DEBUG://run/x")!), .denied(.ownScheme))
    }

    func testForbiddenSchemes() {
        let greedy = URLOpenPolicy(grantedSchemes: ["file", "javascript", "data"], ownSchemes: [])
        for s in ["file:///etc/hosts", "javascript:alert(1)", "data:text/html,hi"] {
            XCTAssertEqual(greedy.decision(for: URL(string: s)!), .denied(.forbiddenScheme), s)
        }
    }

    func testMalformed() {
        XCTAssertEqual(decide("no-scheme"), .denied(.malformed))
    }
}
