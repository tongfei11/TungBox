import Foundation
import SystemConfiguration

/// Watches macOS SCDynamicStore global & physical-interface IPv4/IPv6 state so TUN can
/// rebind immediately when physical interfaces switch, reconnect, or change gateway/IP.
final class TunPhysicalNetworkMonitor {
    private final class CallbackBox: @unchecked Sendable {
        let onRelevantChange: @Sendable () -> Void

        init(onRelevantChange: @escaping @Sendable () -> Void) {
            self.onRelevantChange = onRelevantChange
        }
    }

    private let queue = DispatchQueue(label: "com.tungbox.tun.network-monitor", qos: .utility)
    private var dynamicStore: SCDynamicStore?
    private let onRelevantChange: @Sendable () -> Void

    init(onRelevantChange: @escaping @Sendable () -> Void) {
        self.onRelevantChange = onRelevantChange
    }

    func start() {
        guard dynamicStore == nil else { return }
        let box = CallbackBox(onRelevantChange: onRelevantChange)
        let store: SCDynamicStore? = withExtendedLifetime(box) {
            var context = SCDynamicStoreContext(
                version: 0,
                info: Unmanaged.passUnretained(box).toOpaque(),
                retain: { info in
                    UnsafeRawPointer(Unmanaged<CallbackBox>.fromOpaque(info).retain().toOpaque())
                },
                release: { info in
                    Unmanaged<CallbackBox>.fromOpaque(info).release()
                },
                copyDescription: nil
            )
            let callback: SCDynamicStoreCallBack = { _, changedKeys, info in
                guard let info else { return }
                let callbackBox = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
                let keys = (changedKeys as NSArray?)?.compactMap { $0 as? String } ?? []
                guard TunPhysicalRouteSelector.shouldNotifyDynamicStoreKeys(keys) else { return }
                callbackBox.onRelevantChange()
            }
            return SCDynamicStoreCreate(nil, "com.tung.tungbox.tun-network-monitor" as CFString, callback, &context)
        }
        guard let store else { return }

        let exactKeys = [
            "State:/Network/Global/IPv4",
            "State:/Network/Global/IPv6"
        ] as CFArray
        let patterns = [
            "State:/Network/Interface/[^/]+/IPv4",
            "State:/Network/Interface/[^/]+/IPv6"
        ] as CFArray

        guard SCDynamicStoreSetNotificationKeys(store, exactKeys, patterns),
              SCDynamicStoreSetDispatchQueue(store, queue) else {
            SCDynamicStoreSetDispatchQueue(store, nil)
            return
        }
        dynamicStore = store
    }

    func stop() {
        guard let store = dynamicStore else { return }
        SCDynamicStoreSetDispatchQueue(store, nil)
        dynamicStore = nil
    }

    deinit {
        stop()
    }
}
