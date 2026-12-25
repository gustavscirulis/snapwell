import Foundation

/// Downloads a link that an AI app asked to add. The app may be following instructions hidden in
/// something it read, so this only reaches public HTTPS sites, never this Mac or its local network.
enum RemoteMediaDownload {
    static let maxBytes = 100 * 1024 * 1024
    static let timeout: TimeInterval = 60

    enum DownloadError: LocalizedError, Equatable {
        case notPublic
        case tooLarge
        case failed(Int)

        var errorDescription: String? {
            switch self {
            case .notPublic: "Snapwell can only add public https:// links."
            case .tooLarge: "The file is larger than 100 MB."
            case .failed(let code): "The site didn't return the file (HTTP \(code))."
            }
        }
    }

    /// Returns a temporary file, which the caller removes, and the type the site gave it.
    static func download(_ url: URL) async throws -> (file: URL, contentType: String?) {
        guard await isPublic(url) else { throw DownloadError.notPublic }

        // Ephemeral, so requests carry no cookies or saved sign-ins.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let (bytes, response) = try await session.bytes(from: url, delegate: RedirectCheck())
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // A refused redirect ends here with its 3xx response.
        guard !(300...399).contains(status) else { throw DownloadError.notPublic }
        guard (200...299).contains(status) else { throw DownloadError.failed(status) }
        guard response.expectedContentLength <= Int64(maxBytes) else { throw DownloadError.tooLarge }

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try Data().write(to: file)
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            var buffer = Data()
            var total = 0
            for try await byte in bytes {
                buffer.append(byte)
                guard buffer.count == 1 << 20 else { continue }
                total += buffer.count
                guard total <= maxBytes else { throw DownloadError.tooLarge }
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
            try handle.write(contentsOf: buffer)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return (file, (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"))
    }

    private final class RedirectCheck: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
        ) async -> URLRequest? {
            guard let url = request.url, await RemoteMediaDownload.isPublic(url) else { return nil }
            return request
        }
    }

    // MARK: - Address checks

    /// The name could resolve differently for the download itself. Requiring HTTPS covers that,
    /// because a local device can't present a valid certificate for a public name.
    static func isPublic(_ url: URL) async -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host, !host.isEmpty else { return false }
        return await Task.detached { resolvesPublicly(host) }.value
    }

    private static func resolvesPublicly(_ host: String) -> Bool {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let list else { return false }
        defer { freeaddrinfo(list) }

        for entry in sequence(first: list, next: { $0.pointee.ai_next }) {
            guard let address = entry.pointee.ai_addr else { return false }
            let bytes: [UInt8]
            switch entry.pointee.ai_family {
            case AF_INET:
                bytes = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) }
                }
            case AF_INET6:
                bytes = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }
                }
            default:
                return false
            }
            guard isPublicAddress(bytes) else { return false }
        }
        return true
    }

    /// Takes 4 bytes for IPv4 or 16 for IPv6, in network order.
    static func isPublicAddress(_ bytes: [UInt8]) -> Bool {
        if bytes.count == 16 {
            // IPv4 addresses written as IPv6, including those made by IPv6-only networks.
            let mapped = [UInt8](repeating: 0, count: 10) + [0xFF, 0xFF]
            let translated: [UInt8] = [0x00, 0x64, 0xFF, 0x9B] + [UInt8](repeating: 0, count: 8)
            if bytes.starts(with: mapped) || bytes.starts(with: translated) {
                return isPublicAddress(Array(bytes[12...]))
            }
            // Global unicast, without the 6to4 and Teredo ranges that can wrap a private address.
            return bytes[0] & 0xE0 == 0x20
                && !bytes.starts(with: [0x20, 0x02]) && !bytes.starts(with: [0x20, 0x01, 0x00, 0x00])
        }
        guard bytes.count == 4 else { return false }
        switch (bytes[0], bytes[1]) {
        case (0, _), (10, _), (127, _), (224..., _): return false
        case (100, 64...127), (169, 254), (172, 16...31), (192, 168): return false
        case (192, 0): return bytes[2] != 0
        default: return true
        }
    }
}
