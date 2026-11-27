import SwiftUI
import AVFoundation

@main
struct DrumReelsApp: App {
    @State private var model = ProjectModel()

    init() {
        // Preview should be audible with the ring/silent switch on silent.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
        }
    }
}
