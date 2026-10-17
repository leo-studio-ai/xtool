import AppIntents
import Foundation

struct ExtraIntent: AppIntent {
    static let title: LocalizedStringResource = "Extra"

    @Parameter(title: "Ratio") var ratio: Double
    @Parameter(title: "Count", default: 3) var count: Int
    @Parameter(title: "When") var when: Date?
    @Parameter(title: "Link") var link: URL?
    @Parameter(title: "Mood", default: .calm) var mood: MoodOption

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: "x")
    }
}

struct OpenerIntent: AppIntent {
    static let title: LocalizedStringResource = "Opener"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult & OpensIntent & ProvidesDialog {
        .result(opensIntent: ExtraIntent(), dialog: "ok")
    }
}
