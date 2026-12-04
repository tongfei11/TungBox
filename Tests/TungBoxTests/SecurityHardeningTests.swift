import CryptoKit
import Foundation
import XCTest
@testable import TungBox

final class SecurityHardeningTests: XCTestCase {
    // MARK: - Subscription & Arithmetic Limits

    func testSubscriptionUserInfoAndSaturatingArithmeticRejectOverflow() {
        let valid = SubscriptionImporter.parseSubscriptionUserInfo("upload=10; download=20; total=40; expire=1893456000")
        XCTAssertEqual(valid.upload, 10)
        XCTAssertEqual(valid.download, 20)
        XCTAssertEqual(valid.total, 40)
        XCTAssertNotNil(valid.expiresAt)

        let invalid = SubscriptionImporter.parseSubscriptionUserInfo(
            "upload=-1; download=\(SecurityLimits.subscriptionTrafficMax + 1); total=9223372036854775807; expire=99999999999"
        )
        XCTAssertNil(invalid.upload)
        XCTAssertNil(invalid.download)
        XCTAssertNil(invalid.total)
        XCTAssertNil(invalid.expiresAt)

        let malformed = SubscriptionImporter.parseSubscriptionUserInfo(
            "upload=; download=not-a-number; total=999999999999999999999999999999"
        )
        XCTAssertNil(malformed.upload)
        XCTAssertNil(malformed.download)
        XCTAssertNil(malformed.total)

        XCTAssertEqual(SaturatingArithmetic.add(Int64.max, 1), Int64.max)
        XCTAssertEqual(SaturatingArithmetic.add(12, 30), 42)
        XCTAssertEqual(SaturatingArithmetic.add(Int.max, 1), Int.max)
        XCTAssertEqual(SaturatingArithmetic.add(Int.min, -1), Int.min)
        XCTAssertEqual(SubscriptionTraffic.used(upload: Int64.max, download: Int64.max), Int64.max)
        XCTAssertEqual(SubscriptionTraffic.used(upload: -1, download: 20), 20)
        XCTAssertTrue(SubscriptionTraffic.isInconsistent(used: 30, total: 20))
        XCTAssertFalse(SubscriptionTraffic.isInconsistent(used: 20, total: 30))
        XCTAssertEqual(SaturatingArithmetic.nonnegativeDifference(Int64.max, Int64.min), Int64.max)
        XCTAssertEqual(SaturatingArithmetic.nonnegativeDifference(Int.max, Int.min), Int.max)
        XCTAssertEqual(SaturatingArithmetic.rate(bytes: Int64.max, elapsed: 0.000_001), Int.max)
        XCTAssertEqual(SaturatingArithmetic.rate(bytes: Int.max, elapsed: 0.000_001), Int.max)
    }

    // MARK: - Local Control API Authentication & File Permissions

