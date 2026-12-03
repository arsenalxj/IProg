import CoreFoundation
import Darwin
import Foundation
import OSLog

struct ProbeClient: Sendable {
    var homepage = URL(string: "https://ip111.cn/")!
    var timeout: TimeInterval = 10
    var configuration: @Sendable () -> URLSessionConfiguration = { .ephemeral }

    func run(_ emit: @escaping @Sendable (ProbeEvent) async -> Void) async {
        let config = configuration()
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForResource = timeout
        let round = ProbeRound(configuration: config, timeout: timeout)
        await withTaskCancellationHandler {
            defer { if !Task.isCancelled { round.session.finishTasksAndInvalidate() } }
            do {
                let page = try await round.load(homepage)
                let home = try Homepage(page)
                try Task.checkCancellation()
                await emit(home.domestic.map { .success(.domestic, $0.ip, $0.location) }
                           ?? .failure(.domestic, ProbeFailure.structure.reason))
                await withTaskGroup(of: Void.self) { group in
                    for (id, url) in home.frames {
                        group.addTask {
                            do {
                                try Task.checkCancellation()
                                guard let url else { throw ProbeFailure.structure }
                                let child = try await round.load(url, referer: page.url)
                                let document = try child.document()
                                let body = (try? document.nodes(forXPath: "//*[local-name()='body']").first) ?? document.rootElement()
                                guard let body, let result = IPResult(body) else { throw ProbeFailure.noIP }
                                try Task.checkCancellation()
                                await emit(.success(id, result.ip, result.location))
                            } catch {
                                if !Task.isCancelled { await emit(.failure(id, ProbeFailure.describe(error))) }
                            }
                        }
                    }
                }
            } catch {
                if !Task.isCancelled { await emit(.homepageFailure(ProbeFailure.describe(error))) }
            }
        } onCancel: {
            round.cancel()
        }
    }
}

private enum ProbeFailure: Error {
    case scheme, oversized, timeout, structure, noIP, invalidResponse, encoding, http(Int)

    var reason: String {
        switch self {
        case .scheme: return "协议不支持"
        case .oversized: return "响应过大"
        case .timeout: return "请求超时"
        case .structure: return "页面结构已变化"
        case .noIP: return "未识别到 IP"
        case .invalidResponse: return "响应无效"
        case .encoding: return "页面编码无法识别"
        case .http(let status): return "HTTP \(status)"
        }
    }

    static func describe(_ error: Error) -> String {
        if let failure = error as? Self { return failure.reason }
        guard let failure = error as? URLError else { return "页面解析失败" }
        switch failure.code {
        case .timedOut: return Self.timeout.reason
        case .cannotConnectToHost: return "无法连接服务器"
        case .cannotFindHost, .dnsLookupFailed: return "域名解析失败"
        case .notConnectedToInternet: return "网络未连接"
        case .networkConnectionLost: return "网络连接中断"
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
             .clientCertificateRejected, .clientCertificateRequired: return "TLS 连接失败"
        case .cancelled: return "请求已取消"
        default: return "网络请求失败（\(failure.errorCode)）"
        }
    }
}

private struct ProbeRound: Sendable {
    let session: URLSession
    private let receiver: StreamReceiver

    init(configuration: URLSessionConfiguration, timeout: TimeInterval) {
        receiver = StreamReceiver(timeout: timeout)
        let callbacks = OperationQueue()
        callbacks.maxConcurrentOperationCount = 1
        callbacks.underlyingQueue = receiver.queue
        session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: callbacks)
    }

    func load(_ url: URL, referer: URL? = nil) async throws -> ProbePage {
        guard url.scheme?.lowercased() == "https" else { throw ProbeFailure.scheme }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue(referer?.absoluteString, forHTTPHeaderField: "Referer")
        let get = request
        return try await withCheckedThrowingContinuation { continuation in
            receiver.queue.async { receiver.start(session, get, continuation) }
        }
    }

    func cancel() {
        receiver.queue.async {
            receiver.cancelled = true
            session.invalidateAndCancel()
        }
    }
}

