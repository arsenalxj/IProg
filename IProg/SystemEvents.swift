import AppKit
import Network
import SystemConfiguration

@MainActor
protocol SystemEventSource {
    func start(onNetworkChange: @escaping @MainActor () -> Void, onWake: @escaping @MainActor () -> Void)
    func stop()
}

struct ChangeBaseline<Value: Equatable> {
    private var previous: Value?

    mutating func changed(to value: Value) -> Bool {
        let changed = previous.map { $0 != value } ?? false
        previous = value
        return changed
    }
}

@MainActor
final class MacSystemEvents: SystemEventSource {
    private let proxyKey = "State:/Network/Global/Proxies" as CFString
    private var monitor: NWPathMonitor?
    private var store: SCDynamicStore?
    private var wakeObserver: NSObjectProtocol?
    private var paths = ChangeBaseline<NWPath>()
    private var proxies = ChangeBaseline<NSDictionary>()
    private var onNetworkChange: (@MainActor () -> Void)?

    func start(onNetworkChange: @escaping @MainActor () -> Void, onWake: @escaping @MainActor () -> Void) {
        self.onNetworkChange = onNetworkChange
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated {
                guard let self, self.paths.changed(to: path) else { return }
                self.onNetworkChange?()
            }
        }
        monitor.start(queue: .main)

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { onWake() }
        }

        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                            retain: nil, release: nil, copyDescription: nil)
        guard let store = SCDynamicStoreCreate(nil, "IProg" as CFString, proxyStoreChanged, &context),
              SCDynamicStoreSetNotificationKeys(store, [proxyKey] as CFArray, nil),
              SCDynamicStoreSetDispatchQueue(store, .main) else { return }
        self.store = store
        readProxies(from: store)
    }

    fileprivate func readProxies(from store: SCDynamicStore) {
        let configuration = SCDynamicStoreCopyValue(store, proxyKey) as? NSDictionary ?? [:]
        if proxies.changed(to: configuration) { onNetworkChange?() }
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
        store = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        onNetworkChange = nil
    }
}

private func proxyStoreChanged(_ store: SCDynamicStore, _ keys: CFArray, _ info: UnsafeMutableRawPointer?) {
    guard let info else { return }
    MainActor.assumeIsolated {
        Unmanaged<MacSystemEvents>.fromOpaque(info).takeUnretainedValue().readProxies(from: store)
    }
}
