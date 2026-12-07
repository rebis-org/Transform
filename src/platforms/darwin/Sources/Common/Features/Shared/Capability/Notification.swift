public import Backend
public import Foundation
import Macros
import UserNotifications

#if canImport(AppKit)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

@MemberwiseInit
public struct TaskNotification: Equatable, Sendable {
    public var taskID: TaskID
    public var title: String
    public var body: String
    public var threadIdentifier: String?
    public var outputURL: URL?
}

public enum NotificationCategory {
    public static let completion = "task.completion"
    public static let failure = "task.failure"
    public static let showInFinderAction = "action.showInFinder"
    public static let viewDetailsAction = "action.viewDetails"

    private struct CategoryRow {
        let category: String
        let action: String
        let titleKey: String
    }

    private static let rows: [CategoryRow] = [
        CategoryRow(category: completion, action: showInFinderAction, titleKey: "command.revealFinder"),
        CategoryRow(category: failure, action: viewDetailsAction, titleKey: "command.viewDetails"),
    ]

    @MainActor
    public static func register() {
        let categories = rows.map { row in
            UNNotificationCategory(
                identifier: row.category,
                actions: [
                    UNNotificationAction(
                        identifier: row.action,
                        title: LocalizationTable.string(row.titleKey),
                        options: [.foreground],
                    ),
                ],
                intentIdentifiers: [],
                options: [],
            )
        }
        UNUserNotificationCenter.current().setNotificationCategories(Set(categories))
    }
}

@Client
public struct NotificationClient: Sendable {
    public var requestAuthorizationIfNeeded: @Sendable () async -> Void
    public var authorizationStatus: @Sendable () async -> Authorization = { .authorized }
    public var openSystemSettings: @Sendable () async -> Void = {}
    public var postCompletion: @Sendable (TaskNotification) async -> Void
    public var postFailure: @Sendable (TaskNotification) async -> Void
}

public enum Authorization: String, Sendable, CaseIterable {
    case notDetermined = "notDetermined"
    case denied = "denied"
    case authorized = "authorized"
    case provisional = "provisional"
    case ephemeral = "ephemeral"
}

extension NotificationClient {
    public static let liveValue = Self(
        requestAuthorizationIfNeeded: {
            await LiveNotificationCenter.requestAuthorizationIfNeeded()
        },
        authorizationStatus: {
            await LiveNotificationCenter.authorizationStatus()
        },
        openSystemSettings: {
            await LiveNotificationCenter.openSystemSettings()
        },
        postCompletion: { notification in
            await LiveNotificationCenter.post(notification, isFailure: false)
        },
        postFailure: { notification in
            await LiveNotificationCenter.post(notification, isFailure: true)
        },
    )
}

private enum LiveNotificationCenter {
    static func requestAuthorizationIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }

        let granted = await (try? center.requestAuthorization(options: [.alert, .sound])) == true
        Logs.emit(
            "operations.notification.authorization",
            category: .operations,
            level: .debug,
            fields: ["granted": .flag(granted)],
        )
    }

    static func authorizationStatus() async -> Authorization {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            return .notDetermined

        case .denied:
            return .denied

        case .authorized:
            return .authorized

        case .provisional:
            return .provisional

        case .ephemeral:
            return .ephemeral

        @unknown default:
            return .notDetermined
        }
    }

    static func openSystemSettings() async {
        #if canImport(UIKit)
            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }

            await MainActor.run { UIApplication.shared.open(url) }
        #else
            guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") else { return }

            await MainActor.run { _ = NSWorkspace.shared.open(url) }
        #endif
    }

    static func post(_ notification: TaskNotification, isFailure: Bool) async {
        let taskIdentifier = notification.taskID.rawValue.uuidString
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.threadIdentifier = notification.threadIdentifier ?? "tasks"
        content.categoryIdentifier = isFailure
            ? NotificationCategory.failure
            : NotificationCategory.completion

        content.interruptionLevel = isFailure ? .active : .passive
        if isFailure {
            content.sound = .default
        }
        var userInfo: [AnyHashable: Any] = [:]
        if let outputURL = notification.outputURL?.absoluteString {
            userInfo["outputURL"] = outputURL
        }
        content.userInfo = userInfo

        let request = UNNotificationRequest(
            identifier: "task.\(taskIdentifier)",
            content: content,
            trigger: nil,
        )
        do {
            try await UNUserNotificationCenter.current().add(request)
            Logs.emit(
                "operations.notification.posted",
                category: .operations,
                level: .debug,
                fields: [
                    "task": .text(taskIdentifier),
                    "failure": .flag(isFailure),
                ],
            )
        } catch {
            Logs.emit(
                "operations.notification.postFailed",
                category: .operations,
                level: .error,
                message: failure("post task notification"),
                error: error,
            )
        }
    }
}
