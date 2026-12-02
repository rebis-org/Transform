public import SwiftUI
import Design
import Macros
import Shared

@MemberwiseInit
public struct LicensesView: View {
    @Bindable private var model: LicensesModel

    public var body: some View {
        #if os(iOS)
            NavigationStack {
                list
                    .navigationDestination(isPresented: showsDetail) { detail }
                    .navigationTitle(#localized("licenses.title"))
                    .navigationBarTitleDisplayMode(.large)
            }
            .task {
                model.load()
            }
        #else
            list
                .sheet(item: selection) { component in
                    LicenseDetailSheet(component: component) { model.dismissDetail() }
                        .equatable()
                }
                .task {
                    model.load()
                }
        #endif
    }

    private var list: some View {
        LoadableContent(
            model.state.components,
            retryTitleKey: "licenses.retry",
            retryIdentifier: "licenses.retry",
            failureTitle: \.title,
            failureDetail: \.message,
            onRetry: { model.load() },
        ) { components in
            LicenseListView(components: components) { model.select($0) }
        }
    }

    #if os(iOS)
        @ViewBuilder private var detail: some View {
            if let component = model.state.selectedComponent {
                LicenseDetailContent(component: component)
                    .navigationTitle(Text(verbatim: component.name))
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
    #endif

    private var showsDetail: Binding<Bool> {
        Binding(
            get: { model.state.selectedComponent != nil },
            set: { presented in
                if !presented { model.dismissDetail() }
            },
        )
    }

    private var selection: Binding<LicenseComponent?> {
        Binding(
            get: { model.state.selectedComponent },
            set: { _ in model.dismissDetail() },
        )
    }
}

private struct LicenseListView: View {
    let components: KeyedArray<LicenseComponent>
    let onSelect: (LicenseComponent) -> Void

    var body: some View {
        Form {
            Section {
                ForEach(components) { component in
                    Button {
                        onSelect(component)
                    } label: {
                        LicenseRow(component: component)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("licenses.\(component.id).row")
                }
            }
        }
        .groupedForm()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LicenseRow: View {
    let component: LicenseComponent

    var body: some View {
        let content = Self.chromeContent(for: component)

        ListRow(
            iconSpacing: 0,
            captionSpacing: 2,
            title: {
                Text(content.title)
                    .font(.body)
            },
            caption: {
                if let caption = content.caption {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            },
            trailing: {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            },
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: Self.accessibilityLabel(for: content)))
        .accessibilityHint(#localized("licenses.showLicenseText"))
    }

    static func chromeContent(for component: LicenseComponent) -> ListRowModel {
        ListRowModel(title: component.name, caption: component.subtitle)
    }

    private static func accessibilityLabel(for content: ListRowModel) -> String {
        [content.title, content.caption]
            .compactMap(\.self)
            .joined(separator: ", ")
    }
}

private struct LicenseDetailContent: View {
    let component: LicenseComponent

    var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: component.name)
                .font(.headline)
                .padding(.top, 12)
                .padding(.bottom, 4)

            LicenseTextCollectionView(licenses: component.licenses)
                .frame(minHeight: 280, idealHeight: 400, maxHeight: 400)
        }
    }
}

@MemberwiseEquatable
private struct LicenseDetailSheet: View, Equatable {
    let component: LicenseComponent
    @EqualityExcluded let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            LicenseDetailContent(component: component)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(#localized("common.close")) { onDismiss() }
                            .keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("licenses.detail.close")
                    }
                }
        }
        .adaptiveSheetWidth(
            minWidth: Dimensions.LicensesSheet.minWidth,
            idealWidth: Dimensions.LicensesSheet.idealWidth,
        )
        .frame(minHeight: 340, idealHeight: 460, maxHeight: 460)
    }
}

private struct LicenseTextCollectionView: View {
    let licenses: [LicenseComponent.LicenseText]
    @State private var selectedLicenseID: String?

    var body: some View {
        if licenses.count <= 1 {
            LicenseTextView(text: licenses.first?.text ?? "")
        } else {
            VStack(spacing: Dimensions.Layout.base) {
                Picker(#localized("licenses.license"), selection: $selectedLicenseID) {
                    ForEach(licenses) { license in
                        Text(verbatim: license.id).tag(Optional(license.id))
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                LicenseTextView(text: selectedLicense?.text ?? licenses.first?.text ?? "")
            }
            .onAppear {
                selectedLicenseID = licenses.first?.id
            }
        }
    }

    private var selectedLicense: LicenseComponent.LicenseText? {
        licenses.first { $0.id == selectedLicenseID }
    }
}

private struct LicenseTextView: View {
    let text: String

    var body: some View {
        ScrollView {
            Text(verbatim: text)
                .font(.body.monospaced())
                .textSelection(.enabled)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
