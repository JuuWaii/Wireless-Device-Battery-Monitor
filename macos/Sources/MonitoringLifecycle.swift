import AppKit
import CoreGraphics
import Foundation
import IOKit

struct MonitoringLifecycle {
    enum Event: Sendable {
        case lock, unlock, sleep, wake, sessionInactive, sessionActive, screenWake, terminate
    }

    enum Action: Equatable { case none, suspend, recover, stop }
    private enum Suspension: Hashable { case locked, sleeping, inactive }

    private var suspensions: Set<Suspension> = []
    private var needsInventory = false
    private(set) var terminated = false
    var runs: Bool { !terminated && suspensions.isEmpty }
    var hasCurrentInventory: Bool { runs && !needsInventory }
    var isLocked: Bool { suspensions.contains(.locked) }

    mutating func confirmedInventory() {
        if runs { needsInventory = false }
    }

    mutating func apply(_ event: Event) -> Action {
        guard !terminated else { return .none }
        let wasRunning = runs
        switch event {
        case .lock: suspensions.insert(.locked)
        case .unlock: suspensions.remove(.locked)
        case .sleep: suspensions.insert(.sleeping)
        case .wake: suspensions.remove(.sleeping)
        case .sessionInactive: suspensions.insert(.inactive)
        case .sessionActive: suspensions.remove(.inactive)
        case .screenWake: break
        case .terminate:
            terminated = true
            return .stop
        }
        if wasRunning && !runs {
            needsInventory = true
            return .suspend
        }
        guard runs else { return .none }
        switch event {
        case .unlock, .wake, .sessionActive, .screenWake: return .recover
        default: return .none
        }
    }
}

@MainActor
final class MonitoringSessionEvents {
    private var observations: [(NotificationCenter, NSObjectProtocol)] = []

    static func screenLockStatus() -> Bool? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionOnConsoleKey as String] as? Bool == true else { return nil }
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        // The registry property is optional. A missing value never implies unlock.
        return IORegistryEntryCreateCFProperty(root, "IOConsoleLocked" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
    }

    func start(workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
               distributed: NotificationCenter = DistributedNotificationCenter.default(),
               onEvent: @escaping @MainActor @Sendable (MonitoringLifecycle.Event) -> Void) {
        guard observations.isEmpty else { return }
        observe(workspace, NSWorkspace.willSleepNotification, .sleep, onEvent)
        observe(workspace, NSWorkspace.didWakeNotification, .wake, onEvent)
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification, .sessionInactive, onEvent)
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification, .sessionActive, onEvent)
        observe(workspace, NSWorkspace.screensDidWakeNotification, .screenWake, onEvent)

        // LoginWindow broadcasts these screen events. Session and screen wake
        // notifications also handle power and console-session changes.
        observe(distributed, Notification.Name("com.apple.screenIsLocked"), .lock, onEvent)
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked"), .unlock, onEvent)
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ event: MonitoringLifecycle.Event,
                         _ onEvent: @escaping @MainActor @Sendable (MonitoringLifecycle.Event) -> Void) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { onEvent(event) }
        }
        observations.append((center, observer))
    }

    func stop() {
        for (center, observer) in observations { center.removeObserver(observer) }
        observations.removeAll()
    }
}
