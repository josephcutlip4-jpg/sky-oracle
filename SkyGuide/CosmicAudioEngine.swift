import Foundation
import AVFoundation

/// Procedural Ethereal Cosmic Soundscape + Star-Pan Chime/Hum Engine (100% offline, zero audio files needed).
final class CosmicAudioEngine: ObservableObject {
    @Published var isPlaying: Bool = false

    private let engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private let lock = NSLock()

    private var sampleRate: Double = 44100.0
    private var phase1: Double = 0, phase2: Double = 0, phase3: Double = 0, lfoPhase: Double = 0
    private var masterGain: Float = 0.0
    private var targetGain: Float = 0.0

    // Active star-pan ethereal chimes (up to 6 simultaneous overlapping crystalline notes)
    private struct ChimeVoice {
        var freq: Double
        var phase: Double
        var env: Double
        var decay: Double
        var warmth: Double
    }
    private var chimes: [ChimeVoice] = []
    private var lastStarId: String = ""
    private var lastChimeTime: TimeInterval = 0

    // Celestial D-major pentatonic frequencies (low warm hums -> high crystalline chimes)
    private let scaleHz: [Double] = [146.83, 185.00, 220.00, 293.66, 329.63, 369.99, 440.00, 554.37, 587.33, 659.25, 739.99, 880.00]

    init() {
        setupAudio()
    }

    private func setupAudio() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)

        let format = engine.outputNode.inputFormat(forBus: 0)
        sampleRate = format.sampleRate > 0 ? format.sampleRate : 44100.0

        let node = AVAudioSourceNode { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self = self else { return noErr }
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let dt = 1.0 / self.sampleRate

            self.lock.lock()
            for frame in 0..<Int(frameCount) {
                self.masterGain += (self.targetGain - self.masterGain) * 0.0008
                self.lfoPhase += dt * 0.09
                let breath = 0.72 + 0.28 * sin(self.lfoPhase * 2.0 * .pi)

                // Ethereal deep-space drone pad (D2 73.42Hz + A2 110Hz + F#3 185Hz shimmer)
                self.phase1 += dt * 73.42
                self.phase2 += dt * 110.00
                self.phase3 += dt * 185.00
                let pad = (sin(self.phase1 * 2.0 * .pi) * 0.36
                         + sin(self.phase2 * 2.0 * .pi) * 0.24
                         + sin(self.phase3 * 2.0 * .pi) * 0.12) * breath * Double(self.masterGain) * 0.28

                // Sum active star-pan ethereal chimes / resonant hums
                var chimeSum = 0.0
                if !self.chimes.isEmpty {
                    for i in stride(from: self.chimes.count - 1, through: 0, by: -1) {
                        self.chimes[i].phase += dt * self.chimes[i].freq
                        let p = self.chimes[i].phase * 2.0 * .pi
                        let tone = sin(p) * 0.72 + sin(p * 2.0) * (0.20 * self.chimes[i].warmth) + sin(p * 3.0) * 0.08
                        chimeSum += tone * self.chimes[i].env * 0.18
                        self.chimes[i].env *= self.chimes[i].decay
                        if self.chimes[i].env < 0.0005 {
                            self.chimes.remove(at: i)
                        }
                    }
                }

                let sample = Float(max(-0.85, min(0.85, pad + chimeSum * Double(max(0.25, self.masterGain)))))
                for buf in abl {
                    let ptr = buf.mData?.assumingMemoryBound(to: Float.self)
                    ptr?[frame] = sample
                }
            }
            self.lock.unlock()
            return noErr
        }

        sourceNode = node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    func toggle() {
        if isPlaying {
            isPlaying = false
            lock.lock(); targetGain = 0.0; lock.unlock()
        } else {
            if !engine.isRunning { try? engine.start() }
            isPlaying = true
            lock.lock(); targetGain = 1.0; lock.unlock()
        }
    }

    /// Trigger a delicate ethereal chime/hum whenever the user pans across a new star, planet, or deep-sky object.
    func triggerStarPanChime(objectId: String, mag: Float, bv: Float, isDeepSky: Bool) {
        guard isPlaying else { return }
        let now = Date().timeIntervalSince1970
        if objectId == lastStarId || (now - lastChimeTime) < 0.28 { return }
        lastStarId = objectId
        lastChimeTime = now

        // Hot blue stars (low bv) -> higher crystalline chime; red/orange giants (high bv) -> warm deeper resonant hum
        let norm = max(0.0, min(1.0, Double(1.4 - bv) / 1.8))
        let idx = min(scaleHz.count - 1, max(0, Int(norm * Double(scaleHz.count - 1))))
        let baseFreq = scaleHz[idx]
        let decay = isDeepSky ? 0.99993 : 0.99989

        lock.lock()
        if chimes.count > 6 { chimes.removeFirst() }
        chimes.append(ChimeVoice(freq: baseFreq, phase: 0, env: 1.0, decay: decay, warmth: isDeepSky ? 1.0 : 0.65))
        if isDeepSky {
            // Soft ethereal fifth shimmer for galaxies & nebulae
            chimes.append(ChimeVoice(freq: baseFreq * 1.5, phase: 0, env: 0.55, decay: 0.99994, warmth: 0.4))
        }
        lock.unlock()
    }
}
