public import Foundation
import Macros
import Substrate

#if canImport(AppKit)
    import AppKit
#endif

#if canImport(Darwin)
    import CoreFoundation
#endif

@MemberwiseInit
public struct Notice: Sendable, Equatable {
    public var reason: Int?
    public var keyNames: [String] = []
    public var volumeURL: URL?
    public var objectID: ObjectIdentifier?
}

extension Notice {
    public static let keyNamesUserInfoKey = "keyNames"

    init(_ notification: Notification) {
        var volume: URL?
        #if canImport(AppKit)
            volume = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
        #endif
        self.init(
            reason: notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int,
            keyNames: notification.userInfo?[Self.keyNamesUserInfoKey] as? [String] ?? [],
            volumeURL: volume,
            objectID: (notification.object as? AnyObject).map(ObjectIdentifier.init),
        )
    }

    var userInfo: [AnyHashable: Any] {
        var info: [AnyHashable: Any] = [:]
        if let reason { info[NSUbiquitousKeyValueStoreChangeReasonKey] = reason }
        if !keyNames.isEmpty { info[Self.keyNamesUserInfoKey] = keyNames }
        #if canImport(AppKit)
            if let volumeURL { info[NSWorkspace.volumeURLUserInfoKey] = volumeURL }
        #endif
        return info
    }

    func notification(named name: Notification.Name) -> Notification {
        Notification(name: name, object: nil, userInfo: userInfo)
    }
}

@MemberwiseInit(access: "internal")
public final class NoticeObservation {
    private let cancel: () -> Void

    deinit { cancel() }
}

public enum Doorbell: String, CaseIterable, Sendable {
    case stdKitExecution = "stdKitExecution"
    case lookExtension = "lookExtension"
    case finderExtension = "finderExtension"
    case fileExtension = "fileExtension"
    case browserExtension = "browserExtension"
    case tunables = "tunables"
    case log = "log"
    case diagnostics = "diagnostics"
    case security = "security"

    #if canImport(Darwin)
        private var name: CFNotificationName {
            CFNotificationName("dev.rebis.transform.prefs.\(rawValue).changed" as CFString)
        }
    #endif

    public func post() {
        Log.shared.meters.counter("doorbell.\(rawValue).post").increment()
        #if canImport(Darwin)
            CFNotificationCenterPostNotification(
                CFNotificationCenterGetDarwinNotifyCenter(),
                name,
                nil,
                nil,
                true,
            )
        #endif
    }
}

extension Doorbell {
    static func ringing(forKeyNames names: [String]) -> [Doorbell] {
        var seen = Set<Doorbell>()
        var bells: [Doorbell] = []
        for name in names {
            let namespace = name.prefix { $0 != "-" && $0 != "." }
            guard let bell = Doorbell(rawValue: String(namespace)), seen.insert(bell).inserted else { continue }

            bells.append(bell)
        }
        return bells
    }
}

extension Doorbell {
    public final class Observer: Sendable {
        private let doorbell: Doorbell
        private let callback: @MainActor @Sendable () -> Void

        public init(_ doorbell: Doorbell, callback: @escaping @MainActor @Sendable () -> Void) {
            self.doorbell = doorbell
            self.callback = callback
            #if canImport(Darwin)
                unsafe CFNotificationCenterAddObserver(
                    CFNotificationCenterGetDarwinNotifyCenter(),
                    Unmanaged.passUnretained(self).toOpaque(),
                    { _, observer, _, _, _ in
                        unsafe observer.map {
                            unsafe Unmanaged<Observer>.fromOpaque($0).takeUnretainedValue().ring()
                        }
                    },
                    doorbell.name.rawValue,
                    nil,
                    .deliverImmediately,
                )
            #endif
        }

        deinit {
            #if canImport(Darwin)
                unsafe CFNotificationCenterRemoveEveryObserver(
                    CFNotificationCenterGetDarwinNotifyCenter(),
                    Unmanaged.passUnretained(self).toOpaque(),
                )
            #endif
        }

        fileprivate func ring() {
            Log.shared.meters.counter("doorbell.\(doorbell.rawValue).ring").increment()
            FireAndForget.onMain { self.callback() }
        }
    }
}

public enum Notices {}

extension Notices {
    public struct Kind: Sendable, Hashable {
        public let name: Notification.Name
        fileprivate let center: Center
        fileprivate let bridge: Bridge

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.name == rhs.name
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(name)
        }
    }
}

extension Notices {
    enum Center: Sendable {
        case application

        #if canImport(AppKit)
            case workspace
        #endif

        var notificationCenter: NotificationCenter {
            switch self {
            case .application:
                .default

            #if canImport(AppKit)
                case .workspace:
                    NSWorkspace.shared.notificationCenter
            #endif
            }
        }
    }
}

extension Notices {
    @MemberwiseInit(access: "internal")
    struct Receiver: Sendable {
        let deliver: @MainActor @Sendable (Notice) -> Void
    }

