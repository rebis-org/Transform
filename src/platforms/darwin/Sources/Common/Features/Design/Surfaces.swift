public import Shared
public import SwiftUI
import Backend
import Macros
import UniformTypeIdentifiers

@MainActor
public protocol ErrorPresenting: AnyObject {
    var presentedError: OperationError? { get }

    func dismissError()
}

public struct ErrorQueue: Equatable, Sendable {
    private var presented: OperationError?
    private var pending: [OperationError] = []

    public init() {}

    public var current: OperationError? { presented }

    public mutating func present(_ error: consuming OperationError) {
        if presented == nil {
            presented = error
        } else {
            pending.append(error)
        }
    }

    public mutating func dismiss() {
        presented = pending.isEmpty ? nil : pending.removeFirst()
    }

    public mutating func clear() {
        presented = nil
        pending.removeAll()
    }
}

extension View {
    public func presentedErrorAlert(model: some ErrorPresenting) -> some View {
        alert(
            model.presentedError?.title ?? "",
            isPresented: Binding(
                get: { model.presentedError != nil },
                set: { if !$0 { model.dismissError() } },
            ),
            actions: {
                Button(#localized("menu.ok")) { model.dismissError() }
            },
            message: {
                Text(model.presentedError?.message ?? "")
            },
        )
    }
}

private struct ContainerContentMargins: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        if #available(anyAppleOS 27.1, *) {
            content.contentMargins(for: .container, edges: .horizontal)
        } else {
            content.padding(
                .horizontal,
                horizontalSizeClass == .compact ? Dimensions.Layout.section : Dimensions.Layout.sheet,
            )
        }
    }
}

extension View {
    public func containerContentMargins() -> some View {
        modifier(ContainerContentMargins())
    }
}

@MemberwiseInit
package struct NoticeBanner: View {
    let notice: String

    package var body: some View {
        HStack(spacing: Dimensions.Layout.base) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Text(notice)
                .font(.callout)
                .foregroundStyle(.secondary)

            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

#if canImport(AppKit)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

extension View {
    public func invalidShake(value: some Equatable, isEnabled: Bool = true) -> some View {
        feedback(value: value, isEnabled: isEnabled, effect: ShakeOffset.init(tick:))
    }

    public func completionShine(value: some Equatable, isEnabled: Bool = true) -> some View {
        feedback(value: value, isEnabled: isEnabled, effect: ShineSweep.init(tick:))
    }

    @ContentBuilder
    private func feedback(
        value: some Equatable,
        isEnabled: Bool,
        effect: @escaping (CGFloat) -> some ViewModifier,
    ) -> some View {
        if AccessibilitySettings.reducesMotion {
            self
        } else {
            modifier(FeedbackGate(value: value, isEnabled: isEnabled, effect: effect))
        }
    }
}

private struct FeedbackGate<Value: Equatable, Effect: ViewModifier>: ViewModifier {
    var value: Value
    var isEnabled: Bool
    var effect: (CGFloat) -> Effect

    private let clock = ClockClient.liveValue

    @State private var fires = 0

    @State private var lastFire: ClockInstant?

    func body(content: Content) -> some View {
        content
            .modifier(effect(CGFloat(fires)))
            .animation(Motion.standard.respectingReduceMotion, value: fires)
            .onChange(of: value) {
                guard isEnabled else { return }

                let now = clock.now()
                if let lastFire, lastFire.duration(to: now) < .milliseconds(400) {
                    return
                }
                lastFire = now
                fires += 1
            }
    }
}

private struct ShakeOffset: ViewModifier, Animatable {
    var tick: CGFloat

    var animatableData: CGFloat {
        get { tick }
        set { tick = newValue }
    }

    func body(content: Content) -> some View {
        let phase = tick - floor(tick)
        content.offset(x: sin(phase * 4 * CGFloat.pi) * 5 * (1 - phase))
    }
}

private struct ShineSweep: ViewModifier, Animatable {
    var tick: CGFloat

    var animatableData: CGFloat {
        get { tick }
        set { tick = newValue }
    }

    @Environment(\.layoutDirection)
    private var direction

    func body(content: Content) -> some View {
        let phase = tick - floor(tick)
        content
            .overlay {
                GeometryReader { proxy in
                    let width = proxy.size.width
                    let travel = phase * 1.8 - 0.7
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .white.opacity(0.5 * sin(phase * CGFloat.pi)), location: 0.5),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing,
                    )
                    .frame(width: max(width * 0.35, 1))
                    .offset(x: (direction == .rightToLeft ? -travel : travel) * width)
                    .blendMode(.sourceAtop)
                    .animation(nil, value: phase)
                }
                .allowsHitTesting(false)
            }
            .compositingGroup()
    }
}

