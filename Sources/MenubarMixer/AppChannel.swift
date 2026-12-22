import AppKit
import CoreAudio
import Foundation

/// Drives only the level-meter view, so 30 Hz updates don't re-render the whole row.
final class MeterModel: ObservableObject {
    @Published var level: Float = 0
    /// Recent peak, held briefly and then falling, drawn as a tick on the meter.
    @Published var peak: Float = 0
    /// True while the limiter is holding a boosted app's peaks down.
    @Published var limiting = false
}

/// One row in the mixer: an application that is (or just was) playing audio.
final class AppChannel: ObservableObject, Identifiable {
    enum Status: Equatable {
        case idle                // not intercepted (meters off and volume at 100%)
        case active              // tapped; the slider controls what you hear
        case needsPermission     // can't tap without System Audio Recording permission
        case failed(String)
    }

    let id: String
    let host: HostApp
    let icon: NSImage
    let meter = MeterModel()

    @Published var volume: Float
    @Published var muted: Bool
    @Published var status: Status = .idle
    /// Device UID this app is routed to; nil follows the system output.
    @Published var outputUID: String?
    /// True while a chosen output is unavailable (e.g. earbuds switched off) and the app falls back to the system output.
    @Published var routeMissing = false
    /// True while this app is using a microphone, so it counts as the call and is never lowered.
    @Published var inCall = false
    /// True while auto-duck is lowering this app because another app is on a call.
    @Published var ducked = false

    // Engine bookkeeping (main actor only).
    var tap: AppTap?
    var allProcessObjects: Set<AudioObjectID> = []
    var runningProcessObjects: Set<AudioObjectID> = []
    var isRunning = false
    var lastPlaying = Date()
    var retryAfter = Date.distantPast
    var displayLevel: Float = 0
    var peakHoldAt: CFTimeInterval = 0
    var limitedAt: CFTimeInterval = 0
    /// Auto-duck multiplier applied on top of the user's volume; eases between 1 and the duck level.
    var duck: Float = 1
    var duckTarget: Float = 1
    /// After an adjusted app goes quiet its tap is kept until this time, so it doesn't restart at full volume.
    var holdUntil = Date.distantPast

    init(host: HostApp, volume: Float = 1, muted: Bool = false, outputUID: String? = nil) {
        id = host.path
        self.host = host
        icon = AudioProcs.icon(forPath: host.path)
        self.volume = volume
        self.muted = muted
        self.outputUID = outputUID
    }

    /// Highest volume: 200%, which is +12 dB of boost for quiet apps (a limiter keeps it from clipping).
    static let maxVolume: Float = 2

    /// Volume → linear gain. Up to 100% a squared taper puts more of the slider's travel where the ear is
    /// sensitive (50% ≈ −12 dB) and 100% is exactly unity, so an untouched app is bit-transparent.
    /// Above 100% each step adds the same number of decibels, up to +12 dB at 200%.
    var gain: Float {
        if muted { return 0 }
        if volume <= 1 { return volume * volume }
        return pow(10, (volume - 1) * 12 / 20)
    }

    /// What the tap actually applies: the user's volume, lowered further while ducked.
    var effectiveGain: Float { gain * duck }

    var isBoosted: Bool { volume > 1.001 && !muted }

    /// The user changed this app's volume, mute or speaker.
    var isAdjusted: Bool { muted || abs(volume - 1) > 0.001 || outputUID != nil }

    var needsTap: Bool { isAdjusted || duckTarget < 0.999 || duck < 0.999 }

    /// The app icon's own colour, used for this row's slider, route chip and mute button.
    lazy var tint: AppTint = AppTint(icon: icon)
}
