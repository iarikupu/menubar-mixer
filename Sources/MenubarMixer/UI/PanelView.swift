import CoreAudio
import SwiftUI

struct PanelView: View {
    @ObservedObject var model: MixerModel
    @State private var expanded: DeviceKind?
    @State private var listHeight: CGFloat = 0
    /// Drives the opening moment; false while the panel is closed so each open replays it.
    @State private var desk = Theme.snapshotMode
    @Environment(\.reduceMotion) private var reduce
    /// Rows beyond this height scroll instead of growing the panel.
    private let maxListHeight: CGFloat = 330

    enum DeviceKind { case output, input }

    init(model: MixerModel, showDevices: Bool = false, showInputs: Bool = false) {
        self.model = model
        _expanded = State(initialValue: showDevices ? .output : (showInputs ? .input : nil))
    }

    var body: some View {
        VStack(spacing: 10) {
            header.deskEntrance(desk, step: 0)
            // Each card is its own glass surface (no shared container), so each can lift in on its own beat.
            VStack(spacing: 10) {
                master.deskEntrance(desk, step: 1)
                devices.deskEntrance(desk, step: 2)
                appsSection.deskEntrance(desk, step: 3)
            }
            .padding(.horizontal, 12)
        }
        .frame(width: Theme.panelWidth)
        .padding(.bottom, 12)
        .background(WindowVisibilityReader { model.panelVisible = $0 })
        .animation(Theme.spring(reduce, response: 0.4, damping: 0.86), value: model.channels.map(\.id))
        .animation(Theme.spring(reduce), value: model.permission)
        .animation(Theme.spring(reduce, response: 0.32, damping: 0.88), value: expanded)
        .onAppear { if model.panelVisible || !model.isLive { raiseDesk() } }
        .onChange(of: model.panelVisible) { _, visible in
            if visible { raiseDesk() } else { desk = Theme.snapshotMode; expanded = nil }
        }
    }

