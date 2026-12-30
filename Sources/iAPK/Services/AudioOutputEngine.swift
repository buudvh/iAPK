import AVFoundation
import Foundation

/// Streams 48 kHz stereo Int16 PCM buffers emitted by tinydroid-core into AVAudioEngine.
final class AudioOutputEngine {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private let queue = DispatchQueue(label: "com.buudvh.iapk.audio")
    private var isStarted = false
    private var queuedBuffers = 0
    private let maxQueuedBuffers = 12

    init() {
        self.format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 2,
            interleaved: false
        )!
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !self.isStarted else { return }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
                try self.engine.start()
                self.player.play()
                self.isStarted = true
            } catch {
                self.isStarted = false
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self, self.isStarted else { return }
            self.player.stop()
            self.engine.stop()
            self.isStarted = false
            self.queuedBuffers = 0
        }
    }

    func enqueueInterleavedInt16(_ samples: UnsafePointer<Int16>, sampleCount: Int) {
        let frameCount = sampleCount / 2
        guard frameCount > 0 else { return }
        let copy = Array(UnsafeBufferPointer(start: samples, count: frameCount * 2))

        queue.async { [weak self] in
            guard let self, self.isStarted else { return }
            if self.queuedBuffers >= self.maxQueuedBuffers { return }
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: self.format,
                frameCapacity: AVAudioFrameCount(frameCount)
            ),
                  let channels = buffer.floatChannelData else { return }
            buffer.frameLength = AVAudioFrameCount(frameCount)
            let left = channels[0]
            let right = channels[1]
            let scale: Float = 1.0 / 32768.0
            for i in 0..<frameCount {
                left[i] = Float(copy[i * 2]) * scale
                right[i] = Float(copy[i * 2 + 1]) * scale
            }
            self.queuedBuffers += 1
            self.player.scheduleBuffer(buffer) { [weak self] in
                self?.queue.async {
                    self?.queuedBuffers = max(0, (self?.queuedBuffers ?? 1) - 1)
                }
            }
        }
    }
}
