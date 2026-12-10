public import Foundation
public import Observation
public import StoreKit
public import SwiftUI
import Backend
import CoreGraphics
import Design
import Substrate

public enum EntitlementTier: Equatable, Sendable {
    case free
    case paid(source: PaidSource)

    public var isPaid: Bool {
        if case .paid = self { return true }
        return false
    }

    public enum PaidSource: Equatable, Sendable {
        case subscription(productID: String, expires: Date?)
        case lifetime(productID: String)
        case direct
    }
}

public enum PaywallTrait {
    #if PAYWALL
        public static let isEnabled = true
    #else
        public static let isEnabled = false
    #endif
}

public protocol EntitlementSource: Sendable {
    var initialTier: EntitlementTier { get }

    func tier() async -> EntitlementTier
    func updates() -> AsyncStream<EntitlementTier>
}

public protocol StoreSyncing: Sendable {
    func sync() async throws
}

public struct StoreKitSync: StoreSyncing {
    public init() {}

    public func sync() async throws {
        try await AppStore.sync()
    }
}

public struct StoreKitEntitlementSource: EntitlementSource {
    public let hasCommerce: Bool

    public init(paywall: Bool = PaywallTrait.isEnabled) {
        hasCommerce = paywall
    }

    public var initialTier: EntitlementTier {
        if hasCommerce { .free } else { .paid(source: .direct) }
    }

    public func tier() async -> EntitlementTier {
        guard hasCommerce else { return initialTier }

        var tier = EntitlementTier.free
        for await entitlement in StoreKit.Transaction.currentEntitlements {
            guard case let .verified(transaction) = entitlement else { continue }

            if let granted = Self.tier(for: transaction), granted.isPaid {
                tier = granted
            }
        }
        return tier
    }

