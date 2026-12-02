public import Backend
public import Foundation
public import UserNotifications
import Macros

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

public enum NotificationRoute: String, Sendable, CaseIterable {
    case revealOutput = "action.showInFinder"
    case showTask = "action.viewDetails"
}

@MemberwiseInit
public struct NotificationAction: Sendable, Equatable {
    public let route: NotificationRoute
    public let titleKey: String
}

@MemberwiseInit
public struct NotificationCategoryRow: Sendable, Equatable {
    public let category: String
    public let action: NotificationAction
}

public enum NotificationCategory {
    public static let completion = "task.completion"
    public static let failure = "task.failure"

    private static var completionAction: NotificationAction {
        #if canImport(AppKit)
            NotificationAction(route: .revealOutput, titleKey: "command.revealFinder")
        #else
            NotificationAction(route: .showTask, titleKey: "command.viewDetails")
        #endif
    }

    private static let failureAction = NotificationAction(route: .showTask, titleKey: "command.viewDetails")

    public static var rows: [NotificationCategoryRow] {
        [
            NotificationCategoryRow(category: completion, action: completionAction),
            NotificationCategoryRow(category: failure, action: failureAction),
        ]
    }

    @MainActor
    public static func register() {
        let categories = rows.map { row in
            UNNotificationCategory(
                identifier: row.category,
                actions: [
                    UNNotificationAction(
                        identifier: row.action.route.rawValue,
                        title: LocalizationTable.string(row.action.titleKey),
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

public struct NotificationResponse: Sendable {
    public let route: NotificationRoute
    public let taskID: TaskID?
    public let outputURL: URL?

    @MainActor
    public init?(_ response: UNNotificationResponse) {
        let action = response.actionIdentifier
        if action == UNNotificationDefaultActionIdentifier {
            route = .showTask
        } else if let parsed = NotificationRoute(rawValue: action) {
            route = parsed
        } else {
            return nil
        }

        let userInfo = response.notification.request.content.userInfo
        taskID = (userInfo["taskID"] as? String)
            .flatMap(UUID.init(uuidString:))
            .map { TaskID($0) }
        outputURL = (userInfo["outputURL"] as? String).flatMap(URL.init(string:))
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
        return switch settings.authorizationStatus {
        case .notDetermined:
            .notDetermined

        case .denied:
            .denied

        case .authorized:
            .authorized

        case .provisional:
            .provisional

        case .ephemeral:
            .ephemeral

        @unknown default:
            .notDetermined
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
        var userInfo: [AnyHashable: Any] = ["taskID": taskIdentifier]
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
