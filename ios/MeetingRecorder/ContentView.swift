import SwiftUI

struct ContentView: View {
    @Environment(RecordingStore.self) private var store
    @Environment(Recorder.self) private var recorder
    @State private var selection: String?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(store.recordings) { r in
                    RecordingRow(recording: r, live: r.folder == recorder.folder).tag(r.id)
                }
            }
            .navigationTitle("Meetings")
            .toolbar {
                Button { selection = nil } label: { Label("New recording", systemImage: "record.circle") }
            }
            .overlay {
                if store.recordings.isEmpty {
                    ContentUnavailableView("No recordings yet", systemImage: "mic",
                                           description: Text("Press Record to start."))
                }
            }
        } detail: {
            if let id = selection, let r = store.recordings.first(where: { $0.id == id }), r.folder != recorder.folder {
                RecordingDetail(recording: r) { selection = nil }
                    .id(r.id)
            } else {
                RecordPanel()
            }
        }
    }
}

struct RecordingRow: View {
    let recording: Recording
    let live: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(recording.displayTitle).font(.headline).lineLimit(1)
            HStack {
                Text(recording.started.formatted(date: .abbreviated, time: .shortened))
                if live {
                    Text("Recording").foregroundStyle(.red)
                } else {
                    Text(clock(recording.info.seconds))
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

struct RecordPanel: View {
    @Environment(RecordingStore.self) private var store
    @Environment(Recorder.self) private var recorder

    var body: some View {
        VStack(spacing: 32) {
            Spacer()
            Text(clock(recorder.state == .idle ? 0 : recorder.seconds))
                .font(.system(size: 80, weight: .light, design: .rounded))
                .monospacedDigit()
            LevelMeter(level: recorder.level)
                .frame(maxWidth: 360, maxHeight: 10)
                .opacity(recorder.state == .recording ? 1 : 0.25)
            Picker("Microphone", selection: Binding(get: { recorder.chosenInput ?? "" },
                                                    set: { recorder.choose(input: $0.isEmpty ? nil : $0) })) {
                Text("Automatic (\(recorder.currentInputName))").tag("")
                ForEach(recorder.inputs, id: \.uid) { port in
                    Text(port.portName).tag(port.uid)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("microphone")
            HStack(spacing: 40) {
                switch recorder.state {
                case .idle:
                    BigButton(title: "Record", symbol: "circle.fill", tint: .red) {
                        Task { await recorder.start(store: store) }
                    }
                case .recording:
                    BigButton(title: "Pause", symbol: "pause.fill", tint: .gray) { recorder.pause() }
                    BigButton(title: "Stop", symbol: "stop.fill", tint: .red) { recorder.stop(store: store) }
                case .paused:
                    BigButton(title: "Resume", symbol: "record.circle", tint: .red) { recorder.resume() }
                    BigButton(title: "Stop", symbol: "stop.fill", tint: .gray) { recorder.stop(store: store) }
                }
            }
            if let note = recorder.note {
                Text(note)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
            }
            Spacer()
            Text("Tell the room you are recording. It keeps recording while you use other apps or lock the screen. Recordings stay on this iPad: Files › On My iPad › Meeting Recorder.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.bottom)
        }
        .padding()
    }
}

struct BigButton: View {
    let title: String
    let symbol: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 36))
                    .frame(width: 96, height: 96)
                    .background(Circle().fill(tint.opacity(0.15)))
                    .foregroundStyle(tint)
                Text(title).font(.headline)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(title.lowercased())
    }
}

struct LevelMeter: View {
    let level: Float

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(level > 0.9 ? Color.orange : Color.green)
                    .frame(width: geo.size.width * CGFloat(level))
                    .animation(.linear(duration: 0.1), value: level)
            }
        }
    }
}

struct RecordingDetail: View {
    @Environment(RecordingStore.self) private var store
    @Environment(TranscribeJobs.self) private var jobs
    @AppStorage("threads") private var threads = 4
    let recording: Recording
    let onDelete: () -> Void
    @State private var title = ""
    @State private var player = Player()
    @State private var asking = false

    var body: some View {
        Form {
            Section {
                TextField("Title", text: $title)
                    .font(.title2)
                    .onSubmit { store.rename(recording, to: title) }
                LabeledContent("Recorded", value: recording.started.formatted(date: .complete, time: .shortened))
                LabeledContent("Length", value: clock(recording.info.seconds))
            }
            Section("Listen") {
                HStack(spacing: 16) {
                    Button { player.toggle() } label: {
                        Image(systemName: player.playing ? "pause.circle.fill" : "play.circle.fill").font(.largeTitle)
                    }
                    .buttonStyle(.plain)
                    Slider(value: Binding(get: { player.position }, set: { player.seek($0) }),
                           in: 0...max(player.duration, 1))
                    Text("\(clock(player.position)) / \(clock(player.duration))").monospacedDigit()
                }
            }
            Section {
                Picker("Processor threads", selection: $threads) {
                    ForEach([2, 4, 6, 8], id: \.self) { Text("\($0)").tag($0) }
                }
                if jobs.running == recording.id {
                    ProgressView(value: jobs.fraction) {
                        Text("\(jobs.stage)… \(Int(jobs.fraction * 100))%")
                    } currentValueLabel: {
                        Text(jobs.how == "background task"
                             ? "Carries on if you switch apps; iPadOS shows its progress."
                             : "Keep the app open.")
                    }
                } else {
                    Button("Transcribe on this iPad") { jobs.start(recording, threads: threads) }
                        .disabled(jobs.running != nil)
                        .accessibilityIdentifier("transcribe")
                }
                if let m = jobs.message { Text(m).foregroundStyle(.orange) }
                ForEach(jobs.results(for: recording), id: \.threads) { r in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(String(format: "%@ in %.1f s with %d threads: %.0f× real time%@",
                                    clock(r.audio_seconds), r.words_seconds, r.threads, r.speed,
                                    r.finished ? "" : " (stopped early)"))
                            .font(.headline)
                        Text(String(format: "Model load %.1f s, voice prints %.1f s, %d words, %@ · %@",
                                    r.load_seconds, r.prints_seconds, r.words.count, r.background, r.when))
                            .font(.caption).foregroundStyle(.secondary)
                        Text(r.text).font(.callout).lineLimit(12).textSelection(.enabled)
                    }
                }
            } header: {
                Text("Transcribe on this iPad (test)")
            } footer: {
                Text("Words only, with the same model as the computer; speaker names come later. Results are saved beside the recording for comparing with the computer.")
            }
            Section {
                ShareLink(item: store.shareCopy(recording)) {
                    Label("Share the recording", systemImage: "square.and.arrow.up")
                }
                Button("Delete", role: .destructive) { asking = true }
            } footer: {
                Text("To transcribe it, copy its folder from Files › On My iPad › Meeting Recorder (or the shared file) into the computer's meeting inbox.")
            }
        }
        .navigationTitle(recording.displayTitle)
        .onAppear {
            title = recording.info.title
            player.load(recording.audio)
        }
        .onDisappear {
            player.stop()
            if title != recording.info.title { store.rename(recording, to: title) }
        }
        .confirmationDialog("Delete this recording? It cannot be brought back.", isPresented: $asking,
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                player.stop()
                store.delete(recording)
                onDelete()
            }
        }
    }
}
