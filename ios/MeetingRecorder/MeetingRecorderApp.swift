import SwiftUI

@main
struct MeetingRecorderApp: App {
    @State private var store = RecordingStore()
    @State private var recorder = Recorder()
    @State private var jobs = TranscribeJobs()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
                .environment(recorder)
                .environment(jobs)
                .task { store.recoverUnfinished() }
        }
    }
}