    private func raiseDesk() {
        guard !desk else { return }
        // Next runloop turn, so the hidden starting state is on screen before the cascade begins.
        DispatchQueue.main.async { desk = true }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text("Sound").font(.system(size: 17, weight: .bold))
            if !model.channels.isEmpty {
                // How many apps are making sound right now, in the same green as a healthy level.
                HStack(spacing: 4) {
                    Circle().fill(Theme.levelGood).frame(width: 6, height: 6)
                    Text("\(model.channels.count) playing")
                        .font(.system(size: 11, weight: .semibold))
                        .contentTransition(.numericText(value: Double(model.channels.count)))
                }
                .foregroundStyle(Theme.levelGood)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Theme.levelGood.opacity(0.14)))
                .transition(.crossBlur(reduce: reduce))
            }
            Spacer()
            Menu {
                Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                Toggle("Live level meters", isOn: $model.liveMeters)
                Toggle("Open with \(HotKey.display)", isOn: $model.hotKeyEnabled)
                Divider()
                Toggle("Lower other apps during calls", isOn: $model.autoDuck)
                Picker("Lower them by", selection: $model.duckLevel) {
                    ForEach(MixerModel.duckLevels, id: \.gain) { Text($0.label).tag($0.gain) }
                }
                .disabled(!model.autoDuck)
                Divider()
                Button("Open log file") { model.openLog() }
                Button("Quit Menubar Mixer") { NSApp.terminate(nil) }.keyboardShortcut("q")
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 28, height: 28)
                    .glassSurface(Circle(), interactive: true)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Settings")
        }
        .padding(.horizontal, 26)
        .padding(.top, 14)
        .padding(.bottom, 2)
    }

    // MARK: Master

    private var master: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                MasterSlider(value: Binding(get: { model.masterMuted ? 0 : model.masterVolume }, set: { model.setMasterVolume($0) }),
                             symbol: masterSymbol, muted: model.masterMuted, enabled: model.masterAdjustable,
                             rise: desk || reduce ? 1 : 0) { model.toggleMasterMute() }
                    .animation(desk ? Theme.spring(reduce, response: 0.55, damping: 0.84).delay(0.08) : nil, value: desk)
                Text(model.masterMuted ? "Muted" : "\(Int((model.masterVolume * 100).rounded()))%")
                    .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(model.masterMuted ? .secondary : .primary)
                    .contentTransition(.numericText(value: Double(model.masterVolume)))
                    .frame(width: 48, alignment: .trailing)
            }
            if !model.masterAdjustable {
                Text("This output has no volume control")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 6)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .glassCard()
    }

    private var masterSymbol: String {
        if model.masterMuted || model.masterVolume == 0 { return "speaker.slash.fill" }
        return model.masterVolume < 0.34 ? "speaker.wave.1.fill" : (model.masterVolume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill")
    }

    // MARK: Devices

    private var devices: some View {
        VStack(spacing: 0) {
            deviceHeader(.output, title: "Output", name: model.currentOutput?.name ?? "No output device",
                         symbol: model.currentOutput?.symbol ?? "speaker.wave.2", key: Int(model.currentOutputID))
            if expanded == .output {
                deviceList(model.outputs.map { ($0.id, $0.name, $0.symbol) }, current: model.currentOutputID) { id in
                    if let d = model.outputs.first(where: { $0.id == id }) { model.selectOutput(d) }
                } trailing: { id in
                    if model.mutedOutputs.contains(id) {
                        Image(systemName: "speaker.slash.fill").font(.system(size: 11)).foregroundStyle(Theme.hot)
                            .help("Muted in macOS")
                    }
                }
            }
            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 56).padding(.trailing, 14)
            deviceHeader(.input, title: "Microphone", name: model.currentInput?.name ?? "No microphone",
                         symbol: model.currentInput?.symbol ?? "mic", key: Int(model.currentInputID))
            if expanded == .input {
                deviceList(model.inputs.map { ($0.id, $0.name, $0.symbol) }, current: model.currentInputID) { id in
                    if let d = model.inputs.first(where: { $0.id == id }) { model.selectInput(d) }
                } trailing: { _ in EmptyView() }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .glassCard()
    }

    private func deviceHeader(_ kind: DeviceKind, title: String, name: String, symbol: String, key: Int) -> some View {
        Button { expanded = expanded == kind ? nil : kind } label: {
            HStack(spacing: 10) {
                // The chosen device cross-fades when it changes, from here or from System Settings.
                ZStack {
                    GlyphCircle(symbol: symbol, on: true, size: 32)
                        .id(key)
                        .transition(.crossBlur(reduce: reduce))
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
                    ZStack(alignment: .leading) {
                        Text(name).font(Theme.name).lineLimit(1)
                            .id(key)
                            .transition(.crossBlur(reduce: reduce))
                    }
                }
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded == kind ? 180 : 0))
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .contentShape(Rectangle())
            .animation(Theme.spring(reduce, response: 0.34), value: key)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel("\(title): \(name)")
        .accessibilityHint(expanded == kind ? "Collapses the list" : "Shows every \(title.lowercased())")
    }

    private func deviceList<Trailing: View>(_ items: [(AudioDeviceID, String, String)], current: AudioDeviceID,
                                            select: @escaping (AudioDeviceID) -> Void,
                                            @ViewBuilder trailing: @escaping (AudioDeviceID) -> Trailing) -> some View {
        VStack(spacing: 0) {
            ForEach(items, id: \.0) { item in
                let on = item.0 == current
                Button {
                    select(item.0)
                    expanded = nil
                } label: {
                    // 28 pt glyphs inset 16 so their centres line up with the 32 pt glyph above.
                    HStack(spacing: 12) {
                        GlyphCircle(symbol: item.2, on: on, size: 28)
                        Text(item.1).font(.system(size: 13, weight: on ? .semibold : .regular)).lineLimit(1)
                        Spacer()
                        trailing(item.0)
                        if on {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.accent)
                        }
                    }
                    .padding(.leading, 16).padding(.trailing, 14).padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowButtonStyle())
            }
        }
        .padding(.bottom, 6)
        .transition(reduce ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
    }

    // MARK: Apps

    private var appsSection: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Apps").font(Theme.label).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 4)

            if model.showPermissionBanner {
                PermissionBanner(model: model).padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 8)
                    .transition(.rowSlideBlur(reduce: reduce))
            }

            if model.channels.isEmpty {
                emptyState.transition(.crossBlur(reduce: reduce))
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(Array(model.channels.enumerated()), id: \.element.id) { i, ch in
                            AppRow(model: model, channel: ch, rise: desk || reduce ? 1 : 0, riseDelay: 0.12 + Double(min(i, 5)) * 0.04)
                                .transition(.rowSlideBlur(reduce: reduce))
                        }
                    }
                    .padding(.horizontal, 4).padding(.bottom, 8)
                    .background(GeometryReader { Color.clear.preference(key: ContentHeightKey.self, value: $0.size.height) })
                }
                .frame(height: min(max(listHeight, 1), maxListHeight))
                // When the list scrolls, fade the bottom edge instead of cutting a row in half.
                .mask(alignment: .bottom) {
                    VStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .black.opacity(listHeight > maxListHeight ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 22)
                    }
                }
                .onPreferenceChange(ContentHeightKey.self) { h in
                    if abs(h - listHeight) > 0.5 { listHeight = h }
                }
            }
            if let err = model.loginItemError {
                Text(err).font(.system(size: 11)).foregroundStyle(Theme.hot).padding(.horizontal, 14).padding(.vertical, 8)
            } else if model.loginItemState == .requiresApproval {
                Text("Approve Menubar Mixer in System Settings → General → Login Items.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 8)
            }
        }
        .glassCard()
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "waveform")
                .font(.system(size: 22, weight: .light)).foregroundStyle(.tertiary)
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: model.isLive && model.panelVisible && !reduce)
            Text("Nothing is playing").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.secondary)
            Text("Apps show up here the moment they make sound.").font(.system(size: 11)).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }
}

struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Theme.ink.opacity(configuration.isPressed ? 0.10 : 0))
    }
}

// MARK: - App row

struct AppRow: View {
    @ObservedObject var model: MixerModel
    @ObservedObject var channel: AppChannel
    var rise: CGFloat = 1
    var riseDelay: Double = 0
    @State private var hovering = false
    @Environment(\.reduceMotion) private var reduce

    private var enabled: Bool { channel.status != .needsPermission }
    private var tint: Color { channel.tint.color }

    /// Chooses which speaker this app plays through.
    private var routeMenu: some View {
        let routed = model.outputs.first { $0.uid == channel.outputUID }
        let destination = routed ?? model.currentOutput
        let silent = destination.map { model.mutedOutputs.contains($0.id) } ?? false
        let warn = channel.routeMissing || silent
        return Menu {
            Button {
                model.setOutput(channel, uid: nil)
            } label: {
                Label("System output (\(model.currentOutput?.name ?? "—"))", systemImage: channel.outputUID == nil ? "checkmark" : "speaker.wave.2")
            }
            Divider()
            ForEach(model.outputs) { d in
                Button {
                    model.setOutput(channel, uid: d.uid)
                } label: {
                    Label(d.name, systemImage: channel.outputUID == d.uid ? "checkmark" : d.symbol)
                }
            }
        } label: {
            Image(systemName: warn ? "exclamationmark.triangle.fill" : (routed?.symbol ?? "airplayaudio"))
                .font(.system(size: 9.5, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                // Routed: the app's own colour. Following the system output: quiet grey. Problem: red.
                .foregroundStyle(warn ? Theme.hot : (routed == nil ? Color.secondary : tint))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill((warn ? Theme.hot : (routed == nil ? Theme.ink : tint)).opacity(routed == nil && !warn ? 0.07 : 0.16)))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(silent ? "\(destination?.name ?? "This output") is muted in macOS, so \(channel.host.name) is silent. Unmute it in System Settings → Sound."
                     : channel.routeMissing ? "The chosen output isn’t connected; playing through the system output for now."
                                    : (routed.map { "\(channel.host.name) plays through \($0.name)" } ?? "Choose the speaker for \(channel.host.name)"))
    }

    private var valueText: some View {
        let boosted = channel.isBoosted
        return HStack(spacing: 4) {
            if channel.ducked && !channel.muted {
                DuckBadge(call: model.callApp)
            }
            if channel.meter.limiting && boosted {
                LimitBadge()
            }
            Text(channel.muted ? "Muted" : "\(Int((channel.volume * 100).rounded()))%")
                .font(Theme.value)
                .foregroundStyle(boosted ? Theme.boost : Color.secondary)
                .contentTransition(.numericText(value: Double(channel.volume)))
                .fixedSize()
        }
        .layoutPriority(1)
        .onTapGesture(count: 2) { model.resetVolume(channel) }
        .help(boosted ? "Boosted above 100%. A limiter keeps peaks from distorting. Double-click to reset to 100%."
                      : "Double-click to reset to 100%")
    }

    var body: some View {
        HStack(spacing: 11) {
            Image(nsImage: channel.icon)
                .resizable().interpolation(.high)
                .frame(width: 32, height: 32)
                .opacity(channel.muted ? 0.45 : 1)
                .saturation(channel.muted ? 0.15 : 1)
                .scaleEffect(channel.muted && !reduce ? 0.9 : 1)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(channel.host.name).font(Theme.name).lineLimit(1)
                        .foregroundStyle(channel.muted ? .secondary : .primary)
                    if channel.inCall {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Theme.levelGood)
                            .transition(.opacity.combined(with: .scale(scale: 0.6)))
                            .help("\(channel.host.name) is using the microphone\(model.autoDuck ? ", so other apps are lowered" : "")")
                    }
                    routeMenu
                    Spacer(minLength: 4)
                    valueText
                }
                AppFader(value: Binding(get: { channel.muted ? 0 : channel.volume }, set: { model.setVolume(channel, $0) }),
                         tint: tint, enabled: enabled, muted: channel.muted, rise: rise, label: "\(channel.host.name) volume")
                    .animation(rise == 1 ? Theme.spring(reduce, response: 0.55, damping: 0.84).delay(reduce ? 0 : riseDelay) : nil, value: rise)
                LevelMeter(meter: channel.meter, active: !channel.muted)
                if case .failed = channel.status {
                    Text("Couldn’t intercept this app’s audio. It will retry; the log has details.")
                        .font(.system(size: 11)).foregroundStyle(Theme.hot).padding(.top, 2)
                }
            }
            MuteButton(muted: channel.muted, tint: tint, name: channel.host.name) { model.toggleMute(channel) }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.4)
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.ink.opacity(hovering ? 0.05 : 0)))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Reset to 100%") { model.resetVolume(channel) }
            Button(channel.muted ? "Unmute" : "Mute") { model.toggleMute(channel) }
        }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(Theme.spring(reduce, response: 0.3, damping: 0.7), value: channel.muted)
        .animation(Theme.spring(reduce, response: 0.3), value: channel.isBoosted)
        .animation(.easeOut(duration: 0.15), value: channel.meter.limiting)
        .animation(Theme.spring(reduce, response: 0.35), value: channel.ducked)
        .animation(Theme.spring(reduce, response: 0.35), value: channel.inCall)
    }
}

