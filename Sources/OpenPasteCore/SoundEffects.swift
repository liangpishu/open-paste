import AppKit
import Foundation

public enum SoundEffectStyle: String, CaseIterable, Sendable, Equatable {
    case bubble
    case system

    public var displayName: String {
        switch self {
        case .bubble:
            return "柔和气泡（仿 Paste）"
        case .system:
            return "macOS 系统清脆"
        }
    }
}

public enum SoundEffectEvent: Hashable, Sendable {
    case copy
    case paste
}

/// Lightweight, zero-dependency sound feedback engine using AppKit's `NSSound`.
/// - Lazily initializes sounds on first playback (zero CoreAudio activity when disabled).
/// - Synthesizes crisp, short Paste-style organic bubble cues in memory (no external asset files needed).
/// - Uses private `NSSound` instances so volume adjustments never affect system alerts.
@MainActor
public final class SoundEffects {
    public static let shared = SoundEffects()

    private struct CacheKey: Hashable {
        let style: SoundEffectStyle
        let event: SoundEffectEvent
    }

    private var cachedSounds: [CacheKey: NSSound] = [:]
    private var lastPlayedAt: [SoundEffectEvent: Date] = [:]
    private let throttleInterval: TimeInterval = 0.06

    private init() {}

    public func play(
        _ event: SoundEffectEvent,
        style: SoundEffectStyle,
        ignoreThrottle: Bool = false
    ) {
        let now = Date()
        if !ignoreThrottle, let prev = lastPlayedAt[event], now.timeIntervalSince(prev) < throttleInterval {
            return
        }
        lastPlayedAt[event] = now

        guard let sound = soundInstance(for: event, style: style) else { return }
        if sound.isPlaying {
            sound.stop()
        }
        sound.currentTime = 0
        sound.play()
    }

    private func soundInstance(for event: SoundEffectEvent, style: SoundEffectStyle) -> NSSound? {
        let key = CacheKey(style: style, event: event)
        if let existing = cachedSounds[key] {
            return existing
        }

        let created: NSSound?
        switch style {
        case .bubble:
            let wavData = Self.synthesizeWAV(for: event)
            if let s = NSSound(data: wavData) {
                s.volume = (event == .copy) ? 0.42 : 0.46
                created = s
            } else {
                created = nil
            }

        case .system:
            let path = (event == .copy)
                ? "/System/Library/Sounds/Tink.aiff"
                : "/System/Library/Sounds/Pop.aiff"
            if let s = NSSound(contentsOfFile: path, byReference: false) {
                s.volume = 0.28
                created = s
            } else if let named = NSSound(named: NSSound.Name(event == .copy ? "Tink" : "Pop"))?.copy() as? NSSound {
                named.volume = 0.28
                created = named
            } else {
                created = nil
            }
        }

        if let created {
            cachedSounds[key] = created
        }
        return created
    }

    /// Generates an uncompressed 16-bit mono 44.1 kHz PCM WAV buffer for the given event.
    /// Designed to be ultra-short (46–52 ms), warm, click-free (smooth cosine attack & fade-out to zero),
    /// with an upward bubble pitch glide for `.copy` and a gentle downward settle for `.paste`.
    public nonisolated static func synthesizeWAV(for event: SoundEffectEvent) -> Data {
        let sampleRate = 44_100
        let duration: Double = (event == .copy) ? 0.048 : 0.054
        let sampleCount = Int(Double(sampleRate) * duration)
        let attackSamples = max(1, Int(Double(sampleRate) * 0.0025))
        let releaseSamples = max(1, Int(Double(sampleRate) * 0.005))

        var pcm = Data(capacity: sampleCount * 2)
        var phase = 0.0

        let startFreq: Double
        let endFreq: Double
        let decayTau: Double
        let harmonicMix: Double
        let peakGain: Double

        switch event {
        case .copy:
            // Light, crisp upward bubble pop
            startFreq = 580.0
            endFreq = 980.0
            decayTau = 0.013
            harmonicMix = 0.16
            peakGain = 0.56
        case .paste:
            // Soft, grounded downward settle
            startFreq = 640.0
            endFreq = 410.0
            decayTau = 0.016
            harmonicMix = 0.14
            peakGain = 0.58
        }

        for i in 0..<sampleCount {
            let t = Double(i) / Double(sampleRate)
            let progress = Double(i) / Double(max(1, sampleCount - 1))

            // Smooth exponential-feeling frequency glide
            let glide = 1.0 - pow(1.0 - progress, 2.2)
            let freq = startFreq + (endFreq - startFreq) * glide
            phase += 2.0 * Double.pi * freq / Double(sampleRate)

            // Smooth envelope: raised-cosine attack + exponential decay + cosine tail fade to exact zero
            let attackEnv: Double = (i < attackSamples)
                ? 0.5 * (1.0 - cos(Double.pi * Double(i) / Double(attackSamples)))
                : 1.0
            let decayEnv = exp(-t / decayTau)
            let remaining = sampleCount - 1 - i
            let tailEnv: Double = (remaining < releaseSamples)
                ? 0.5 * (1.0 - cos(Double.pi * Double(remaining) / Double(releaseSamples)))
                : 1.0

            let tone = sin(phase) + harmonicMix * sin(phase * 2.0)
            let normalizedTone = tone / (1.0 + harmonicMix)
            let sampleValue = normalizedTone * attackEnv * decayEnv * tailEnv * peakGain
            let clamped = max(-1.0, min(1.0, sampleValue))
            var int16Sample = Int16(clamped * 32767.0).littleEndian
            withUnsafeBytes(of: &int16Sample) { pcm.append(contentsOf: $0) }
        }

        return wrapPCMAsWAV(pcmData: pcm, sampleRate: sampleRate, channels: 1, bitsPerSample: 16)
    }

    private nonisolated static func wrapPCMAsWAV(
        pcmData: Data,
        sampleRate: Int,
        channels: Int,
        bitsPerSample: Int
    ) -> Data {
        let byteRate = sampleRate * channels * (bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(pcmData.count)
        let chunkSize = UInt32(36 + pcmData.count)

        var header = Data(capacity: 44 + pcmData.count)
        header.append(contentsOf: "RIFF".utf8)
        appendLE(&header, chunkSize)
        header.append(contentsOf: "WAVE".utf8)
        header.append(contentsOf: "fmt ".utf8)
        appendLE(&header, UInt32(16))               // Subchunk1Size (PCM)
        appendLE(&header, UInt16(1))                // AudioFormat = 1 (PCM)
        appendLE(&header, UInt16(channels))         // NumChannels
        appendLE(&header, UInt32(sampleRate))       // SampleRate
        appendLE(&header, UInt32(byteRate))         // ByteRate
        appendLE(&header, UInt16(blockAlign))       // BlockAlign
        appendLE(&header, UInt16(bitsPerSample))    // BitsPerSample
        header.append(contentsOf: "data".utf8)
        appendLE(&header, dataSize)
        header.append(pcmData)
        return header
    }

    private nonisolated static func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
