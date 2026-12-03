import Foundation
import Observation

enum ProbeRowID: Int, CaseIterable, Sendable {
    case domestic, overseas, google
}

enum ProbeEvent: Sendable {
    case success(ProbeRowID, String, String)
    case failure(ProbeRowID, String)
    case homepageFailure(String)
}

enum RowState: Equatable {
    case empty
    case loading(previousIP: String?, location: String)
    case success(ip: String, location: String)
    case failure(String)

    var loadingState: RowState {
        switch self {
        case let .success(ip, location): return .loading(previousIP: ip, location: location)
        case .loading: return self
        case .empty, .failure: return .loading(previousIP: nil, location: "")
        }
    }
}

@MainActor @Observable
final class MonitorModel {
    typealias Query = @Sendable (@escaping @Sendable (ProbeEvent) async -> Void) async -> Void

    private(set) var rows: [ProbeRowID: RowState] = [:]
    private(set) var homepageError: String?
    private(set) var openCount = 0
    private(set) var isRefreshing = false
    private var lastDetection: Date?
    @ObservationIgnored private let query: Query
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private(set) var pendingNetworkChange: Task<Void, Never>?
    @ObservationIgnored private(set) var currentQuery: Task<Void, Never>?

    init(query: @escaping Query = { emit in await ProbeClient().run(emit) }) {
        self.query = query
    }

    var statusText: String {
        if homepageError != nil { return "检测失败" }
        let time = lastDetection?.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
        if isRefreshing { return time.map { "正在刷新（上次 \($0)）" } ?? "正在刷新…" }
        return time.map { "更新于 \($0)" } ?? "未获取"
    }

    func didOpen() {
        openCount += 1
        refresh()
    }

    func networkChanged() {
        if pendingNetworkChange == nil { invalidateResults() }
        pendingNetworkChange?.cancel()
        pendingNetworkChange = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            self?.startQuery()
        }
    }

    func refresh() {
        pendingNetworkChange?.cancel()
        invalidateResults()
        startQuery()
    }

    private func invalidateResults() {
        generation += 1
        currentQuery?.cancel()
        isRefreshing = true
        homepageError = nil
        for row in ProbeRowID.allCases {
            rows[row] = (rows[row] ?? .empty).loadingState
        }
    }

    private func startQuery() {
        pendingNetworkChange = nil
        let id = generation
        currentQuery = Task { [weak self, query] in
            guard !Task.isCancelled else { return }
            await query { [weak self] event in await self?.receive(event, generation: id) }
            guard let self, self.generation == id else { return }
            self.isRefreshing = false
            self.lastDetection = self.homepageError == nil ? .now : nil
            self.currentQuery = nil
        }
    }

    private func receive(_ event: ProbeEvent, generation id: Int) {
        guard id == generation else { return }
        switch event {
        case let .success(row, ip, location): rows[row] = .success(ip: ip, location: location)
        case let .failure(row, reason): rows[row] = .failure(reason)
        case let .homepageFailure(reason):
            homepageError = reason
            rows.removeAll(keepingCapacity: true)
        }
    }
}
