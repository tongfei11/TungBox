import Darwin
import Foundation

/// Lightweight SSDP / UPnP (`M-SEARCH`) discovery for LAN smart TVs, game consoles,
/// NAS boxes, and Windows devices without requiring root privileges.
enum LANSSDPDiscovery {
    private static let multicastGroup = "239.255.255.250"
    private static let multicastPort: UInt16 = 1900
    static let maxDescriptionBytes = 65_536

    /// Performs a bounded SSDP multicast scan and fetches private-LAN UPnP descriptions.
    /// Must be called off the main thread.
    static func discoverDevices(listenDuration: TimeInterval = 2.0) -> [String: LANDeviceIdentity] {
        let locationsByIP = sendMSearchAndCollectLocations(listenDuration: listenDuration)
        guard !locationsByIP.isEmpty else { return [:] }

        var identities: [String: LANDeviceIdentity] = [:]
        for (ip, locationURL) in locationsByIP {
            guard isAllowedLocationURL(locationURL, expectedHost: ip),
                  let xml = fetchDescriptionXML(from: locationURL),
                  let identity = parseUPnPDeviceXML(xml) else { continue }
            identities[ip] = identity
        }
        return identities
    }

    private static func sendMSearchAndCollectLocations(listenDuration: TimeInterval) -> [String: URL] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [:] }
        defer { close(fd) }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var timeout = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = multicastPort.bigEndian
        guard inet_pton(AF_INET, multicastGroup, &dest.sin_addr) == 1 else { return [:] }

        let request = [
            "M-SEARCH * HTTP/1.1",
            "HOST: \(multicastGroup):\(multicastPort)",
            "MAN: \"ssdp:discover\"",
            "MX: 2",
            "ST: ssdp:all",
            "",
            ""
        ].joined(separator: "\r\n")

        let requestBytes = Array(request.utf8)
        _ = withUnsafePointer(to: &dest) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                sendto(fd, requestBytes, requestBytes.count, 0, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        var locationsByIP: [String: URL] = [:]
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(listenDuration)

        while Date() < deadline {
            var senderAddr = sockaddr_in()
            var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bytesRead = withUnsafeMutablePointer(to: &senderAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    recvfrom(fd, &buffer, buffer.count, 0, sockPtr, &addrLen)
                }
            }
            guard bytesRead > 0 else { continue }
            guard let responseText = String(bytes: buffer[0..<bytesRead], encoding: .utf8) else { continue }
            let headers = parseSSDPHeaders(responseText)
            guard let locationStr = headers["location"],
                  let url = URL(string: locationStr),
                  let ip = ipString(from: senderAddr),
                  locationsByIP[ip] == nil else { continue }
            locationsByIP[ip] = url
        }

        return locationsByIP
    }

    private static func ipString(from addr: sockaddr_in) -> String? {
        var copy = addr.sin_addr
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &copy, &buf, socklen_t(buf.count)) != nil else { return nil }
        let end = buf.firstIndex(of: 0) ?? buf.count
        let bytes = buf[..<end].map { UInt8(bitPattern: $0) }
        let ip = String(decoding: bytes, as: UTF8.self)
        return ip.isEmpty ? nil : ip
    }

    /// Streams the UPnP XML description with strict redirect blocking and incremental
    /// byte-limit enforcement so oversized or redirected responses are aborted immediately.
    private static func fetchDescriptionXML(from url: URL) -> String? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.5
        config.timeoutIntervalForResource = 2.0
        config.connectionProxyDictionary = [:]
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false

        let delegate = BoundedNoRedirectDelegate(maxBytes: maxDescriptionBytes)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url, timeoutInterval: 1.5)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let task = session.dataTask(with: request)
        task.resume()
        return delegate.waitForUTF8(timeout: 2.2)
    }

    // MARK: - Pure Parsing & Safety Helpers

    static func parseSSDPHeaders(_ response: String) -> [String: String] {
        var headers: [String: String] = [:]
        for line in response.components(separatedBy: .newlines) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty, !value.isEmpty {
                headers[key] = value
            }
        }
        return headers
    }

    /// Validates that `url` uses `http`/`https`, points to a private IPv4 address,
    /// and strictly matches the UDP SSDP responder's IP address (`expectedHost`).
    static func isAllowedLocationURL(_ url: URL, expectedHost: String) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return false }
        guard host == expectedHost else { return false }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        let a = parts[0], b = parts[1]
        if a == 10 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 192 && b == 168 { return true }
        return false
    }

    static func parseUPnPDeviceXML(_ xml: String) -> LANDeviceIdentity? {
        let friendlyName = extractXMLTag("friendlyName", from: xml)
        let modelName = extractXMLTag("modelName", from: xml)
        let manufacturer = extractXMLTag("manufacturer", from: xml)

        let displayName = [friendlyName, modelName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let displayName else { return nil }

        let combined = [friendlyName, modelName, manufacturer].compactMap { $0 }.joined(separator: " ")
        let icon = LANDeviceIdentifier.inferIcon(fromText: combined)
        return LANDeviceIdentity(name: displayName, icon: icon, confidence: 105)
    }

    private static func extractXMLTag(_ tag: String, from xml: String) -> String? {
        let openTag = "<\(tag)>"
        let closeTag = "</\(tag)>"
        guard let startRange = xml.range(of: openTag, options: .caseInsensitive),
              let endRange = xml.range(of: closeTag, options: .caseInsensitive, range: startRange.upperBound..<xml.endIndex) else {
            return nil
        }
        let value = String(xml[startRange.upperBound..<endRange.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

private final class BoundedNoRedirectDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxBytes: Int
    private let lock = NSLock()
    private var buffer = Data()
    private var failed = false
    private let semaphore = DispatchSemaphore(value: 0)

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    func waitForUTF8(timeout: TimeInterval) -> String? {
        guard semaphore.wait(timeout: .now() + timeout) == .success else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard !failed, !buffer.isEmpty, buffer.count <= maxBytes else { return nil }
        return String(data: buffer, encoding: .utf8)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Strictly reject redirects so private-IP / same-host checks cannot be bypassed via 302.
        lock.lock()
        failed = true
        lock.unlock()
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              response.expectedContentLength <= Int64(maxBytes) else {
            lock.lock()
            failed = true
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let exceeded = failed || (buffer.count + data.count > maxBytes)
        if exceeded {
            failed = true
            buffer.removeAll(keepingCapacity: false)
            lock.unlock()
            dataTask.cancel()
            return
        }
        buffer.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error != nil {
            lock.lock()
            failed = true
            lock.unlock()
        }
        semaphore.signal()
    }
}
