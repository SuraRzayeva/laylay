//
//  AlarmTone.swift
//  BabyMonitor
//
//  Chime + siren generator, proven in the Phase 3 spike (it fired through a locked
//  screen). Synthesises its beeps, so no bundled audio asset is needed.
//
//  Also owns the silence keepalive: a looping player of pure zeros. iOS keeps a
//  backgrounded audio app alive because it is *playing* — an active-but-idle
//  session is suspendable, and a suspended app can never sound the alarm. This
//  loop is "the session renders silence when no stream is present" made literal.
//

import AVFoundation

@MainActor
final class AlarmTone {
    private let chimePlayer: AVAudioPlayer?
    private let sirenPlayer: AVAudioPlayer?
    private let silencePlayer: AVAudioPlayer?
    private let pingPlayer: AVAudioPlayer?

    init() {
        chimePlayer = Self.player(samples: Self.beepSamples(beeps: 2, frequency: 660))
        sirenPlayer = Self.player(samples: Self.beepSamples(beeps: 3, frequency: 950))
        silencePlayer = Self.player(samples: [Int16](repeating: 0, count: 44100))
        pingPlayer = Self.player(samples: Self.beepSamples(beeps: 1, frequency: 440, amplitude: 4500))
        sirenPlayer?.numberOfLoops = -1
        silencePlayer?.numberOfLoops = -1
        chimePlayer?.prepareToPlay()
        sirenPlayer?.prepareToPlay()
        silencePlayer?.prepareToPlay()
        pingPlayer?.prepareToPlay()
    }

    func chime() {
        chimePlayer?.currentTime = 0
        chimePlayer?.play()
    }

    /// The battery warning's soft ping (SPEC). Deliberately unlike the chime —
    /// one low, quiet note, not two bright ones: a battery is something to deal
    /// with in the morning, and it must never be mistaken at 3am for the sound
    /// that means the monitor has stopped working.
    func ping() {
        pingPlayer?.currentTime = 0
        pingPlayer?.play()
    }

    func startSiren() {
        guard sirenPlayer?.isPlaying != true else { return }
        sirenPlayer?.currentTime = 0
        sirenPlayer?.play()
    }

    func stopSiren() {
        sirenPlayer?.stop()
    }

    func stop() {
        chimePlayer?.stop()
        sirenPlayer?.stop()
    }

    func startKeepalive() {
        guard silencePlayer?.isPlaying != true else { return }
        silencePlayer?.play()
    }

    func stopKeepalive() {
        silencePlayer?.stop()
    }

    private static func player(samples: [Int16]) -> AVAudioPlayer? {
        try? AVAudioPlayer(data: wav(samples: samples))
    }

    private static func beepSamples(beeps: Int, frequency: Double,
                                    amplitude: Double = 12000,
                                    sampleRate: Double = 44100) -> [Int16]
    {
        let beep = 0.25, gap = 0.15, fade = 0.01
        var samples: [Int16] = []
        for _ in 0 ..< beeps {
            for index in 0 ..< Int(beep * sampleRate) {
                let time = Double(index) / sampleRate
                let envelope = min(1, min(time, beep - time) / fade)
                samples.append(Int16(sin(2 * .pi * frequency * time) * envelope * amplitude))
            }
            samples.append(contentsOf: repeatElement(0, count: Int(gap * sampleRate)))
        }
        return samples
    }

    private static func wav(samples: [Int16], sampleRate: Double = 44100) -> Data {
        var data = Data()
        func append16(_ value: UInt16) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func append32(_ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }

        let byteCount = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        append32(36 + byteCount)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append32(16)
        append16(1) // PCM
        append16(1) // mono
        append32(UInt32(sampleRate))
        append32(UInt32(sampleRate) * 2) // byte rate
        append16(2) // block align
        append16(16) // bits per sample
        data.append(contentsOf: Array("data".utf8))
        append32(byteCount)
        for sample in samples { append16(UInt16(bitPattern: sample)) }
        return data
    }
}
