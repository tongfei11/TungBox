import Darwin
import Foundation

/// Discovers LAN devices via macOS native Bonjour (`NetServiceBrowser`), extracting
/// human-readable names and exact hardware model hints (e.g. `iPhone16,2`, `Mac15,3`)
/// even when clients use randomized MAC addresses.
/// All `NetServiceBrowser` and `NetService` callbacks run on `RunLoop.main`.
final class LANBonjourDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    static let serviceTypes: [String] = [
        "_companion-link._tcp.",
        "_airplay._tcp.",
        "_device-info._tcp.",
        "_googlecast._tcp.",
        "_smb._tcp."
    ]

    var onDeviceDiscovered: (@MainActor (String, LANDeviceIdentity) -> Void)?

    private var browsers: [NetServiceBrowser] = []
    private var resolvingServices: [NetService] = []
    private var stopWorkItem: DispatchWorkItem?
    private(set) var isScanning = false

    func startScan(duration: TimeInterval = 8.0) {
        stop()
        isScanning = true

        for type in Self.serviceTypes {
            let browser = NetServiceBrowser()
            browser.delegate = self
            browser.schedule(in: .main, forMode: .common)
            browser.searchForServices(ofType: type, inDomain: "local.")
            browsers.append(browser)
        }

        let workItem = DispatchWorkItem { [weak self] in
            self?.stop()
        }
        stopWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: workItem)
    }

    func stop() {
        stopWorkItem?.cancel()
        stopWorkItem = nil
        for browser in browsers {
            browser.delegate = nil
            browser.stop()
        }
        browsers.removeAll()
        for service in resolvingServices {
            service.delegate = nil
            service.stop()
        }
        resolvingServices.removeAll()
        isScanning = false
    }

    // MARK: - NetServiceBrowserDelegate

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard isScanning else { return }
        service.delegate = self
        service.schedule(in: .main, forMode: .common)
        resolvingServices.append(service)
        service.resolve(withTimeout: 4.0)
    }

    // MARK: - NetServiceDelegate

    func netServiceDidResolveAddress(_ sender: NetService) {
        let txtDict = Self.decodeTXTRecord(sender.txtRecordData())
        let ips = Self.extractIPv4Addresses(from: sender.addresses ?? [])
        if let identity = Self.parseIdentity(serviceType: sender.type, serviceName: sender.name, txtRecords: txtDict),
           !ips.isEmpty {
            let callback = onDeviceDiscovered
            for ip in ips {
                MainActor.assumeIsolated {
                    callback?(ip, identity)
                }
            }
        }
        sender.delegate = nil
        resolvingServices.removeAll { $0 === sender }
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        sender.delegate = nil
        resolvingServices.removeAll { $0 === sender }
    }

    // MARK: - Pure Parsing Helpers

    static func decodeTXTRecord(_ data: Data?) -> [String: String] {
        guard let data, !data.isEmpty else { return [:] }
        let raw = NetService.dictionary(fromTXTRecord: data)
        var result: [String: String] = [:]
        for (key, value) in raw {
            if let text = String(data: value, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                result[key] = text
            }
        }
        return result
    }

    static func parseIdentity(
        serviceType: String,
        serviceName: String,
        txtRecords: [String: String]
    ) -> LANDeviceIdentity? {
        let typeLower = serviceType.lowercased()
        let cleanedServiceName = serviceName.trimmingCharacters(in: .whitespacesAndNewlines)

        // Google Cast / Android TV / Nest speakers
        if typeLower.contains("_googlecast") {
            let friendly = txtRecords["fn"] ?? cleanedServiceName
            let model = txtRecords["md"] ?? ""
            guard !friendly.isEmpty else { return nil }
            let icon = inferIconFromModel(model) ?? LANDeviceIdentifier.inferIcon(fromText: "\(friendly) \(model)")
            return LANDeviceIdentity(name: friendly, icon: icon, confidence: 110)
        }

        // Apple Companion Link / AirPlay / Device Info
        let modelCode = txtRecords["rpMd"] ?? txtRecords["model"] ?? ""
        if !modelCode.isEmpty {
            let icon = inferIconFromModel(modelCode) ?? LANDeviceIdentifier.inferIcon(fromText: cleanedServiceName)
            let displayName = cleanedServiceName.isEmpty ? friendlyAppleModelName(from: modelCode) : cleanedServiceName
            guard !displayName.isEmpty else { return nil }
            return LANDeviceIdentity(name: displayName, icon: icon, confidence: 110)
        }

        // SMB or generic Bonjour service with a readable name
        guard !cleanedServiceName.isEmpty else { return nil }
        if let fromHost = LANDeviceIdentifier.identifyFromHostname(cleanedServiceName) {
            return LANDeviceIdentity(name: fromHost.name, icon: fromHost.icon, confidence: 105)
        }
        return nil
    }

    static func inferIconFromModel(_ model: String) -> LANDeviceIcon? {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }
        if lower.hasPrefix("iphone") { return .iphone }
        if lower.hasPrefix("ipad") { return .ipad }
        if lower.hasPrefix("macbook") { return .laptop }
        if lower.hasPrefix("imac") || lower.hasPrefix("macmini") || lower.hasPrefix("macstudio") || lower.hasPrefix("macpro") {
            return .desktop
        }
        if lower.hasPrefix("mac") { return .laptop }
        if lower.hasPrefix("appletv") || lower.contains("chromecast") || lower.contains("tv") {
            return .other
        }
        return nil
    }

    private static func friendlyAppleModelName(from model: String) -> String {
        let lower = model.lowercased()
        if lower.hasPrefix("iphone") { return "iPhone" }
        if lower.hasPrefix("ipad") { return "iPad" }
        if lower.hasPrefix("macbook") { return "MacBook" }
        if lower.hasPrefix("imac") { return "iMac" }
        if lower.hasPrefix("mac") { return "Mac" }
        if lower.hasPrefix("appletv") { return "Apple TV" }
        return model
    }

    private static func extractIPv4Addresses(from addresses: [Data]) -> [String] {
        var ips: [String] = []
        var seen = Set<String>()
        for data in addresses {
            data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress,
                      rawBuffer.count >= MemoryLayout<sockaddr_in>.size else { return }
                let sockAddr = base.assumingMemoryBound(to: sockaddr.self)
                guard sockAddr.pointee.sa_family == UInt8(AF_INET) else { return }
                var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let status = getnameinfo(
                    sockAddr,
                    socklen_t(rawBuffer.count),
                    &hostBuffer,
                    socklen_t(hostBuffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                guard status == 0 else { return }
                let end = hostBuffer.firstIndex(of: 0) ?? hostBuffer.count
                let bytes = hostBuffer[..<end].map { UInt8(bitPattern: $0) }
                let ip = String(decoding: bytes, as: UTF8.self)
                if !ip.isEmpty, !ip.hasPrefix("127."), !ip.hasPrefix("169.254."), seen.insert(ip).inserted {
                    ips.append(ip)
                }
            }
        }
        return ips
    }
}
