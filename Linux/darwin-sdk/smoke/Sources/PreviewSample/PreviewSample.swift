import SwiftUI

public struct Greeting: View {
    public var body: some View { Text("x") }
}

#Preview {
    Text("x")
}

// Other SDK macros the reference apps use: SwiftUI's @Entry (OpenAppleMacros)
// and @Observable (the Swift toolchain's ObservationMacros).
extension EnvironmentValues {
    @Entry var greetingName = "x"
}

@Observable
public final class GreetingModel {
    public var name = "x"
}
