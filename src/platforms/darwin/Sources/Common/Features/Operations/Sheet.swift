#if canImport(AppKit)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif
package import Shared
package import SwiftUI
import Backend
import Design
import Macros

package enum OperationContainer {
    case sheet
    case pushed
}

#if canImport(AppKit)
    struct Sizing: ViewModifier {
        let width: CGFloat
        var maxHeight: CGFloat?

        // periphery:ignore
        @State private var height: CGFloat = Dimensions.OperationSheet.height

        func body(content: Content) -> some View {
            content
                .adaptiveSheetHeight(
                    $height,
                    minHeight: Dimensions.OperationSheet.height,
                    maxHeight: maxHeight,
                )
                .adaptiveSheetWidth(minWidth: width, idealWidth: width)
        }
    }
#endif

package struct OperationSheet<Content: View, Secondary: View>: View {
    @Bindable package var model: OperationModel
    let width: CGFloat
    let container: OperationContainer

    #if canImport(AppKit)
        @State private var presentingScreen: NSScreen?
    #endif

    private let form: () -> Content
    private let secondaryActions: () -> Secondary

    package init(
        model: OperationModel,
        width: CGFloat,
        container: OperationContainer = .sheet,
        @ContentBuilder secondary: @escaping () -> Secondary,
        @ContentBuilder form: @escaping () -> Content,
    ) {
        self.model = model
        self.width = width
        self.container = container
        secondaryActions = secondary
        self.form = form
    }

    package var body: some View {
        #if canImport(AppKit)
            SheetFrame(
                title: model.kindDescriptor.verb,
                subject: model.sheetSubject,
                outcome: model.sheetOutcome,
                primaryTitle: model.kindDescriptor.verb,
                isPrimaryEnabled: model.canRun,
                onPrimary: { model.run() },
                onCancel: { model.dismiss() },
                secondary: secondaryActions,
            ) { sheetBody }
                .modifier(Sizing(width: width, maxHeight: maxSheetHeight))
                .background(PresentingScreenProbe(screen: $presentingScreen))
                .onChange(of: model.isRunning) { _, isRunning in
                    if isRunning { model.dismiss() }
                }
                .presentedErrorAlert(model: model)
        #else
            VStack(spacing: 0) {
                if let notice = model.state.notice {
                    NoticeBanner(notice: notice.message)
                        .padding(.horizontal, Dimensions.Layout.sheet)
                        .padding(.vertical, Dimensions.Layout.medium)
                }
                switch container {
                case .sheet:
                    NavigationStack {
                        compactForm
                            .toolbar { operationToolbar }
                    }
                    .operationSheetSizing()

                case .pushed:
                    VStack(spacing: 0) {
                        compactForm

                        if !model.isRunning {
                            Divider()

                            SheetRunButton(model: model)
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, Dimensions.Layout.sheet)
                                .padding(.vertical, Dimensions.Layout.spacious)
                        }
                    }
                    .navigationBarBackButtonHidden(true)
                    .navigationBarTitleDisplayMode(.inline)
                    .navigationTitle(model.kindDescriptor.verb)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            SheetDismissButton(model: model)
                        }
                        ToolbarItem(placement: .primaryAction) {
                            secondaryActions()
                        }
                    }
                }
            }
            .presentedErrorAlert(model: model)
        #endif
    }

    #if canImport(AppKit)
        @ContentBuilder private var sheetBody: some View {
            if let notice = model.state.notice {
                NoticeBanner(notice: notice.message)
                    .symbolEffectWiggleIfAllowed(value: notice)
            }

            form()
                .disabled(model.isRunning || model.state.starting)
        }

        private var maxSheetHeight: CGFloat {
            (presentingScreen?.visibleFrame.height ?? 800) * DesignMetrics.current.sheetHeightCap
        }
    #else
        private var compactForm: some View {
            Form {
                if model.isRunning {
                    LabeledContent(#localized("sheet.status")) {
                        OperationRunningControls(model: model)
                    }
                    .accessibilityElement(children: .contain)
                }

                form()
                    .disabled(model.isRunning || model.state.starting)
            }
            .groupedForm()
        }

        @ContentBuilder private var operationToolbar: some ToolbarContent {
            ToolbarItem(placement: .cancellationAction) {
                SheetDismissButton(model: model)
            }
            ToolbarItem(placement: .primaryAction) {
                secondaryActions()
            }
            ToolbarItem(placement: .confirmationAction) {
                SheetRunButton(model: model)
            }
        }
    #endif
}