// Registration, delegate callbacks, cancellation and deadlines all run on the same serial queue.
private final class StreamReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "IProg.probe.stream")
    var cancelled = false
    private let timeout: TimeInterval
    private static let limit = 256 * 1024
    private static let logger = Logger(subsystem: "IProg", category: "Probe")
    private var pending: [Int: Transfer] = [:]

    private final class Transfer {
        let continuation: CheckedContinuation<ProbePage, Error>
        var data = Data()
        var response: HTTPURLResponse?
        var failure: ProbeFailure?
        var deadline: DispatchWorkItem?

        init(_ continuation: CheckedContinuation<ProbePage, Error>) { self.continuation = continuation }

        func stop(_ task: URLSessionTask, _ reason: ProbeFailure) {
            guard failure == nil else { return }
            failure = reason
            task.cancel()
        }
    }

    init(timeout: TimeInterval) { self.timeout = timeout }

    func start(_ session: URLSession, _ request: URLRequest, _ continuation: CheckedContinuation<ProbePage, Error>) {
        guard !cancelled else { continuation.resume(throwing: CancellationError()); return }
        let task = session.dataTask(with: request)
        let transfer = Transfer(continuation)
        pending[task.taskIdentifier] = transfer
        let deadline = DispatchWorkItem { [weak transfer, weak task] in
            if let task { transfer?.stop(task, .timeout) }
        }
        transfer.deadline = deadline
        queue.asyncAfter(deadline: .now() + timeout, execute: deadline)
        task.resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard request.url?.scheme?.lowercased() == "https" else {
            pending[task.taskIdentifier]?.stop(task, .scheme)
            completionHandler(nil)
            return
        }
        var next = request
        for header in ["Referer", "User-Agent"] {
            next.setValue(task.originalRequest?.value(forHTTPHeaderField: header), forHTTPHeaderField: header)
        }
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let transfer = pending[dataTask.taskIdentifier] else { completionHandler(.cancel); return }
        guard let http = response as? HTTPURLResponse, let url = http.url else {
            transfer.stop(dataTask, .invalidResponse)
            completionHandler(.cancel)
            return
        }
        Self.logger.debug("最终响应 \(url.absoluteString, privacy: .private) HTTP \(http.statusCode)")
        let failure: ProbeFailure?
        if url.scheme?.lowercased() != "https" { failure = .scheme }
        else if http.statusCode != 200 { failure = .http(http.statusCode) }
        else if http.expectedContentLength > Self.limit { failure = .oversized }
        else { failure = nil }
        if let failure {
            transfer.stop(dataTask, failure)
            completionHandler(.cancel)
            return
        }
        transfer.response = http
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let transfer = pending[dataTask.taskIdentifier], transfer.failure == nil else { return }
        guard data.count <= Self.limit - transfer.data.count else { transfer.stop(dataTask, .oversized); return }
        transfer.data.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let transfer = pending.removeValue(forKey: task.taskIdentifier) else { return }
        transfer.deadline?.cancel()
        if let failure = transfer.failure { transfer.continuation.resume(throwing: failure) }
        else if let error { transfer.continuation.resume(throwing: error) }
        else if let response = transfer.response, let url = response.url {
            transfer.continuation.resume(returning: ProbePage(url: url, charset: response.textEncodingName, data: transfer.data))
        } else { transfer.continuation.resume(throwing: ProbeFailure.invalidResponse) }
    }
}

private struct ProbePage {
    let url: URL
    let charset: String?
    let data: Data

    func document() throws -> XMLDocument {
        var encodings: [String.Encoding] = []
        if let charset {
            let cf = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            if cf != kCFStringEncodingInvalidId { encodings.append(String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))) }
        }
        encodings.append(.utf8)
        encodings.append(String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))))
        guard let html = encodings.lazy.compactMap({ String(data: data, encoding: $0) }).first else { throw ProbeFailure.encoding }
        // Foundation's HTML tidy parser needs the HTTP-style charset declaration even after decoding.
        guard html.range(of: "<!ENTITY", options: .caseInsensitive) == nil else { throw ProbeFailure.structure }
        var utf8 = Data("<meta http-equiv='Content-Type' content='text/html; charset=utf-8'>".utf8)
        utf8.append(contentsOf: html.utf8)
        return try XMLDocument(data: utf8, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
    }
}

private struct Homepage {
    let domestic: IPResult?
    let frames: [(ProbeRowID, URL?)]

    init(_ page: ProbePage) throws {
        let document = try page.document()
        func card(_ title: String) throws -> XMLNode? {
            guard let heading = try document.nodes(forXPath: "//*[normalize-space(text())='\(title)']").first else { return nil }
            return try heading.nodes(forXPath: "ancestor::*[contains(concat(' ', normalize-space(@class), ' '), ' card ')][1]").first ?? heading.parent
        }
        func frame(_ title: String) throws -> URL? {
            guard let card = try card(title),
                  let src = try card.nodes(forXPath: ".//*[local-name()='iframe']/@src").first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !src.isEmpty else { return nil }
            return URL(string: src, relativeTo: page.url)?.absoluteURL
        }
        domestic = try card("从国内测试").flatMap(IPResult.init)
        frames = [(.overseas, try frame("从国外测试")), (.google, try frame("从谷歌测试"))]
    }
}

private struct IPResult {
    let ip: String
    let location: String

    init?(_ container: XMLNode) {
        var text = ""
        func collect(_ node: XMLNode) {
            if node.kind == .text { text += node.stringValue ?? ""; return }
            guard node.kind == .element else { return }
            let name = node.localName?.lowercased() ?? ""
            switch name {
            case "head", "script", "style", "iframe", "noscript", "footer": return
            case "br": text.append("\n"); return
            default: break
            }
            let block = name == "div" || name == "p" || name == "body" || name == "section"
            if block { text.append("\n") }
            for child in node.children ?? [] { collect(child) }
            if block { text.append("\n") }
        }
        collect(container)
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        func address(_ line: String) -> String? {
            for token in line.split(whereSeparator: { $0.isWhitespace || "[]()（）,，：".contains($0) }) {
                guard token.utf8.count <= 45, token.contains(":") || token.contains("."), !token.utf8.contains(0) else { continue }
                let candidate = String(token)
                var v4 = in_addr()
                var v6 = in6_addr()
                if inet_pton(AF_INET, candidate, &v4) == 1 || inet_pton(AF_INET6, candidate, &v6) == 1 { return candidate }
            }
            return nil
        }
        for (index, line) in lines.enumerated() {
            guard let found = address(line) else { continue }
            ip = found
            let next = lines.indices.contains(index + 1) ? lines[index + 1] : ""
            location = next.contains("您访问") || next.contains("所使用的IP") || address(next) != nil ? "" : next
            return
        }
        return nil
    }
}
