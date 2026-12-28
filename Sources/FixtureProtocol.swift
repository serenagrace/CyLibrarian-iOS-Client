#if DEBUG
import UIKit

final class FixtureProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var removed: Set<String> = []
    private static var failOnce = false

    static func configure() {
        var configuration = Configuration()
        configuration.origin = "https://ui.invalid"
        configuration.contributor = "Fixture"
        configuration.passwordFree = true
        try? configuration.save()
        lock.withLock {
            removed = []
            failOnce = ProcessInfo.processInfo.arguments.contains("--ui-testing-fail-once")
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "ui.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url?.path ?? ""
        if path.hasPrefix("/canalave/media/") {
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 120))
            let data = renderer.pngData { context in
                UIColor.systemIndigo.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
            }
            respond(data, type: "image/png")
            return
        }
        let operation = request.url?.lastPathComponent ?? ""
        let args = Self.arguments(request)
        var value: JSON = .object(["found": .bool(true)])
        if operation == "login" {
            respond(Data("{\"found\":true}".utf8), headers: ["Set-Cookie": "__Secure-canalave=fixture; Path=/; Secure"])
            return
        }
        if operation == "browse" || operation == "trash" {
            if Self.lock.withLock({ let fail = Self.failOnce; Self.failOnce = false; return fail }) {
                respond(Data("{}".utf8), code: 503)
                return
            }
            let removed = Self.lock.withLock { Self.removed }
            let all = (0..<120).map(Self.item).filter { !removed.contains($0["id"].string) }
            let offset = args["offset"].int
            let page = Array(all.dropFirst(offset).prefix(30))
            value = .object([
                "items": .array(page), "more": .bool(offset + page.count < all.count),
                "total": .integer(all.count),
                "timeline": .array([.object(["year": .string("2025"), "count": .integer(all.count)])]),
            ])
        } else if operation == "item" {
            value = .object([
                "found": .bool(true), "id": args["item_id"], "tags": .strings(["beach", "red_shirt"]),
                "date": .string("2025-06-01"), "classification": .string("safe"),
            ])
        } else if operation == "collections" {
            value = .object(["collections": .array([
                .object(["id": .string("00000000-0000-0000-0000-000000000200"),
                         "name": .string("Archive"), "system_role": .string("archive"), "contains_item": .bool(false)]),
                .object(["id": .string("00000000-0000-0000-0000-000000000201"),
                         "name": .string("Favorites"), "system_role": .string("favorites"), "contains_item": .bool(false)]),
            ])])
        } else if operation == "item-trash" || operation == "collection-change" {
            _ = Self.lock.withLock { Self.removed.insert(args["item_id"].string) }
        } else if operation == "tag" {
            value = .object(["found": .bool(true), "applied_tags": .strings(["baseball"]), "marked_nsfw": .bool(false)])
        } else if ["review", "face"].contains(operation) { value = .object(["found": .bool(false)]) }
        respond((try? JSONEncoder().encode(value)) ?? Data("{}".utf8))
    }

    static func arguments(_ request: URLRequest) -> JSON {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable && data.count < 2 * 1024 * 1024 {
                let count = stream.read(&bytes, maxLength: bytes.count)
                guard count > 0 else { break }
                data.append(contentsOf: bytes.prefix(count))
            }
        }
        return (try? JSONDecoder().decode(JSON.self, from: data)) ?? .null
    }

    static func item(_ index: Int) -> JSON {
        .object([
            "id": .string(String(format: "00000000-0000-0000-0000-%012d", index + 1)),
            "name": .string("Photo \(index + 1).jpg"), "kind": .string("file"),
            "date": .string("2025-06-01"), "date_source": .string("capture"),
        ])
    }

    private func respond(_ data: Data, type: String = "application/json", code: Int = 200, headers: [String: String] = [:]) {
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1",
                                       headerFields: headers.merging(["Content-Type": type]) { old, _ in old })!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
#endif
