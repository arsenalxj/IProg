import CoreFoundation
import Foundation
import XCTest
@testable import IProg

private final class ProbeProtocol: URLProtocol {
    typealias Handler = (ProbeProtocol) -> Void
    private static let lock = NSLock()
    private static var handlers: [String: Handler] = [:]
    var onStop: (() -> Void)?

    static func install(_ host: String, _ handler: @escaping Handler) {
        lock.withLock { handlers[host] = handler }
    }

    static func remove(_ host: String) {
        lock.withLock { handlers[host] = nil }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let handler = Self.lock.withLock { Self.handlers[request.url?.host ?? ""] }
        guard let handler else { fail(.cannotFindHost); return }
        handler(self)
    }
    override func stopLoading() { onStop?() }

    func fail(_ error: URLError.Code) { client?.urlProtocol(self, didFailWithError: URLError(error)) }

    func begin(status: Int = 200, charset: String? = nil, length: Int? = nil, url: URL? = nil) {
        var fields = ["Content-Type": "text/html" + (charset.map { "; charset=\($0)" } ?? "")]
        if let length { fields["Content-Length"] = String(length) }
        let response = HTTPURLResponse(url: url ?? request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }

    func send(_ data: Data) { client?.urlProtocol(self, didLoad: data) }
    func finish() { client?.urlProtocolDidFinishLoading(self) }

    func html(_ text: String, charset: String? = "utf-8", encoding: String.Encoding = .utf8, url: URL? = nil) {
        begin(charset: charset, url: url)
        send(text.data(using: encoding)!)
        finish()
    }

    func redirect(to target: URL) {
        let response = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1",
                                       headerFields: ["Location": target.absoluteString])!
        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
    }
}

private enum Observed: Equatable {
    case success(ProbeRowID, String, String)
    case failure(ProbeRowID, String)
    case homepageFailure(String)

    init(_ event: ProbeEvent) {
        switch event {
        case let .success(row, ip, location): self = .success(row, ip, location)
        case let .failure(row, message): self = .failure(row, message)
        case let .homepageFailure(message): self = .homepageFailure(message)
        }
    }
}

private actor EventLog {
    private(set) var events: [Observed] = []
    func record(_ event: ProbeEvent) { events.append(Observed(event)) }
}

// Anonymized IP111 markup. Keep the three titles, result paragraphs and iframe nesting from the site.
private func home(_ domestic: String = "<p>192.0.2.8<br/>中国 佛山市</p>", overseas: String? = "child", google: String? = "/google") -> String {
    func frame(_ src: String?) -> String { src.map { "<p><iframe src='\($0)' width='100%'></iframe></p>" } ?? "" }
    return """
    <!doctype html><html lang="zh"><head><meta charset="UTF-8"></head><body>
    <div class="card-deck mb-3 text-center">
      <div class="card mb-4 shadow-sm"><div class="card-header">从谷歌测试</div>
        <div class="card-body">\(frame(google))</div></div>
      <div class="card mb-4 shadow-sm"><div class="card-header">从国内测试</div>
        <div class="card-body">\(domestic)<p>这是您访问国内网站所使用的IP</p></div></div>
      <div class="card mb-4 shadow-sm"><div class="card-header">从国外测试</div>
        <div class="card-body">\(frame(overseas))</div></div>
    </div></body></html>
    """
}

final class ProbeTests: XCTestCase {
    private func client(timeout: TimeInterval = 2, handler: @escaping ProbeProtocol.Handler) -> ProbeClient {
        let host = "\(UUID().uuidString.lowercased()).invalid"
        ProbeProtocol.install(host, handler)
        addTeardownBlock { ProbeProtocol.remove(host) }
        return ProbeClient(homepage: URL(string: "https://\(host)/index.html")!, timeout: timeout) {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [ProbeProtocol.self]
            return config
        }
    }

    private func events(_ client: ProbeClient) async -> [Observed] {
        let log = EventLog()
        await client.run { await log.record($0) }
        return await log.events
    }

    func testCardsByTitleRelativeToFinalURLAndRequestHeaders() async {
        let long = "2001:0db8:1234:5678:90ab:cdef:1234:5678"
        let client = client { route in
            let url = route.request.url!
            let finalURL = URL(string: "/region/index.html", relativeTo: url)!.absoluteURL
            if url.path == "/index.html" { route.html(home(), url: finalURL); return }
            XCTAssertEqual(route.request.httpMethod, "GET")
            XCTAssertEqual(route.request.value(forHTTPHeaderField: "Referer"), finalURL.absoluteString)
            XCTAssertTrue(route.request.value(forHTTPHeaderField: "User-Agent")?.contains("Mozilla/") == true)
            switch url.path {
            case "/region/child": route.html("<div>999.1.1.1<br/>\(long)<br/>加拿大</div>")
            case "/google": route.html("2001:db8::1<br/>英国")
            default: XCTFail("意外的子页路径 \(url.path)"); route.fail(.badURL)
            }
        }
        let results = await events(client)
        XCTAssertEqual(results.first, .success(.domestic, "192.0.2.8", "中国 佛山市"))
        XCTAssertTrue(results.contains(.success(.overseas, long, "加拿大")))
        XCTAssertTrue(results.contains(.success(.google, "2001:db8::1", "英国")))
        XCTAssertEqual(results.count, 3)
    }

