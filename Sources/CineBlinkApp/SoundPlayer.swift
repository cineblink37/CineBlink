import AVFoundation
import CineBlinkCore

/// Sound for the scrub window. ffmpeg decodes the audio of the film into memory, in pieces, and the macOS audio engine plays it.
/// The player is started at the moment the first picture is on screen, so sound and picture begin together every time,
/// wherever in the film the playback starts (a separate player program would need a different time to start each time).
@MainActor
final class SoundPlayer {
    private var engine = AVAudioEngine()
    private var node = AVAudioPlayerNode()
    private var task: Task<Void, Never>?
    private var delayTask: Task<Void, Never>?
    private var firstReady = false, pictureIsUp = false, started = false
    private var aheadSeconds = 0.0
    private var delay = 0.0
    private var playedAt: Double?                 // wall-clock time when the sound began (for catching up after a late piece)
    private var mediaStart = 0.0                  // film time of the first sample
    private let rate = 48000.0
    private lazy var format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!

    /// Starts decoding at `from` (seconds). `offset` > 0 plays the sound earlier, < 0 later.
    func start(tools: Tools, input: URL, from: Double, offset: Double) {
        stop()
        engine = AVAudioEngine(); node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do { try engine.start() } catch { return }
        let begin = max(0, from + max(0, offset))
        mediaStart = begin; playedAt = nil
        delay = max(0, -offset)
        let rate = self.rate
        task = Task { [weak self] in
            var t = begin
            var piece = 0
            // Short pieces first, so the sound is ready quickly and every next piece is decoded while the one before is playing.
            // (Reading a piece out of a big film file can take seconds after a jump, when nothing is in the disk cache yet.)
            let spans = [2.0, 6.0, 20.0]
            while !Task.isCancelled {
                let span = spans[min(piece, spans.count - 1)]
                guard let data = await decodeAudio(tools: tools, input: input, from: t, duration: span),
                      !Task.isCancelled, let self else { return }
                let frames = data.count / 8                 // 2 channels × 4 bytes
                if frames == 0 { return }                   // end of the film
                // If this piece came too late (the sound ran dry), drop what is already past, so the sound jumps back in step
                // with the picture instead of staying behind by the waiting time.
                var skip = 0
                if let p = self.playedAt {
                    let late = Date().timeIntervalSinceReferenceDate - (p + (t - self.mediaStart))
                    if late > 0.08 { skip = min(frames - 1, Int(late * rate)) }
                }
                self.schedule(skip > 0 ? data.dropFirst(skip * 8) : data, frames: frames - skip)
                t += Double(frames) / rate
                piece += 1
                if piece == 1 { self.firstReady = true; self.tryPlay() }
                while self.aheadSeconds > 30 && !Task.isCancelled { try? await Task.sleep(nanoseconds: 500_000_000) }
            }
        }
    }

    /// The first picture is on screen: the sound may begin (as soon as it is decoded).
    func pictureReady() { pictureIsUp = true; tryPlay() }

    func stop() {
        task?.cancel(); task = nil
        delayTask?.cancel(); delayTask = nil
        node.stop()
        if engine.isRunning { engine.stop() }
        firstReady = false; pictureIsUp = false; started = false; aheadSeconds = 0; playedAt = nil
    }

    private func tryPlay() {
        guard firstReady, pictureIsUp, !started else { return }
        started = true
        playedAt = Date().timeIntervalSinceReferenceDate + delay
        if delay > 0 {
            let d = delay
            delayTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(d * 1_000_000_000))
                if !Task.isCancelled { self?.node.play() }
            }
        } else {
            node.play()
        }
    }

    private func schedule(_ data: Data, frames: Int) {
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channels = buf.floatChannelData else { return }
        buf.frameLength = AVAudioFrameCount(frames)
        data.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: Float.self)
            let l = channels[0], r = channels[1]
            for i in 0..<frames { l[i] = p[2 * i]; r[i] = p[2 * i + 1] }
        }
        let secs = Double(frames) / rate
        aheadSeconds += secs
        node.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.aheadSeconds -= secs }
        }
    }
}
