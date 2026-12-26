import Foundation
import AVFoundation

/// Lush Multi-Layered Evolving Space Soundscape + Cathedral Reverb + Star-Pan Chimes (100% offline).
final class CosmicAudioEngine: ObservableObject {
    @Published var isPlaying: Bool = false

    private let engine = AVAudioEngine()
    private let reverb = AVAudioUnitReverb()
    private var sourceNode: AVAudioSourceNode?
    private let lock = NSLock()

    private var sampleRate: Double = 44100.0
    private var masterGain: Float = 0.0
    private var targetGain: Float = 0.0
    private var clockSec: Double = 0.0

    // 5-voice evolving stereo harmonic pad (smoothly morphs across celestial suspended chords)
    private let chords: [[Double]] = [
        [73.42, 110.00, 164.81, 185.00, 277.18], // Dmaj9
        [61.74,  92.50, 146.83, 220.00, 277.18], // Bm9
        [49.00,  73.42, 123.47, 185.00, 277.18], // Gmaj7#11
        [55.00,  82.41, 123.47, 185.00, 246.94]  // A6/9
    ]
    private var voiceFreq: [Double] = [73.42, 110.00, 164.81, 185.00, 277.18]
    private var phaseL: [Double] = [0, 0, 0, 0, 0]
    private var phaseR: [Double] = [0, 0, 0, 0, 0]
    private let detuneHz: [Double] = [0.0, 0.18, -0.24, 0.31, -0.37]
    private let voiceAmp: [Double] = [0.24, 0.19, 0.14, 0.11, 0.08]
    private let lfoRates: [Double] = [0.045, 0.062, 0.079, 0.053, 0.091]

    // Ultra-soft filtered cosmic breath noise
    private var noiseState: UInt64 = 0x9E3779B97F4A7C15
    private var lpNoiseL: Double = 0.0
    private var lpNoiseR: Double = 0.0

    // Active star-pan ethereal chimes
    private struct ChimeVoice {
        var freq: Double
        var phase: Double
        var env: Double
        var decay: Double
        var warmth: Double
        var pan: Double
    }
    private var chimes: [ChimeVoice] = []
    private var lastStarId: String = ""
    private var lastChimeTime: TimeInterval = 0

    // D Lydian / Major Pentatonic shimmer notes
    private let scaleHz: [Double] = [146.83, 185.00, 220.00, 277.18, 293.66, 329.63, 369.99, 440.00, 554.37, 587.33, 659.25, 739.99, 880.00]

    init() {
        setupAudio()
    }

    private func nextWhiteNoise() -> Double {
        noiseState = noiseState &* 6364136223846793005 &+ 1442695040888963407
        let val = Double((noiseState >> 33) & 0x7FFFFFFF) / Double(0x7FFFFFFF)
        return val * 2.0 - 1.0
    }

