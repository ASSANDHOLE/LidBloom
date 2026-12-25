# CoreBrightness probes

These standalone tools reproduce the observations in the [hardware notes](../../docs/corebrightnessd.md). The app and its automated tests run independently of them. For everyday development, use [the simulated logo and test suite](../../README.md#build-from-source).

## Read the current state

Run these commands from the repository root on a supported Mac with Xcode installed. The build script compiles the probes and writes CoreBrightness inspection files under `.build/probes`.

```sh
tools/probes/build.sh
cd .build/probes
./props LEPWMState LEBacklightMode DisplayLogicalState
```

| Tool | Output |
| --- | --- |
| `props KEY…` | Current values for the requested CoreBrightness properties |
| `status` | Full `StatusInfo` dump |
| `ledsample [SECONDS]` | Fade factor and measured logo and keyboard backlight duty cycles |
| `classes` | CoreBrightness client and light emitter classes |
| `methods CLASS…` | Objective-C methods for each class |
| `clamshell --sample-only` | One snapshot of lid state and LED readings |

## Hardware experiments

**Quit Lid Bloom and any other logo controller before running these experiments.** They can change real power, lid, display or keyboard settings. The app’s simulation flag only applies to its debug executable. Check the original settings before testing and verify them again afterward.

| Tool | What changes |
| --- | --- |
| `lectl KEY=VALUE[@SECONDS]…` | Writes each numeric property and samples the resulting fade, nits and duty cycle |
| `setmode N` | Changes the persistent logo power setting |
| `sidefx` | Changes blanking and power modes while sampling display state |
| `fadecurve` | Measures a two-second fade, a partial fade and a held level |
| `clamshell` | Tests closed-lid lighting with an external display. The optional `--power-event` adds a display power event. |
| `lidawake [log]` | Tests closed-lid lighting without an external display and temporarily prevents sleep |
| `flatmapping` | Steps the display brightness through native and flat logo mappings. See [brightness policy](../../docs/corebrightnessd.md#brightness-policy). |
| `setmapping KEY JSON` | Replaces a mapping, watches it for five seconds and attempts to restore the original |

For an end-to-end check through `LogoController`, see the [live-check executable](../livecheck/Sources/LidBloomLiveTest/main.swift). Compile it separately with `swift build --package-path tools/livecheck`. Running it changes real lighting. Its `--hear` option uses the system audio tap and can trigger a permission prompt.

## Inspect the framework

CoreBrightness resides in the dyld shared cache. The build script uses `dyld_info` to generate `cb.asm`, `cstrings.txt` and `cfstrings.txt` next to the compiled probes. Keep each dump with the tools and macOS version that produced it.

| Tool | Purpose |
| --- | --- |
| `python3 refs.py cb.asm SYMBOL…` | List the CFString constants referenced by each function |
| `python3 whoref.py cb.asm KEY…` | Find functions that reference a key |
| `python3 calls.py cb.asm SYMBOL…` | Show selectors, keys and branches in order |
| `cfstr ADDR…` and `cstr ADDR:LEN…` | Resolve CFString and C string addresses |
| `stubs ADDR…` | Decode Objective-C selector stubs |
| `table ADDR` | Print a seven-entry NSString table |
| `peek ADDR` | Print six instruction words at an address |