#if !canImport(AppKit)
    extension View {
        @ContentBuilder
        fileprivate func operationSheetSizing() -> some View {
            if #available(iOS 18.0, *) {
                presentationSizing(.form)
                    .presentationDragIndicator(.visible)
            } else {
                presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
        }
    }
#endif

#if canImport(AppKit)
    private struct PresentingScreenProbe: NSViewRepresentable {
        @Binding var screen: NSScreen?

        func makeNSView(context _: Context) -> NSView {
            let view = NSView()
            update(with: view)
            return view
        }

        func updateNSView(_ nsview: NSView, context _: Context) {
            update(with: nsview)
        }

        @MainActor
        private func update(with view: NSView) {
            let newScreen = unsafe view.window?.screen ?? NSScreen.main
            if newScreen !== screen {
                screen = newScreen
            }
        }
    }
#endif

@MemberwiseInit(access: "internal")
@MemberwiseEquatable
struct PathRow: View, Equatable {
    let label: String
    let path: String?
    let placeholder: String
    var isChooseDisabled: Bool = false
    @EqualityExcluded let onChoose: () -> Void

    var body: some View {
        ValueRow(Text(label)) {
            HStack(spacing: Dimensions.Layout.base) {
                Group {
                    if let path {
                        Text(verbatim: path)
                    } else {
                        Text(placeholder)
                    }
                }
                .foregroundStyle(path == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)

                Button(#localized("sheet.choose"), action: onChoose)
                    .disabled(isChooseDisabled)
            }
        }
    }
}

extension OperationModel {
    var sheetSubject: String? {
        let sources = state.sources
        guard !sources.isEmpty else { return nil }
        guard sources.count > 1 else { return sources[0].lastPathComponent }

        return #localized("sheet.sourceCount", Int64(sources.count))
    }

    var sheetOutcome: String? {
        guard let destination = state.destination else { return nil }

        return #localized("sheet.outcome", destination.lastPathComponent)
    }
}

package struct OperationSheetModifier<SheetContent: View>: ViewModifier {
    @Binding package var model: OperationModel?
    private let sheet: (OperationModel) -> SheetContent

    package init(
        model: Binding<OperationModel?>,
        @ContentBuilder sheet: @escaping (OperationModel) -> SheetContent,
    ) {
        _model = model
        self.sheet = sheet
    }

    package func body(content: Content) -> some View {
        content.sheet(item: $model) { operationModel in
            sheet(operationModel)
        }
    }
}

extension View {
    package func operationSheet(
        model: Binding<OperationModel?>,
        @ContentBuilder sheet: @escaping (OperationModel) -> some View,
    ) -> some View {
        modifier(OperationSheetModifier(model: model, sheet: sheet))
    }
}

@MemberwiseInit
struct OperationRunningControls: View {
    @Bindable package var model: OperationModel

    package var body: some View {
        HStack(spacing: Dimensions.Layout.base) {
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)

            Text(model.kindDescriptor.progressTitle)
                .foregroundStyle(.secondary)

            Spacer(minLength: 0)

            if model.isSuspendable {
                Button(#localized("sheet.pause")) {
                    model.suspend()
                }
                .disabled(model.task?.cancelConfirmationPending == true)
                .accessibilityLabel(#localized("sheet.pauseRunning"))
                .accessibilityIdentifier("operation.\(model.kind.rawValue).pause")
                .fixedSize()
                .layoutPriority(1)
            }

            Button(#localized("common.cancel")) {
                model.cancel()
            }
            .disabled(model.task?.cancelConfirmationPending == true)
            .accessibilityLabel(#localized("sheet.cancelRunning"))
            .accessibilityIdentifier("operation.\(model.kind.rawValue).cancel")
            .fixedSize()
            .layoutPriority(1)
        }
    }
}

@MemberwiseInit
struct SheetDismissButton: View {
    @Bindable package var model: OperationModel

    package var body: some View {
        Button(#localized("common.cancel"), role: .cancel) {
            model.dismiss()
        }
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel(#localized("sheet.cancelSheet"))
        .accessibilityIdentifier("operation.\(model.kind.rawValue).dismiss")
    }
}

@MemberwiseInit
struct SheetRunButton: View {
    @Bindable package var model: OperationModel

