import AppKit
import Foundation
import XCTest
@testable import TungBox

// MARK: - HTTP Stubbing

final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    fileprivate static let sessionHeader = "X-TungBox-Mock-Session"
    private static let handlers = LockedValue<[String: Handler]>([:])

    fileprivate static func register(_ handler: @escaping Handler) -> String {
        let token = UUID().uuidString
        handlers.mutate { $0[token] = handler }
        return token
    }

    fileprivate static func unregister(_ token: String) {
        handlers.mutate { _ = $0.removeValue(forKey: token) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let token = request.value(forHTTPHeaderField: Self.sessionHeader),
              let handler = Self.handlers.get()[token] else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class MockURLSessionBox: @unchecked Sendable {
    let session: URLSession
    private let token: String

    init(handler: @escaping MockURLProtocol.Handler) {
        self.token = MockURLProtocol.register(handler)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        config.httpAdditionalHeaders = [MockURLProtocol.sessionHeader: token]
        self.session = URLSession(configuration: config)
    }

    func invalidate() {
        session.invalidateAndCancel()
        MockURLProtocol.unregister(token)
    }

    deinit {
        MockURLProtocol.unregister(token)
    }
}

extension URLSession {
    static func withMock(
        handler: @escaping MockURLProtocol.Handler,
        isolation: isolated (any Actor)? = #isolation,
        _ body: (URLSession) async throws -> Void
    ) async rethrows {
        let box = MockURLSessionBox(handler: handler)
        defer { box.invalidate() }
        try await body(box.session)
    }
}

extension URLRequest {
    func readBodyData() -> Data? {
        if let httpBody { return httpBody }
        guard let stream = httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }

    func readBodyJSON() -> [String: Any]? {
        readBodyData().flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}

func makeHTTPResponse(
    url: URL,
    statusCode: Int,
    headers: [String: String]? = ["Content-Type": "application/json"]
) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers)!
}

// MARK: - Filesystem, UserDefaults & Shell

func withTemporaryDirectory<T>(
    prefix: String = "TungBoxTest",
    create: Bool = true,
    _ body: (URL) throws -> T
) throws -> T {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
    if create {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    defer { try? FileManager.default.removeItem(at: root) }
    return try body(root)
}

func withTemporaryDirectory<T>(
    prefix: String = "TungBoxTest",
    create: Bool = true,
    isolation: isolated (any Actor)? = #isolation,
    _ body: (URL) async throws -> T
) async throws -> T {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
    if create {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    defer { try? FileManager.default.removeItem(at: root) }
    return try await body(root)
}

func withTempStore<T>(prefix: String = "TungBoxStore", _ body: (Store, URL) throws -> T) throws -> T {
    try withTemporaryDirectory(prefix: prefix, create: false) { root in
        try body(Store(baseURL: root), root)
    }
}

func withTempStore<T>(
    prefix: String = "TungBoxStore",
    isolation: isolated (any Actor)? = #isolation,
    _ body: (Store, URL) async throws -> T
) async throws -> T {
    try await withTemporaryDirectory(prefix: prefix, create: false) { root in
        try await body(Store(baseURL: root), root)
    }
}

func withIsolatedDefaults<T>(
    prefix: String = "TungBoxTests",
    _ body: (UserDefaults, String) throws -> T
) throws -> T {
    let suite = "\(prefix).\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    return try body(defaults, suite)
}

func runShell(_ arguments: [String]) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

// MARK: - JSON Helpers

func parseJSONObject(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
    try XCTUnwrap(ConfigCodec.parseObject(from: text), "Expected valid JSON object", file: file, line: line)
}

func assertJSONEqual(
    _ lhs: Any?,
    _ rhs: Any?,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    switch (lhs, rhs) {
    case let (l as [String: Any], r as [String: Any]):
        XCTAssertTrue(NSDictionary(dictionary: l).isEqual(to: r), message(), file: file, line: line)
    case let (l as [Any], r as [Any]):
        XCTAssertTrue(NSArray(array: l).isEqual(to: r), message(), file: file, line: line)
    case (nil, nil):
        break
    default:
        XCTFail("JSON values differ or have incompatible types: \(message())", file: file, line: line)
    }
}

// MARK: - Concurrency Gate

struct AsyncGate: Sendable {
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init() {
        (stream, continuation) = AsyncStream<Void>.makeStream()
    }

    func signal() {
        continuation.yield(())
        continuation.finish()
    }

    func wait() async {
        var iterator = stream.makeAsyncIterator()
        _ = await iterator.next()
    }
}

// MARK: - AppKit UI Helpers

@MainActor
func withAppearance<T>(isDark: Bool, schemeIndex: Int? = nil, _ body: () throws -> T) rethrows -> T {
    let previousDark = MD3.isDark
    let previousScheme = MD3.currentSchemeIndex
    MD3.isDark = isDark
    if let schemeIndex { MD3.currentSchemeIndex = schemeIndex }
    defer {
        MD3.isDark = previousDark
        MD3.currentSchemeIndex = previousScheme
    }
    return try body()
}

@MainActor
func withOffscreenWindow<T>(
    size: NSSize,
    styleMask: NSWindow.StyleMask = [.borderless],
    _ body: (NSWindow) throws -> T
) rethrows -> T {
    _ = NSApplication.shared
    let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: size),
        styleMask: styleMask,
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    defer {
        window.contentView = nil
        window.delegate = nil
        window.close()
    }
    return try body(window)
}

@MainActor
func descendants(of root: NSView) -> [NSView] {
    root.subviews + root.subviews.flatMap { descendants(of: $0) }
}

func makeMouseEvent(
    type: NSEvent.EventType = .leftMouseDown,
    at point: NSPoint = .zero,
    windowNumber: Int = 0
) throws -> NSEvent {
    try XCTUnwrap(NSEvent.mouseEvent(
        with: type,
        location: point,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: windowNumber,
        context: nil,
        eventNumber: 0,
        clickCount: 1,
        pressure: 1
    ))
}

@MainActor
final class TestActionRecorder: NSObject {
    var count = 0
    weak var lastSender: AnyObject?

    @objc func record(_ sender: AnyObject?) {
        count += 1
        lastSender = sender
    }
}
