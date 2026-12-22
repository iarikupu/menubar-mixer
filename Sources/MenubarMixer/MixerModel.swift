import AppKit
import CoreAudio
import ServiceManagement
import SwiftUI

/// Everything the panel shows: master volume / output device, the list of playing apps and their taps.
/// Main thread only.
final class MixerModel: ObservableObject {
    // MARK: Published state

    @Published private(set) var outputs: [OutputDevice] = []
    @Published private(set) var currentOutputID = AudioDeviceID(kAudioObjectUnknown)
    @Published private(set) var inputs: [InputDevice] = []
    @Published private(set) var currentInputID = AudioDeviceID(kAudioObjectUnknown)
    @Published private(set) var masterVolume: Float = 0.5
    @Published private(set) var masterMuted = false
    /// Output devices whose own system mute is on; an app routed to one of these is silent however loud its slider is.
    @Published private(set) var mutedOutputs: Set<AudioDeviceID> = []
    @Published private(set) var masterAdjustable = true
    @Published private(set) var channels: [AppChannel] = []
    @Published private(set) var permission: AudioPermission = .unknown
    @Published private(set) var loginItemState: SMAppService.Status = .notRegistered
    @Published var loginItemError: String?
    @Published var liveMeters: Bool {
        didSet { UserDefaults.standard.set(liveMeters, forKey: Keys.liveMeters); reconcile() }
    }
    /// The volume shown in the menu bar icon while you scroll on it; nil the rest of the time.
    @Published private(set) var scrollFeedback: Float?
    @Published var hotKeyEnabled: Bool {
        didSet { UserDefaults.standard.set(hotKeyEnabled, forKey: Keys.hotKey); HotKey.shared.apply() }
    }
    /// Lower other apps while one is using the microphone (a call or meeting).
    @Published var autoDuck: Bool {
        didSet { UserDefaults.standard.set(autoDuck, forKey: Keys.autoDuck); reconcile() }
    }
    /// Gain multiplier for ducked apps.
    @Published var duckLevel: Float {
        didSet { UserDefaults.standard.set(duckLevel, forKey: Keys.duckLevel); reconcile() }
    }
    static let duckLevels: [(label: String, gain: Float)] = [("A little", 0.5), ("A lot", 0.25), ("Almost silent", 0.06)]
    /// Name of the app on a call while auto-duck is lowering the others; nil otherwise.
    @Published private(set) var callApp: String?
    @Published var panelVisible = false {
        didSet { if panelVisible != oldValue { panelVisibilityChanged() } }
    }

    var showPermissionBanner: Bool {
        permission == .denied || (permission == .unknown && (AudioCapturePermission.isQueryable || !isLive))
    }

    var currentOutput: OutputDevice? { outputs.first { $0.id == currentOutputID } }
    var currentInput: InputDevice? { inputs.first { $0.id == currentInputID } }

    // MARK: Internals

    private enum Keys {
        static let channels = "channelSettings"
        static let liveMeters = "liveMeters"
        static let hotKey = "globalShortcut"
        static let askedPermission = "askedAudioPermission"
        static let autoDuck = "autoDuck"
        static let duckLevel = "duckLevel"
    }
    private struct Saved: Codable { var volume: Float; var muted: Bool; var output: String? }

    static weak var current: MixerModel?
    let isLive: Bool
    private var saved: [String: Saved] = [:]
    private var persistWork: DispatchWorkItem?

    private let systemListener = CAListener()
    private var deviceListener: CAListener?
    private var processListeners: [AudioObjectID: CAListener] = [:]
    private var reconcileTimer: Timer?
    private var meterTimer: Timer?
    private var ignoreDeviceEchoUntil = Date.distantPast
    private var preMuteVolume: Float?
    private var permissionOverride: AudioPermission?
    private let removalGrace: TimeInterval = 4
    /// Adjusted apps that went quiet keep their tap this long, so a pause and resume never plays at full volume.
    private let holdDuration: TimeInterval = 180
    /// Quiet adjusted apps whose rows are gone but whose taps are still held, keyed by channel id.
    private var held: [String: AppChannel] = [:]
    private var duckTimer: Timer?
    private var micListener: CAListener?

