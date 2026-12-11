import AppKit
import Foundation
import Sauce

public enum SoundEffectStyle: String, CaseIterable, Sendable, Equatable {
    case applePop = "apple_pop"
    case appleTactile = "apple_tactile"
    case appleCrisp = "apple_crisp"
    case minimalTap = "minimal_tap"

    public var displayName: String {
        switch self {
        case .applePop:
            return "苹果经典气泡（推荐）"
        case .appleTactile:
            return "苹果起落双音"
        case .appleCrisp:
            return "系统清脆短响"
        case .minimalTap:
            return "极简木琴轻击"
        }
    }

    /// Relative gain trim so all styles have balanced perceived loudness at the same user volume slider setting.
    var gainMultiplier: Float {
        switch self {
        case .applePop:
            return 1.0
        case .appleTactile:
            return 0.95
        case .appleCrisp:
            return 0.72
        case .minimalTap:
            return 0.92
        }
    }
}

public enum SoundEffectEvent: Hashable, Sendable {
    case copy
    case paste
}

/// Lightweight, zero-dependency sound feedback engine using AppKit's `NSSound`.
/// - Lazily loads Apple's built-in macOS studio micro-interaction sounds (with acoustic marimba WAV fallback).
/// - Uses private `NSSound` instances so volume adjustments never affect system alerts.
/// - Zero CoreAudio activity when sound effects are disabled.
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
        volume: Double = 0.80,
        ignoreThrottle: Bool = false
    ) {
        let now = Date()
        if !ignoreThrottle, let prev = lastPlayedAt[event], now.timeIntervalSince(prev) < throttleInterval {
            return
        }
        lastPlayedAt[event] = now

        guard let sound = soundInstance(for: event, style: style) else { return }
        let clampedVolume = Float(min(max(0.0, volume), 1.0)) * style.gainMultiplier
        sound.volume = min(1.0, max(0.05, clampedVolume))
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
        case .applePop:
            let path = (event == .copy)
                ? "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Media Keys.aif"
                : "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/acknowledgment_sent.caf"
            created = loadPrivateSound(atPath: path, fallbackEvent: event)

        case .appleTactile:
            let path = (event == .copy)
                ? "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/begin_record.caf"
                : "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/end_record.caf"
            created = loadPrivateSound(atPath: path, fallbackEvent: event)

        case .appleCrisp:
            let path = (event == .copy)
                ? "/System/Library/Sounds/Tink.aiff"
                : "/System/Library/Sounds/Bottle.aiff"
            created = loadPrivateSound(atPath: path, fallbackEvent: event)

        case .minimalTap:
            created = NSSound(data: Self.synthesizeWAV(for: event))
        }

        if let created {
            cachedSounds[key] = created
        }
        return created
    }

    private func loadPrivateSound(atPath path: String, fallbackEvent: SoundEffectEvent) -> NSSound? {
        if let sound = NSSound(contentsOfFile: path, byReference: false) {
            return sound
        }
        return NSSound(data: Self.synthesizeWAV(for: fallbackEvent))
    }

    /// Generates a crisp, acoustic marimba-pluck 16-bit mono 44.1 kHz PCM WAV buffer.
    /// Uses musical intervals (C6 for copy, G5 for paste) with fast-decaying upper harmonics and
    /// cosine attack/release envelopes to exact zero so there is zero harshness or DC click.
    public nonisolated static func synthesizeWAV(for event: SoundEffectEvent) -> Data {
        let sampleRate = 44_100
        let duration: Double = (event == .copy) ? 0.072 : 0.082
        let sampleCount = Int(Double(sampleRate) * duration)
        let attackSamples = max(1, Int(Double(sampleRate) * 0.0018))
        let releaseSamples = max(1, Int(Double(sampleRate) * 0.008))

        // Musical perfect-fourth pair: C6 (1046.5 Hz) for copy, G5 (784.0 Hz) for paste
        let fundamental: Double = (event == .copy) ? 1046.5 : 784.0
        let bodyTau: Double = (event == .copy) ? 0.017 : 0.021
        let harmonic2Tau: Double = 0.007
        let strikeTau: Double = 0.0025

        var pcm = Data(capacity: sampleCount * 2)

        for i in 0..<sampleCount {
            let t = Double(i) / Double(sampleRate)

            let attackEnv: Double = (i < attackSamples)
                ? 0.5 * (1.0 - cos(Double.pi * Double(i) / Double(attackSamples)))
                : 1.0
            let remaining = sampleCount - 1 - i
            let tailEnv: Double = (remaining < releaseSamples)
                ? 0.5 * (1.0 - cos(Double.pi * Double(remaining) / Double(releaseSamples)))
                : 1.0

            let f1 = sin(2.0 * Double.pi * fundamental * t) * exp(-t / bodyTau)
            let f2 = 0.32 * sin(2.0 * Double.pi * (fundamental * 2.0) * t) * exp(-t / harmonic2Tau)
            let f3 = 0.14 * sin(2.0 * Double.pi * (fundamental * 3.0) * t) * exp(-t / strikeTau)

            let sampleValue = (f1 + f2 + f3) * attackEnv * tailEnv * 0.65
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
        appendLE(&header, UInt32(16))
        appendLE(&header, UInt16(1))
        appendLE(&header, UInt16(channels))
        appendLE(&header, UInt32(sampleRate))
        appendLE(&header, UInt32(byteRate))
        appendLE(&header, UInt16(blockAlign))
        appendLE(&header, UInt16(bitsPerSample))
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

/// Passive, non-blocking global monitor that detects external `⌘V` and `⌥⇧⌘V` paste shortcuts
/// to trigger paste confirmation audio in any app without ever reading typed characters or blocking input.
@MainActor
public final class GlobalPasteSoundMonitor {
    private var monitorToken: Any?
    private var suppressUntil: Date = .distantPast

    public init() {}

    public var isRunning: Bool { monitorToken != nil }

    public func start(onExternalPaste: @escaping @MainActor () -> Void) {
        guard monitorToken == nil else { return }
        monitorToken = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard !event.isARepeat else { return }
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            guard flags == .command || flags == [.command, .shift, .option] else { return }
            let keyCode = event.keyCode
            Task { @MainActor [weak self] in
                guard let self, Date() >= self.suppressUntil else { return }
                let vKeyCode = Sauce.shared.keyCode(for: .v)
                guard keyCode == vKeyCode else { return }
                onExternalPaste()
            }
        }
    }

    public func stop() {
        if let monitorToken {
            NSEvent.removeMonitor(monitorToken)
            self.monitorToken = nil
        }
    }

    /// Suppresses global `⌘V` audio briefly right before OpenPaste synthesizes its own `⌘V` so paste never double-plays.
    public func suppressBriefly(seconds: TimeInterval = 0.45) {
        suppressUntil = Date().addingTimeInterval(seconds)
    }
}
