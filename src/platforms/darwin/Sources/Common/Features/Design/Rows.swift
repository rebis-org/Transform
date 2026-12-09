public import Backend
public import SwiftUI
import Macros
import Shared

@MemberwiseInit
package struct ListRowModel: Equatable {
    package var title: String
    package var caption: String?
    package var trailingValue: String?
}

package struct Row<Icon: View, Label: View, Caption: View, Trailing: View>: View {
    let alignment: VerticalAlignment
    let iconSpacing: CGFloat
    let captionSpacing: CGFloat
    let contentSpacing: CGFloat
    let expands: Bool
    let hoverHighlight: Bool
    let insets: EdgeInsets?
    @ContentBuilder var icon: Icon
    @ContentBuilder var label: Label
    @ContentBuilder var caption: Caption
    @ContentBuilder var trailing: Trailing

    package init(
        iconSpacing: CGFloat = Dimensions.Row.iconSpacing,
        captionSpacing: CGFloat = Dimensions.Row.captionSpacing,
        contentSpacing: CGFloat = 0,
        expands: Bool = true,
        hoverHighlight: Bool = false,
        padding insets: EdgeInsets? = nil,
        alignment: VerticalAlignment = .center,
        @ContentBuilder icon: () -> Icon = { EmptyView() },
        @ContentBuilder title: () -> Label,
        @ContentBuilder caption: () -> Caption = { EmptyView() },
        @ContentBuilder trailing: () -> Trailing = { EmptyView() },
    ) {
        self.iconSpacing = iconSpacing
        self.captionSpacing = captionSpacing
        self.contentSpacing = contentSpacing
        self.expands = expands
        self.hoverHighlight = hoverHighlight
        self.insets = insets
        self.alignment = alignment
        self.icon = icon()
        label = title()
        self.caption = caption()
        self.trailing = trailing()
    }

    package var body: some View {
        HStack(alignment: alignment, spacing: iconSpacing) {
            icon

            HStack(spacing: contentSpacing) {
                VStack(alignment: .leading, spacing: captionSpacing) {
                    label
                    caption
                }

                if expands {
                    Spacer(minLength: Dimensions.Layout.base)
                }

                trailing
            }
        }
        .modifier(OptionalRowPadding(insets: insets))
        .modifier(ListRowHover(isEnabled: hoverHighlight))
    }
}

package typealias ListRow<Icon: View, Title: View, Caption: View, Trailing: View> = Row<Icon, Title, Caption, Trailing>
package typealias ValueRow<Label: View, Caption: View, Trailing: View> = Row<EmptyView, Label, Caption, Trailing>
package typealias ActionRow<Leading: View, Trailing: View> = Row<EmptyView, Leading, EmptyView, Trailing>

extension Row where Icon == EmptyView {
    package init(
        captionSpacing: CGFloat = Dimensions.Row.captionSpacing,
        @ContentBuilder label: () -> Label,
        @ContentBuilder caption: () -> Caption = { EmptyView() },
        @ContentBuilder trailing: () -> Trailing,
    ) {
        self.init(
            iconSpacing: 0,
            captionSpacing: captionSpacing,
            contentSpacing: Dimensions.Layout.base,
            expands: true,
            alignment: .firstTextBaseline,
            title: label,
            caption: caption,
            trailing: trailing,
        )
    }
}

extension Row where Icon == EmptyView, Label == Text {
    package init(
        _ title: String,
        @ContentBuilder trailing: () -> Trailing,
    ) where Caption == EmptyView {
        self.init(label: { Text(title) }, trailing: trailing)
    }

    package init(
        _ title: String,
        @ContentBuilder caption: () -> Caption,
        @ContentBuilder trailing: () -> Trailing,
    ) {
        self.init(label: { Text(title) }, caption: caption, trailing: trailing)
    }
}

extension Row where Icon == EmptyView, Label == Text, Caption == EmptyView {
    package init(
        _ label: Text,
        @ContentBuilder trailing: () -> Trailing,
    ) {
        self.init(label: { label }, trailing: trailing)
    }
}

extension Row where Icon == EmptyView, Caption == EmptyView {
    package init(
        @ContentBuilder leading: () -> Label,
        @ContentBuilder trailing: () -> Trailing,
    ) {
        self.init(
            iconSpacing: 0,
            contentSpacing: Dimensions.Layout.base,
            expands: true,
            alignment: .firstTextBaseline,
            title: leading,
            trailing: trailing,
        )
    }
}

extension Row where Icon == EmptyView, Caption == EmptyView, Trailing == Text {
    package init(note: String, @ContentBuilder leading: () -> Label) {
        self.init(leading: leading) { Text(note).rowNote() }
    }
}

extension Text {
    package func rowNote() -> Text {
        font(.caption).foregroundStyle(.secondary)
    }
}

private struct OptionalRowPadding: ViewModifier {
    let insets: EdgeInsets?

    package func body(content: Content) -> some View {
        if let insets {
            content.padding(insets)
        } else {
            content
        }
    }
}

private struct ListRowHover: ViewModifier {
    let isEnabled: Bool
    @State private var isHovering = false

    package func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .animatableHighlight(
                isActive: isEnabled && isHovering,
                color: Wash.hover,
                opacity: Wash.opacity,
                shape: RoundedRectangle(cornerRadius: Dimensions.Radius.chip, style: .continuous),
            )
            .animation(Motion.highlight.respectingReduceMotion, value: isHovering)
            .onHover { hovering in
                guard isEnabled else { return }

                isHovering = hovering
            }
    }
}