    public func updates() -> AsyncStream<EntitlementTier> {
        AsyncStream { continuation in
            let task = OwnedTask.run {
                for await update in StoreKit.Transaction.updates {
                    guard case let .verified(transaction) = update else {
                        await continuation.yield(tier())
                        continue
                    }

                    await transaction.finish()
                    await continuation.yield(tier())
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func tier(for transaction: StoreKit.Transaction) -> EntitlementTier? {
        if transaction.revocationDate != nil {
            return .free
        }
        switch transaction.productType {
        case .nonConsumable:
            return .paid(source: .lifetime(productID: transaction.productID))

        case .autoRenewable:
            let expires = transaction.expirationDate
            if let expires, expires <= Date() {
                return .free
            }
            return .paid(source: .subscription(
                productID: transaction.productID,
                expires: expires,
            ))

        default:
            return nil
        }
    }
}

#if canImport(AppKit)
    import AppKit
#endif

#if canImport(AppKit)
    enum PurchaseSheetOcclusionProbe {
        static func occludingApps(hostWindowNumber: Int) -> [String] {
            guard let windows = CGWindowListCopyWindowInfo(
                      [.optionOnScreenOnly, .excludeDesktopElements],
                      kCGNullWindowID,
                  ) as? [[String: Any]],
                  let hostIndex = windows.firstIndex(where: { number(of: $0) == hostWindowNumber }),
                  let hostBounds = bounds(of: windows[hostIndex])
            else { return [] }

            let ownProcessID = ProcessInfo.processInfo.processIdentifier
            let frontWindows = windows[..<hostIndex]
            guard let sheetIndex = frontWindows.lastIndex(where: {
                isPurchaseSheet($0, hostBounds: hostBounds)
            }), let sheetBounds = bounds(of: frontWindows[sheetIndex])
            else { return [] }

            var names: [String] = []
            for window in frontWindows[..<sheetIndex] {
                guard let processID = processIdentifier(of: window),
                      processID != ownProcessID,
                      alpha(of: window) > 0,
                      let windowBounds = bounds(of: window),
                      windowBounds.intersects(sheetBounds),
                      let name = actionableAppName(processID: processID),
                      !names.contains(name)
                else { continue }

                names.append(name)
            }
            return names
        }

        private static func isPurchaseSheet(_ window: [String: Any], hostBounds: CGRect) -> Bool {
            guard let windowBounds = bounds(of: window),
                  hostBounds.insetBy(dx: -4, dy: -4).contains(windowBounds)
            else { return false }

            let ratio = (windowBounds.width * windowBounds.height)
                / (hostBounds.width * hostBounds.height)
            return ratio > 0.1 && ratio < 0.95
        }

        private static func actionableAppName(processID: pid_t) -> String? {
            guard let app = NSRunningApplication(processIdentifier: processID),
                  app.activationPolicy == .regular
            else { return nil }

            return app.localizedName
        }

        private static func number(of window: [String: Any]) -> Int? {
            window[kCGWindowNumber as String] as? Int
        }

        private static func processIdentifier(of window: [String: Any]) -> pid_t? {
            window[kCGWindowOwnerPID as String] as? pid_t
        }

        private static func alpha(of window: [String: Any]) -> Double {
            window[kCGWindowAlpha as String] as? Double ?? 1
        }

        private static func bounds(of window: [String: Any]) -> CGRect? {
            guard let raw = window[kCGWindowBounds as String] as? [String: Any],
                  let x = raw["X"] as? Double,
                  let y = raw["Y"] as? Double,
                  let width = raw["Width"] as? Double,
                  let height = raw["Height"] as? Double
            else { return nil }

            return CGRect(x: x, y: y, width: width, height: height)
        }
    }
#endif

#if canImport(AppKit)
    import AppKit
#endif

@MainActor
public protocol StoreModelProtocol {
    var products: [Product] { get }
    var tier: EntitlementTier { get }
    var isPurchasing: Bool { get }
    var isRestoring: Bool { get }
    var isLoadingProducts: Bool { get }
    var purchaseError: String? { get }
    var pendingProductID: String? { get }
    var occludingApps: [String] { get }

    func loadProducts() async
    func beginPurchase(_ product: Product)
    func endPurchase(_ product: Product, result: Result<Product.PurchaseResult, any Error>) async
    func restore() async
    func refreshEntitlements() async
}

@MainActor
public enum StoreModel {
    public static let productIdentifiers = [
        "dev.rebis.transform.paid.tier.4",
        "dev.rebis.transform.paid.tier.3",
        "dev.rebis.transform.paid.tier.2",
        "dev.rebis.transform.paid.tier.1",
    ]

    public static let shared: any StoreModelProtocol = make()

    public static func make(
        entitlementSource: any EntitlementSource = StoreKitEntitlementSource(),
        syncing: any StoreSyncing = StoreKitSync(),
        restoreTimeout: Duration = .seconds(30),
    ) -> any StoreModelProtocol {
        Modern(
            entitlementSource: entitlementSource,
            syncing: syncing,
            restoreTimeout: restoreTimeout,
        )
    }
}

private enum PurchaseOutcome: String, Sendable {
    case completed = "completed"
    case unverified = "unverified"
    case pending = "pending"
    case cancelled = "cancelled"
    case unknown = "unknown"
    case failed = "failed"
}

extension StoreModel {
    @Observable
    @MainActor
    public final class Modern: StoreModelProtocol {
        public private(set) var products: [Product] = []
        public private(set) var tier: EntitlementTier
        public private(set) var isPurchasing = false
        public private(set) var isRestoring = false
        public private(set) var isLoadingProducts = false
        public private(set) var purchaseError: String?
        public private(set) var pendingProductID: String?
        public private(set) var occludingApps: [String] = []

        #if canImport(AppKit)
            private var isOcclusionPollActive = false
        #endif

        private let entitlementSource: any EntitlementSource
        private let syncing: any StoreSyncing
        private let restoreTimeout: Duration

        public init(
            entitlementSource: any EntitlementSource,
            syncing: any StoreSyncing = StoreKitSync(),
            restoreTimeout: Duration = .seconds(30),
        ) {
            self.entitlementSource = entitlementSource
            self.syncing = syncing
            self.restoreTimeout = restoreTimeout
            tier = entitlementSource.initialTier
            StoreModel.publish(tier)
            monitorEntitlements()
        }

        public func loadProducts() async {
            guard products.isEmpty, !isLoadingProducts else { return }

            isLoadingProducts = true
            purchaseError = nil
            defer { isLoadingProducts = false }
            do {
                let loaded = try await Product.products(for: StoreModel.productIdentifiers)
                products = loaded
                if loaded.isEmpty {
                    purchaseError = #localized("paywall.unavailable")
                }
            } catch {
                Logs.emit(
                    "store.products.failed",
                    category: .app,
                    level: .error,
                    message: failure("load products"),
                    error: error,
                )
                purchaseError = error.localizedDescription
            }
        }

        public func beginPurchase(_ product: Product) {
            isPurchasing = true
            purchaseError = nil
            if pendingProductID == product.id {
                pendingProductID = nil
            }
            #if canImport(AppKit)
                isOcclusionPollActive = true
                FireAndForget.onMain { await self.pollOcclusion() }
            #endif
        }

        public func endPurchase(
            _ product: Product,
            result: Result<Product.PurchaseResult, any Error>,
        ) async {
            let outcome: PurchaseOutcome
            let failureText: String?
            switch result {
            case let .success(purchaseResult):
                outcome = await Logs.withSpan("store.purchase", category: .app) { _ in
                    switch purchaseResult {
                    case let .success(verification):
                        switch verification {
                        case let .verified(transaction):
                            await transaction.finish()
                            return .completed

                        case .unverified:
                            return .unverified
                        }

                    case .pending:
                        return .pending

                    case .userCancelled:
                        return .cancelled

                    @unknown default:
                        return .unknown
                    }
                }
                failureText = switch outcome {
                case .unknown, .unverified:
                    #localized("paywall.unverified")

                default:
                    nil
                }

            case let .failure(error):
                outcome = .failed
                failureText = error.localizedDescription
            }
            Log.shared.meters.counter("store.purchase.\(outcome.rawValue)").increment()
            Logs.emit(
                "store.purchase.settled",
                category: .app,
                level: outcome == .failed ? .error : .notice,
                fields: ["outcome": .text(outcome.rawValue)],
            )
            if let failureText {
                purchaseError = failureText
            }
            if outcome == .pending {
                pendingProductID = product.id
            }
            #if canImport(AppKit)
                isOcclusionPollActive = false
            #endif
            isPurchasing = false
            await refreshEntitlements()
        }

        public func restore() async {
            guard !isRestoring else { return }

            isRestoring = true
            purchaseError = nil
            defer { isRestoring = false }
            do {
                try await syncWithDeadline({ try await self.syncing.sync() }, timeout: restoreTimeout)
            } catch {
                Logs.emit(
                    "store.restore.failed",
                    category: .app,
                    level: .error,
                    message: failure("restore purchases"),
                    error: error,
                )
                purchaseError = error.localizedDescription
            }
            await refreshEntitlements()
        }

        public func refreshEntitlements() async {
            await apply(entitlementSource.tier())
        }

        private func apply(_ next: EntitlementTier) {
            let previous = tier
            tier = next
            StoreModel.publish(next)
            if next.isPaid {
                pendingProductID = nil
                purchaseError = nil
            }
            if previous != next {
                Logs.emit(
                    "store.tier.changed",
                    category: .app,
                    level: .notice,
                    fields: [
                        "wasPaid": .flag(previous.isPaid),
                        "paid": .flag(next.isPaid),
                    ],
                )
            }
        }

        private func monitorEntitlements() {
            FireAndForget.onMain {
                await self.refreshEntitlements()

                for await next in self.entitlementSource.updates() {
                    self.apply(next)
                }
            }
        }

        #if canImport(AppKit)
            private func pollOcclusion() async {
                while isOcclusionPollActive {
                    let host = NSApp.keyWindow?.windowNumber ?? 0
                    let occluders = PurchaseSheetOcclusionProbe.occludingApps(
                        hostWindowNumber: host,
                    )
                    if occluders != occludingApps {
                        occludingApps = occluders
                    }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                occludingApps = []
            }
        #endif
    }
}

private enum PaidTier {
    static let isPaid = Locked(false)
}

extension StoreModel {
    nonisolated package static func currentTierIsPaid() -> Bool {
        PaidTier.isPaid.withLock { $0 }
    }

    fileprivate static func publish(_ tier: EntitlementTier) {
        PaidTier.isPaid.withLock { $0 = tier.isPaid }
    }
}

private struct StoreUnavailable: LocalizedError {
    var errorDescription: String? { #localized("paywall.unavailable") }
}

private func syncWithDeadline(
    _ operation: @escaping @Sendable () async throws -> Void,
    timeout: Duration,
) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        let settled = Locked(false)
        @Sendable func finish(_ outcome: Result<Void, any Error>) {
            let first = settled.withLock { state -> Bool in
                guard !state else { return false }

                state = true
                return true
            }
            guard first else { return }

            continuation.resume(with: outcome)
        }

        FireAndForget.run {
            do {
                try await operation()
                finish(.success(()))
            } catch {
                finish(.failure(error))
            }
        }
        FireAndForget.run {
            try? await Task.sleep(for: timeout)
            finish(.failure(StoreUnavailable()))
        }
    }
}

@MainActor
func storeTask(_ work: @escaping @MainActor @Sendable () async -> Void) {
    FireAndForget.onMain(work)
}

#if canImport(AppKit)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

public struct PaidSettingsPane: View {
    @State private var store = StoreModel.shared
    @State private var showPaywall = false
    @State private var manageError: String?

    public init() {}

    public var body: some View {
        Form {
            Section {
                LabeledContent(
                    #localized("sheet.status"),
                ) {
                    Text(
                        store.tier.isPaid
                            ? #localized("paid.status.paid")
                            : #localized("paid.status.free"),
                    )
                    .foregroundStyle(store.tier.isPaid ? Palette.success : .secondary)
                }
            }

            Section {
                Button(
                    store.tier.isPaid
                        ? #localized("paid.donate")
                        : #localized("paid.upgrade"),
                ) {
                    showPaywall = true
                }

                Button(#localized("paid.restore")) {
                    storeTask { await store.restore() }
                }
                .disabled(store.isRestoring)

                Button(#localized("paid.manage")) {
                    storeTask { await manageSubscriptions() }
                }
                .disabled(!store.tier.isPaid)
            } footer: {
                if let message = manageError ?? store.purchaseError {
                    Text(message)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .groupedForm()
        .task { await store.loadProducts() }
        .sheet(isPresented: $showPaywall) {
            PaywallSheet { showPaywall = false }
        }
    }

    private func manageSubscriptions() async {
        #if canImport(UIKit)
            guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })
            else {
                manageError = #localized("paid.manage.unavailable")
                return
            }

            do {
                try await AppStore.showManageSubscriptions(in: scene)
            } catch {
                manageError = error.localizedDescription
            }
        #else
            let opened = await MainActor.run {
                NSWorkspace.shared.open(
                    URL(string: "https://apps.apple.com/account/subscriptions")!,
                )
            }
            manageError = opened
                ? nil
                : #localized("paid.manage.unavailable")
        #endif
    }
}