    private func setupAudio() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)

        let outFormat = engine.outputNode.inputFormat(forBus: 0)
        sampleRate = outFormat.sampleRate > 0 ? outFormat.sampleRate : 44100.0
        let renderFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) ?? outFormat

        reverb.loadFactoryPreset(.cathedral)
        reverb.wetDryMix = 48.0

        let node = AVAudioSourceNode(format: renderFormat) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self = self else { return noErr }
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let dt = 1.0 / self.sampleRate
            let twoPi = 2.0 * Double.pi

            self.lock.lock()
            for frame in 0..<Int(frameCount) {
                self.clockSec += dt
                self.masterGain += (self.targetGain - self.masterGain) * 0.0005

                // Smoothly evolve across 4 celestial chords (15s per chord)
                let chordIdx = Int(self.clockSec / 15.0) % self.chords.count
                let targetChord = self.chords[chordIdx]

                var sumL = 0.0
                var sumR = 0.0

                for v in 0..<5 {
                    self.voiceFreq[v] += (targetChord[v] - self.voiceFreq[v]) * 0.000035
                    let f = self.voiceFreq[v]
                    let breath = 0.62 + 0.38 * sin(self.clockSec * self.lfoRates[v] * twoPi + Double(v) * 1.1)

                    self.phaseL[v] += dt * (f + self.detuneHz[v])
                    self.phaseR[v] += dt * (f - self.detuneHz[v])
                    if self.phaseL[v] > 1.0 { self.phaseL[v] -= 1.0 }
                    if self.phaseR[v] > 1.0 { self.phaseR[v] -= 1.0 }

                    let pL = self.phaseL[v] * twoPi
                    let pR = self.phaseR[v] * twoPi
                    // Warm fundamental + delicate octave/fifth overtone sheen
                    let sL = sin(pL) * 0.78 + sin(pL * 2.0) * 0.16 + sin(pL * 3.0) * 0.06
                    let sR = sin(pR) * 0.78 + sin(pR * 2.0) * 0.16 + sin(pR * 3.0) * 0.06
                    let gain = self.voiceAmp[v] * breath
                    sumL += sL * gain
                    sumR += sR * gain
                }

                // Subtle low-pass cosmic wind breath
                let wL = self.nextWhiteNoise()
                let wR = self.nextWhiteNoise()
                self.lpNoiseL += (wL - self.lpNoiseL) * 0.004
                self.lpNoiseR += (wR - self.lpNoiseR) * 0.004
                let windBreath = 0.5 + 0.5 * sin(self.clockSec * 0.035 * twoPi)
                sumL += self.lpNoiseL * 0.032 * windBreath
                sumR += self.lpNoiseR * 0.032 * windBreath

                let padScale = Double(self.masterGain) * 0.42
                var outL = sumL * padScale
                var outR = sumR * padScale

                // Sum crystalline stereo star-pan chimes
                if !self.chimes.isEmpty {
                    let chimeMaster = Double(max(0.20, self.masterGain)) * 0.18
                    for i in stride(from: self.chimes.count - 1, through: 0, by: -1) {
                        self.chimes[i].phase += dt * self.chimes[i].freq
                        if self.chimes[i].phase > 1.0 { self.chimes[i].phase -= 1.0 }
                        let p = self.chimes[i].phase * twoPi
                        let tone = sin(p) * 0.68 + sin(p * 2.0) * (0.22 * self.chimes[i].warmth) + sin(p * 3.0) * 0.10
                        let sig = tone * self.chimes[i].env * chimeMaster
                        let panR = 0.5 + self.chimes[i].pan * 0.35
                        let panL = 1.0 - panR
                        outL += sig * panL
                        outR += sig * panR
                        self.chimes[i].env *= self.chimes[i].decay
                        if self.chimes[i].env < 0.0004 {
                            self.chimes.remove(at: i)
                        }
                    }
                }

                let clampedL = Float(max(-0.85, min(0.85, outL)))
                let clampedR = Float(max(-0.85, min(0.85, outR)))
                if abl.count >= 2 {
                    abl[0].mData?.assumingMemoryBound(to: Float.self)[frame] = clampedL
                    abl[1].mData?.assumingMemoryBound(to: Float.self)[frame] = clampedR
                } else if let buf = abl.first {
                    buf.mData?.assumingMemoryBound(to: Float.self)[frame] = (clampedL + clampedR) * 0.5
                }
            }
            self.lock.unlock()
            return noErr
        }

        sourceNode = node
        engine.attach(node)
        engine.attach(reverb)
        engine.connect(node, to: reverb, format: renderFormat)
        engine.connect(reverb, to: engine.mainMixerNode, format: renderFormat)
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

    func triggerStarPanChime(objectId: String, mag: Float, bv: Float, isDeepSky: Bool) {
        guard isPlaying else { return }
        let now = Date().timeIntervalSince1970
        if objectId == lastStarId || (now - lastChimeTime) < 0.32 { return }
        lastStarId = objectId
        lastChimeTime = now

        let norm = max(0.0, min(1.0, Double(1.4 - bv) / 1.8))
        let idx = min(scaleHz.count - 1, max(0, Int(norm * Double(scaleHz.count - 1))))
        let baseFreq = scaleHz[idx]
        let decay = isDeepSky ? 0.999945 : 0.99991
        let pan = Double((abs(objectId.hashValue) % 100)) / 50.0 - 1.0

        lock.lock()
        if chimes.count > 8 { chimes.removeFirst() }
        chimes.append(ChimeVoice(freq: baseFreq, phase: 0, env: 1.0, decay: decay, warmth: isDeepSky ? 1.0 : 0.7, pan: pan))
        if isDeepSky {
            chimes.append(ChimeVoice(freq: baseFreq * 1.5, phase: 0, env: 0.52, decay: 0.99995, warmth: 0.45, pan: -pan))
        }
        lock.unlock()
    }
}
