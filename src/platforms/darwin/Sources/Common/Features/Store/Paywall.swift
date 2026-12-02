public import SwiftUI
import Backend
import Design
import Macros
import Shared
import StoreKit

#if canImport(AppKit)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

struct PaywallView: View {
    var store: StoreModel.Modern
    var onDismiss: @MainActor () -> Void

    var body: some View {
        VStack(spacing: Dimensions.Layout.section) {
            occlusionBanner
            Text(#localized("paywall.title"))
                .font(.title2)
            Text(verbatim: store.tier.statusText)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            content
                .frame(minWidth: 360, minHeight: 120)

            Button(#localized("paid.restore")) {
                storeTask { await store.restore() }
            }
            .buttonStyle(.borderless)
            .disabled(store.isRestoring || store.isPurchasing)
            .accessibilityIdentifier("paywall.restore")

            HStack {
                Spacer()
                Button(#localized("common.done")) { onDismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("paywall.done")
            }
        }
        .padding(Dimensions.Layout.panel)
        .onDisappear { store.endPurchaseSession() }
    }

    @ContentBuilder private var content: some View {
        if store.isLoadingProducts || store.isRestoring || store.isPurchasing {
            ProgressView()
                .accessibilityLabel(#localized("paywall.loading"))
        } else if store.products.isEmpty {
            PaywallFailureNotice(
                message: store.purchaseError ?? #localized("paywall.unavailable"),
            ) {
                storeTask { await store.loadProducts() }
            }
        } else {
            VStack(spacing: Dimensions.Layout.medium) {
                if let error = store.purchaseError {
                    PaywallFailureNotice(message: error) {
                        storeTask { await store.restore() }
                    }
                }
                if store.pendingProductID != nil {
                    Label(
                        #localized("paywall.pending"),
                        systemImage: "clock",
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
                StoreView(products: offeredProducts)
                    .onInAppPurchaseStart { product in
                        store.beginPurchase(product)
                    }
                    .onInAppPurchaseCompletion { product, result in
                        await store.endPurchase(product, result: result)
                    }
                Text(#localized("paywall.donations.note"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var offeredProducts: [Product] {
        store.products.filter { product in
            switch product.type {
            case .consumable:
                true

            case .nonConsumable:
                PaywallTrait.isEnabled && !store.tier.isPaid

            default:
                false
            }
        }
    }

    @ContentBuilder private var occlusionBanner: some View {
        if !store.occludingApps.isEmpty {
            VStack(alignment: .leading, spacing: Dimensions.Layout.small) {
                Text(#localized("paywall.occlusion.title"))
                    .font(.headline)
                HStack {
                    ForEach(store.occludingApps, id: \.self) { name in
                        Text(name)
                            .padding(.horizontal, Dimensions.Layout.base)
                            .padding(.vertical, Dimensions.Layout.hairline)
                            .background(.quaternary, in: Capsule())
                    }
                }
                Text(#localized("paywall.occlusion.message"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(Dimensions.Layout.spacious)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface(
                in: RoundedRectangle(cornerRadius: Dimensions.Radius.control, style: .continuous),
            )
            .transition(unsafe AnyTransition.opacity)
        }
    }
}

private struct PaywallFailureNotice: View {
    let message: String
    let onRetry: @MainActor () -> Void

    var body: some View {
        VStack(spacing: Dimensions.Layout.base) {
            Text(message)
                .foregroundStyle(.secondary)
            Button(#localized("paywall.retry"), action: onRetry)
                .accessibilityIdentifier("paywall.retry")
        }
    }
}

@MemberwiseInit
public struct PaywallSheet: View {
    @State private var store = StoreModel.shared
    private let onDismiss: @MainActor () -> Void

    public var body: some View {
        PaywallView(store: store, onDismiss: onDismiss)
    }
}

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
                    Text(verbatim: store.tier.statusText)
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
            manageError = nil
            guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })
            else {
                manageError = #localized("paid.manage.unavailable")
                return
            }

            do {
                try await AppStore.showManageSubscriptions(in: scene)
                manageError = nil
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

extension EntitlementTier {
    fileprivate var statusText: String {
        if isPaid { #localized("paid.status.paid") } else { #localized("paid.status.free") }
    }
}

@MainActor
func storeTask(_ work: @escaping @MainActor @Sendable () async -> Void) {
    FireAndForget.onMain(work)
}
