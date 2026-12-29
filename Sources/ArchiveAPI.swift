import CryptoKit
import Foundation
import Security

final class PortalTLS: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
    let host: String
    let certificate: Data?
    let expectedDigest: String?

    init(host: String, certificate: Data?, expectedDigest: String? = nil) {
        self.host = host
        self.certificate = certificate
        self.expectedDigest = expectedDigest
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host.caseInsensitiveCompare(host) == .orderedSame,
              let trust = challenge.protectionSpace.serverTrust
        else { completionHandler(.performDefaultHandling, nil); return }
        var anchor = certificate.flatMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        if let expectedDigest, let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] {
            anchor = chain.first { Self.digest(SecCertificateCopyData($0) as Data) == expectedDigest }
            guard anchor != nil else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        }
        if let anchor {
            guard SecTrustSetAnchorCertificates(trust, [anchor] as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(trust, false) == errSecSuccess
            else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        }
        if SecTrustEvaluateWithError(trust, nil) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else { completionHandler(.cancelAuthenticationChallenge, nil) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

actor ArchiveAPI {
    let origin: URL
    private let password: String
    let session: URLSession
    private var cookie: String?
    private var loginTask: Task<String, Error>?

    init(origin: URL, password: String, certificate: Data? = nil, session: URLSession? = nil) {
        self.origin = origin
        self.password = password
        let settings = URLSessionConfiguration.ephemeral
        settings.httpShouldSetCookies = false
        settings.httpMaximumConnectionsPerHost = 6
        settings.timeoutIntervalForRequest = 30
        settings.timeoutIntervalForResource = 360
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") { settings.protocolClasses = [FixtureProtocol.self] }
        #endif
        self.session = session ?? URLSession(
            configuration: settings,
            delegate: PortalTLS(host: origin.host ?? "", certificate: certificate), delegateQueue: nil
        )
    }

    func close() {
        loginTask?.cancel()
        session.invalidateAndCancel()
        cookie = nil
    }

    private func login() async throws -> String {
        if let cookie { return cookie }
        if let loginTask { return try await loginTask.value }
        let task = Task<String, Error> {
            var request = URLRequest(url: origin.appendingPathComponent("canalave/api/login"))
            request.httpMethod = "POST"
            request.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(JSON.object(
                password.isEmpty ? [:] : ["password": .string(password)]
            ))
            let (data, response) = try await session.data(for: request)
            _ = try Self.response(data, response)
            guard let http = response as? HTTPURLResponse,
                  let header = http.value(forHTTPHeaderField: "Set-Cookie"),
                  let value = header.components(separatedBy: ";").first,
                  value.hasPrefix("__Secure-canalave=")
            else { throw CanalaveError.session }
            return value
        }
        loginTask = task
        defer { loginTask = nil }
        let result = try await task.value
        cookie = result
        return result
    }

    func request(path: String) async throws -> URLRequest {
        let cookie = try await login()
        guard path.hasPrefix("/canalave/"), !path.contains(".."),
              let url = URL(string: origin.absoluteString + path)
        else { throw CanalaveError.response }
        var request = URLRequest(url: url)
        request.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        return request
    }

    func call(_ operation: String, _ arguments: [String: JSON] = [:]) async throws -> JSON {
        guard operation.range(of: "^[a-z][a-z-]*$", options: .regularExpression) != nil else {
            throw CanalaveError.response
        }
        return try await post(path: "/canalave/api/" + operation, arguments)
    }

    func post(path: String, _ arguments: [String: JSON]) async throws -> JSON {
        for attempt in 0...1 {
            var request = try await request(path: path)
            let old = cookie
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(JSON.object(arguments))
            let (data, response) = try await session.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 401, attempt == 0 {
                if cookie == old { cookie = nil }
                continue
            }
            return try Self.response(data, response)
        }
        throw CanalaveError.session
    }

    func mediaRequest(id: String, nsfw: Bool, preview: Bool, trash: Bool = false,
                      playback: Bool = false) async throws -> URLRequest {
        guard UUID(uuidString: id) != nil else { throw CanalaveError.response }
        return try await request(path: "/canalave/media/\(id)?include_nsfw=\(nsfw)&preview=\(preview)&trash=\(trash)&playback=\(playback)")
    }

    func media(id: String, nsfw: Bool, preview: Bool, trash: Bool = false) async throws -> Data {
        for attempt in 0...1 {
            let request = try await mediaRequest(id: id, nsfw: nsfw, preview: preview, trash: trash)
            let old = cookie
            let (data, response) = try await session.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 401, attempt == 0 {
                if cookie == old { cookie = nil }
                continue
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw CanalaveError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
            }
            return data
        }
        throw CanalaveError.session
    }

    func download(id: String, nsfw: Bool) async throws -> URL {
        for attempt in 0...1 {
            let request = try await mediaRequest(id: id, nsfw: nsfw, preview: false)
            let old = cookie
            let (url, response) = try await session.download(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 401, attempt == 0 {
                try? FileManager.default.removeItem(at: url)
                if cookie == old { cookie = nil }
                continue
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                try? FileManager.default.removeItem(at: url)
                throw CanalaveError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
            }
            return url
        }
        throw CanalaveError.session
    }

    func stream(id: String, nsfw: Bool, range: String) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        for attempt in 0...1 {
            var request = try await mediaRequest(id: id, nsfw: nsfw, preview: false, playback: true)
            request.setValue(range, forHTTPHeaderField: "Range")
            let old = cookie
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw CanalaveError.response }
            if http.statusCode == 401, attempt == 0 {
                bytes.task.cancel()
                if cookie == old { cookie = nil }
                continue
            }
            guard [200, 206].contains(http.statusCode) else {
                bytes.task.cancel()
                throw CanalaveError.http(http.statusCode)
            }
            return (bytes, http)
        }
        throw CanalaveError.session
    }

    func upload(file: URL, name: String, contributor: String, digest: String,
                cellular: Bool = true) async throws -> JSON {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= 2 * 1024 * 1024 * 1024 else { throw CanalaveError.oversized }
        for attempt in 0...1 {
            var request = try await request(path: "/canalave/mobile/upload")
            let old = cookie
            request.httpMethod = "POST"
            request.timeoutInterval = 360
            request.allowsCellularAccess = cellular
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue(digest, forHTTPHeaderField: "X-Content-SHA256")
            request.setValue(Data(name.utf8).base64EncodedString(), forHTTPHeaderField: "X-Filename")
            request.setValue(Data(contributor.utf8).base64EncodedString(), forHTTPHeaderField: "X-Contributor")
            let (data, response) = try await session.upload(for: request, fromFile: file)
            if (response as? HTTPURLResponse)?.statusCode == 401, attempt == 0 {
                if cookie == old { cookie = nil }
                continue
            }
            let result = try Self.response(data, response)
            guard result["found"].bool else { throw CanalaveError.rejected }
            return result
        }
        throw CanalaveError.session
    }

    static func response(_ data: Data, _ response: URLResponse) throws -> JSON {
        guard let http = response as? HTTPURLResponse else { throw CanalaveError.response }
        if http.statusCode == 401 { throw CanalaveError.session }
        guard (200...299).contains(http.statusCode) else { throw CanalaveError.http(http.statusCode) }
        if http.statusCode == 204 { return .object([:]) }
        guard data.count <= 8 * 1024 * 1024 else { throw CanalaveError.response }
        return try JSONDecoder().decode(JSON.self, from: data)
    }
}