    // MARK: Init

    init(live: Bool = true) {
        isLive = live
        liveMeters = UserDefaults.standard.object(forKey: Keys.liveMeters) as? Bool ?? true
        hotKeyEnabled = UserDefaults.standard.object(forKey: Keys.hotKey) as? Bool ?? true
        autoDuck = UserDefaults.standard.object(forKey: Keys.autoDuck) as? Bool ?? true
        duckLevel = UserDefaults.standard.object(forKey: Keys.duckLevel) as? Float ?? 0.25
        guard live else { return }
        Self.current = self
        loadSaved()
        refreshDevices()
        refreshLoginItem()
        permission = AudioCapturePermission.status()
        log("started; permission=\(permission) output=\(currentOutput?.name ?? "?")")

        let defaultIn = CA.address(kAudioHardwarePropertyDefaultInputDevice)
        systemListener.add(CA.system, defaultIn) { [weak self] in self?.refreshDevices() }
        let defaultOut = CA.address(kAudioHardwarePropertyDefaultOutputDevice)
        let devices = CA.address(kAudioHardwarePropertyDevices)
        let processList = CA.address(kAudioHardwarePropertyProcessObjectList)
        systemListener.add(CA.system, defaultOut) { [weak self] in self?.refreshDevices(); self?.reconcile() }
        systemListener.add(CA.system, devices) { [weak self] in self?.refreshDevices(); self?.reconcile() }
        systemListener.add(CA.system, processList) { [weak self] in self?.reconcile() }

        reconcileTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.tick() }
        reconcileTimer?.tolerance = 0.3

        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.shutdown()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            log("wake from sleep: rebuilding taps")
            self?.releaseHeld()
            self?.stopAllTaps()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.refreshDevices(); self?.reconcile() }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            let bars = NSApp.windows.filter { String(describing: type(of: $0)).contains("StatusBar") }
            log("menu bar item windows: \(bars.map { "\(type(of: $0)) frame=\(NSStringFromRect($0.frame)) visible=\($0.isVisible)" })")
        }
        reconcile()
        // First launch: ask for System Audio Recording once, up front, so the sliders just work afterwards.
        if permission == .unknown, AudioCapturePermission.isQueryable, !UserDefaults.standard.bool(forKey: Keys.askedPermission) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.requestPermission() }
        }
    }

    /// Canned data for layout snapshots; never touches CoreAudio.
    static func mock(permission: AudioPermission = .authorized, many: Bool = false) -> MixerModel {
        let m = MixerModel(live: false)
        m.outputs = [
            OutputDevice(id: 1, uid: "a", name: "CMF Buds Pro 2", transport: kAudioDeviceTransportTypeBluetooth),
            OutputDevice(id: 2, uid: "b", name: "MacBook Pro Speakers", transport: kAudioDeviceTransportTypeBuiltIn),
            OutputDevice(id: 3, uid: "c", name: "LG UltraFine", transport: kAudioDeviceTransportTypeDisplayPort),
        ]
        m.currentOutputID = 1
        m.inputs = [
            InputDevice(id: 11, uid: "mic-a", name: "MacBook Pro Microphone", transport: kAudioDeviceTransportTypeBuiltIn),
            InputDevice(id: 12, uid: "mic-b", name: "CMF Buds Pro 2", transport: kAudioDeviceTransportTypeBluetooth),
        ]
        m.currentInputID = 11
        m.masterVolume = 0.62
        m.permission = permission
        func ch(_ name: String, _ path: String, _ v: Float, _ muted: Bool, _ level: Float, out: String? = nil, limiting: Bool = false) -> AppChannel {
            let c = AppChannel(host: HostApp(path: path, bundleID: name, name: name), volume: v, muted: muted, outputUID: out)
            c.status = permission == .authorized ? .active : .needsPermission
            c.meter.level = level
            c.meter.peak = min(1, level + 0.12)
            c.meter.limiting = limiting
            return c
        }
        m.channels = [
            ch("Spotify", "/Applications/Spotify.app", 0.8, false, 0.72),
            ch("Brave Browser", "/Applications/Brave Browser.app", 1.6, false, 0.9, limiting: true),
            ch("Microsoft Teams", "/Applications/Microsoft Teams.app", 0.55, false, 0.4, out: "b"),
            ch("Safari", "/Applications/Safari.app", 1, true, 0),
        ]
        if many {
            m.channels += [
                ch("Music", "/System/Applications/Music.app", 1, false, 0.6),
                ch("Google Chrome", "/Applications/Google Chrome.app", 0.3, false, 0.25),
                ch("Podcasts", "/System/Applications/Podcasts.app", 1.2, false, 0.5),
                ch("TV", "/System/Applications/TV.app", 0.7, false, 0.35),
            ]
        }
        return m
    }

    func setChannelsForSnapshot(_ list: [AppChannel]) { channels = list }
    /// Snapshot: Teams is on a call and the other apps are lowered.
    func simulateCallForSnapshot() {
        callApp = "Microsoft Teams"
        for ch in channels { if ch.host.name == "Microsoft Teams" { ch.inCall = true } else { ch.ducked = true } }
    }
    func setMutedOutputsForSnapshot(_ ids: Set<AudioDeviceID>) { mutedOutputs = ids }

    // MARK: Master volume & output devices

    func refreshDevices() {
        guard isLive else { return }
        let list = Devices.outputs()
        let cur = Devices.defaultOutput()
        if list != outputs { outputs = list }
        if cur != currentOutputID {
            currentOutputID = cur
            preMuteVolume = nil
            attachDeviceListener(cur)
            log("default output → \(currentOutput?.name ?? "?") (\(cur))")
        }
        let ins = Devices.inputs()
        if ins != inputs {
            inputs = ins
            // Per-process mic changes aren't notified, but each microphone reports when any app starts or stops
            // using it, which is how a call is noticed straight away.
            let l = CAListener()
            for d in ins { l.add(d.id, CA.address(kAudioDevicePropertyDeviceIsRunningSomewhere)) { [weak self] in self?.reconcile() } }
            micListener = l
        }
        let curIn = Devices.defaultInput()
        if curIn != currentInputID {
            currentInputID = curIn
            log("default input → \(currentInput?.name ?? "?") (\(curIn))")
        }
        refreshMutedOutputs()
        refreshMaster()
    }

    private func refreshMutedOutputs() {
        let muted = Set(outputs.filter { Devices.isMuted($0.id) == true }.map(\.id))
        if muted != mutedOutputs { mutedOutputs = muted }
    }

    private func attachDeviceListener(_ id: AudioDeviceID) {
        let l = CAListener()
        for a in Devices.volumeListenerAddresses(id) { l.add(id, a) { [weak self] in self?.refreshMaster() } }
        deviceListener = l
    }

    private func refreshMaster() {
        guard isLive, Date() >= ignoreDeviceEchoUntil else { return }
        let id = currentOutputID
        let vol = Devices.volume(id)
        masterAdjustable = vol != nil
        if let vol, vol != masterVolume { masterVolume = vol }
        let muted = Devices.isMuted(id) ?? (preMuteVolume != nil)
        if muted != masterMuted { masterMuted = muted }
    }

    func setMasterVolume(_ v: Float) {
        let v = max(0, min(1, v))
        masterVolume = v
        ignoreDeviceEchoUntil = Date().addingTimeInterval(0.25)
        guard isLive else { return }
        if v > 0, masterMuted { setMasterMuted(false) }
        Devices.setVolume(currentOutputID, v)
    }

    private var scrollFeedbackWork: DispatchWorkItem?

    /// Scrolling on the menu bar icon. The icon shows the level while you scroll and settles back afterwards.
    func nudgeMasterVolume(by delta: Float) {
        guard masterAdjustable, delta != 0 else { return }
        let base = masterMuted ? 0 : masterVolume
        let v = max(0, min(1, base + delta))
        setMasterVolume(v)
        scrollFeedback = v
        scrollFeedbackWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scrollFeedback = nil }
        scrollFeedbackWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    func toggleMasterMute() { setMasterMuted(!masterMuted) }

    private func setMasterMuted(_ muted: Bool) {
        masterMuted = muted
        ignoreDeviceEchoUntil = Date().addingTimeInterval(0.25)
        guard isLive else { return }
        if Devices.hasMute(currentOutputID) {
            Devices.setMuted(currentOutputID, muted)
        } else if muted {
            // Devices with no mute switch: park the volume at zero and remember it.
            preMuteVolume = masterVolume
            Devices.setVolume(currentOutputID, 0)
        } else if let restore = preMuteVolume {
            preMuteVolume = nil
            Devices.setVolume(currentOutputID, restore)
        }
    }

    func selectInput(_ device: InputDevice) {
        guard device.id != currentInputID else { return }
        if isLive { Devices.setDefaultInput(device.id) } else { currentInputID = device.id }
    }

    func selectOutput(_ device: OutputDevice) {
        guard device.id != currentOutputID else { return }
        if isLive { Devices.setDefaultOutput(device.id) } else { currentOutputID = device.id }
    }

    // MARK: Per-app volume

    func setVolume(_ channel: AppChannel, _ v: Float) {
        channel.volume = max(0, min(AppChannel.maxVolume, v))
        if channel.muted && v > 0 { channel.muted = false }
        applyChange(channel)
    }

    func toggleMute(_ channel: AppChannel) {
        channel.muted.toggle()
        applyChange(channel)
    }

    func resetVolume(_ channel: AppChannel) {
        channel.volume = 1
        channel.muted = false
        applyChange(channel)
    }

    /// Route one app to a specific output device (nil = follow the system output).
    func setOutput(_ channel: AppChannel, uid: String?) {
        guard channel.outputUID != uid else { return }
        channel.outputUID = uid
        log("route \(channel.host.name) → \(uid.flatMap { u in outputs.first { $0.uid == u }?.name } ?? "system default")")
        guard isLive else { return }
        stopTap(channel)
        ensureTap(channel)
        schedulePersist(channel)
    }

    /// The device this app should actually play through right now.
    func resolvedOutput(for channel: AppChannel) -> OutputDevice? {
        if let uid = channel.outputUID, let d = outputs.first(where: { $0.uid == uid }) { return d }
        return currentOutput
    }

    private func applyChange(_ channel: AppChannel) {
        guard isLive else { return }
        ensureTap(channel)
        schedulePersist(channel)
    }

    // MARK: Persistence

    private func loadSaved() {
        if let data = UserDefaults.standard.data(forKey: Keys.channels),
           let decoded = try? JSONDecoder().decode([String: Saved].self, from: data) { saved = decoded }
    }

    private func schedulePersist(_ channel: AppChannel) {
        let key = channel.host.persistKey
        if abs(channel.volume - 1) < 0.001 && !channel.muted && channel.outputUID == nil { saved[key] = nil } else { saved[key] = Saved(volume: channel.volume, muted: channel.muted, output: channel.outputUID) }
        persistWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flushSaved() }
        persistWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func flushSaved() {
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: Keys.channels) }
    }

    // MARK: Discovering apps

    private func tick() {
        if permission != .authorized {
            let latest = permissionOverride ?? AudioCapturePermission.status()
            if latest != permission {
                log("permission changed: \(permission) → \(latest)")
                permission = latest
            }
        }
        if isLive { refreshMutedOutputs() }
        reconcile()
    }

    func reconcile() {
        guard isLive else { return }
        let procs = AudioProcs.list()
        AudioProcs.forgetPids(except: Set(procs.map(\.pid)))

        struct Group { var host: HostApp; var all = Set<AudioObjectID>(); var running = Set<AudioObjectID>(); var input = false }
        var groups: [String: Group] = [:]
        let myBundle = Bundle.main.bundleIdentifier
        for p in procs where p.pid != getpid() {
            guard let host = AudioProcs.hostApp(forPid: p.pid), host.bundleID != myBundle else { continue }
            var g = groups[host.path] ?? Group(host: host)
            g.all.insert(p.objectID)
            if p.runningOutput { g.running.insert(p.objectID) }
            if p.runningInput { g.input = true }
            groups[host.path] = g
        }
        syncProcessListeners(Set(procs.map(\.objectID)))

        // Auto-duck: an app recording from a microphone is on a call, so every other app is lowered.
        let caller = autoDuck && canTap ? groups.values.filter(\.input).map(\.host.name).sorted().first : nil
        if callApp != caller {
            log(caller.map { "call detected in \($0): lowering other apps" } ?? "call ended: restoring other apps")
            callApp = caller
        }
        func duckTarget(_ id: String) -> Float { caller != nil && groups[id]?.input != true ? duckLevel : 1 }

        let now = Date()
        for ch in channels + Array(held.values) {
            if let g = groups[ch.id] {
                ch.allProcessObjects = g.all
                ch.runningProcessObjects = g.running
                ch.isRunning = !g.running.isEmpty
                if ch.isRunning { ch.lastPlaying = now }
            } else {
                ch.allProcessObjects = []
                ch.runningProcessObjects = []
                ch.isRunning = false
            }
        }

        // Rows appear when an app starts playing and fade out a few seconds after it stops.
        var next = channels
        var changed = false
        for (key, g) in groups where !g.running.isEmpty && !next.contains(where: { $0.id == key }) {
            if let ch = held.removeValue(forKey: key) {
                // Resuming within the hold time: its tap never stopped, so the first sound is already at its volume.
                ch.isRunning = true
                ch.lastPlaying = now
                next.append(ch)
                changed = true
                log("+ \(g.host.name) resumed with its tap still held")
                continue
            }
            let s = saved[g.host.persistKey]
            let ch = AppChannel(host: g.host, volume: s?.volume ?? 1, muted: s?.muted ?? false, outputUID: s?.output)
            // A new app joining during a call starts lowered rather than fading down from full volume.
            ch.duckTarget = duckTarget(key)
            ch.duck = ch.duckTarget
            ch.allProcessObjects = g.all
            ch.runningProcessObjects = g.running
            ch.isRunning = true
            ch.lastPlaying = now
            next.append(ch)
            changed = true
            log("+ \(g.host.name) [\(g.host.persistKey)] vol=\(ch.volume) muted=\(ch.muted) processes=\(g.all.count)")
        }
        let leaving = next.filter { !$0.isRunning && now.timeIntervalSince($0.lastPlaying) > removalGrace }
        if !leaving.isEmpty {
            for ch in leaving {
                if ch.isAdjusted, ch.tap != nil, !ch.allProcessObjects.isEmpty {
                    ch.holdUntil = now.addingTimeInterval(holdDuration)
                    held[ch.id] = ch
                    log("- \(ch.host.name) (tap held for \(Int(holdDuration)) s)")
                } else {
                    stopTap(ch)
                    log("- \(ch.host.name)")
                }
            }
            next.removeAll { ch in leaving.contains { $0 === ch } }
            changed = true
        }
        if changed { withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { channels = next } }

        // Held taps end once the hold runs out, the app quits, or it is no longer adjusted.
        for (key, ch) in held where now > ch.holdUntil || ch.allProcessObjects.isEmpty || !ch.isAdjusted {
            stopTap(ch)
            held[key] = nil
            log("released held tap for \(ch.host.name)")
        }

        var easing = false
        for ch in channels + Array(held.values) {
            let inCall = groups[ch.id]?.input == true
            if ch.inCall != inCall { ch.inCall = inCall }
            ch.duckTarget = duckTarget(ch.id)
            let ducked = ch.duckTarget < 1
            if ch.ducked != ducked { ch.ducked = ducked }
            if ch.duck != ch.duckTarget { easing = true }
        }
        for ch in channels { ensureTap(ch) }
        for ch in held.values { ensureTap(ch) }
        if easing { startDuckEasing() }
    }

    /// Eases each app's duck multiplier toward its target: about 0.3 s down when a call starts, about 1 s back up after.
    private func startDuckEasing() {
        guard duckTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.stepDuck() }
        RunLoop.main.add(t, forMode: .common)
        duckTimer = t
    }

    private func stepDuck() {
        var moving = false
        for ch in channels + Array(held.values) where ch.duck != ch.duckTarget {
            // Ease in decibels so the fade sounds even.
            let cur = 20 * log10(max(ch.duck, 1e-3)), target = 20 * log10(max(ch.duckTarget, 1e-3))
            let rate: Float = target < cur ? 0.16 : 0.06
            let next = cur + (target - cur) * rate
            if abs(target - next) < 0.1 { ch.duck = ch.duckTarget } else { ch.duck = pow(10, next / 20); moving = true }
            ch.tap?.setGain(ch.effectiveGain)
        }
        if !moving {
            duckTimer?.invalidate()
            duckTimer = nil
            let summary = (channels + Array(held.values)).map { "\($0.host.name) ×\(String(format: "%.2f", $0.duck))" }.joined(separator: ", ")
            log("duck settled: \(summary)")
            reconcile() // drops taps that were only needed for ducking
        }
    }

    private func releaseHeld() {
        for ch in held.values { stopTap(ch) }
        held.removeAll()
    }

    private func syncProcessListeners(_ live: Set<AudioObjectID>) {
        for id in processListeners.keys where !live.contains(id) { processListeners[id] = nil }
        for id in live where processListeners[id] == nil {
            let l = CAListener()
            l.add(id, CA.address(kAudioProcessPropertyIsRunningOutput)) { [weak self] in self?.reconcile() }
            processListeners[id] = l
        }
    }

    // MARK: Taps

    private var canTap: Bool {
        switch permission {
        case .authorized: return true
        case .denied: return false
        case .unknown: return !AudioCapturePermission.isQueryable // can't ask → just try
        }
    }

    private func ensureTap(_ ch: AppChannel) {
        guard isLive else { return }
        guard canTap else {
            stopTap(ch)
            ch.status = ch.isRunning || ch.needsTap ? .needsPermission : .idle
            return
        }
        // Meter-only taps keep the output device and coreaudiod busy, so they only run while the panel is open.
        let wanted = (liveMeters && panelVisible) || ch.needsTap
        guard wanted, let output = resolvedOutput(for: ch) else {
            stopTap(ch)
            if ch.status != .idle { ch.status = .idle }
            return
        }
        let missing = ch.outputUID != nil && !outputs.contains { $0.uid == ch.outputUID }
        if ch.routeMissing != missing { ch.routeMissing = missing }
        if let tap = ch.tap {
            let covered = ch.runningProcessObjects.isSubset(of: tap.processObjects)
            // Untouched apps get a listen-only tap (meters, original audio left alone); adjusted ones a full tap.
            let wrongMode = tap.monitorOnly != !ch.needsTap
            if tap.outputUID != output.uid || !covered || !tap.running || wrongMode {
                log("rebuilding tap for \(ch.host.name) (output: \(tap.outputUID) → \(output.uid), uncovered process: \(!covered), mode change: \(wrongMode))")
                stopTap(ch)
            } else {
                tap.setGain(ch.effectiveGain)
                if ch.status != .active { ch.status = .active }
                return
            }
        }
        guard ch.isRunning, Date() >= ch.retryAfter else { return }
        do {
            let tap = try AppTap(processObjects: Array(ch.allProcessObjects), outputUID: output.uid, name: ch.host.name, gain: ch.effectiveGain, monitorOnly: !ch.needsTap)
            ch.tap = tap
            ch.status = .active
            log("tap on \(ch.host.name): \(tap.monitorOnly ? "listen-only" : "active"), \(ch.allProcessObjects.count) process(es), out=\(output.name), \(tap.formatSummary), gain=\(ch.effectiveGain)")
        } catch {
            ch.retryAfter = Date().addingTimeInterval(5)
            ch.status = .failed("\(error)")
            log("tap on \(ch.host.name) failed: \(error)")
        }
    }

    private func stopTap(_ ch: AppChannel) {
        guard let tap = ch.tap else { return }
        tap.stop()
        ch.tap = nil
        ch.displayLevel = 0
        if ch.meter.level != 0 { ch.meter.level = 0 }
        if ch.meter.peak != 0 { ch.meter.peak = 0 }
        if ch.meter.limiting { ch.meter.limiting = false }
    }

    private func stopAllTaps() { channels.forEach(stopTap) }

    private func shutdown() {
        flushSaved()
        releaseHeld()
        stopAllTaps()
        log("shutdown")
    }

    // MARK: Level meters

    private func panelVisibilityChanged() {
        meterTimer?.invalidate()
        meterTimer = nil
        guard isLive else { return }
        log("panel \(panelVisible ? "opened" : "closed")")
        if panelVisible {
            refreshDevices()
            refreshLoginItem()
            reconcile()
            let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.updateMeters() }
            RunLoop.main.add(t, forMode: .common)
            meterTimer = t
        } else {
            // Drop the meter-only taps a moment after closing, so a quick reopen doesn't rebuild them.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, !self.panelVisible else { return }
                self.reconcile()
            }
        }
    }

    /// Meter ballistics at 60 Hz: a quick rise, a ~200 ms fall, and a peak tick that holds for 0.8 s before dropping.
    private func updateMeters() {
        let now = CACurrentMediaTime()
        for ch in channels {
            guard let tap = ch.tap else { continue }
            let peak = tap.takePeak()
            let db = 20 * log10(max(peak, 1e-5))
            let target = max(0, min(1, (db + 54) / 54))
            ch.displayLevel = target > ch.displayLevel ? target * 0.7 + ch.displayLevel * 0.3 : ch.displayLevel * 0.92
            let shown = ch.displayLevel < 0.015 ? 0 : ch.displayLevel
            if abs(shown - ch.meter.level) > 0.002 { ch.meter.level = shown }

            var hold = ch.meter.peak
            if shown >= hold { hold = shown; ch.peakHoldAt = now } else if now - ch.peakHoldAt > 0.8 { hold = max(shown, hold - 0.012) }
            if abs(hold - ch.meter.peak) > 0.002 || (hold == 0 && ch.meter.peak != 0) { ch.meter.peak = hold }

            if tap.takeLimiterReduction() > 0.3 { ch.limitedAt = now }
            let limiting = now - ch.limitedAt < 0.35
            if limiting != ch.meter.limiting { ch.meter.limiting = limiting }
        }
    }

    // MARK: Permission

    func requestPermission() {
        UserDefaults.standard.set(true, forKey: Keys.askedPermission)
        log("requesting System Audio Recording permission")
        AudioCapturePermission.request { [weak self] granted in
            guard let self else { return }
            log("permission request result: granted=\(granted)")
            self.permissionOverride = granted ? .authorized : nil
            self.permission = granted ? .authorized : AudioCapturePermission.status()
            self.reconcile()
        }
    }

    func openPermissionSettings() { NSWorkspace.shared.open(AudioCapturePermission.settingsURL) }

    /// macOS applies a changed audio-capture permission to new launches, so offer a one-click relaunch.
    func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.7; /usr/bin/open -n \"\(path)\""]
        try? task.run()
        NSApp.terminate(nil)
    }

    // MARK: Login item

    func refreshLoginItem() {
        guard isLive else { return }
        loginItemState = SMAppService.mainApp.status
    }

    var launchAtLogin: Bool { loginItemState == .enabled || loginItemState == .requiresApproval }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
            log("launch at login \(on ? "register" : "unregister") failed: \(error)")
        }
        refreshLoginItem()
        if loginItemState == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func openLog() { NSWorkspace.shared.open(Log.url) }
}