    func testLocalAPISecretsAndPermissions() throws {
        try withTemporaryDirectory(create: false) { root in
            let userURL = root.appendingPathComponent("user-api-secret")
            let tunURL = root.appendingPathComponent("tun-api-secret")
            let userSecret = try LocalAPISecret.loadOrCreate(at: userURL)
            let tunSecret = try LocalAPISecret.loadOrCreate(at: tunURL)
            let directoryPermissions = try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber
            let filePermissions = try FileManager.default.attributesOfItem(atPath: userURL.path)[.posixPermissions] as? NSNumber

            XCTAssertEqual(userSecret.count, 64)
            XCTAssertNotEqual(userSecret, tunSecret)
            XCTAssertEqual(try LocalAPISecret.loadOrCreate(at: userURL), userSecret)
            XCTAssertEqual(directoryPermissions?.intValue, 0o700)
            XCTAssertEqual(filePermissions?.intValue, 0o600)
            XCTAssertEqual(LocalAPISecret.secret(forPort: 9090, userSecret: userSecret, tunSecret: tunSecret), userSecret)
            XCTAssertEqual(LocalAPISecret.secret(forPort: TungBoxConfig.tunDaemonClashPort, userSecret: userSecret, tunSecret: tunSecret), tunSecret)
        }

        try withTemporaryDirectory { root in
            let target = root.appendingPathComponent("target")
            let link = root.appendingPathComponent("secret")
            try Data("0".utf8).write(to: target)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            XCTAssertThrowsError(try LocalAPISecret.loadOrCreate(at: link))
        }

        try withTempStore { store, root in
            try Data("old".utf8).write(to: store.tunRequestConfigURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.tunRequestConfigURL.path)
            try TunServiceManager.writeRequestConfig("new", store: store)
            let permissions = try FileManager.default.attributesOfItem(atPath: store.tunRequestConfigURL.path)[.posixPermissions] as? NSNumber
            XCTAssertEqual(permissions?.intValue, 0o600)
            XCTAssertEqual(try String(contentsOf: store.tunRequestConfigURL, encoding: .utf8), "new")

            let legacy = root.appendingPathComponent("run_profile.json")
            let current = root.appendingPathComponent("run-1234.json")
            let userFile = root.appendingPathComponent("profile.json")
            try Data().write(to: legacy)
            try Data().write(to: current)
            try Data().write(to: userFile)
            _ = Store(baseURL: root)
            XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: current.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: userFile.path))
        }
    }

    func testClashAPIConfigRedactionAuthHeaderProbeAndSessionIsolation() async throws {
        let secret = String(repeating: "a", count: 64)
        let persistent = LocalAPIConfiguration.removingSecret(from: [
            "experimental": ["clash_api": ["external_controller": "127.0.0.1:9090", "default_mode": "Rule", "secret": "must-not-persist"]]
        ])
        let persistentData = try JSONSerialization.data(withJSONObject: persistent)
        XCTAssertFalse(String(decoding: persistentData, as: UTF8.self).contains("secret"))

        let runtime = LocalAPIConfiguration.authenticated(persistent, listen: "127.0.0.1:9090", secret: secret)
        XCTAssertEqual(((runtime["experimental"] as? [String: Any])?["clash_api"] as? [String: Any])?["secret"] as? String, secret)

        for method in ["GET", "PUT", "DELETE"] {
            let request = try ClashAPI.makeRequest(path: "/connections", method: method, port: 9090, secret: "test-secret")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-secret")
        }

        let sessionConfig = ClashAPI.defaultSession.configuration
        XCTAssertNil(sessionConfig.urlCache)
        XCTAssertEqual(sessionConfig.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertNil(sessionConfig.httpCookieStorage)
        XCTAssertFalse(sessionConfig.httpShouldSetCookies)

        try await URLSession.withMock(handler: { request in
            let status = request.value(forHTTPHeaderField: "Authorization") == "Bearer test-secret" ? 200 : 401
            return (makeHTTPResponse(url: request.url!, statusCode: status), Data("{}".utf8))
        }) { session in
            try await ClashAPI.verifyAuthentication(port: 9090, secret: "test-secret", session: session)
            let wrong = try ClashAPI.makeRequest(path: "/proxies", port: 9090, secret: "wrong-secret")
            let (_, response) = try await session.data(for: wrong)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 401)
        }
    }

    // MARK: - Remote Content & YAML Resource Limits

    func testBoundedAccumulatorAndURLSessionDelegateEnforceLimits() throws {
        var exact = BoundedDataAccumulator(maxBytes: 4)
        try exact.acceptExpectedLength(4)
        try exact.append(Data([1, 2]))
        try exact.append(Data([3, 4]))
        XCTAssertEqual(exact.data.count, 4)

        var declared = BoundedDataAccumulator(maxBytes: 4)
        XCTAssertThrowsError(try declared.acceptExpectedLength(5)) { error in
            XCTAssertEqual(error as? SecurityLimitError, .responseTooLarge(limit: 4))
        }

        var streamed = BoundedDataAccumulator(maxBytes: 4)
        try streamed.append(Data([1, 2, 3]))
        XCTAssertThrowsError(try streamed.append(Data([4, 5]))) { error in
            XCTAssertEqual(error as? SecurityLimitError, .responseTooLarge(limit: 4))
        }
        XCTAssertEqual(streamed.data, Data([1, 2, 3]))

        let url = URL(string: "https://example.com/subscription")!
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: url)

        let declaredDelegate = BoundedURLSessionDelegate(maxBytes: 4)
        var disposition: URLSession.ResponseDisposition?
        declaredDelegate.urlSession(
            session, dataTask: task,
            didReceive: URLResponse(url: url, mimeType: "application/octet-stream", expectedContentLength: 5, textEncodingName: nil)
        ) { disposition = $0 }
        XCTAssertEqual(disposition, .cancel)
        XCTAssertThrowsError(try declaredDelegate.wait(timeout: 0.1)) { error in
            XCTAssertEqual(error as? SecurityLimitError, .responseTooLarge(limit: 4))
        }

        let streamedDelegate = BoundedURLSessionDelegate(maxBytes: 4)
        streamedDelegate.urlSession(
            session, dataTask: task,
            didReceive: URLResponse(url: url, mimeType: "application/octet-stream", expectedContentLength: -1, textEncodingName: nil)
        ) { _ in }
        streamedDelegate.urlSession(session, dataTask: task, didReceive: Data([1, 2, 3]))
        streamedDelegate.urlSession(session, dataTask: task, didReceive: Data([4, 5]))
        XCTAssertThrowsError(try streamedDelegate.wait(timeout: 0.1)) { error in
            XCTAssertEqual(error as? SecurityLimitError, .responseTooLarge(limit: 4))
        }

        XCTAssertThrowsError(
            try BoundedRemoteDataLoader.fetch(url: URL(fileURLWithPath: "/tmp/should-not-be-read"), maxBytes: 4)
        ) { error in
            XCTAssertEqual(error as? SecurityLimitError, .invalidRemoteURL)
        }
    }

    func testYAMLAndClashParserEnforceDepthLineSizeNodeFlowAndProxyLimits() throws {
        func nestedYAML(depth: Int) -> String {
            (0..<depth).map { String(repeating: " ", count: $0 * 2) + "k\($0):" }.joined(separator: "\n")
                + "\n" + String(repeating: " ", count: depth * 2) + "value: ok"
        }

        XCTAssertNotNil(try SubscriptionFormatParser.parseYAMLDocument(nestedYAML(depth: SecurityLimits.yamlMaxDepth)))
        XCTAssertThrowsError(try SubscriptionFormatParser.parseYAMLDocument(nestedYAML(depth: SecurityLimits.yamlMaxDepth + 1))) { error in
            XCTAssertEqual(error as? SecurityLimitError, .yamlTooDeep(limit: SecurityLimits.yamlMaxDepth))
        }

        let longLine = "key: " + String(repeating: "a", count: SecurityLimits.yamlMaxLineBytes)
        XCTAssertThrowsError(try SubscriptionFormatParser.parseYAMLDocument(longLine)) { error in
            XCTAssertEqual(error as? SecurityLimitError, .yamlLineTooLong(limit: SecurityLimits.yamlMaxLineBytes))
        }

        let oversized = String(repeating: "a", count: SecurityLimits.subscriptionBytes + 1)
        XCTAssertThrowsError(try SubscriptionFormatParser.parseYAMLDocument(oversized)) { error in
            XCTAssertEqual(error as? SecurityLimitError, .responseTooLarge(limit: SecurityLimits.subscriptionBytes))
        }

        let tooManyNodes = (0...SecurityLimits.yamlMaxNodes).map { "k\($0): v" }.joined(separator: "\n")
        XCTAssertThrowsError(try SubscriptionFormatParser.parseYAMLDocument(tooManyNodes)) { error in
            XCTAssertEqual(error as? SecurityLimitError, .yamlTooComplex(limit: SecurityLimits.yamlMaxNodes))
        }

        let flowBypass = "values: [" + Array(repeating: "a", count: SecurityLimits.yamlMaxNodes).joined(separator: ",") + "]"
        XCTAssertThrowsError(try SubscriptionFormatParser.parseYAMLDocument(flowBypass)) { error in
            XCTAssertEqual(error as? SecurityLimitError, .yamlTooComplex(limit: SecurityLimits.yamlMaxNodes))
        }

        let proxies = Array(repeating: "  - {}", count: SecurityLimits.maxProxyNodes + 1).joined(separator: "\n")
        let clashYAML = "proxies:\n\(proxies)\nproxy-groups:\n  - {name: all, type: select, proxies: []}"
        XCTAssertThrowsError(try SubscriptionFormatParser.parseClashProxiesWithSummary(clashYAML)) { error in
            XCTAssertEqual(error as? SecurityLimitError, .tooManyProxyNodes(limit: SecurityLimits.maxProxyNodes))
        }
    }

    // MARK: - Core Update Trust & Archive Security

    func testCoreUpdateTrustDigestsIdentityRangeAndPathTraversal() async throws {
        XCTAssertEqual(
            CoreUpdater.trustedSHA256(version: "1.14.2", architecture: "arm64"),
            "925c5382eca8492b0150f868a6db20b18290a38700e621724b3703fd453e032d"
        )
        XCTAssertNil(CoreUpdater.trustedSHA256(version: "1.14.0", architecture: "arm64"))
        XCTAssertNil(CoreUpdater.trustedSHA256(version: "1.12.22", architecture: "arm64"))
        XCTAssertNil(CoreUpdater.trustedSHA256(version: "1.14.1", architecture: "arm64"))

        let archive = Data("trusted archive".utf8)
        let digest = CoreArtifactTrust.sha256Hex(archive)
        XCTAssertNoThrow(try CoreUpdater.verifyArchiveIntegrity(archive, expectedSHA256: digest))
        XCTAssertThrowsError(try CoreUpdater.verifyArchiveIntegrity(archive + Data([0]), expectedSHA256: digest))

        let trusted = CoreRelease(
            version: "1.14.2",
            tag: "v1.14.2",
            assetName: "sing-box-1.14.2-darwin-arm64.tar.gz",
            downloadURL: URL(string: "https://github.com/SagerNet/sing-box/releases/download/v1.14.2/sing-box-1.14.2-darwin-arm64.tar.gz")!
        )
        XCTAssertNoThrow(try CoreUpdater.validateTrustedRelease(trusted, architecture: "arm64"))
        XCTAssertThrowsError(try CoreUpdater.validateTrustedRelease(.init(version: trusted.version, tag: "v1.12.22", assetName: trusted.assetName, downloadURL: trusted.downloadURL), architecture: "arm64"))
        XCTAssertThrowsError(try CoreUpdater.validateTrustedRelease(.init(version: trusted.version, tag: trusted.tag, assetName: "payload.tar.gz", downloadURL: trusted.downloadURL), architecture: "arm64"))
        XCTAssertThrowsError(try CoreUpdater.validateTrustedRelease(.init(version: trusted.version, tag: trusted.tag, assetName: trusted.assetName, downloadURL: URL(string: "https://example.com/\(trusted.assetName)")!), architecture: "arm64"))
        XCTAssertThrowsError(try CoreUpdater.validateTrustedRelease(trusted, architecture: "amd64"))

        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "amd64"
        #endif
        let patch141 = try await CoreUpdater.release(version: "1.14.1")
        XCTAssertEqual(patch141.version, "1.14.1")
        XCTAssertNoThrow(try CoreUpdater.validateReleaseIdentity(patch141, architecture: arch))
        let patch142 = try await CoreUpdater.release(version: "1.14.2")
        XCTAssertNoThrow(try CoreUpdater.validateReleaseIdentity(patch142, architecture: arch))
        do {
            _ = try await CoreUpdater.release(version: "1.15.0")
            XCTFail("1.15.x 不应进入当前兼容范围")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("暂未确认兼容"))
        }

        let releaseData = try JSONSerialization.data(withJSONObject: [
            "assets": [[
                "name": "sing-box-1.13.9-darwin-arm64.tar.gz",
                "digest": "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
            ]]
        ])
        XCTAssertEqual(
            try CoreUpdater.officialAssetSHA256(from: releaseData, assetName: "sing-box-1.13.9-darwin-arm64.tar.gz"),
            "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        )
        XCTAssertThrowsError(try CoreUpdater.officialAssetSHA256(from: releaseData, assetName: "other.tar.gz"))

        XCTAssertNoThrow(try CoreUpdater.validateArchiveEntryPaths(["sing-box-1.14.2/", "sing-box-1.14.2/sing-box"]))
        XCTAssertThrowsError(try CoreUpdater.validateArchiveEntryPaths(["../../Library/LaunchDaemons/payload"]))
        XCTAssertThrowsError(try CoreUpdater.validateArchiveEntryPaths(["/tmp/payload"]))
    }

    // MARK: - TUN Install TOCTOU & Staging Cleanup

    func testTunVerifiedCopyAndPrivilegedStagingCleanup() throws {
        try withTemporaryDirectory { root in
            let source = root.appendingPathComponent("source")
            let destination = root.appendingPathComponent("destination")
            let original = Data("trusted".utf8)
            try original.write(to: source)
            let digest = SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(
                try runShell(["-c", TunServiceManager.verifiedCopyCommand(sourcePath: source.path, destinationPath: destination.path, expectedSHA256: digest)]),
                0
            )
            XCTAssertEqual(try Data(contentsOf: destination), original)

            // Reject source modified after digest was bound.
            let tamperedDest = root.appendingPathComponent("tampered-destination")
            try Data("replaced".utf8).write(to: source)
            XCTAssertNotEqual(
                try runShell(["-c", TunServiceManager.verifiedCopyCommand(sourcePath: source.path, destinationPath: tamperedDest.path, expectedSHA256: digest)]),
                0
            )
        }

        // Privileged staging trap cleans directories containing spaces on failure.
        let stagingDir = FileManager.default.temporaryDirectory.appendingPathComponent("TungBox staging \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }
        XCTAssertNotEqual(try runShell(["-c", TunServiceManager.privilegedStagingPrelude(path: stagingDir.path) + "\nfalse"]), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingDir.path))
    }
}
