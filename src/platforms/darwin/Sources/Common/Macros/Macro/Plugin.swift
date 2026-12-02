public import SwiftSyntaxMacros
import SwiftCompilerPlugin

@main
struct MacroPlugin: CompilerPlugin {
    let providingMacros: [any Macro.Type] = [
        PreferenceKeysMacro.self,
        PreferenceDomainMacro.self,
        ClientMacro.self,
        MemberwiseInitMacro.self,
        MemberwiseEquatableMacro.self,
        MarkerMacro.self,
        CaseIdentifiableMacro.self,
        TransitionTableMacro.self,
        ObservablePreferenceDomainMacro.self,
        PreferenceObservedMacro.self,
        LocalizedMacro.self,
    ]
}
