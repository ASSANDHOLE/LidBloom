# How Lid Bloom controls the lid

This guide describes the 1.7.1 implementation. The numerical measurements come from
[Ark0N’s original experiments](https://github.com/Ark0N/LogoLight/blob/69d3202b4bc0d7ac83d061d2ef0acecf0c42ed18/docs/corebrightnessd.md)
on a MacBook Pro with a PROLED XDR Display and macOS 27.2. The Hot Corner observations below
come from this fork on macOS 27.3. These private interfaces can change with macOS.

## From a button to the LED

[LightingSession](../Sources/LidBloomCore/LightingSession.swift) combines the saved preset,
the power setting, Focus, lid position and display state. It asks
[LogoController](../Sources/LidBloomCore/LogoController.swift) to apply the result.
[LightEmitter](../Sources/LidBloomCore/LightEmitter.swift) sends the actual commands to
`corebrightnessd` through `BrightnessSystemClient` in the private CoreBrightness framework.

The [Control Center extension](../Controls/BacklightControl.swift) sends power and mode
requests to the app through [ControlLink](../Sources/LidBloomCore/ControlLink.swift).
Its sandbox allows lookup of the app’s Mach port. The extension caches the last reply.
The `CustomLighting` control shows the inverse of `useDefault` and leaves power unchanged.

### Keys

| CoreBrightness property | How the app uses it |
| --- | --- |
| `LEBacklightMode` | Write 0 for off and 2 for on. The daemon persists this setting. Focus and display rules leave it intact. |
| `DisplayLogicalState` | Blank (1) starts a fade to dark. Unblank (2) starts a fade to lit. Repeating the same state has no effect. |
| `LEPWMFactorFadeDuration` | Sets the duration of the next transition in seconds. Zero restores automatic timing. |
| `LEPWMState` | Reads the fade position and the brightness values used to drive the LED. |
| `LEPWMBrightnessNitsMapping` | Maps panel brightness to the base brightness of the logo. |
| `DisplayNitsKey` | Reads the built-in display directly, even while the logo uses a constant mapping. |
| `CBClamshellState` | Reads the lid position last observed by the daemon. |
| `ClamshellUpdate` | Tells a module which lid position to use. The app corrects the keyboard and display modules separately. |
| `DisplayPowerStateEvent` | Music only can temporarily send DidWake (2) and DidSleep (4) to CoreBrightness during display sleep. |

The Objective-C copy methods return retained objects. A successful setter reports delivery.
For operations where the result matters, check the state that the daemon subsequently reports.

## Brightness mappings

The daemon computes the LED output in stages. The following values were observed at 7 lux
during a fade, with the display close to 600 nits.

```text
DisplayNits               599.9999
PWMNitsPreRestriction     999.9998
MinNitsRestriction         16.7978
MaxNitsRestriction        202.7677
AppliedNits               202.7677
Factor                      0.4455301
NitsMultiplier              1.1
FinalNits                  99.37305
```

The panel mapping gives `PWMNitsPreRestriction`. Ambient light sets the lower and upper
bounds on `AppliedNits`. The final output is `AppliedNits × Factor × NitsMultiplier`.
A hold fixes the factor, so the light can still respond to changes in the room.

### Brightness policy

| Selection | Mapping |
| --- | --- |
| Default | Return the saved display curve to macOS and stop the effects. |
| Custom, limit off | Map every input to 1000 nits before ambient restrictions. The display slider no longer sets the peak. |
| Custom, limit on | Use the native curve. The chosen brightness scales the resulting peak. |
| Limited Sound with Music only | While awake, evaluate the native curve at the built-in panel’s brightness and hold that result in a constant mapping. |

The measured native mapping on the original test machine was a sequence of
`[panel nits, logo nits]` pairs.

```text
[0,0] [0.1,12.5] [16.84,12.5] [34.12,28.62] [50,45.37] [69.11,65.52]
[140,150] [300,300] [600,1000] [3.402823e38,1000]
```

Lid Bloom saves the actual nonconstant curve in `DisplayBrightnessMapping` before replacing
it. It uses the measured default only if the saved curve is unavailable. On normal exit the
controller restores the saved curve if a constant override is still present. A new system
curve takes precedence over a previously saved copy.

A mapping can read back immediately while the LED still uses the previous curve.
[DisplayBrightness.rewrite](../Sources/LidBloomCore/DisplayBrightness.swift) reapplies the
built-in display’s current slider value to prompt the daemon to use the new mapping.
Upstream observed a ramp of about 0.75 seconds after that write. In one 57 lux test,
`AppliedNits` rose from 47 to 413 while the display slider stayed at 0.30.

With Music only and the limit enabled, the controller samples the panel every 250 ms
while awake. It allows a moving display slider to apply a pending mapping naturally,
then checks `PWMNitsPreRestriction` and retries a missed write. It avoids writing the
display slider while the screen sleeps. Sound can attenuate its own output if the
reported `AppliedNits` exceeds the saved ceiling. It never boosts output to compensate for
a dimmer reading. An earlier experiment with boosting briefly overshot by a factor of 2.6.

The brightness slider uses the perceptual curve `0.02 + 0.98 × brightness²`. Off and
darkness are explicit states. During a limited preview the app also accounts for the ratio
between `AppliedNits` and `MaxNitsRestriction`.

## The fade curve

The daemon starts a new fade from rest on a change of direction. Its duration covers the
remaining distance to 0 or 1. In a two-second fade, the observed progress at each fraction
of the duration was as follows.

| Elapsed | 0 | .05 | .10 | .15 | .20 | .25 | .30 | .35 | .40 | .45 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Progress | 0 | .04 | .13 | .24 | .37 | .48 | .57 | .66 | .74 | .79 |

| Elapsed | .50 | .55 | .60 | .65 | .70 | .75 | .80 | .85 | .90 | .95 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Progress | .84 | .88 | .91 | .93 | .95 | .97 | .98 | .99 | .99 | 1 |

The fit is a critically damped spring, `p(s) = 1 − (1 + 6.51s) × exp(−6.51s)`, where
`s` is elapsed time divided by the fade duration. The peak normalized slope is `6.51/e`.
[FadeCurve](../Sources/LidBloomCore/LightEmitter.swift) and the test daemon use these
measurements. The observed frame interval was about 17.5 ms, with a first movement
18–20 ms after a command. Restarting a fade on every frame can stall it.

### Holding a level

The daemon exposes no direct setter for an arbitrary factor. The emitter starts a fade,
polls the factor every 10 ms and stops near the desired level by starting an extremely
slow fade. A duration of `1e9` seconds holds the output visibly steady.

A hold finishes in Unblank. If necessary the emitter first switches to Blank with the long
duration. It immediately resets the next duration to zero. The current fade retains its
latched duration, and the next system sleep can start a normal fade to dark. A subsequent
rise in the same direction needs a brief reversal first.

### Easing onto a level

A simple stop at an intermediate level interrupted moves at 44–89% of their peak speed
in the original tests. For a settled target the emitter measures speed over recent polls
and starts easing after 70% of the move. With remaining distance `r` and speed `v`,
it uses `2 × |r| / |v|` seconds, bounded to 0.15–1.2 seconds. Four or six short segments
follow a quadratic ease-out. The emitter times each segment against the clock and
skips expired segments after a stall. Measured stopping speeds dropped to 10–17% of peak.

### The keyboard backlight

A global Blank also dims the keyboard. While the display is awake, the app immediately
corrects the keyboard through `setProperty:withKey:keyboardID:`. The last global state
readback can include that correction, so the emitter tracks its own direction separately.
During display sleep the app keeps the keyboard dark. Frequent corrections can produce a
visible dip, which is why the app limits the number of fade segments.

## Display sleep

On macOS 27.3, a Hot Corner set to Put Display to Sleep exposed a bug in 1.5.3. The
daemon started its fade to zero with the prior billion-second duration before the app
received the sleep notification. A held Sound fallback could remain visible. The
[hold sequence](#holding-a-level) changed in 1.5.4 to reset the duration before sleep.

[LightingSession](../Sources/LidBloomCore/LightingSession.swift) distinguishes display
sleep from full Mac sleep. An explicit display rule can suppress every effect or allow
Sound while the meter detects playback. The exception skips the normal idle delay,
fallback, minimum and charging effect. Full Mac sleep suspends the animation and capture.

With the native mapping, the daemon can flag zero display brightness before the sleep
notification. A later DidWake alone could not restore the LED in the observed Hot Corner
case. This is why the limited Sound path prepares the constant mapping while awake.
Without a prior awake reading, the capped exception stays dark until the display wakes.

For audible playback during display sleep, `LightEmitter` sends the global DidWake event
and immediately sends DidSleep to the display and keyboard modules. It releases the
temporary state on silence. A real wake clears the temporary state before the window
layout settles, so a late stop cannot send another DidSleep. These are module events.
The display rule itself requests no power-management wake.

[Display policy tests](../Sources/LidBloomTests/DisplayPolicyTests.swift) reproduce the
event ordering with a simulated daemon. Hardware behavior can vary by OS and panel.

## Following the sound

[PlaybackMonitor](../Sources/LidBloomCore/PlaybackMonitor.swift) watches Core Audio
output flags in Auto mode. It excludes the app’s own process. Each observed stop
ends that process’s previous stream immediately, so a restart before the next
lighting tick still counts as a start. The periodic check only reads output flags.
It never opens a tap to sample for sound.

Capture closes on the first quiet tick after the last output stops. While an output
stays open, each start or audible buffer gives it five seconds before silence
closes the tap. An unchanged silent stream cannot reopen it. If Core Audio merges
notifications or a player resumes without changing its output flag, **Resume audio
capture** gives the tap one more chance, even if no output is reported.

[SystemAudioLevel](../Sources/LidBloomCore/SystemAudioLevel.swift) uses a private
aggregate device and a stereo process tap. Changing output devices can require
rebuilding the tap. The audio callback measures channel energy in memory.
[MusicResponse](../Sources/LidBloomCore/MusicResponse.swift) computes Beat, Bass,
Treble or Volume. Whole-mix activity determines silence independently of the selected
band. A short activity hold and a timeout cover gaps between callbacks.

[LogoAnimator](../Sources/LidBloomCore/LogoEffect.swift) samples the meter roughly
every 30 ms. Fade out controls the audio envelope. Max rise and Max fall bound the
hardware fade using the spring’s maximum slope. A separate animator handles the idle
effect so active playback can take over without restarting capture. Its brightness is a
fraction of the current peak. In Sound mode charging replaces only the idle effect.

## The lid

Closing the lid sends `ClamshellUpdate` to the logo, keyboards and display modules.
`CBClamshellState` reports the daemon’s view of the physical lid independently of
client overrides. Wait for that state before applying an override. The daemon can
otherwise overwrite the client’s change.

When closed-lid lighting is allowed, the emitter tells the logo the lid is open and
restores the closed state for keyboards and displays. The display-specific correction
matters for True Tone. Upstream measured a warm tint on two external displays after
a global lid override and recorded normal color after the per-display correction.

A rise from zero may wait for the display-ready gate. Tests saw delays of up to 0.17 s
on an idle screen, sometimes reaching a 0.5 s timeout. Morse times its flashes from the
start of visible movement. When the screen is awake, [AppDelegate](../Sources/LidBloom/AppDelegate.swift)
requests a new frame through the menu bar icon or a nearly transparent one-point panel
if the icon is hidden.

### Lid sleep

With external power and the closed-lid option enabled, [LidSleepBlocker](../Sources/LidBloomCore/LidSleep.swift)
can take system and idle sleep assertions and set `kPMSetClamshellSleepState` on
`IOPMrootDomain`. The setting can outlive the app. A separate copy of the executable
runs with `--lid-guard` and the parent PID to restore lid sleep after exit.

The blocker checks for a running guard before each hold. If it cannot start or replace
the guard, it releases its assertions and restores lid sleep when no external display
is connected. An external display can require the same kernel setting for clamshell mode.

The kernel bit is shared with `powerd`. Upstream traced the behavior to
`IOPMrootDomain::setClamShellSleepDisable` in XNU and `setClamshellSleepState` in
PowerManagement. A full wake can cause `powerd` to change the bit again after five seconds.
The app renews assertions after wake and rechecks the hold every two seconds.
[Lid sleep tests](../Sources/LidBloomTests/LidSleepTests.swift) model those transitions.

Connecting power after the Mac has already gone to sleep behind a closed lid can
produce a dark wake. The logo may remain off. The upstream
[report and reproduction steps](https://github.com/Ark0N/LogoLight/issues/11#issuecomment-7959883545)
describe a different condition from a missing recovery guard.

## Reading the LED without corebrightnessd

The I/O Registry entry `bklb-backlight@0` exposes high and low periods. Its duty cycle is
`high / (high + low)`. The NVRAM mirror `bklb-backlight-enabled` may lag behind a power
change. [LogoStatusReader](../Sources/LidBloomCore/LogoStatusReader.swift) checks the
hardware, while the controller prefers a current mode reading from the daemon.

See the [probes](../tools/probes/README.md) for read-only checks and hardware experiments.