@MemberwiseInit
package struct EmptyState: View {
    let title: String
    var explanation: String?
    var actionTitle: String?
    var action: (() -> Void)?

    package var body: some View {
        VStack(spacing: Dimensions.Layout.base) {
            Text(title)
                .font(.callout)
            if let explanation {
                Text(explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .controlSize(.small)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

@MemberwiseInit
package struct LoadingView: View {
    let label: Text

    package init(_ key: String) {
        label = Text(key)
    }

    package var body: some View {
        VStack(spacing: Dimensions.Layout.spacious) {
            ProgressView()
                .controlSize(.small)

            label
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

package struct WorkbenchCard<Content: View>: View {
    let content: Content
    let surface: Color

    package init(surface: Color = Self.defaultSurface, @ContentBuilder content: () -> Content) {
        self.content = content()
        self.surface = surface
    }

    package static var defaultSurface: Color {
        #if canImport(AppKit)
            Color(.controlBackgroundColor)
        #else
            Color(.secondarySystemBackground)
        #endif
    }

    package var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Dimensions.Card.padding)
            .glassSurface(
                in: RoundedRectangle(cornerRadius: Dimensions.Radius.card, style: .continuous),
                fill: surface,
            )
    }
}

@MemberwiseInit(access: "private")
package struct CardHeader<Trailing: View>: View {
    package enum Prominence {
        case prominent
        case subtle
    }

    let title: String
    let systemImage: String?
    var prominence: Prominence = .prominent
    @ContentBuilder let trailing: () -> Trailing

    package init(
        _ title: String,
        systemImage: String? = nil,
        prominence: Prominence = .prominent,
    ) where Trailing == EmptyView {
        self.init(title: title, systemImage: systemImage, prominence: prominence) { EmptyView() }
    }

    package init(
        _ title: String,
        systemImage: String? = nil,
        prominence: Prominence = .prominent,
        @ContentBuilder trailing: @escaping () -> Trailing,
    ) {
        self.init(title: title, systemImage: systemImage, prominence: prominence, trailing: trailing)
    }

    package var body: some View {
        HStack(spacing: Dimensions.Layout.base) {
            if let systemImage, prominence == .prominent {
                Image(systemName: systemImage)
                    .accessibilityHidden(true)
            }

            Text(title)
                .font(prominence == .subtle ? .callout.weight(.medium) : .headline)
                .foregroundStyle(prominence == .subtle ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))

            Spacer(minLength: Dimensions.Layout.section)

            trailing()
                .layoutPriority(1)
        }
    }
}

private struct SheetTitleBar: View {
    let title: String
    let subject: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Dimensions.Layout.base) {
            Text(title)
                .font(.headline)

            if let subject {
                Text(subject)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 0)
        }
    }
}

private struct SheetActionBar<Secondary: View>: View {
    let outcome: String?
    let primaryTitle: String
    let isPrimaryEnabled: Bool
    let onPrimary: () -> Void
    let onCancel: () -> Void
    @ContentBuilder var secondary: Secondary

    var body: some View {
        HStack(spacing: Dimensions.Layout.base) {
            if let outcome {
                Text(outcome)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: Dimensions.Layout.base)

            secondary

            Button(#localized("common.cancel"), role: .cancel, action: onCancel)
                .keyboardShortcut(.cancelAction)

            Button(primaryTitle, action: onPrimary)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!isPrimaryEnabled)
        }
    }
}

package struct SheetFrame<Body: View, Secondary: View>: View {
    let title: String
    let subject: String?
    let outcome: String?
    let primaryTitle: String
    let isPrimaryEnabled: Bool
    let onPrimary: () -> Void
    let onCancel: () -> Void
    @ContentBuilder var secondary: Secondary
    @ContentBuilder var content: Body

    package init(
        title: String,
        subject: String? = nil,
        outcome: String? = nil,
        primaryTitle: String,
        isPrimaryEnabled: Bool = true,
        onPrimary: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        @ContentBuilder secondary: () -> Secondary,
        @ContentBuilder content: () -> Body,
    ) {
        self.title = title
        self.subject = subject
        self.outcome = outcome
        self.primaryTitle = primaryTitle
        self.isPrimaryEnabled = isPrimaryEnabled
        self.onPrimary = onPrimary
        self.onCancel = onCancel
        self.secondary = secondary()
        self.content = content()
    }

    package var body: some View {
        VStack(spacing: 0) {
            header

            Form {
                content
            }
            .formStyle(.grouped)

            footer
        }
        .background(.background)
    }

    private var header: some View {
        SheetTitleBar(title: title, subject: subject)
            .padding(.horizontal, Dimensions.Layout.sheet)
            .padding(.top, Dimensions.Layout.sheet)
            .padding(.bottom, Dimensions.Layout.spacious)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()

            SheetActionBar(
                outcome: outcome,
                primaryTitle: primaryTitle,
                isPrimaryEnabled: isPrimaryEnabled,
                onPrimary: onPrimary,
                onCancel: onCancel,
            ) {
                secondary
            }
            .padding(.horizontal, Dimensions.Layout.sheet)
            .padding(.vertical, Dimensions.Layout.spacious)
        }
    }
}

extension SheetFrame where Secondary == EmptyView {
    package init(
        title: String,
        subject: String? = nil,
        outcome: String? = nil,
        primaryTitle: String,
        isPrimaryEnabled: Bool = true,
        onPrimary: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        @ContentBuilder content: () -> Body,
    ) {
        self.init(
            title: title,
            subject: subject,
            outcome: outcome,
            primaryTitle: primaryTitle,
            isPrimaryEnabled: isPrimaryEnabled,
            onPrimary: onPrimary,
            onCancel: onCancel,
            secondary: { EmptyView() },
            content: content,
        )
    }
}

package struct FormSheet<Content: View, Secondary: View>: View {
    let title: String
    let subject: String?
    let outcome: String?
    let primaryTitle: String
    let isPrimaryEnabled: Bool
    let minWidth: CGFloat
    let minHeight: CGFloat
    let onPrimary: () -> Void
    let onCancel: () -> Void
    @ContentBuilder var secondary: Secondary
    @ContentBuilder var content: Content

    package init(
        title: String,
        subject: String? = nil,
        outcome: String? = nil,
        primaryTitle: String,
        isPrimaryEnabled: Bool = true,
        minWidth: CGFloat = Dimensions.EditorSheet.minWidth,
        minHeight: CGFloat = Dimensions.EditorSheet.minHeight,
        onPrimary: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        @ContentBuilder secondary: () -> Secondary,
        @ContentBuilder content: () -> Content,
    ) {
        self.title = title
        self.subject = subject
        self.outcome = outcome
        self.primaryTitle = primaryTitle
        self.isPrimaryEnabled = isPrimaryEnabled
        self.minWidth = minWidth
        self.minHeight = minHeight
        self.onPrimary = onPrimary
        self.onCancel = onCancel
        self.secondary = secondary()
        self.content = content()
    }

    package var body: some View {
        let frame = SheetFrame(
            title: title,
            subject: subject,
            outcome: outcome,
            primaryTitle: primaryTitle,
            isPrimaryEnabled: isPrimaryEnabled,
            onPrimary: onPrimary,
            onCancel: onCancel,
            secondary: { secondary },
            content: { content },
        )

        Group {
            #if canImport(AppKit)
                frame
                    .frame(width: minWidth)
                    .frame(minHeight: minHeight)
            #else
                frame
                    .adaptiveSheetWidth(minWidth: minWidth)
                    .frame(minHeight: minHeight)
            #endif
        }
    }
}

extension FormSheet where Secondary == EmptyView {
    package init(
        title: String,
        subject: String? = nil,
        outcome: String? = nil,
        primaryTitle: String,
        isPrimaryEnabled: Bool = true,
        minWidth: CGFloat = Dimensions.EditorSheet.minWidth,
        minHeight: CGFloat = Dimensions.EditorSheet.minHeight,
        onPrimary: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        @ContentBuilder content: () -> Content,
    ) {
        self.init(
            title: title,
            subject: subject,
            outcome: outcome,
            primaryTitle: primaryTitle,
            isPrimaryEnabled: isPrimaryEnabled,
            minWidth: minWidth,
            minHeight: minHeight,
            onPrimary: onPrimary,
            onCancel: onCancel,
            secondary: { EmptyView() },
            content: content,
        )
    }
}

extension View {
    package func adaptiveSheetHeight(
        _ height: Binding<CGFloat>,
        minHeight: CGFloat? = nil,
        maxHeight: CGFloat? = nil,
    ) -> some View {
        modifier(AdaptiveSheetHeightModifier(height: height, minHeight: minHeight, maxHeight: maxHeight))
    }

    package func adaptiveSheetWidth(
        minWidth: CGFloat? = nil,
        idealWidth: CGFloat? = nil,
        maxWidth: CGFloat? = nil,
    ) -> some View {
        modifier(AdaptiveSheetWidthModifier(minWidth: minWidth, idealWidth: idealWidth, maxWidth: maxWidth))
    }
}

private struct AdaptiveSheetWidthModifier: ViewModifier {
    @Environment(\.horizontalSizeClass)
    private var sizeClass
    let minWidth: CGFloat?
    let idealWidth: CGFloat?
    let maxWidth: CGFloat?

    package func body(content: Content) -> some View {
        let cap = maxWidth ?? idealWidth ?? minWidth
        return content.frame(
            minWidth: sizeClass == .compact ? nil : minWidth,
            idealWidth: sizeClass == .compact ? nil : idealWidth,
            maxWidth: sizeClass == .compact ? nil : cap,
        )
    }
}

private struct AdaptiveSheetHeightModifier: ViewModifier {
    @Binding var height: CGFloat
    let minHeight: CGFloat?
    let maxHeight: CGFloat?

    package init(height: Binding<CGFloat>, minHeight: CGFloat? = nil, maxHeight: CGFloat? = nil) {
        _height = height
        self.minHeight = minHeight
        self.maxHeight = maxHeight
    }

    package func body(content: Content) -> some View {
        content
            .frame(height: height)
            .id(height)
            .background(content.modifier(IdealHeightReader(height: $height, minHeight: minHeight, maxHeight: maxHeight)))
    }
}

package struct AdaptiveLineText: View {
    let text: String
    let font: Font?
    let foregroundStyle: AnyShapeStyle?
    let maxWrappedLines: Int

    @State private var idealHeight: CGFloat = 0
    @State private var singleLineHeight: CGFloat = 0

    package init(
        _ text: String,
        font: Font? = nil,
        foregroundStyle: some ShapeStyle? = nil,
        maxWrappedLines: Int = 2,
    ) {
        self.text = text
        self.font = font
        self.foregroundStyle = foregroundStyle.map(AnyShapeStyle.init)
        self.maxWrappedLines = maxWrappedLines
    }

    private var wrapsToMultipleLines: Bool {
        idealHeight > singleLineHeight + 1
    }

    package var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(foregroundStyle ?? AnyShapeStyle(.primary))
            .lineLimit(wrapsToMultipleLines ? maxWrappedLines : 1)
            .truncationMode(.middle)
        #if canImport(AppKit)
            .textSelection(.enabled)
        #endif
            .background {
                VStack(spacing: 0) {
                    Text(text)
                        .font(font)
                        .lineLimit(1)
                        .modifier(IdealHeightReader(height: $singleLineHeight))
                    Text(text)
                        .font(font)
                        .lineLimit(nil)
                        .modifier(IdealHeightReader(height: $idealHeight))
                }
                .accessibilityHidden(true)
            }
    }
}

package struct IdealHeightReader: ViewModifier {
    @Binding var height: CGFloat
    let minHeight: CGFloat?
    let maxHeight: CGFloat?

    package init(height: Binding<CGFloat>, minHeight: CGFloat? = nil, maxHeight: CGFloat? = nil) {
        _height = height
        self.minHeight = minHeight
        self.maxHeight = maxHeight
    }

    package func body(content: Content) -> some View {
        content
            .accessibilityHidden(true)
            .accessibilityElement(children: .ignore)
            .fixedSize(horizontal: false, vertical: true)
            .opacity(0)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { ideal in
                let floor = minHeight ?? 0
                let ceiling = max(maxHeight ?? .infinity, floor)
                height = min(max(ideal, floor), ceiling)
            }
    }
}

package struct FileDropHandler: ViewModifier {
    @Binding var isTargeted: Bool
    let onOpenURLs: ([URL]) -> Void
    var onDropBegan: (() -> Void)?
    var onResolved: (() async -> Void)?
    @State private var pendingProviders: [NSItemProvider] = []
    @State private var dropRequestID = 0

    package init(
        isTargeted: Binding<Bool>,
        onOpenURLs: @escaping ([URL]) -> Void,
        onDropBegan: (() -> Void)? = nil,
        onResolved: (() async -> Void)? = nil,
    ) {
        _isTargeted = isTargeted
        self.onOpenURLs = onOpenURLs
        self.onDropBegan = onDropBegan
        self.onResolved = onResolved
    }

    package func body(content: Content) -> some View {
        content
            .onDrop(of: [UTType.fileURL], isTargeted: $isTargeted) { providers in
                guard !providers.isEmpty else { return false }

                onDropBegan?()
                pendingProviders = providers
                dropRequestID += 1
                return true
            }
            .task(id: dropRequestID) {
                guard dropRequestID > 0 else { return }

                let requestID = dropRequestID
                let providers = pendingProviders
                let indexes = Array(providers.indices)
                let urls = await ((try? boundedConcurrentMap(indexes, maxConcurrentTasks: 4) {
                    @MainActor index in await Self.fileURL(from: providers[index])
                }) ?? [])
                    .compactMap(\.self)
                guard requestID == dropRequestID else { return }

                pendingProviders = []
                guard !urls.isEmpty else { return }

                onOpenURLs(urls)
                await onResolved?()
            }
    }

    nonisolated private static func fileURL(from provider: NSItemProvider) async -> URL? {
        await ItemProviderResolver.fileURL(from: provider)
    }
}

public struct LoadableContent<Value: Equatable & Sendable, Failure: Error & Equatable & Sendable, Content: View>: View {
    private let state: Loadable<Value, Failure>
    private let retryTitleKey: String
    private let retryIdentifier: String
    private let failureTitle: (Failure) -> String
    private let failureDetail: (Failure) -> String?
    private let onRetry: () -> Void
    @ContentBuilder private let content: (Value) -> Content

    public init(
        _ state: Loadable<Value, Failure>,
        retryTitleKey: String = "common.retry",
        retryIdentifier: String = "common.retry",
        failureTitle: @escaping (Failure) -> String,
        failureDetail: @escaping (Failure) -> String? = { _ in nil },
        onRetry: @escaping () -> Void,
        @ContentBuilder content: @escaping (Value) -> Content,
    ) {
        self.state = state
        self.retryTitleKey = retryTitleKey
        self.retryIdentifier = retryIdentifier
        self.failureTitle = failureTitle
        self.failureDetail = failureDetail
        self.onRetry = onRetry
        self.content = content
    }

    public var body: some View {
        switch state {
        case .idle, .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

        case let .failed(failure):
            FailureState(
                title: failureTitle(failure),
                detail: failureDetail(failure),
                retryTitleKey: retryTitleKey,
                retryIdentifier: retryIdentifier,
                onRetry: onRetry,
            )

        case let .loaded(value):
            content(value)
        }
    }
}

private struct FailureState: View {
    let title: String
    let detail: String?
    let retryTitleKey: String
    let retryIdentifier: String
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: Dimensions.Layout.base) {
            Image(systemName: "exclamationmark.triangle")
                .accessibilityHidden(true)
                .font(.largeTitle)
                .foregroundStyle(.secondary)

            Text(verbatim: title)
                .font(.headline)

            if let detail {
                Text(verbatim: detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }

            Button(#localized(retryTitleKey), action: onRetry)
                .accessibilityIdentifier(retryIdentifier)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
