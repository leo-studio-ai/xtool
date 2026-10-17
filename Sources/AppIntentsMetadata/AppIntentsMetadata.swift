import Foundation

/// An open-source stand-in for Xcode's `appintentsmetadataprocessor`.
///
/// It turns the compiler's `.swiftconstvalues` (from `-emit-const-values`) into the
/// `Metadata.appintents/extract.actionsdata` that the OS reads to register App Intents,
/// App Shortcuts and Focus filters. It covers app intents with primitive and `AppEnum`
/// parameters, parameter summaries, App Shortcuts and `SetFocusFilterIntent`.
/// Anything else is rejected rather than guessed.
public enum AppIntentsMetadata {
    public struct Error: Swift.Error, CustomStringConvertible {
        public var description: String

        init(_ description: String) {
            self.description = description
        }

        static func unsupported(_ what: String, in type: String) -> Self {
            Self("appintentsmetadataprocessor: \(type): unsupported App Intents construct: \(what)")
        }
    }

    /// Value of `version` in `version.json`, as written by Xcode 26.
    static let metadataVersion = "3.0"

    /// The Xcode build whose output format this reproduces; the tools version to
    /// record when no Xcode is involved.
    public static let formatToolsVersion = "17F113"

    /// Builds the `extract.actionsdata` document.
    ///
    /// - Parameters:
    ///   - constValues: Contents of each `.swiftconstvalues` file of the module.
    ///   - staticMetadata: Contents of each dependency's `extract.actionsdata`
    ///     (Xcode's `--static-metadata-file-list`), merged into the result.
    ///   - toolsVersion: Xcode build version, e.g. `17F113`.
    /// - Returns: `nil` if there is nothing to write, which mirrors Xcode skipping the output.
    public static func extract(
        constValues: [Data],
        staticMetadata: [Data] = [],
        toolsVersion: String
    ) throws -> Data? {
        var actions: [String: Any] = [:]
        var enums: [[String: Any]] = []
        var entities: [String: Any] = [:]
        var queries: [String: Any] = [:]
        var autoShortcuts: [[String: Any]] = []
        var providerMangledName: String?

        let types = try constValues.flatMap { data in
            guard let types = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                throw Error("appintentsmetadataprocessor: malformed .swiftconstvalues")
            }
            return types
        }
        for type in types.map(ConstType.init) {
            if type.conforms(to: "AppIntents.AppIntent") {
                actions[type.identifier] = try action(type)
            } else if type.conforms(to: "AppIntents.AppEnum") {
                enums.append(try appEnum(type))
            } else if type.conforms(to: "AppIntents.AppShortcutsProvider") {
                autoShortcuts = try shortcuts(type)
                providerMangledName = type.mangledName
            } else {
                throw Error.unsupported("conformances \(type.conformances)", in: type.name)
            }
        }

