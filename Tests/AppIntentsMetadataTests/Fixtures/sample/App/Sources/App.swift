import SwiftUI
import IntentKit

@main
struct SampleApp: App {
    init() { IntentKit.touch() }
    var body: some Scene { WindowGroup { Text("Sample") } }
}
