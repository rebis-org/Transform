import Observation

@attached(member, names: arbitrary)
public macro PreferenceKeys(namePrefix: String) = #externalMacro(module: "Macro", type: "PreferenceKeysMacro")

@attached(member, names: arbitrary)
public macro PreferenceDomain(projection: Bool) = #externalMacro(module: "Macro", type: "PreferenceDomainMacro")

@attached(member, names: named(init))
public macro Client() = #externalMacro(module: "Macro", type: "ClientMacro")

@attached(member, names: named(init))
public macro MemberwiseInit(access: String = "public") = #externalMacro(module: "Macro", type: "MemberwiseInitMacro")

@attached(member, names: named(init), named(tree))
public macro ModsWire() = #externalMacro(module: "Macro", type: "ModsWireMacro")

@attached(peer)
public macro Wire(_ key: String) = #externalMacro(module: "Macro", type: "MarkerMacro")

@attached(peer)
public macro WireOptional() = #externalMacro(module: "Macro", type: "MarkerMacro")

@attached(peer)
public macro WireLenient() = #externalMacro(module: "Macro", type: "MarkerMacro")

@attached(member, names: named(==), named(hash(into:)))
public macro MemberwiseEquatable() = #externalMacro(module: "Macro", type: "MemberwiseEquatableMacro")

@attached(peer)
public macro EqualityExcluded() = #externalMacro(module: "Macro", type: "MarkerMacro")

@attached(peer)
public macro PreferenceGroup(_ name: String) = #externalMacro(module: "Macro", type: "MarkerMacro")

@attached(peer)
public macro PreferenceExcluded() = #externalMacro(module: "Macro", type: "MarkerMacro")

@attached(member, names: named(id))
public macro CaseIdentifiable() = #externalMacro(module: "Macro", type: "CaseIdentifiableMacro")

@attached(member, names: named(lookup), named(next))
public macro TransitionTable<Phase, Event>() = #externalMacro(module: "Macro", type: "TransitionTableMacro")

@attached(member, names: arbitrary)
@attached(memberAttribute)
@attached(extension, conformances: Observable)
public macro ObservablePreferenceDomain() = #externalMacro(module: "Macro", type: "ObservablePreferenceDomainMacro")

@attached(accessor, names: named(get), named(set))
public macro PreferenceObserved() = #externalMacro(module: "Macro", type: "PreferenceObservedMacro")

@attached(peer)
public macro StorageKey(_ key: Any) = #externalMacro(module: "Macro", type: "MarkerMacro")

@freestanding(expression)
public macro localized(_ key: String, _ values: Any...) -> String = #externalMacro(
    module: "Macro",
    type: "LocalizedMacro",
)