    package var body: some View {
        Button(model.kindDescriptor.verb) {
            model.run()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!model.canRun)
        .accessibilityLabel(#localized("sheet.runNow"))
        .accessibilityIdentifier("operation.\(model.kind.rawValue).run")
    }
}

struct DetectedFormatRow: View {
    var label: String
    var format: Format?

    var body: some View {
        if let format {
            LabeledContent(label) {
                Text(format.rawValue.uppercased())
                    .font(.body.monospaced())
            }
        }
    }
}

struct FormatPickerRow: View {
    let title: String
    @Binding var selection: Format?
    let offered: [Format]

    var body: some View {
        Picker(title, selection: Binding(
            get: { selection ?? (offered.first ?? .zip) },
            set: { selection = $0 },
        )) {
            ForEach(offered, id: \.self) { format in
                Label {
                    Text(format.rawValue.uppercased())
                } icon: {
                    Image(systemName: format.isContainer ? "doc.zipper" : "doc")
                        .accessibilityHidden(true)
                        .symbolReplaceTransitionIfAllowed()
                }
                .tag(format)
            }
        }
    }
}

@MemberwiseInit(access: "package")
package struct SavePresetButton: View {
    @Bindable package var model: OperationModel
    @State private var presetName: String = ""
    @State private var isNamingPreset: Bool = false
    @State private var kind: ConfigurationKind = .prefab

    package var body: some View {
        Menu {
            Button(#localized("settings.presets.saveAsPrefab")) { beginSaving(.prefab) }
                .accessibilityIdentifier("settings.presets.saveCurrent")
            Button(#localized("settings.presets.saveAsPreset")) { beginSaving(.preset) }
                .accessibilityIdentifier("settings.presets.saveCurrentPreset")
        } label: {
            Text(#localized("settings.presets.saveCurrent"))
        }
        .alert(#localized("settings.presets.saveCurrent"), isPresented: $isNamingPreset) {
            TextField(#localized("common.name"), text: $presetName)
            Button(#localized("common.cancel"), role: .cancel) { presetName = "" }
            Button(#localized("common.save")) {
                model.saveCurrentPreset(named: presetName, kind: kind)
                presetName = ""
            }
        }
    }

    private func beginSaving(_ configurationKind: ConfigurationKind) {
        kind = configurationKind
        isNamingPreset = true
    }
}

@MemberwiseInit
struct PresetChooser: View {
    @Bindable private var model: OperationModel

    var body: some View {
        if !model.configurations.isEmpty {
            Picker(#localized("settings.presets.select"), selection: selection) {
                Text(#localized("settings.presets.custom")).tag(UUID?.none)
                ForEach(model.configurations) { configuration in
                    Text(label(for: configuration)).tag(Optional(configuration.id))
                }
            }
            .accessibilityIdentifier("operation.presets.select")
        }
    }

    private func label(for configuration: PresetSummary) -> String {
        let kind = configuration.kind == .prefab
            ? #localized("settings.presets.kind.prefab")
            : #localized("settings.presets.kind.preset")

        return "\(kind) \(configuration.name)"
    }

    private var selection: Binding<UUID?> {
        Binding(
            get: {
                guard let id = model.selectedPresetID,
                      model.configurations.contains(where: { $0.id == id })
                else { return nil }

                return id
            },
            set: { id in
                if let id {
                    model.selectPreset(id)
                } else {
                    model.clearConfigurationSelection()
                }
            },
        )
    }
}

struct DecodeParametersSection: View {
    let format: Format?
    @Binding var options: StdKitDecompressionOptions

    var body: some View {
        if let surface = format?.decodeSurface, !surface.isEmpty {
            Section {
                DecodeParameterRows(
                    options: $options,
                    surface: surface,
                    identifierPrefix: nil,
                )
            } header: {
                Text(#localized("options.decodeParameters"))
            }
        }
    }
}

@MemberwiseInit
struct OperationOptionsEditor: View {
    @Bindable private var model: OperationModel

    var body: some View {
        switch model.kind.form.options {
        case .compression:
            compression

        case .extraction:
            extraction

        case .decompression:
            decompression
        }
    }

    @ContentBuilder private var compression: some View {
        if model.kind.form.showsPlanningBound || !model.configurations.isEmpty {
            Section {
                PresetChooser(model: model)

                if model.kind.form.showsPlanningBound {
                    Toggle(
                        #localized("options.usePlanningBound"),
                        isOn: $model.options.usePlanningBound,
                    )
                }
            } header: {
                Text(#localized("options.generalParameters"))
            }
        }
        CompressionOptionsEditor(
            options: $model.options,
            format: model.format,
            locksStoredParameters: model.isConfigurationLocked,
            inheritedRuleCount: model.inheritedRuleCount,
        )
    }

    @ContentBuilder private var extraction: some View {
        Section {
            Toggle(
                #localized("settings.archives.allowBackslashes"),
                isOn: $model.options.zipExtraction.allowBackslashes,
            )
            .disabled(model.isConfigurationLocked)

            StepperField(
                title: #localized("options.stripComponents"),
                value: stripComponents,
                range: 0 ... 64,
                step: 1,
            )
            .disabled(model.isConfigurationLocked)
            .accessibilityIdentifier("operation.extract.stripComponents")

            Toggle(
                #localized("options.excludeEmptyTARDirectories"),
                isOn: $model.options.tarExtraction.excludeEmptyDirectories,
            )
            .disabled(model.isConfigurationLocked)

            Toggle(
                #localized("options.ignoreTARModes"),
                isOn: $model.options.tarExtraction.ignoreModes,
            )
            .disabled(model.isConfigurationLocked)

            Toggle(
                #localized("common.inheritQuarantineAttribute"),
                isOn: $model.options.inheritsQuarantine,
            )

            SafetyLimitPicker(resourceLimit: $model.options.resourceLimit)
        } header: {
            Text(#localized(extractionHeaderKey))
        }

        DecodeParametersSection(format: model.format, options: $model.options.decompression)

        if model.showsPassword {
            Section {
                PasswordSecureField(
                    password: $model.options.password,
                    warning: model.requiresPassword ? #localized("error.cryptoPasswordRequired") : nil,
                )
                if model.offersSubset {
                    Toggle(
                        #localized("options.skipEncryptedEntries"),
                        isOn: skipsUnreadableEntries,
                    )
                    .accessibilityIdentifier("operation.extract.skipEncryptedEntries")
                }
            } header: {
                Text(#localized("options.passwordParameters"))
            }
        }

        ExclusionOptionsEditor(options: $model.options, inheritedRuleCount: model.inheritedRuleCount)
    }

    @ContentBuilder private var decompression: some View {
        Section {
            SafetyLimitPicker(resourceLimit: $model.options.resourceLimit)
        } header: {
            Text(#localized(decompressionHeaderKey))
        }

        DecodeParametersSection(format: model.format, options: $model.options.decompression)
    }

    private var extractionHeaderKey: String {
        operationOptionsHeaderKey(format: model.format, hasExtraParameters: model.showsPassword)
    }

    private var decompressionHeaderKey: String {
        operationOptionsHeaderKey(format: model.format, hasExtraParameters: false)
    }

    private var stripComponents: Binding<UInt64> {
        Binding(
            get: { max(model.options.zipExtraction.stripComponents, model.options.tarExtraction.stripComponents) },
            set: { count in
                model.options.zipExtraction.stripComponents = count
                model.options.tarExtraction.stripComponents = count
            },
        )
    }

    private var skipsUnreadableEntries: Binding<Bool> {
        Binding(
            get: { model.options.skipsUnreadableEntries ?? false },
            set: { model.options.skipsUnreadableEntries = $0 },
        )
    }
}

private func operationOptionsHeaderKey(format: Format?, hasExtraParameters: Bool) -> String {
    if format?.decodeSurface.isEmpty == false || hasExtraParameters { "options.generalParameters" } else { "sheet.parameters" }
}

@MemberwiseInit
package struct OperationSheetView: View {
    @Bindable package var model: OperationModel
    package var container: OperationContainer = .sheet

    package var body: some View {
        OperationSheet(
            model: model,
            width: model.kind.form.width,
            container: container,
            secondary: { secondary },
        ) {
            form
        }
    }

    @ContentBuilder private var form: some View {
        sourceRow
        formatRow
        destinationRow

        if model.kind.form.showsCapacityGauge {
            DestinationCapacityGauge(capacity: model.state.capacity)
        }

        if model.kind.form.showsPresetChooser {
            PresetChooser(model: model)
        }

        OperationOptionsEditor(model: model)
    }

    @ContentBuilder private var sourceRow: some View {
        switch model.kind.form.source {
        case .multiple:
            PathRow(
                label: #localized("sheet.sources"),
                path: model.state.sources.isEmpty
                    ? nil
                    : model.state.sources.map(\.lastPathComponent).joined(separator: ", "),
                placeholder: #localized("sheet.sources.empty"),
            ) {
                model.chooseSources()
            }
            .equatable()

        case let .single(titleKey, emptyKey):
            PathRow(
                label: #localized(titleKey),
                path: model.state.sources.first?.path,
                placeholder: #localized(emptyKey),
            ) {
                model.chooseSources()
            }
            .equatable()

        case .archive:
            PathRow(
                label: #localized("sheet.archive"),
                path: model.state.sources.first?.path,
                placeholder: #localized("sheet.archive.empty"),
            ) {
                model.chooseSources()
            }
            .equatable()
        }
    }

    @ContentBuilder private var formatRow: some View {
        switch model.kind.form.format {
        case let .picker(titleKey):
            FormatPickerRow(
                title: #localized(titleKey),
                selection: $model.format,
                offered: model.kind.offeredFormats(in: model.capabilities),
            )
            .disabled(model.isConfigurationLocked)

        case let .detected(labelKey):
            DetectedFormatRow(label: #localized(labelKey), format: model.format)
        }
    }

    private var destinationRow: some View {
        PathRow(
            label: #localized(model.kind.form.destination.titleKey),
            path: model.state.destination?.path,
            placeholder: #localized("sheet.destination.empty"),
            isChooseDisabled: destinationChooseDisabled,
        ) {
            model.chooseDestination()
        }
        .equatable()
    }

    @ContentBuilder private var secondary: some View {
        switch model.kind.form.secondary {
        case .savePreset:
            SavePresetButton(model: model)

        case .absent:
            EmptyView()
        }
    }

    private var destinationChooseDisabled: Bool {
        switch model.kind.form.source {
        case .multiple:
            !model.canChooseDestination

        case .archive, .single:
            model.state.sources.isEmpty || model.gateNotice != nil
        }
    }
}

@MemberwiseInit
package struct DestinationCapacityGauge: View {
    let capacity: VolumeCapacity?

    package var body: some View {
        if let capacity, let totalBytes = capacity.total, let availableBytes = capacity.available, totalBytes.value > 0 {
            let usedBytes = totalBytes - min(availableBytes, totalBytes)
            let fraction = usedBytes.converted(to: .bytes).value / totalBytes.converted(to: .bytes).value
            let freeText = OperationFormatting.byteCount(availableBytes)
            let totalText = OperationFormatting.byteCount(totalBytes)
            let freeOfTotal = #localized("sheet.diskFreeOfTotal", freeText, totalText)
            let needsSymbol = AccessibilitySettings.differentiatesWithoutColor || AccessibilitySettings.increasesContrast

            Gauge(value: fraction, in: 0 ... 1) {
                Text(#localized("sheet.destinationDisk"))
            } currentValueLabel: {
                HStack(spacing: Dimensions.Layout.base) {
                    if needsSymbol, let symbol = capacitySymbol(fraction) {
                        Image(systemName: symbol)
                            .accessibilityHidden(true)
                    }

                    Text(freeOfTotal)
                        .font(.caption.monospacedDigit())
                }
            }
            .gaugeStyle(.linearCapacity)
            .tint(gaugeTint(fraction, increasesContrast: AccessibilitySettings.increasesContrast))
            .accessibilityLabel(#localized("sheet.destinationDisk"))
            .accessibilityValue(freeOfTotal)
        }
    }

    private func gaugeColor(for fraction: Double) -> Color {
        switch fraction {
        case ..<0.8:
            Palette.success

        case ..<0.95:
            Palette.warning

        default:
            Palette.destructive
        }
    }

    private func capacitySymbol(_ fraction: Double) -> String? {
        switch fraction {
        case ..<0.8:
            nil

        case ..<0.95:
            "exclamationmark.triangle.fill"

        default:
            "xmark.octagon.fill"
        }
    }

    private func gaugeTint(_ fraction: Double, increasesContrast: Bool) -> Color {
        if increasesContrast { .primary } else { gaugeColor(for: fraction) }
    }
}
