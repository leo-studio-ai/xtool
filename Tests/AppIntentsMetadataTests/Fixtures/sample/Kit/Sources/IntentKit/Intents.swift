import AppIntents
import Foundation

enum MoodOption: String, AppEnum {
    case joyful
    case calm
    case low

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Mood")
    }

    static var caseDisplayRepresentations: [MoodOption: DisplayRepresentation] {
        [.joyful: "Joyful", .calm: "Calm", .low: "Low"]
    }
}

struct LogMoodIntent: AppIntent {
    static let title: LocalizedStringResource = "Log a mood"
    static let description = IntentDescription("Log how you feel right now.")

    @Parameter(title: "Mood") var mood: MoodOption
    @Parameter(title: "Note") var note: String?

    static var parameterSummary: some ParameterSummary { Summary("Log \(\.$mood)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "Logged \(mood.rawValue)")
    }
}

struct AskIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask a question"
    static let description = IntentDescription("Ask with a prompt.")

    @Parameter(title: "Prompt") var prompt: String

    static var parameterSummary: some ParameterSummary { Summary("Ask \(\.$prompt)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "OK")
    }
}

struct OpenJournalIntent: AppIntent {
    static let title: LocalizedStringResource = "Open journal"
    static let description = IntentDescription("Open your journal.")
    static let openAppWhenRun = true

    @Parameter(title: "Duration (minutes)") var minutes: Int?

    func perform() async throws -> some IntentResult { .result() }
}

struct SampleShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: LogMoodIntent(),
            phrases: ["Log my mood in \(.applicationName)", "Log a mood in \(.applicationName)"],
            shortTitle: "Log a mood",
            systemImageName: "heart.circle"
        )
        AppShortcut(
            intent: OpenJournalIntent(),
            phrases: ["Open my journal in \(.applicationName)"],
            shortTitle: "Open journal",
            systemImageName: "book.closed"
        )
        AppShortcut(
            intent: AskIntent(),
            phrases: ["Ask \(.applicationName)"],
            shortTitle: "Ask",
            systemImageName: "bubble.left"
        )
    }
}

struct QuietFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Quiet"
    static let description = IntentDescription("Filter the sample while you focus.")

    @Parameter(title: "Allow nudges", default: true)
    var nudges: Bool

    @Parameter(title: "Updates only", default: false)
    var updatesOnly: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "Quiet", subtitle: nudges ? "Nudges on" : "Nudges off")
    }

    func perform() async throws -> some IntentResult { .result() }
}

public enum IntentKit {
    public static func touch() {}
}
