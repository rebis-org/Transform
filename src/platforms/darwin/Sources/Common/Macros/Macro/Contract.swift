import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

public enum Contract: Error, CustomStringConvertible {
    case keysNeedsPrefix
    case groupedNonKey(member: String, group: String)
    case groupNameShape(String)
    case domainNeedsKeyEnum
    case domainProjectionNeedsStruct
    case domainUnreadableValueType(String)
    case clientRequiresVar(String)
    case clientRequiresSendable(String)
    case clientEmpty
    case explicitType(String)
    case memberwiseEmpty
    case memberwiseNotStructOrClass
    case memberwiseNeedsEquatableOrHashable
    case closureMember(String)
    case caseNotEnum
    case caseNeedsIdentifiable
    case caseNeedsCase
    case transitionNeedsTypeArguments
    case transitionNeedsRows
    case transitionRowShape
    case duplicateTransitionRow
    case markerNeedsStoredProperty(String)
    case storageKeyNeedsExpression
    case storageKeyNeedsVar
    case observableNeedsClass
    case observableNeedsFinal
    case observableNeedsMainActor
    case observableNeedsTypeAnnotation(String)
    case declaredStoreNeedsInitializer
    case declaredRequiredMember(String)
    case localizedNeedsKey
    case localizedTooManyValues
    case localizedUnknown(String, nearest: String?)
    case localizedArity(String, declared: Int, passed: Int)
    case nonIdentifierPattern(String)
    case conditionalMember(String)
    case boolArgumentNotLiteral(String)
    case stringArgumentNotLiteral(String)
    case unexpectedAttributeArgument(String)
    case invalidAccess(String)