/// "Call" tag shown while auto-duck is lowering this app because another app is using the microphone.
private struct DuckBadge: View {
    var call: String?
    var body: some View {
        Text("CALL")
            .font(.system(size: 8.5, weight: .heavy, design: .rounded))
            .tracking(0.4)
            .foregroundStyle(Theme.levelGood)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(Capsule().strokeBorder(Theme.levelGood.opacity(0.6), lineWidth: 1))
            .fixedSize()
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
            .help("Lowered while \(call ?? "another app") uses the microphone. It comes back when the call ends.")
    }
}

/// "Limit" tag shown while the limiter is holding a boosted app's peaks down.
private struct LimitBadge: View {
    var body: some View {
        Text("LIMIT")
            .font(.system(size: 8.5, weight: .heavy, design: .rounded))
            .tracking(0.4)
            .foregroundStyle(Theme.boost)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(Capsule().strokeBorder(Theme.boost.opacity(0.6), lineWidth: 1))
            .fixedSize()
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
            .help("The limiter is holding peaks down so the boost doesn’t distort.")
    }
}

/// Mute toggle in the app's colour: coloured while the app is audible, grey once muted.
private struct MuteButton: View {
    let muted: Bool
    let tint: Color
    let name: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(muted ? Color.secondary : tint)
                .frame(width: 28, height: 28)
                .contentTransition(.symbolEffect(.replace))
                .background(Circle().fill((muted ? Theme.ink : tint).opacity(hovering ? 0.22 : 0.14)))
        }
        .buttonStyle(PressScaleStyle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help(muted ? "Unmute \(name)" : "Mute \(name)")
        .accessibilityLabel(muted ? "Unmute \(name)" : "Mute \(name)")
    }
}

/// Presses in on mouse-down, springs back on release.
struct PressScaleStyle: ButtonStyle {
    @Environment(\.reduceMotion) private var reduce
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduce ? 0.88 : 1)
            .animation(Theme.spring(reduce, response: 0.22, damping: 0.65), value: configuration.isPressed)
    }
}

// MARK: - Permission banner

struct PermissionBanner: View {
    @ObservedObject var model: MixerModel

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: model.permission == .denied ? "lock.slash" : "lock.shield")
                .font(.system(size: 15)).foregroundStyle(Theme.accent).padding(.top, 1)
            VStack(alignment: .leading, spacing: 6) {
                Text(model.permission == .denied ? "Per-app volume is off" : "Allow per-app volume")
                    .font(.system(size: 13, weight: .semibold))
                Text(model.permission == .denied
                     ? "Apps that are playing are listed, but macOS hasn’t let Menubar Mixer capture their audio, so the sliders are disabled. Turn on Menubar Mixer under Privacy & Security → Screen & System Audio Recording → System Audio Recording Only, then restart the app."
                     : "To change one app’s volume, Menubar Mixer needs “System Audio Recording” access. macOS will ask once; the audio never leaves your Mac.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if model.permission == .denied {
                        PillButton(title: "Open Settings", prominent: true) { model.openPermissionSettings() }
                        PillButton(title: "Restart app") { model.relaunch() }
                    } else {
                        PillButton(title: "Allow…", prominent: true) { model.requestPermission() }
                        PillButton(title: "Open Settings") { model.openPermissionSettings() }
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.accent.opacity(0.10)))
    }
}