    @MemberwiseInit(access: "internal")
    struct Bridge: Sendable {
        let post: @Sendable (NotificationCenter, AnyObject?, Notice) -> Void
        let observe: @Sendable (NotificationCenter, AnyObject?, Receiver) -> NoticeObservation
        let forward: @Sendable (NotificationCenter, AsyncStream<Notice>.Continuation) -> Task<Void, Never>
    }
}

extension Notices.Bridge {
    static func legacy(_ name: Notification.Name) -> Self {
        Self(
            post: { center, object, notice in
                center.post(name: name, object: object, userInfo: notice.userInfo)
            },
            observe: { center, object, receiver in
                let token = center.addObserver(forName: name, object: object, queue: .main) { notification in
                    let payload = Notice(notification)
                    MainActor.assumeIsolated {
                        receiver.deliver(payload)
                    }
                }
                return NoticeObservation { center.removeObserver(token) }
            },
            forward: { center, continuation in
                OwnedTask.run {
                    for await notification in center.notifications(named: name, object: nil) {
                        continuation.yield(Notice(notification))
                    }
                }
            },
        )
    }

    @available(anyAppleOS 26.0, *)
    static func typed<Message: NoticePayload & NotificationCenter.AsyncMessage>(
        _: Message.Type,
        subject: (@Sendable (AnyObject?) -> Message.Subject)? = nil,
    ) -> Self where Message.Subject: AnyObject {
        Self(
            post: { center, object, notice in
                guard let subject else {
                    center.post(name: Message.name, object: object, userInfo: notice.userInfo)
                    return
                }

                var payload = notice
                if let object {
                    payload.objectID = ObjectIdentifier(subject(object))
                }
                center.post(Message(notice: payload), subject: subject(object))
            },
            observe: { center, _, receiver in
                let token = center.addObserver(for: Message.self) { message in
                    let notice = message.notice
                    await MainActor.run {
                        receiver.deliver(notice)
                    }
                }
                return NoticeObservation { center.removeObserver(token) }
            },
            forward: { center, continuation in
                OwnedTask.run {
                    for await message in center.messages(for: Message.self) {
                        continuation.yield(message.notice)
                    }
                }
            },
        )
    }
}

@available(anyAppleOS 26.0, *)
protocol NoticePayload: Sendable {
    // periphery:ignore
    static var name: Notification.Name { get }

    var notice: Notice { get }

    init(notice: Notice)
}

@available(anyAppleOS 26.0, *)
extension NoticePayload where Self: NotificationCenter.AsyncMessage {
    static func makeMessage(_ notification: Notification) -> Self? {
        Self(notice: Notice(notification))
    }

    static func makeNotification(_ message: Self) -> Notification {
        message.notice.notification(named: name)
    }
}

@available(anyAppleOS 26.0, *)
struct DefaultsValuesRemovedMessage: NoticePayload, NotificationCenter.AsyncMessage {
    typealias Subject = UserDefaults

    static let name = Notification.Name.transformDefaultsValuesRemoved

    let notice: Notice
}

@available(anyAppleOS 26.0, *)
struct MemoryPreferencesChangedMessage: NoticePayload, NotificationCenter.AsyncMessage {
    typealias Subject = UserDefaults

    static let name = Notification.Name.memoryPreferencesChanged

    let notice: Notice
}

@available(anyAppleOS 26.0, *)
struct UserDefaultsDidChangeMessage: NoticePayload, NotificationCenter.AsyncMessage {
    typealias Subject = UserDefaults

    static let name = UserDefaults.didChangeNotification

    let notice: Notice
}

@available(anyAppleOS 26.0, *)
struct UbiquitousStoreChangedMessage: NoticePayload, NotificationCenter.AsyncMessage {
    typealias Subject = NSUbiquitousKeyValueStore

    static let name = NSUbiquitousKeyValueStore.didChangeExternallyNotification

    let notice: Notice
}

#if canImport(AppKit)
    @available(macOS 26.0, *)
    struct ColumnDidResizeMessage: NoticePayload, NotificationCenter.AsyncMessage {
        typealias Subject = NSTableView

        static let name = NSTableView.columnDidResizeNotification

        let notice: Notice
    }

    @available(macOS 26.0, *)
    struct ToolbarWillAddItemMessage: NoticePayload, NotificationCenter.AsyncMessage {
        typealias Subject = NSToolbar

        static let name = NSToolbar.willAddItemNotification

        let notice: Notice
    }

    @available(macOS 26.0, *)
    struct ToolbarDidRemoveItemMessage: NoticePayload, NotificationCenter.AsyncMessage {
        typealias Subject = NSToolbar

        static let name = NSToolbar.didRemoveItemNotification

        let notice: Notice
    }

    @available(macOS 26.0, *)
    struct VolumeDidMountMessage: NoticePayload, NotificationCenter.AsyncMessage {
        typealias Subject = NSWorkspace

        static let name = NSWorkspace.didMountNotification

        let notice: Notice
    }

    @available(macOS 26.0, *)
    struct VolumeDidUnmountMessage: NoticePayload, NotificationCenter.AsyncMessage {
        typealias Subject = NSWorkspace

        static let name = NSWorkspace.didUnmountNotification

        let notice: Notice
    }
#endif

