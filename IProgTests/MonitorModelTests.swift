import XCTest
@testable import IProg

@MainActor
final class MonitorModelTests: XCTestCase {
    private typealias Emit = @Sendable (ProbeEvent) async -> Void

    // Retain the callbacks so the test can deliver a response after cancellation.
    private actor PendingQuery {
        struct Request {
            let emit: Emit
            let finish: CheckedContinuation<Void, Never>
        }

        let requests: AsyncStream<Request>
        private let deliveries: AsyncStream<Request>.Continuation
        private(set) var count = 0

        init() {
            (requests, deliveries) = AsyncStream.makeStream(of: Request.self)
        }

        func run(_ emit: @escaping Emit) async {
            count += 1
            await withCheckedContinuation { finish in deliveries.yield(Request(emit: emit, finish: finish)) }
        }
    }

    func testReopenAndRefreshInvalidateOldIPAndIgnoreLateFailure() async throws {
        let network = PendingQuery()
        let model = MonitorModel { await network.run($0) }
        var requests = network.requests.makeAsyncIterator()
        model.didOpen()
        let first = await requests.next()!
        await first.emit(.success(.google, "203.0.113.1", "日本"))
        let oldTask = model.currentQuery
        model.refresh()
        XCTAssertEqual(model.rows[.google], .loading(previousIP: "203.0.113.1", location: "日本"))
        let second = await requests.next()!
        await second.emit(.success(.domestic, "192.0.2.4", "中国"))
        XCTAssertEqual(model.rows[.domestic], .success(ip: "192.0.2.4", location: "中国"))
        await first.emit(.homepageFailure("旧请求超时"))
        first.finish.resume()
        await oldTask?.value
        XCTAssertTrue(model.isRefreshing)
        XCTAssertNil(model.homepageError)
        await second.emit(.failure(.overseas, "响应过大"))
        await second.emit(.success(.google, "2001:db8::2", ""))
        let latest = model.currentQuery
        second.finish.resume()
        await latest?.value
        XCTAssertFalse(model.isRefreshing)
        XCTAssertEqual(model.rows[.overseas], .failure("响应过大"))
        XCTAssertEqual(model.rows[.google], .success(ip: "2001:db8::2", location: ""))
        model.didOpen()
        let third = await requests.next()!
        XCTAssertEqual(model.rows[.google], .loading(previousIP: "2001:db8::2", location: ""))
        await third.emit(.homepageFailure("首页请求超时"))
        third.finish.resume()
        await model.currentQuery?.value
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertEqual(model.statusText, "检测失败")
    }

    func testNetworkBurstCoalescesAndManualRefreshSupersedesPendingEvent() async {
        let network = PendingQuery()
        var requests = network.requests.makeAsyncIterator()
        let model = MonitorModel { await network.run($0) }
        model.refresh()
        let old = await requests.next()!
        let oldTask = model.currentQuery
        await old.emit(.success(.google, "192.0.2.1", "日本"))
        model.networkChanged()
        let stale = RowState.loading(previousIP: "192.0.2.1", location: "日本")
        XCTAssertEqual(model.rows[.google], stale)
        await old.emit(.success(.google, "192.0.2.2", "日本"))
        old.finish.resume()
        await oldTask?.value
        XCTAssertEqual(model.rows[.google], stale)
        XCTAssertTrue(model.isRefreshing)
        let displaced = model.pendingNetworkChange
        model.networkChanged()
        XCTAssertEqual(displaced?.isCancelled, true)
        let delayed = model.pendingNetworkChange
        await delayed?.value
        let first = await requests.next()!
        let active = model.currentQuery
        first.finish.resume()
        await active?.value
        model.networkChanged()
        let pending = model.pendingNetworkChange
        model.didOpen()
        XCTAssertEqual(pending?.isCancelled, true)
        let manual = await requests.next()!
        await pending?.value
        let count = await network.count
        XCTAssertEqual(count, 3)
        manual.finish.resume()
        await model.currentQuery?.value
    }
}
