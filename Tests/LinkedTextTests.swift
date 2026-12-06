import XCTest

/// The selection's links, read from the HTML a browser copies, sent to the
/// model as numbered Markdown links and turned back into addresses for showing.
final class LinkedTextTests: XCTestCase {

    /// What Chrome put on the clipboard for two paragraphs of a news page (the
    /// inline styles shortened): a link with a screen-reader-only span inside.
    private let chromeHTML = """
        <meta charset='utf-8'><p style="color: rgb(0, 0, 0); font-size: medium;">We promptly reported \
        these weaknesses. The government referred to these discoveries in <a href="https://example.com/announcement" \
        target="_blank">its December 2 announcement<span class="sr-only" style="position: absolute; width: 1px; \
        height: 1px; padding: 0px; margin: -1px; overflow: hidden; clip: rect(0px, 0px, 0px, 0px); white-space: nowrap; \
        border: 0px;">(opens in a new window)</span></a>.</p><p style="color: rgb(0, 0, 0);">We strongly support the \
        <a href="https://example.com/call">government’s call</a> to speed up the move. These are <b>also unrelated</b> \
        to <a href="https://example.com/papers?a=1&amp;b=(2)">Anthropic’s recent papers</a>.</p>
        """
    private let chromePlain = """
        We promptly reported these weaknesses. The government referred to these discoveries in its December 2 \
        announcement(opens in a new window).

        We strongly support the government’s call to speed up the move. These are also unrelated to Anthropic’s recent papers.
        """

    func testChromeCopyBecomesNumberedLinksWithoutHiddenText() throws {
        let linked = try XCTUnwrap(LinkedText.fromHTML(chromeHTML, plain: chromePlain))
        XCTAssertEqual(linked.markdown, """
            We promptly reported these weaknesses. The government referred to these discoveries in \
            [its December 2 announcement](1).

            We strongly support the [government’s call](2) to speed up the move. These are also unrelated to \
            [Anthropic’s recent papers](3).
            """)
        XCTAssertEqual(linked.urls.map(\.absoluteString),
                       ["https://example.com/announcement", "https://example.com/call",
                        "https://example.com/papers?a=1&b=(2)"])
    }

    func testSafariConvertedSpaces() throws {
        let html = """
            <head><meta charset="UTF-8"></head><p style="font-size: medium;">Referred to in<span \
            class="Apple-converted-space">&nbsp;</span><a href="https://example.com/x">the announcement</a>.</p>
            """
        let linked = try XCTUnwrap(LinkedText.fromHTML(html, plain: "Referred to in the announcement."))
        XCTAssertEqual(linked.markdown, "Referred to in [the announcement](1).", "a no-break space becomes a plain one")
    }

    func testFallsBackWhenTheHTMLSaysSomethingElse() {
        XCTAssertNil(LinkedText.fromHTML(chromeHTML, plain: "Some other text entirely."))
    }

    func testNothingToKeepMeansPlainText() {
        XCTAssertNil(LinkedText.fromHTML("<p>Just words.</p>", plain: "Just words."),
                     "no link and nothing hidden: the plain text is enough")
    }

    func testHiddenTextAloneIsStillDropped() throws {
        let html = #"<p>Read more<span style="display: none">secret</span> here.</p>"#
        let linked = try XCTUnwrap(LinkedText.fromHTML(html, plain: "Read moresecret here."))
        XCTAssertEqual(linked.markdown, "Read more here.")
        XCTAssertTrue(linked.urls.isEmpty)
    }

    func testOnlyWebLinksAreKeptAndRepeatsShareANumber() throws {
        let html = """
            <p><a href="javascript:alert(1)">bad</a> <a href="https://a.example/">one</a> and \
            <a href="https://a.example/">again</a> <a href="mailto:x">mail</a></p>
            """
        let linked = try XCTUnwrap(LinkedText.fromHTML(html, plain: "bad one and again mail"))
        XCTAssertEqual(linked.markdown, "bad [one](1) and [again](1) mail")
        XCTAssertEqual(linked.urls.count, 1)
    }

    func testBracketsInLinkWordsAreEscapedAndBreaksAndListsKept() throws {
        let html = """
            <div>Line one<br>Line two</div><ul><li><a href="https://e.example/">see [1]</a></li><li>two</li></ul>\
            <script>var x = "<p>no</p>";</script>
            """
        let linked = try XCTUnwrap(LinkedText.fromHTML(html, plain: "Line one\nLine two\nsee [1]\ntwo"))
        XCTAssertEqual(linked.markdown, "Line one\nLine two\n\n[see \\[1\\]](1)\n\ntwo")
    }

    func testResolveTurnsNumbersIntoAddresses() {
        let linked = LinkedText(markdown: "", urls: [URL(string: "https://e.example/a")!,
                                                     URL(string: "https://e.example/b(c)")!])
        XCTAssertEqual(linked.resolve("政府在[12 月 2 日的公告](1)中提到，见[论文]（2）。[多余](3)"),
                       "政府在[12 月 2 日的公告](<https://e.example/a>)中提到，见[论文](<https://e.example/b(c)>)。[多余](3)")
        XCTAssertEqual(linked.resolve("还没写完 [公告](1"), "还没写完 [公告](1", "a half-written link waits")
    }
}