    public var description: String {
        switch self {
        case .keysNeedsPrefix:
            "PreferenceKeys requires a namePrefix string literal."

        case let .groupedNonKey(member, group):
            "`\(member)` declares group `\(group)` but is not a preference key; only a stored key or a key binding joins a group."

        case let .groupNameShape(group):
            "group name `\(group)` must be lowerCamelCase, because it names the emitted list."

        case .domainNeedsKeyEnum:
            "PreferenceDomain requires a nested Key enum."

        case .domainProjectionNeedsStruct:
            "PreferenceDomain(projection:) applies to a struct."

        case let .domainUnreadableValueType(name):
            "PreferenceDomain cannot read the value type of key \(name); declare PreferenceKey<T> or add @PreferenceExcluded."

        case let .clientRequiresVar(name):
            "Client requires var members; `\(name)` is let."

        case let .clientRequiresSendable(name):
            "Client requires stored @Sendable closure vars; `\(name)` is not one."

        case .clientEmpty:
            "Client requires at least one stored @Sendable closure var."

        case let .explicitType(name):
            "MemberwiseInit requires an explicit type annotation on `\(name)`; an inferred type would silently drop it from the initializer."

        case .memberwiseEmpty:
            "MemberwiseInit requires at least one initializable stored property."

        case .memberwiseNotStructOrClass:
            "MemberwiseEquatable applies to a struct or a class."

        case .memberwiseNeedsEquatableOrHashable:
            "MemberwiseEquatable requires an Equatable or Hashable conformance on the declaration."

        case let .closureMember(name):
            "`\(name)` is a closure and has no value equality; mark it @EqualityExcluded."

        case .caseNotEnum:
            "CaseIdentifiable applies to an enum."

        case .caseNeedsIdentifiable:
            "CaseIdentifiable requires an Identifiable conformance on the declaration."

        case .caseNeedsCase:
            "CaseIdentifiable requires at least one enum case."

        case .transitionNeedsTypeArguments:
            "TransitionTable requires <Phase, Event> type arguments."

        case .transitionNeedsRows:
            "TransitionTable requires a `static let rows` array literal of row initializers."

        case .transitionRowShape:
            "Each row must be `.init(phase:event:next:)` with literal member references."

        case .duplicateTransitionRow:
            "duplicate phase and event row; the runtime table would silently keep the last"

        case let .markerNeedsStoredProperty(name):
            "`@\(name)` applies to a stored property."

        case .storageKeyNeedsExpression:
            "@StorageKey requires a key expression such as `Key.flagKey`."

        case .storageKeyNeedsVar:
            "@StorageKey applies to a mutable stored property; a let cannot be persisted."

        case .observableNeedsClass:
            "`@ObservablePreferenceDomain` applies to a class."

        case .observableNeedsFinal:
            "`@ObservablePreferenceDomain` requires a final class."

        case .observableNeedsMainActor:
            "`@ObservablePreferenceDomain` requires a @MainActor class."

        case let .observableNeedsTypeAnnotation(name):
            "`\(name)` needs an explicit type annotation; the generated accessors replace the stored property."

        case .declaredStoreNeedsInitializer:
            "`preferenceStores` is declared, so `@ObservablePreferenceDomain` cannot generate the storage initializer; declare an initializer that assigns it."

        case let .declaredRequiredMember(name):
            "The type declares `\(name)`; the macro MUST generate that member."

        case .localizedNeedsKey:
            "#localized needs a catalog key."

        case .localizedTooManyValues:
            "#localized substitutes at most two values."

        case let .localizedUnknown(key, nearest):
            nearest.map { "'\(key)' is not a catalog key; '\($0)' is the nearest one." }
                ?? "'\(key)' is not a catalog key."

        case let .localizedArity(key, declared, passed):
            "'\(key)' declares \(declared) \(declared == 1 ? "value" : "values"); the call passes \(passed)."

        case let .nonIdentifierPattern(pattern):
            "`\(pattern)` is not an identifier pattern; declare one stored property per name."

        case let .conditionalMember(name):
            "`\(name)` is inside a conditional compilation clause; a generated member cannot carry the condition. Move it out of the clause."

        case let .boolArgumentNotLiteral(label):
            "PreferenceDomain requires a Boolean literal for `\(label)`."

        case let .stringArgumentNotLiteral(label):
            "A string literal is required for `\(label)`."

        case let .unexpectedAttributeArgument(label):
            "The attribute has no `\(label)` argument."

        case let .invalidAccess(value):
            "MemberwiseInit accepts public, package, internal, fileprivate, or private for access; `\(value)` is not one."
        }
    }

    private var identifier: String {
        switch self {
        case .groupedNonKey:
            "groupedNonKey"

        case .groupNameShape:
            "groupNameShape"

        case .closureMember:
            "closureMember"

        case .duplicateTransitionRow:
            "duplicateTransitionRow"

        case .observableNeedsTypeAnnotation:
            "preferencePropertyType"

        default:
            "contract"
        }
    }

    var diagnosticID: MessageID { MessageID(domain: "TransformMacro", id: identifier) }
}

struct ContractMessage: DiagnosticMessage {
    let message: String
    let diagnosticID: MessageID
    var severity: DiagnosticSeverity { .error }
}

struct ContractFixIt: FixItMessage {
    let message: String
    let fixItID: MessageID
}

extension Contract {
    func diagnose(
        at node: some SyntaxProtocol,
        in context: some MacroExpansionContext,
        fixIts: [FixIt] = [],
    ) {
        context.diagnose(
            Diagnostic(
                node: node,
                message: ContractMessage(message: description, diagnosticID: diagnosticID),
                fixIts: fixIts,
            ),
        )
    }
}

func exclusionFixIt(for declaration: VariableDeclSyntax) -> FixIt {
    let start = declaration.positionAfterSkippingLeadingTrivia
    return FixIt(
        message: ContractFixIt(
            message: "Add @EqualityExcluded",
            fixItID: MessageID(domain: "TransformMacro", id: "excludeMember"),
        ),
        changes: [.replaceText(range: start ..< start, with: "@EqualityExcluded ", in: Syntax(declaration))],
    )
}
