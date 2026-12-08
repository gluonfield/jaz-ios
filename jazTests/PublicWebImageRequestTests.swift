import Foundation
import XCTest
@testable import jaz

final class PublicWebImageRequestTests: XCTestCase {
    func testPublicAddressCheckRejectsNonRoutableIPv4AndIPv6() async {
        for host in [
            "0.0.0.0", "10.0.0.1", "127.0.0.1", "127.1", "100.64.0.1", "169.254.1.1",
            "172.16.0.1", "192.168.1.1", "198.18.0.1", "224.0.0.1", "255.255.255.255",
            "::", "::1", "::ffff:127.0.0.1", "fc00::1", "fe80::1", "ff02::1", "2002:7f00:1::1",
        ] {
            let allowed = await PublicWebImageRequest.resolvesOnlyToPublicAddresses(host)
            XCTAssertFalse(allowed, host)
        }

        // Numeric destinations are checked without contacting the network.
        for host in ["8.8.8.8", "2606:4700:4700::1111"] {
            let allowed = await PublicWebImageRequest.resolvesOnlyToPublicAddresses(host)
            XCTAssertTrue(allowed, host)
        }
    }

    func testRedirectsReapplyURLAndDNSChecks() async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let image = PublicWebImageRequest(session: session, hostCheck: { $0 == "public.example" })
        let original = try XCTUnwrap(URL(string: "https://public.example/original"))
        let task = session.dataTask(with: original)
        let response = try XCTUnwrap(HTTPURLResponse(url: original, statusCode: 302, httpVersion: nil, headerFields: nil))

        func redirect(to url: URL) async -> URLRequest? {
            await withCheckedContinuation { continuation in
                image.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: url)) {
                    continuation.resume(returning: $0)
                }
            }
        }

        for address in [
            "http://public.example/image",
            "https://user:password@public.example/image",
            "https://localhost./image",
            "https://device.local/image",
            "https://private.example/image",
            "https://[::1]/image",
        ] {
            let url = try XCTUnwrap(URL(string: address))
            let approved = await redirect(to: url)
            XCTAssertNil(approved, address)
        }
        let url = try XCTUnwrap(URL(string: "https://public.example/image"))
        let approved = await redirect(to: url)
        XCTAssertEqual(approved?.url, url)
    }
}