        // Dependencies contribute their intents and types, never their App Shortcuts.
        for data in staticMetadata {
            guard let dependency = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Error("appintentsmetadataprocessor: malformed static metadata")
            }
            actions.merge(dependency["actions"] as? [String: Any] ?? [:]) { own, _ in own }
            enums += dependency["enums"] as? [[String: Any]] ?? []
            entities.merge(dependency["entities"] as? [String: Any] ?? [:]) { own, _ in own }
            queries.merge(dependency["queries"] as? [String: Any] ?? [:]) { own, _ in own }
        }

        guard !actions.isEmpty || !enums.isEmpty || !entities.isEmpty || providerMangledName != nil else {
            return nil
        }

        var document: [String: Any] = [
            "actions": actions,
            "assistantEntities": [Any](),
            "assistantIntentNegativePhrases": [Any](),
            "assistantIntents": [Any](),
            "autoShortcuts": autoShortcuts,
            "entities": entities,
            "enums": enums,
            "generator": ["name": "xcode-tools", "version": toolsVersion],
            "negativePhrases": [Any](),
            "queries": queries,
            "shortcutTileColor": 14,
            "version": 1,
        ]
        document["autoShortcutProviderMangledName"] = providerMangledName
        return try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
    }

    /// The `version.json` written next to `extract.actionsdata`.
    public static func versionFile(toolsVersion: String) -> Data {
        Data("""
        {
          "toolsVersion" : "\(toolsVersion)",
          "version" : "\(metadataVersion)"
        }
        """.utf8)
    }

    // MARK: - Actions

    private static func action(_ type: ConstType) throws -> [String: Any] {
        guard let title = type.property("title")?.rawLiteral else {
            throw Error.unsupported("missing literal static title", in: type.name)
        }
        let openAppWhenRun = type.property("openAppWhenRun")?.rawLiteral == "true"
        let isDiscoverable = type.property("isDiscoverable")?.rawLiteral != "false"
        let (outputFlags, outputType) = try performResult(type)

        var action: [String: Any] = [
            "assistantDefinedSchemaTraits": [Any](),
            "assistantDefinedSchemas": [Any](),
            "authenticationPolicy": 0,
            "availabilityAnnotations": anyPlatform,
            "effectiveBundleIdentifiers": [Any](),
            "fullyQualifiedTypeName": type.name,
            "identifier": type.identifier,
            "isAuthPolExplicit": false,
            "isDiscoverable": isDiscoverable,
            "mangledTypeName": type.mangledName,
            "mangledTypeNameByBundleIdentifier": [String: Any](),
            "mangledTypeNameByBundleIdentifierV2": [String: Any](),
            "mangledTypeNameV2": type.mangledName,
            "openAppWhenRun": openAppWhenRun,
            "outputFlags": outputFlags,
            "parameters": try type.parameters.map { try parameter($0, of: type) },
            "presentationStyle": 0,
            "requiredCapabilities": [Any](),
            "supportedModes": openAppWhenRun ? 2 : 1,
            "systemProtocolMetadata": [Any](),
            "systemProtocolMetadataV2": [Any](),
            "systemProtocols": [Any](),
            "title": localized(title),
            "typeSpecificMetadata": [Any](),
            "visibilityMetadata": ["assistantOnly": false, "isDiscoverable": isDiscoverable],
        ]
        action["outputType"] = outputType

        if let description = type.property("description") {
            guard let text = description.rawLiteral else {
                throw Error.unsupported("non-literal description", in: type.name)
            }
            action["descriptionMetadata"] = ["descriptionText": localized(text), "searchKeywords": [Any]()]
        }
        if let summary = type.property("parameterSummary") {
            action["actionConfiguration"] = ["actionSummary": ["wrapper": try parameterSummary(summary, of: type)]]
        }
        if type.conforms(to: "AppIntents.SetFocusFilterIntent") {
            let focus = "com.apple.link.systemProtocol.FocusConfiguration"
            action["systemProtocols"] = [focus]
            action["systemProtocolMetadata"] = [focus, ["empty": [String: Any]()]]
            action["systemProtocolMetadataV2"] = [focus, ["empty": [String: Any]()]]
        }
        return action
    }

    /// `outputFlags` bits and `outputType` from the opaque `perform()` result type.
    private static func performResult(_ type: ConstType) throws -> (Int, [String: Any]?) {
        guard let result = type.associatedType("PerformResult") else { return (0, nil) }
        var flags = 0
        var outputType: [String: Any]?
        for requirement in result["opaqueTypeProtocolRequirements"] as? [String] ?? [] {
            switch requirement {
            case "AppIntents.IntentResult":
                break
            case "AppIntents.OpensIntent":
                flags |= 1
            case "AppIntents.ProvidesDialog":
                flags |= 4
            case "AppIntents.ReturnsValue":
                let substituted = result["substitutedTypeName"] as? String ?? ""
                guard let open = substituted.range(of: "ReturnsValue<"),
                      let close = substituted.range(of: ">", options: .backwards),
                      let primitive = Primitive(typeName: String(substituted[open.upperBound..<close.lowerBound]))
                else { throw Error.unsupported("result \(substituted)", in: type.name) }
                outputType = primitive.valueType
            default:
                throw Error.unsupported("result requirement \(requirement)", in: type.name)
            }
        }
        return (flags, outputType)
    }

    private static func parameterSummary(_ summary: ConstValue, of type: ConstType) throws -> [String: Any] {
        guard let summaryType = summary.initType, summaryType.hasPrefix("AppIntents.IntentParameterSummary<"),
              let string = summary.argument(""), string.kind == "InterpolatedStringLiteral",
              let segments = (string.value as? [String: Any])?["segments"] as? [[String: Any]]
        else { throw Error.unsupported("parameter summary shape", in: type.name) }

        var format = ""
        var identifiers: [String] = []
        for segment in segments.map(ConstValue.init) {
            switch segment.kind {
            case "RawLiteral":
                format += segment.value as? String ?? ""
            case "KeyPath":
                guard let path = (segment.value as? [String: Any])?["path"] as? String, path.hasPrefix("$") else {
                    throw Error.unsupported("summary key path", in: type.name)
                }
                let name = String(path.dropFirst())
                format += "${\(name)}"
                identifiers.append(name)
            default:
                throw Error.unsupported("summary segment \(segment.kind)", in: type.name)
            }
        }
        return [
            "otherParameterIdentifiers": [Any](),
            "summaryString": ["formatString": format, "parameterIdentifiers": identifiers],
        ]
    }

    // MARK: - Parameters

    private static func parameter(_ property: ConstValue, of type: ConstType) throws -> [String: Any] {
        guard let name = property.label, var valueTypeName = property.type else {
            throw Error.unsupported("parameter without name", in: type.name)
        }
        let isOptional = valueTypeName.hasPrefix("Swift.Optional<")
        if isOptional {
            valueTypeName = String(valueTypeName.dropFirst("Swift.Optional<".count).dropLast())
        }
        guard let title = property.argument("title")?.rawLiteral else {
            throw Error.unsupported("parameter \(name) without literal title", in: type.name)
        }
        if let description = property.argument("description"), description.kind != "NilLiteral" {
            throw Error.unsupported("parameter \(name) description", in: type.name)
        }

        let valueType: [String: Any]
        let resolvable: [[String: Any]]
        let defaultValue: [String: Any]?
        let defaultArgument = property.argument("default").flatMap { $0.kind == "NilLiteral" ? nil : $0 }

        if let primitive = Primitive(typeName: valueTypeName) {
            valueType = primitive.valueType
            resolvable = primitive.resolvableInputTypes
            defaultValue = try defaultArgument.map { argument in
                guard let literal = argument.rawLiteral, let encoded = primitive.defaultValue(literal) else {
                    throw Error.unsupported("default value of parameter \(name)", in: type.name)
                }
                return encoded
            }
        } else if valueTypeName.hasPrefix(type.module + ".") {
            // A type from this module: an AppEnum (anything else is rejected when its
            // own constvalues entry is processed).
            valueType = ["linkEnumeration": ["wrapper": ["identifier": unqualified(valueTypeName)]]]
            resolvable = []
            defaultValue = try defaultArgument.map { argument in
                guard argument.kind == "Enum", let caseName = (argument.value as? [String: Any])?["name"] as? String else {
                    throw Error.unsupported("default value of parameter \(name)", in: type.name)
                }
                return ["string": ["wrapper": caseName]]
            }
        } else {
            throw Error.unsupported("parameter \(name) of type \(valueTypeName)", in: type.name)
        }

        return [
            "capabilities": defaultValue == nil ? 0 : 1,
            "dynamicOptionsSupport": 0,
            "inputConnectionBehavior": 0,
            "isInput": false,
            "isOptional": isOptional,
            "name": name,
            "resolvableInputTypes": resolvable,
            "title": localized(title),
            "typeSpecificMetadata": defaultValue.map { ["LNValueTypeSpecificMetadataKeyDefaultValue", $0] } ?? [],
            "valueType": valueType,
        ]
    }

    /// Primitive parameter types, with the identifiers and coercions Xcode 26 records.
    struct Primitive {
        var identifier: Int
        var resolvable: [Int]
        var resolvesFromIntArray = false
        var defaultValue: (String) -> [String: Any]? = { _ in nil }

        init?(typeName: String) {
            switch typeName {
            case "Swift.String":
                self.init(identifier: 0, resolvable: [0, 2], resolvesFromIntArray: true)
            case "Swift.Bool":
                self.init(identifier: 1, resolvable: [1]) { literal in
                    ["true": 1, "false": 0][literal].map { ["int": ["wrapper": $0]] }
                }
            case "Swift.Int":
                self.init(identifier: 2, resolvable: [0, 2, 7]) { literal in
                    Int(literal).map { ["int": ["wrapper": $0]] }
                }
            case "Swift.Double":
                self.init(identifier: 7, resolvable: [0, 2, 7])
            case "Foundation.Date":
                self.init(identifier: 8, resolvable: [8])
            case "Foundation.URL":
                self.init(identifier: 11, resolvable: [0, 11])
            default:
                return nil
            }
        }

        private init(
            identifier: Int,
            resolvable: [Int],
            resolvesFromIntArray: Bool = false,
            defaultValue: @escaping (String) -> [String: Any]? = { _ in nil }
        ) {
            self.identifier = identifier
            self.resolvable = resolvable
            self.resolvesFromIntArray = resolvesFromIntArray
            self.defaultValue = defaultValue
        }

        static func valueType(_ identifier: Int) -> [String: Any] {
            ["primitive": ["wrapper": ["typeIdentifier": identifier]]]
        }

        var valueType: [String: Any] { Self.valueType(identifier) }

        /// Xcode emits these from a set, so their order varies between runs.
        var resolvableInputTypes: [[String: Any]] {
            var types = resolvable.map { ["kindValue": 0, "valueType": Self.valueType($0)] }
            if resolvesFromIntArray {
                let array: [String: Any] = ["capabilities": 3, "memberValueType": Self.valueType(2)]
                types.append(["kindValue": 0, "valueType": ["array": ["wrapper": array]]])
            }
            return types
        }
    }

    // MARK: - Enums

    private static func appEnum(_ type: ConstType) throws -> [String: Any] {
        guard let typeDisplay = type.property("typeDisplayRepresentation"),
              let displayName = typeDisplay.rawLiteral ?? typeDisplay.argument("name")?.rawLiteral
        else { throw Error.unsupported("non-literal typeDisplayRepresentation", in: type.name) }
        if let numericFormat = typeDisplay.argument("numericFormat"), numericFormat.kind != "NilLiteral" {
            throw Error.unsupported("numericFormat", in: type.name)
        }
        guard let representations = type.property("caseDisplayRepresentations"), representations.kind == "Dictionary",
              let entries = representations.value as? [[String: Any]]
        else { throw Error.unsupported("non-literal caseDisplayRepresentations", in: type.name) }

        let cases = try entries.map { entry in
            let key = ConstValue(entry["key"] as? [String: Any] ?? [:])
            let value = ConstValue(entry["value"] as? [String: Any] ?? [:])
            guard key.kind == "Enum", let name = (key.value as? [String: Any])?["name"] as? String,
                  let title = value.rawLiteral
            else { throw Error.unsupported("case display representation", in: type.name) }
            return ["displayRepresentation": ["title": localized(title)], "identifier": name] as [String: Any]
        }

        return [
            "assistantDefinedSchemas": [Any](),
            "availabilityAnnotations": anyPlatform,
            "cases": cases,
            "displayTypeName": localized(displayName),
            "effectiveBundleIdentifiers": [Any](),
            "fullyQualifiedTypeName": type.name,
            "identifier": type.identifier,
            "isSystem": false,
            "mangledTypeName": type.mangledName,
            "mangledTypeNameByBundleIdentifier": [String: Any](),
            "numericFormatTypeName": localized(displayName),
            "visibilityMetadata": ["assistantOnly": false, "isDiscoverable": true],
        ]
    }

    // MARK: - App Shortcuts

    private static func shortcuts(_ type: ConstType) throws -> [[String: Any]] {
        if type.property("shortcutTileColor") != nil {
            throw Error.unsupported("shortcutTileColor", in: type.name)
        }
        guard let builder = type.property("appShortcuts")?.value as? [String: Any],
              builder["type"] as? String == "AppIntents.AppShortcutsBuilder",
              let members = builder["members"] as? [[String: Any]]
        else { throw Error.unsupported("non-literal appShortcuts", in: type.name) }

        return try members.map { member in
            let element = ConstValue(member["element"] as? [String: Any] ?? [:])
            guard member["kind"] as? String == "buildExpression", element.initType == "AppIntents.AppShortcut",
                  let intent = element.argument("intent")?.type,
                  let phrases = element.argument("phrases")?.value as? [[String: Any]],
                  let shortTitle = element.argument("shortTitle")?.rawLiteral,
                  let systemImageName = element.argument("systemImageName")?.rawLiteral
            else { throw Error.unsupported("App Shortcut shape", in: type.name) }

            return [
                "actionIdentifier": unqualified(intent),
                "availabilityAnnotations": anyPlatform,
                "phraseTemplates": try phrases.map { localized(try phrase(ConstValue($0), in: type)) },
                "shortTitle": localized(shortTitle),
                "systemImageName": systemImageName,
            ]
        }
    }

    private static func phrase(_ value: ConstValue, in type: ConstType) throws -> String {
        if let literal = value.rawLiteral { return literal }
        guard value.kind == "InterpolatedStringLiteral",
              let segments = (value.value as? [String: Any])?["segments"] as? [[String: Any]]
        else { throw Error.unsupported("phrase \(value.kind)", in: type.name) }
        return try segments.map(ConstValue.init).map { segment in
            if let literal = segment.rawLiteral { return literal }
            guard segment.kind == "Enum", (segment.value as? [String: Any])?["name"] as? String == "applicationName" else {
                throw Error.unsupported("phrase interpolation \(segment.kind)", in: type.name)
            }
            return "${applicationName}"
        }.joined()
    }

    // MARK: - Helpers

    private static var anyPlatform: [String: Any] { ["LNPlatformNameWildcard": ["introducedVersion": "*"]] }

    private static func localized(_ key: String) -> [String: Any] {
        ["alternatives": [Any](), "key": key]
    }

    private static func unqualified(_ typeName: String) -> String {
        String(typeName.split(separator: ".").last ?? Substring(typeName))
    }
}

