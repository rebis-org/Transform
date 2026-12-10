public import Backend
public import Shared
public import SwiftUI
import Design
import Macros

@MemberwiseInit
public struct TaskProgressHUD: View {
    public let tasks: KeyedArray<TaskProgressSnapshot>
    public var showsHeader: Bool = true
    public var showsSurface: Bool = true
    public let showsThroughputChart: Bool
    public let sampleCount: Int
    public let onCancel: (TaskProgressSnapshot.ID) -> Void
    public let onResume: (TaskProgressSnapshot.ID) -> Void
    public let onDismiss: (() -> Void)?
    public var onRowsHeightChange: (@MainActor (CGFloat) -> Void)?

    public var body: some View {
        surface(content)
            .onPreferenceChange(HUDContentHeightKey.self) { height in
                guard height > 0 else { return }

                MainActor.assumeIsolated { onRowsHeightChange?(height) }
            }
            .accessibilityIdentifier("home.hud")
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader {
                header
                    .padding(.horizontal, Dimensions.Layout.section)
                    .padding(.vertical, Dimensions.Layout.spacious)

                Divider()
            }

            ScrollView {
                rows
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollClipDisabled()
        }
        .frame(
            minWidth: Dimensions.HUD.minWidth,
            maxWidth: Dimensions.HUD.maxWidth,
            alignment: .leading,
        )
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: Dimensions.Layout.section) {
            ForEach(tasks) { task in
                TaskProgressRow(
                    task: task,
                    onCancel: onCancel,
                    onResume: onResume,
                    chartSampleCount: showsThroughputChart ? sampleCount : nil,
                    showsCancelWhenUnavailable: true,
                )
                .equatable()
            }
        }
        .padding(Dimensions.Layout.section)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: HUDContentHeightKey.self, value: proxy.size.height)
            }
        }
    }

    @ContentBuilder
    private func surface(_ content: some View) -> some View {
        if showsSurface {
            content
                .glassSurface(in: RoundedRectangle(cornerRadius: Dimensions.Radius.control))
                .clipShape(RoundedRectangle(cornerRadius: Dimensions.Radius.control))
                .shadow(
                    color: shadowColor.opacity(Motion.modalShadowOpacity),
                    radius: Motion.modalShadowRadius,
                    x: 0,
                    y: 0,
                )
        } else {
            content
        }
    }

    private var shadowColor: Color {
        #if canImport(AppKit)
            Color(nsColor: .shadowColor)
        #else
            .black
        #endif
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text(#localized("queue.taskCenter"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 0)

            Text(runningTasksLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel(runningTasksLabel)

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(#localized("common.close"))
                .padding(.leading, Dimensions.Layout.base)
            }
        }
    }

    private var runningTasksLabel: String {
        #localized("queue.tasksRunning", tasks.filter(\.isActive).count)
    }
}

private struct HUDContentHeightKey: SwiftUI.PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