    func testDeclaredCharsetThenUTF8AndGB18030Fallback() async {
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let client = client { route in
            switch route.request.url!.path {
            case "/index.html": route.html(home(), charset: nil)
            case "/child": route.html("<p>192.0.2.2<br/>日本 东京</p>", charset: nil, encoding: gb)
            default: route.html("<body>192.0.2.3<br/>Montréal</body>", charset: "iso-8859-1", encoding: .isoLatin1)
            }
        }
        let results = await events(client)
        XCTAssertTrue(results.contains(.success(.domestic, "192.0.2.8", "中国 佛山市")))
        XCTAssertTrue(results.contains(.success(.overseas, "192.0.2.2", "日本 东京")))
        XCTAssertTrue(results.contains(.success(.google, "192.0.2.3", "Montréal")))
    }

    func testMissingLocationFrameAndInvalidIPAreIndependent() async {
        let client = client { route in
            if route.request.url!.path == "/index.html" { route.html(home("<div>192.0.2.99</div>", overseas: nil)) }
            else { route.html("<body><script>192.0.2.1</script><!-- 192.0.2.2 --><div>256.0.0.1<br>2001:::1</div></body>") }
        }
        let results = await events(client)
        XCTAssertTrue(results.contains(.success(.domestic, "192.0.2.99", "")))
        XCTAssertTrue(results.contains(.failure(.overseas, "页面结构已变化")))
        XCTAssertTrue(results.contains(.failure(.google, "未识别到 IP")))
    }

    func testInitialSchemeMustBeHTTPSForHomeAndChildren() async {
        var insecure = client { _ in XCTFail("首页不应发出请求") }
        insecure.homepage = URL(string: "http://insecure.invalid/")!
        let rejected = await events(insecure)
        XCTAssertEqual(rejected, [.homepageFailure("协议不支持")])

        let child = client { route in
            XCTAssertEqual(route.request.url?.scheme, "https")
            if route.request.url!.path == "/index.html" { route.html(home("", overseas: "http://insecure.invalid/")) }
            else { route.begin(status: 403); route.finish() }
        }
        let results = await events(child)
        XCTAssertTrue(results.contains(.failure(.domestic, "页面结构已变化")))
        XCTAssertTrue(results.contains(.failure(.overseas, "协议不支持")))
        XCTAssertTrue(results.contains(.failure(.google, "HTTP 403")))
    }

    func testHomepageAndChildRejectInsecureRedirects() async {
        let target = URL(string: "http://insecure.invalid/")!
        let homepage = client { $0.redirect(to: target) }
        let rejected = await events(homepage)
        XCTAssertEqual(rejected, [.homepageFailure("协议不支持")])

        let child = client { route in
            switch route.request.url!.path {
            case "/index.html": route.html(home())
            case "/child": route.redirect(to: target)
            default: route.fail(.serverCertificateUntrusted)
            }
        }
        let results = await events(child)
        XCTAssertTrue(results.contains(.failure(.overseas, "协议不支持")))
        XCTAssertTrue(results.contains(.failure(.google, "TLS 连接失败")))
    }

    func testChunkedOversizeCancelsOnlyThatChildAndExactLimitSucceeds() async {
        let limit = 256 * 1024
        let stopped = expectation(description: "超限后关闭数据流")
        let client = client { route in
            switch route.request.url!.path {
            case "/index.html": route.html(home())
            case "/child":
                route.onStop = { stopped.fulfill() }
                route.begin()
                route.send(Data(repeating: 32, count: limit / 2))
                route.send(Data(repeating: 32, count: limit / 2 + 1))
            default:
                route.begin()
                let result = Data("<p>192.0.2.7</p>".utf8)
                route.send(result)
                route.send(Data(repeating: 32, count: limit - result.count))
                route.finish()
            }
        }
        let results = await events(client)
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertTrue(results.contains(.failure(.overseas, "响应过大")))
        XCTAssertTrue(results.contains(.success(.google, "192.0.2.7", "")))
        XCTAssertEqual(results.count, 3)
    }

    func testOversizedHomepageAndBlockedHomepageReportOneCause() async {
        let oversized = client { $0.begin(length: 256 * 1024 + 1) }
        let refused = client { $0.fail(.cannotConnectToHost) }
        let oversizeResult = await events(oversized)
        let refusedResult = await events(refused)
        XCTAssertEqual(oversizeResult, [.homepageFailure("响应过大")])
        XCTAssertEqual(refusedResult, [.homepageFailure("无法连接服务器")])
    }

    func testDeadlineStopsAnUnfinishedStreamAndReportsTimeout() async {
        let stopped = expectation(description: "到总时限时取消任务")
        let client = client(timeout: 0.2) { route in
            route.onStop = { stopped.fulfill() }
            route.begin()
            route.send(Data("<div>".utf8))
        }
        let results = await events(client)
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertEqual(results, [.homepageFailure("请求超时")])
    }

    func testChildrenRunIndependentlyAndParentCancellationStopsPendingRequest() async {
        let started = expectation(description: "国外栏已开始接收")
        let stopped = expectation(description: "取消轮次时终止国外栏请求")
        let google = expectation(description: "谷歌栏在国外栏未完成时已发布")
        let client = client(timeout: 10) { route in
            switch route.request.url!.path {
            case "/index.html": route.html(home())
            case "/child":
                route.onStop = { stopped.fulfill() }
                route.begin()
                started.fulfill()
            default: route.html("<div>192.0.2.5</div>")
            }
        }
        let log = EventLog()
        let run = Task {
            await client.run { event in
                await log.record(event)
                if case .success(.google, _, _) = event { google.fulfill() }
            }
        }
        await fulfillment(of: [started, google], timeout: 2)
        run.cancel()
        await run.value
        await fulfillment(of: [stopped], timeout: 2)
        let results = await log.events
        XCTAssertEqual(results, [.success(.domestic, "192.0.2.8", "中国 佛山市"), .success(.google, "192.0.2.5", "")])
    }
}