@available(anyAppleOS 26.0, *)
extension Notices.Kind {
    init<Message: NoticePayload & NotificationCenter.AsyncMessage>(
        _: Message.Type,
        center: Notices.Center = .application,
        subject: (@Sendable (AnyObject?) -> Message.Subject)? = nil,
    ) where Message.Subject: AnyObject {
        name = Message.name
        self.center = center
        bridge = .typed(Message.self, subject: subject)
    }
}

extension Notices.Kind {
    init(_ name: Notification.Name, center: Notices.Center = .application) {
        self.name = name
        self.center = center
        bridge = .legacy(name)
    }
}

extension Notices.Kind {
    public static let defaultsValuesRemoved: Notices.Kind = {
        guard #available(anyAppleOS 26.0, *) else {
            return Notices.Kind(Notification.Name.transformDefaultsValuesRemoved)
        }

        return Notices.Kind(DefaultsValuesRemovedMessage.self) { $0 as? UserDefaults ?? .standard }
    }()

    public static let memoryPreferencesChanged: Notices.Kind = {
        guard #available(anyAppleOS 26.0, *) else {
            return Notices.Kind(Notification.Name.memoryPreferencesChanged)
        }

        return Notices.Kind(MemoryPreferencesChangedMessage.self) { $0 as? UserDefaults ?? .standard }
    }()

    public static let userDefaultsDidChange: Notices.Kind = {
        guard #available(anyAppleOS 26.0, *) else {
            return Notices.Kind(UserDefaults.didChangeNotification)
        }

        return Notices.Kind(UserDefaultsDidChangeMessage.self) { $0 as? UserDefaults ?? .standard }
    }()

    public static let ubiquitousStoreChanged: Notices.Kind = {
        guard #available(anyAppleOS 26.0, *) else {
            return Notices.Kind(NSUbiquitousKeyValueStore.didChangeExternallyNotification)
        }

        return Notices.Kind(UbiquitousStoreChangedMessage.self) { $0 as? NSUbiquitousKeyValueStore ?? .default }
    }()

    #if canImport(AppKit)
        public static let columnDidResize: Notices.Kind = {
            guard #available(macOS 26.0, *) else {
                return Notices.Kind(NSTableView.columnDidResizeNotification)
            }

            return Notices.Kind(ColumnDidResizeMessage.self)
        }()

        public static let toolbarWillAddItem: Notices.Kind = {
            guard #available(macOS 26.0, *) else {
                return Notices.Kind(NSToolbar.willAddItemNotification)
            }

            return Notices.Kind(ToolbarWillAddItemMessage.self)
        }()

        public static let toolbarDidRemoveItem: Notices.Kind = {
            guard #available(macOS 26.0, *) else {
                return Notices.Kind(NSToolbar.didRemoveItemNotification)
            }

            return Notices.Kind(ToolbarDidRemoveItemMessage.self)
        }()

        public static let volumeDidMount: Notices.Kind = {
            guard #available(macOS 26.0, *) else {
                return Notices.Kind(NSWorkspace.didMountNotification, center: .workspace)
            }

            return Notices.Kind(VolumeDidMountMessage.self, center: .workspace)
        }()

        public static let volumeDidUnmount: Notices.Kind = {
            guard #available(macOS 26.0, *) else {
                return Notices.Kind(NSWorkspace.didUnmountNotification, center: .workspace)
            }

            return Notices.Kind(VolumeDidUnmountMessage.self, center: .workspace)
        }()
    #endif

    static let all: [Notices.Kind] = {
        var kinds: [Notices.Kind] = [
            .defaultsValuesRemoved,
            .memoryPreferencesChanged,
            .userDefaultsDidChange,
            .ubiquitousStoreChanged,
        ]
        #if canImport(AppKit)
            kinds += [.columnDidResize, .toolbarWillAddItem, .toolbarDidRemoveItem, .volumeDidMount, .volumeDidUnmount]
        #endif
        return kinds
    }()

    private static let byName = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })

    public init?(name: Notification.Name) {
        guard let kind = Self.byName[name] else { return nil }

        self = kind
    }
}

extension Notices {
    public static func post(_ kind: Kind, object: AnyObject? = nil, notice: Notice = Notice()) {
        kind.bridge.post(kind.center.notificationCenter, object, notice)
    }

    public static func observe(
        _ kind: Kind,
        object: AnyObject? = nil,
        handler: @escaping @MainActor @Sendable (Notice) -> Void,
    ) -> NoticeObservation {
        kind.bridge.observe(kind.center.notificationCenter, object, Receiver(deliver: handler))
    }

    public static func stream(_ kinds: [Kind]) -> AsyncStream<Notice> {
        AsyncStream { continuation in
            let forwarders = kinds.map { kind in
                kind.bridge.forward(kind.center.notificationCenter, continuation)
            }
            continuation.onTermination = { _ in
                for forwarder in forwarders { forwarder.cancel() }
            }
        }
    }
}

extension Notification.Name {
    public static let transformDefaultsValuesRemoved = Self("dev.rebis.transform.defaults.values.removed")

    static let memoryPreferencesChanged = Self("dev.rebis.transform.tests.preferences.changed")
}
