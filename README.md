<p align="center">
  <img src="docs/icon.png" width="92" alt="">
</p>

# Lid Bloom

Control the illuminated Apple logo on a [MacBook Pro with a PROLED XDR Display](https://support.apple.com/en-us/149248). Set a steady glow, pulse to system audio, or keep the lid dark during a Focus.

**[Download Lid Bloom 1.7.1 for Mac (DMG)](https://github.com/ASSANDHOLE/LidBloom/releases/download/v1.7.1/Lid-Bloom-1.7.1-227-notarized.dmg)** · [Release notes, ZIP and checksums](https://github.com/ASSANDHOLE/LidBloom/releases/tag/v1.7.1)

The app and disk image are signed with Developer ID and notarized by Apple.

This fork of [Ark0N/LogoLight](https://github.com/Ark0N/LogoLight) adds a settings window, a saved Custom preset, display sleep rules, and separate Control Center buttons for power and mode. It runs without administrator access or agent integrations. The app uses private macOS interfaces that may change with an OS update.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/settings-dark.png">
    <img src="docs/settings-light.png" width="738" alt="Lid Bloom settings with Custom and Sound selected. Beat controls the pulse, with an 80% peak and a steady fallback at half the peak.">
  </picture>
  <br>
  <sub>Sound mode in the built-in simulator</sub>
</p>

## Install or update

1. Download the DMG from the [latest release](https://github.com/ASSANDHOLE/LidBloom/releases/latest).
2. Quit any running copy of Lid Bloom or LogoLight and any other logo controllers.
3. Open the DMG, drag **Lid Bloom** to **Applications**, then eject the disk image.
4. Open **Lid Bloom** from Applications. macOS may ask you to approve login or system audio access again after an update.

Under **General**, you can enable **Launch at login** and the menu bar icon. Closing Settings leaves the app running. You can reopen Settings from Spotlight even if the icon is hidden.

## Choose your lighting

In **Light**, turn on the logo and choose **Default** for automatic macOS lighting or **Custom** to recall your last preset. Switching modes preserves the power setting.

Control Center has two buttons. **Lid Bloom** toggles power. **Custom** lights up when your preset is selected and switches back to Default when turned off. You can also Option-click the menu bar bulb to toggle power.

| Effect | What you can adjust |
| --- | --- |
| Steady | Brightness and the fade when switching power |
| Breathe, Pulse, Heartbeat | Cycle length and minimum light as a share of peak |
| Morse | Type a message, preview the dots and dashes, then play once or loop. Flashes use the active ceiling. The slider sets idle brightness. |
| Sound | Respond to Beat, Bass, Treble or Volume and choose what happens in silence. |

Choose **Manual** to set the peak or **Battery** to follow the charge level. **Limit to macOS brightness** makes 100% follow the built-in display and ambient light. With the limit off, the logo still adapts to ambient light.

## Make the logo pulse to music

1. In **Light**, select **Custom → Sound**. Allow system audio access when prompted. The app measures playback in memory and discards the samples. Calls, speech and notifications can trigger pulses too.
2. Choose **Beat** for sharp attacks, **Bass** for low notes, **Treble** for bright accents or **Volume** for overall loudness. **Sensitivity** changes the response. **Fade out** sets how long a sound lingers.
3. In **When silent**, choose a steady light, an animation or darkness. With an 80% peak and a 50% fallback, the idle setting is 40%. The wait starts when audio stops.
4. In **Listening & motion**, adjust the minimum while playing and the maximum rise and fall speeds. These limits are independent of fade out.

**Auto** stops capturing when the last audio output stops. If a player keeps its output open, Auto allows five seconds of silence before pausing capture. It resumes when macOS reports playback starting again, even after a brief stop and restart in the same player. If macOS sends no new start event, choose **Resume audio** in Light settings or **Resume audio capture** from the menu bar.

**Always** keeps capture active throughout Sound mode, so the macOS recording indicator may stay visible.

## Rules and automation

- **Display sleep** can follow macOS, wait for all displays to sleep, or follow the built-in display alone. Choose **Off** for darkness or **Music only** to let Sound react while the Mac is awake. Silence stays dark even if a fallback or charging effect is set.
- **Music only** with the macOS limit uses the last brightness ceiling measured while the display was awake. If you launch the app with the display asleep, the logo waits for a reading after wake.
- **Allow light with lid closed** can keep the Mac awake while plugged in. The app checks that its recovery helper is running before disabling lid sleep. **Breathe while charging** yields to playing audio in Sound mode and active Morse messages.
- **Focus** can pause the light and restore the previous state when the Focus ends. In System Settings, open **Focus**, select a Focus and add the **Pause Lid Bloom** filter.
- **Shortcuts** offers **Set Logo Power**, **Set Logo Mode** and **Set Logo Brightness**. The brightness action selects Custom and Manual, preserving the power setting.

## Build from source

If you prefer to compile Lid Bloom yourself, use Xcode 27 with Swift Build. The package targets macOS 14 or later. Sound uses macOS 14.2 APIs and the Control Center extension targets macOS 26. Physical lighting requires supported hardware.

```sh
make test
make app
```

Copy `build/Lid Bloom.app` to Applications. By default, `make app` uses ad hoc signing and the bundle identifier `com.assandhole.lidbloom`.

To try the interface with a simulated logo and synthetic sound, run a debug build from the repository root.

```sh
swift build && LIDBLOOM_SIMULATE=1 "$(swift build --show-bin-path)/LidBloom"
```

## Development

The [macOS app](Sources/LidBloom) uses the [lighting core](Sources/LidBloomCore) to drive the logo. The [Control Center extension](Controls) sends requests to the app over [ControlLink](Sources/LidBloomCore/ControlLink.swift).

The [icon generator](scripts/make-icon.swift) draws the glass orb in Swift. Run `swift scripts/make-icon.swift` to regenerate the [macOS icon](Resources/AppIcon.icns) and [README image](docs/icon.png).

The [test suite](Sources/LidBloomTests) uses simulated devices. The [hardware notes](docs/corebrightnessd.md) explain brightness, sleep and audio behavior. The [probe tools](tools/probes/README.md) include optional experiments that change real hardware settings.

## Credits

Based on [LogoLight by Ark0N](https://github.com/Ark0N/LogoLight), distributed under the [MIT License](LICENSE). This project is independent of Apple.
