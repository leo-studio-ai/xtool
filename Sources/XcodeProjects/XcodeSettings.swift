import Foundation

/// Xcode build settings as layered assignments, evaluated the way `xcodebuild` does:
/// a higher level overrides a lower one, `$(inherited)` reads the next lower level,
/// and conditional assignments (`KEY[sdk=macosx*][arch=arm64]`) apply when they match.
public struct XcodeSettings: Sendable {
    public struct Condition: Sendable, Hashable {
        /// `sdk`, `arch` or `config`.
        public var name: String
        /// A pattern in which `*` matches any run of characters.
        public var pattern: String

        public init(name: String, pattern: String) {
            self.name = name
            self.pattern = pattern
        }
    }

    public struct Assignment: Sendable, Hashable {
        public var key: String
        public var conditions: [Condition]
        public var value: String

        public init(key: String, conditions: [Condition] = [], value: String) {
            self.key = key
            self.conditions = conditions
            self.value = value
        }

        /// Parses `KEY` or `KEY[sdk=iphoneos*][arch=arm64]` as written in projects and xcconfig files.
        public init?(rawKey: String, value: String) {
            guard let open = rawKey.firstIndex(of: "[") else {
                guard Self.isValidName(rawKey) else { return nil }
                self.init(key: rawKey, value: value)
                return
            }
            let key = String(rawKey[..<open])
            guard Self.isValidName(key) else { return nil }
            var conditions: [Condition] = []
            var rest = rawKey[open...]
            while rest.first == "[" {
                guard let close = rest.firstIndex(of: "]") else { return nil }
                let body = rest[rest.index(after: rest.startIndex)..<close]
                for part in body.split(separator: ",") {
                    let pair = part.split(separator: "=", maxSplits: 1).map {
                        $0.trimmingCharacters(in: .whitespaces)
                    }
                    guard pair.count == 2 else { return nil }
                    conditions.append(Condition(name: pair[0], pattern: pair[1]))
                }
                rest = rest[rest.index(after: close)...]
            }
            guard rest.allSatisfy(\.isWhitespace) else { return nil }
            self.init(key: key, conditions: conditions, value: value)
        }

        public static func isValidName(_ name: String) -> Bool {
            guard let first = name.unicodeScalars.first, first == "_" || first.isASCII && CharacterSet.letters.contains(first) else {
                return false
            }
            return name.unicodeScalars.allSatisfy { $0 == "_" || CharacterSet.alphanumerics.contains($0) && $0.isASCII }
        }
    }

    public struct Level: Sendable {
        /// Describes the source, e.g. `project Debug` or a file path, for diagnostics.
        public var name: String
        public var assignments: [Assignment]

        public init(name: String, assignments: [Assignment]) {
            self.name = name
            self.assignments = assignments
        }

        public init(name: String, values: [String: String]) {
            self.init(name: name, assignments: values.sorted { $0.key < $1.key }.compactMap {
                Assignment(rawKey: $0.key, value: $0.value)
            })
        }
    }

    /// Lowest precedence first.
    public var levels: [Level]
    /// Values for conditions: `sdk` (e.g. `macosx26.0`), `arch`, `config`.
    public var conditionValues: [String: String]

    public init(levels: [Level], conditionValues: [String: String] = [:]) {
        self.levels = levels
        self.conditionValues = conditionValues
    }

    /// A copy with `level` added at the highest precedence.
    public func adding(_ level: Level) -> Self {
        var copy = self
        copy.levels.append(level)
        return copy
    }

    /// Every key with an assignment that applies.
    public var keys: Set<String> {
        Set(levels.flatMap(\.assignments).filter(matches).map(\.key))
    }

    /// The fully expanded value; undefined settings expand to the empty string.
    public func value(_ key: String) -> String {
        var evaluator = Evaluator(settings: self)
        return evaluator.value(key, below: levels.count)
    }

    /// The value split into words the way Xcode splits list settings (shell-style quoting).
    public func list(_ key: String) -> [String] {
        Self.splitWords(value(key))
    }

    public func bool(_ key: String) -> Bool {
        ["YES", "TRUE", "1"].contains(value(key).uppercased())
    }

    /// Expands `$(VAR)` references in an arbitrary string, such as an Info.plist value.
    public func expand(_ string: String) -> String {
        var evaluator = Evaluator(settings: self)
        return evaluator.expand(string, key: nil, level: levels.count)
    }

    public func resolved() -> [String: String] {
        Dictionary(uniqueKeysWithValues: keys.map { ($0, value($0)) })
    }

    fileprivate func matches(_ assignment: Assignment) -> Bool {
        assignment.conditions.allSatisfy { condition in
            Self.glob(condition.pattern, matches: conditionValues[condition.name] ?? "")
        }
    }

