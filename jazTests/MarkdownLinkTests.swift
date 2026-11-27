import SwiftUI
import XCTest
@testable import jaz

@MainActor
final class MarkdownLinkTests: XCTestCase {
    func testMixedFormattingKeepsOneLinkedLabelAndExactPunctuation() throws {
        let source = "Before[**Bold** and *italic*](https://jaz.chat/docs),after."
        let attributed = MarkdownInlineStyle.attributedString(source, fontSize: 16)
        let segments = MarkdownLinkSegment.parse(attributed)
        let links = segments.filter { $0.url != nil }

        XCTAssertEqual(segments.map { String($0.text.characters) }.joined(), "BeforeBold and italic,after.")
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.url?.absoluteString, "https://jaz.chat/docs")
        let label = try XCTUnwrap(links.first?.text)
        let bold = try XCTUnwrap(label.range(of: "Bold"))
        let italic = try XCTUnwrap(label.range(of: "italic"))
        XCTAssertEqual(label[bold].font, JazFont.ui(16, weight: .semibold))
        XCTAssertEqual(label[italic].font, JazFont.ui(16).italic())
        let underline = Text.LineStyle(pattern: .solid, color: JazTheme.ink3)
        XCTAssertTrue(label.runs.allSatisfy { $0.underlineStyle == underline })
        let plain = segments.filter { $0.url == nil }
        XCTAssertTrue(plain.allSatisfy { $0.text.runs.allSatisfy { $0.underlineStyle == nil } })
    }

    func testAdjacentLinksToSameURLKeepSeparateFavicons() throws {
        let source = "[**one**](https://jaz.chat)[*two*](https://jaz.chat)"
        let segments = MarkdownLinkSegment.parse(MarkdownInlineStyle.attributedString(source, fontSize: 16))
        let links = segments.filter { $0.url != nil }
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(links.map { String($0.text.characters) }, ["one", "two"])
        XCTAssertEqual(try XCTUnwrap(links.first).text.font, JazFont.ui(16, weight: .semibold))
        XCTAssertEqual(try XCTUnwrap(links.last).text.font, JazFont.ui(16).italic())
    }

    func testRichLinkLabelsPreserveCodeStrikeAndSurroundingEmphasis() throws {
        let source = "🙂 **[plain *italic* and `code` with ~~gone~~](https://jaz.chat/docs)**"
        let attributed = MarkdownInlineStyle.attributedString(source, fontSize: 16)
        let segment = try XCTUnwrap(MarkdownLinkSegment.parse(attributed).first { $0.url != nil })
        let label = segment.text
        XCTAssertEqual(String(label.characters), "plain italic and code with gone")
        XCTAssertEqual(label[try XCTUnwrap(label.range(of: "plain"))].font, JazFont.ui(16, weight: .semibold))
        XCTAssertEqual(label[try XCTUnwrap(label.range(of: "italic"))].font, JazFont.ui(16, weight: .semibold).italic())
        XCTAssertEqual(label[try XCTUnwrap(label.range(of: "code"))].font, JazFont.mono(15, weight: .semibold))
        XCTAssertEqual(label[try XCTUnwrap(label.range(of: "gone"))].strikethroughStyle, .single)
    }

    func testLinkedCodeSpansKeepTheirEdgeDelimiters() throws {
        let cases = [
            ("`code`", "code"),
            ("**Bold** and `*literal*`", "*literal*"),
            ("``foo ` bar``", "foo ` bar"),
            ("` code `", "code"),
            ("`code` after", "code"),
        ]
        for (source, code) in cases {
            let attributed = MarkdownInlineStyle.attributedString("🙂 [\(source)](https://jaz.chat)", fontSize: 16)
            let label = try XCTUnwrap(MarkdownLinkSegment.parse(attributed).first { $0.url != nil }).text
            let range = try XCTUnwrap(label.range(of: code))
            XCTAssertEqual(label[range].font, JazFont.mono(15, weight: .medium), source)
        }
    }

    func testWebAutolinksExcludeCodeEmailAndLocalReferences() throws {
        let source = "https://jaz.chat/docs `https://code.invalid` bare.example.com [mail](mailto:hello@example.com) [file](/tmp/app.swift:12)"
        let segments = MarkdownLinkSegment.parse(MarkdownInlineStyle.attributedString(source, fontSize: 16))
        let links = segments.compactMap(\.url)
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(links.first?.absoluteString, "https://jaz.chat/docs")
        XCTAssertEqual(FileReferenceParser.reference(from: try XCTUnwrap(links.last))?.line, 12)
        XCTAssertNil(FaviconSource.host(for: try XCTUnwrap(links.last)))
        XCTAssertTrue(segments.contains {
            $0.url == nil && $0.text.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true }
        })
    }

    func testFaviconUsesOnlyWebHostnameMatchingDesktop() throws {
        let url = try XCTUnwrap(URL(string: "https://user:password@JAZ.chat:8443/private?q=secret#fragment"))
        let host = try XCTUnwrap(FaviconSource.host(for: url))
        XCTAssertEqual(host, "jaz.chat")
        XCTAssertEqual(FaviconSource.imageURL(forHost: host)?.absoluteString, "https://www.google.com/s2/favicons?domain=jaz.chat&sz=64")
        for source in ["file:///tmp/app.swift", "mailto:user@example.com", "jaz://session/1", "/relative/path"] {
            XCTAssertNil(FaviconSource.host(for: try XCTUnwrap(URL(string: source))))
        }
    }

    func testInlineMathAndHighlightedLinksKeepTheirSeparateRuns() throws {
        let content = MarkdownInlineContent.parse(
            "Read [Jaz docs](https://jaz.chat), with \\(x^2\\).",
            fontSize: 16,
            weight: .regular,
            foreground: JazTheme.ink,
            findHighlight: TextFindHighlight(query: "Jaz docs", active: true)
        )
        XCTAssertTrue(content.containsMath)
        let links = content.rows.flatMap { $0 }.compactMap { run -> AttributedString? in
            if case let .link(text, _, _) = run.kind {
                return text
            }
            return nil
        }
        XCTAssertEqual(links.count, 1)
        XCTAssertTrue(try XCTUnwrap(links.first).runs.allSatisfy { $0.backgroundColor != nil })
    }

    func testFindOccurrenceCountsVisibleLabelsInsteadOfHiddenURLs() throws {
        let highlight = TextFindHighlight(query: "docs", active: true, activeOccurrence: 1)
        let content = MarkdownInlineContent.parse(
            "[Jaz docs](https://jaz.chat/docs)\nJaz docs",
            fontSize: 16,
            weight: .regular,
            foreground: JazTheme.ink,
            findHighlight: highlight
        )
        let secondRow = try XCTUnwrap(content.rows.last)
        let texts = secondRow.compactMap { run -> AttributedString? in
            if case let .text(text) = run.kind {
                return text
            }
            return nil
        }
        let lastWord = try XCTUnwrap(texts.last)
        XCTAssertEqual(String(lastWord.characters), "docs")
        XCTAssertEqual(
            lastWord.runs.first?.backgroundColor,
            TextFindHighlighter.backgroundColor(in: "docs", highlight: TextFindHighlight(query: "docs", active: true))
        )
    }

    func testFaviconRequestsCoalesceByHostAndCacheSuccessfulImages() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FaviconTestURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            FaviconTestURLProtocol.handler = nil
        }
        var requests = 0
        FaviconTestURLProtocol.handler = { request in
            requests += 1
            XCTAssertEqual(request.url?.host, "www.google.com")
            try await Task.sleep(for: .milliseconds(30))
            let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { context in
                UIColor.blue.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
            }
            return (200, try XCTUnwrap(image.pngData()))
        }
        let cache = FaviconCache(session: session)
        let first = try XCTUnwrap(URL(string: "https://jaz.chat/a"))
        let second = try XCTUnwrap(URL(string: "https://jaz.chat/b?different=page"))
        async let a = cache.image(for: first)
        async let b = cache.image(for: second)
        let images = await [a, b]
        XCTAssertTrue(images.allSatisfy { $0 != nil })
        let reused = await cache.image(for: second)
        XCTAssertNotNil(reused)
        XCTAssertEqual(requests, 1)
    }

    func testMissingFaviconCachesFallbackWithoutRepeatedRequests() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FaviconTestURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            FaviconTestURLProtocol.handler = nil
        }
        var requests = 0
        FaviconTestURLProtocol.handler = { _ in
            requests += 1
            return (404, Data())
        }
        let cache = FaviconCache(session: session)
        let url = try XCTUnwrap(URL(string: "https://missing.invalid"))
        let first = await cache.image(for: url)
        let second = await cache.image(for: url)
        XCTAssertNil(first)
        XCTAssertNil(second)
        XCTAssertEqual(requests, 1)
    }
}

private final class FaviconTestURLProtocol: URLProtocol, @unchecked Sendable {
    @MainActor static var handler: ((URLRequest) async throws -> (Int, Data))?

    nonisolated override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    nonisolated override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    nonisolated override func startLoading() {
        Task { @MainActor in
            do {
                guard let handler = Self.handler, let url = request.url else {
                    throw URLError(.badURL)
                }
                let (status, data) = try await handler(request)
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    nonisolated override func stopLoading() {}
}
