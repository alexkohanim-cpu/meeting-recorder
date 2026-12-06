import AVFoundation
import Observation

@MainActor @Observable
final class Player {
    private(set) var playing = false
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var url: URL?

    func load(_ url: URL) {
        guard url != self.url else { return }
        stop()
        self.url = url
        player = try? AVAudioPlayer(contentsOf: url)
        duration = player?.duration ?? 0
        position = 0
    }

    func toggle() {
        guard let player else { return }
        if player.isPlaying {
            player.pause()
            playing = false
            timer?.invalidate()
            return
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        playing = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let p = self.player else { return }
                self.position = p.currentTime
                if !p.isPlaying { self.playing = false; self.timer?.invalidate() }
            }
        }
    }

    func seek(_ t: Double) {
        player?.currentTime = t
        position = t
    }

    func stop() {
        player?.stop()
        playing = false
        timer?.invalidate()
        url = nil
    }
}
