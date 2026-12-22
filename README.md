# Menubar Mixer

A native SwiftUI menu-bar volume mixer for macOS 14.4+, styled after Control Center with Liquid Glass on macOS 26.

- **Master volume**: a Control Center–style bar with mute, plus an output picker.
- **Per-app volume**: every app that is playing audio gets its own slider, mute button and live level meter.
- **Per-app speakers**: send each app to a different output, for example music to your earbuds and a browser to the laptop speakers at the same time.
- **Remembers your settings**: each app's volume, mute and speaker are restored the next time it plays. After an adjusted app pauses, the mixer keeps hold of it for 3 minutes, so it never comes back at full volume.
- **Lowers other apps during calls**: while an app uses the microphone (a call, a meeting), the others fade down and fade back up when it ends. A CALL tag marks lowered apps and a mic icon marks the app on the call. Choose how far, or turn it off, in the ⋯ menu.
- **Muted-speaker warning**: an app routed to a device that macOS has muted shows a red warning.
- **Boost to 200%**: quiet apps can go past 100%. The fader turns amber above 100%, and a limiter keeps loud peaks from distorting (a LIMIT tag shows while it's working).
- **Microphone picker**: choose the input device under the speaker picker. It follows changes made in System Settings.
- **Keyboard shortcut**: ⌃⌥M opens or closes the panel from any app. Turn it off in the ⋯ menu.
- **Scroll on the menu bar icon** to change the overall volume. The icon briefly fills to show the level.
- **Colour with a meaning**: each app takes its colour from its own icon, meters go green, amber, red as the level nears clipping, amber means boost and red means a problem.
- **Motion**: opening the panel lifts the cards in and raises the faders; rows slide in and out as apps start and stop. With Reduce Motion on, everything is a simple fade.
- Light and dark appearance, optional launch at login, no Dock icon.

<p align="center"><img src="docs/screenshot.png" width="340" alt="Menubar Mixer panel"></p>

## Install (download)

1. Download the `Menubar-Mixer-<version>.zip` file from the [latest release](../../releases/latest) and unzip it. It runs on Apple silicon and Intel.
2. Move **Menubar Mixer.app** to Applications and open it.
3. The app isn't notarized, so macOS blocks the first launch. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. Alternatively, run this once:
   ```sh
   xattr -dr com.apple.quarantine "/Applications/Menubar Mixer.app"
   ```
4. Allow **System Audio Recording** when asked. Without it, the master volume and output picker still work, but per-app sliders are disabled.

The icon (three sliders) appears in the menu bar. If you don't see it, your menu bar may be full: on a notched MacBook, extra icons hide behind the notch. Remove or ⌘-drag away a few other icons. While the icon is hidden, open the app again from Finder or Spotlight and the panel appears in the top-right corner.

## Build from source

Needs macOS 14.4+ and the Xcode Command Line Tools (`xcode-select --install`). Full Xcode isn't required.

```sh
./make-app.sh              # builds "Menubar Mixer.app" here (SwiftPM + ad-hoc codesign)
open "Menubar Mixer.app"   # always launch via open/Finder, not the raw binary
./make-app.sh --install    # also copy to ~/Applications and launch from there
./make-app.sh --release    # universal build zipped into dist/ for sharing
```

The bundle is ad-hoc signed with an identifier-only designated requirement, so the audio permission survives rebuilds. If macOS ever asks again after a rebuild, allow it and restart the app once.

## How per-app volume works

For each playing app, `CATapDescription` + `AudioHardwareCreateProcessTap` taps all of that app's audio processes, muting the original (`mutedWhenTapped`). Browser helper processes roll up into the browser. A private aggregate device (tap in → output device) plays the audio back with a gain applied in the IOProc.

Every app gets its own aggregate device, so each app can also be routed to a different speaker. While the panel is open, apps you haven't adjusted get a listen-only tap that only feeds the level meter and leaves their audio untouched. These taps are removed a few seconds after the panel closes, so they cost no battery in the background. Turn off *Live level meters* in the ⋯ menu to skip them entirely. Adjusting or re-routing an app takes over all of its audio.

When an adjusted app goes quiet its tap is kept for 3 minutes rather than removed, so if it plays again the tap is already muting the original and the first sound comes out at the right volume. The hold ends early if the app quits or is set back to 100%.

Auto-duck watches each microphone for an app starting or stopping recording (`kAudioDevicePropertyDeviceIsRunningSomewhere`), then checks which app it is (`kAudioProcessPropertyIsRunningInput`). Every other app gets a tap and fades down in decibels over about 0.3 s, then back up over about 1 s after the call. An app that starts playing during a call starts lowered. Whole apps are lowered, so music in a browser tab isn't lowered while a meeting runs in the same browser.

Above 100% the gain is followed by a linked peak limiter (one gain for both channels, instant attack, ~120 ms release) that holds peaks at −1 dBFS, so a boosted app gets louder without clipping. At or below 100% the limiter is idle and the audio is untouched.

The ⌃⌥M shortcut uses Carbon's hot key API and scrolling on the icon is handled by the app's own status item, so neither needs Accessibility permission. If another app already uses ⌃⌥M, turn the shortcut off in the ⋯ menu.

Settings are stored in UserDefaults. ⋯ → *Launch at login* uses `SMAppService`, and macOS may ask you to approve it under Login Items.

## Limits

- **Browser tabs:** Chromium browsers (Brave, Chrome) play every tab through one audio process, so CoreAudio can't tell tabs apart. Per-tab volume or speaker choice would need a browser extension.
- **Latency:** adjusted and routed apps are delayed by roughly one audio buffer (a few ms). That's fine for music, but may show as slight lip-sync drift on Bluetooth video.
- **Device volume still applies:** a routed app's loudness also depends on that device's own volume and mute. The master slider controls the system output.

## Diagnostics

- **Log:** `~/Library/Logs/MenubarMixer.log` (⋯ → Open log file).
- **`MenubarMixer diag [--volume-roundtrip]`:** lists devices, audio processes and permission state.
- **`open -n "Menubar Mixer.app" --args --mock [--many|--empty]`:** shows sample apps in the real panel, for checking the design.
- **`open -n "Menubar Mixer.app" --args selftest`:** plays a test tone, taps it at several gains and logs what comes out. Output peaks should scale exactly with gain.
- **`open -n "Menubar Mixer.app" --args selftest2`:** does the same with two tones sent to two different speakers. Run both self-tests through `open` so macOS applies the app's audio permission.
- **`MenubarMixer snapshot out.png [--dark] [--denied] [--unknown] [--empty] [--many] [--devices] [--mics] [--muted] [--call]`:** renders the panel with canned data. Offscreen renders can't draw Liquid Glass, so cards show a flat fill.