/// One entry of a `.swiftconstvalues` file.
private struct ConstType {
    var raw: [String: Any]

    init(_ raw: [String: Any]) {
        self.raw = raw
    }

    var name: String { raw["typeName"] as? String ?? "" }
    var module: String { String(name.prefix { $0 != "." }) }
    var identifier: String { String(name.dropFirst(module.count + 1)) }
    var mangledName: String { raw["mangledTypeName"] as? String ?? "" }
    var conformances: [String] { raw["conformances"] as? [String] ?? [] }
    private var properties: [ConstValue] { (raw["properties"] as? [[String: Any]] ?? []).map(ConstValue.init) }

    func conforms(to proto: String) -> Bool {
        conformances.contains(proto)
    }

    func property(_ label: String) -> ConstValue? {
        properties.first { $0.label == label }
    }

    /// `@Parameter` properties in declaration order.
    var parameters: [ConstValue] {
        properties.filter { property in
            (property.raw["propertyWrappers"] as? [[String: Any]] ?? []).contains {
                $0["type"] as? String == "AppIntents.IntentParameter"
            }
        }
    }

    func associatedType(_ alias: String) -> [String: Any]? {
        (raw["associatedTypeAliases"] as? [[String: Any]] ?? []).first { $0["typeAliasName"] as? String == alias }
    }
}

/// A value node (`valueKind` + `value`) or a property/argument carrying one.
private struct ConstValue {
    var raw: [String: Any]

    init(_ raw: [String: Any]) {
        self.raw = raw
    }

    var label: String? { raw["label"] as? String }
    var type: String? { raw["type"] as? String }
    var kind: String { raw["valueKind"] as? String ?? "" }
    var value: Any? { raw["value"] }
    var rawLiteral: String? { kind == "RawLiteral" ? value as? String : nil }
    var initType: String? { kind == "InitCall" ? (value as? [String: Any])?["type"] as? String : nil }

    func argument(_ label: String) -> ConstValue? {
        guard kind == "InitCall", let arguments = (value as? [String: Any])?["arguments"] as? [[String: Any]] else {
            return nil
        }
        return arguments.map(ConstValue.init).first { $0.label == label }
    }
}