    /// Xcode's condition patterns support `*` wildcards only.
    public static func glob(_ pattern: String, matches value: String) -> Bool {
        let parts = pattern.split(separator: "*", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1 else { return pattern == value }
        var rest = Substring(value)
        guard rest.hasPrefix(parts[0]) else { return false }
        rest = rest.dropFirst(parts[0].count)
        for part in parts.dropFirst().dropLast() where !part.isEmpty {
            guard let range = rest.range(of: part) else { return false }
            rest = rest[range.upperBound...]
        }
        return rest.hasSuffix(parts[parts.count - 1])
    }

    /// Splits on unquoted whitespace, honoring single quotes, double quotes and backslashes.
    public static func splitWords(_ string: String) -> [String] {
        var words: [String] = []
        var current = ""
        var inWord = false
        var quote: Character?
        var escaped = false
        for character in string {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\" && quote != "'" {
                escaped = true
                inWord = true
            } else if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                inWord = true
            } else if character.isWhitespace {
                if inWord { words.append(current) }
                current = ""
                inWord = false
            } else {
                current.append(character)
                inWord = true
            }
        }
        if inWord { words.append(current) }
        return words
    }

    /// Quotes a word so that `splitWords` returns it unchanged.
    public static func quoteWord(_ word: String) -> String {
        guard word.isEmpty || word.contains(where: { $0.isWhitespace || "\"'\\".contains($0) }) else { return word }
        return "\"" + word.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

private struct Evaluator {
    let settings: XcodeSettings
    var depth = 0

    init(settings: XcodeSettings) {
        self.settings = settings
    }

    /// The value of `key` from the highest level below `limit` that assigns it.
    mutating func value(_ key: String, below limit: Int) -> String {
        for index in stride(from: limit - 1, through: 0, by: -1) {
            // Within a level, a more specific condition wins; among equals, the last one.
            let candidates = settings.levels[index].assignments.filter { $0.key == key && settings.matches($0) }
            guard let assignment = candidates.enumerated().max(by: { lhs, rhs in
                (lhs.element.conditions.count, lhs.offset) < (rhs.element.conditions.count, rhs.offset)
            })?.element else { continue }
            return expand(assignment.value, key: key, level: index)
        }
        return ""
    }

    mutating func expand(_ string: String, key: String?, level: Int) -> String {
        guard string.contains("$") else { return string }
        depth += 1
        defer { depth -= 1 }
        // Cyclic references expand to nothing rather than recursing forever.
        guard depth < 64 else { return "" }
        var result = ""
        var index = string.startIndex
        while index < string.endIndex {
            let character = string[index]
            let next = string.index(after: index)
            guard character == "$", next < string.endIndex else {
                result.append(character)
                index = next
                continue
            }
            let opener = string[next]
            if opener == "(" || opener == "{" {
                let closer: Character = opener == "(" ? ")" : "}"
                guard let end = matchingClose(in: string, from: string.index(after: next), open: opener, close: closer) else {
                    result.append(contentsOf: string[index...])
                    break
                }
                let body = expand(String(string[string.index(after: next)..<end]), key: key, level: level)
                result += reference(body, key: key, level: level)
                index = string.index(after: end)
            } else if opener == "_" || opener.isLetter {
                var end = next
                while end < string.endIndex, string[end] == "_" || string[end].isLetter || string[end].isNumber {
                    end = string.index(after: end)
                }
                result += reference(String(string[next..<end]), key: key, level: level)
                index = end
            } else {
                result.append(character)
                index = next
            }
        }
        return result
    }

    private func matchingClose(in string: String, from start: String.Index, open: Character, close: Character) -> String.Index? {
        var nesting = 0
        var index = start
        while index < string.endIndex {
            if string[index] == open {
                nesting += 1
            } else if string[index] == close {
                if nesting == 0 { return index }
                nesting -= 1
            }
            index = string.index(after: index)
        }
        return nil
    }

    private mutating func reference(_ body: String, key: String?, level: Int) -> String {
        var parts = body.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let name = parts.removeFirst()
        var value: String
        // A setting that references itself reads the inherited value, as in `FLAGS = $(FLAGS) -x`.
        if name == "inherited" || name == key {
            guard let key else { return "" }
            value = self.value(key, below: level)
        } else {
            value = self.value(name, below: settings.levels.count)
        }
        for modifier in parts {
            value = Self.apply(modifier, to: value)
        }
        return value
    }

    // swiftlint:disable:next cyclomatic_complexity
    static func apply(_ modifier: String, to value: String) -> String {
        if modifier.hasPrefix("default=") {
            return value.isEmpty ? String(modifier.dropFirst("default=".count)) : value
        }
        let path = value as NSString
        switch modifier {
        case "lower": return value.lowercased()
        case "upper": return value.uppercased()
        case "quote": return XcodeSettings.quoteWord(value)
        case "base": return (path.lastPathComponent as NSString).deletingPathExtension
        case "file": return path.lastPathComponent
        case "dir": return path.deletingLastPathComponent.isEmpty ? "./" : path.deletingLastPathComponent + "/"
        case "suffix": return path.pathExtension.isEmpty ? "" : "." + path.pathExtension
        case "standardizepath": return value.isEmpty ? value : (path.standardizingPath as String)
        case "identifier": return identifier(value, allowed: CharacterSet.alphanumerics, replacement: "_", leadingDigit: true)
        case "c99extidentifier":
            return identifier(value, allowed: CharacterSet.alphanumerics, replacement: "_", leadingDigit: true)
        case "rfc1034identifier":
            return identifier(value, allowed: CharacterSet.alphanumerics.union(["-", "."]), replacement: "-", leadingDigit: false)
        default: return value
        }
    }

    private static func identifier(_ value: String, allowed: CharacterSet, replacement: String, leadingDigit: Bool) -> String {
        var result = String(value.unicodeScalars.map { scalar in
            scalar.isASCII && allowed.contains(scalar) ? Character(scalar) : Character(replacement)
        })
        if leadingDigit, let first = result.first, first.isNumber { result = "_" + result }
        return result
    }
}

/// `.xcconfig` files: `KEY[cond] = value` lines, `//` comments and `#include`/`#include?` directives.
public enum XCConfig {
    public struct ParseError: Error, CustomStringConvertible {
        public var description: String
    }

    /// Parses `url` and its includes, in order, into one settings level.
    public static func level(contentsOf url: URL) throws -> XcodeSettings.Level {
        var assignments: [XcodeSettings.Assignment] = []
        var visiting: [String] = []
        try parse(url, into: &assignments, visiting: &visiting)
        return .init(name: url.path, assignments: assignments)
    }

    public static func assignments(in text: String, path: String = "<string>") throws -> [XcodeSettings.Assignment] {
        try lines(of: text).enumerated().compactMap { offset, line in
            guard !line.hasPrefix("#") else { return nil }
            return try assignment(line, path: path, line: offset + 1)
        }
    }

    private static func parse(_ url: URL, into assignments: inout [XcodeSettings.Assignment], visiting: inout [String]) throws {
        let path = url.standardizedFileURL.path
        guard !visiting.contains(path) else { throw ParseError(description: "\(path): recursive #include") }
        visiting.append(path)
        defer { visiting.removeLast() }
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw ParseError(description: "\(path): cannot read xcconfig file (\(error.localizedDescription))")
        }
        for (offset, line) in lines(of: text).enumerated() {
            if line.hasPrefix("#include") {
                let optional = line.hasPrefix("#include?")
                let rest = line.dropFirst(optional ? "#include?".count : "#include".count).trimmingCharacters(in: .whitespaces)
                guard rest.count >= 2, rest.hasPrefix("\""), rest.hasSuffix("\"") else {
                    throw ParseError(description: "\(path):\(offset + 1): malformed #include")
                }
                let target = String(rest.dropFirst().dropLast())
                let included = target.hasPrefix("/")
                    ? URL(fileURLWithPath: target)
                    : url.deletingLastPathComponent().appendingPathComponent(target)
                if optional && !FileManager.default.fileExists(atPath: included.path) { continue }
                try parse(included, into: &assignments, visiting: &visiting)
            } else if let assignment = try assignment(line, path: path, line: offset + 1) {
                assignments.append(assignment)
            }
        }
    }

    /// Lines with comments removed and whitespace trimmed. Xcode treats every `//` as a comment.
    private static func lines(of text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let content = line.range(of: "//").map { line[..<$0.lowerBound] } ?? line[...]
            return content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func assignment(_ line: String, path: String, line number: Int) throws -> XcodeSettings.Assignment? {
        guard !line.isEmpty else { return nil }
        // Conditions contain `=` too: the assignment's `=` is the first one outside brackets.
        var brackets = 0
        let separator = line.firstIndex { character in
            if character == "[" { brackets += 1 } else if character == "]" { brackets -= 1 }
            return character == "=" && brackets == 0
        }
        guard let equals = separator,
              let assignment = XcodeSettings.Assignment(
                rawKey: line[..<equals].trimmingCharacters(in: .whitespaces),
                value: String(line[line.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
              ) else {
            throw ParseError(description: "\(path):\(number): expected KEY = value")
        }
        return assignment
    }
}
