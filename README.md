# Argent

A manual photo and cinema camera for iPhone: log and RAW video, open gate, film recipes, RAW / HEIF / JPEG XL stills. Swift, SwiftUI (iOS 26 Liquid Glass), AVFoundation and Metal. No third-party code.

## Status

**This project has never been built.** It was written without Xcode or an iPhone. The pure-Swift colour and DNG code is unit-tested on Linux; everything that touches Apple frameworks has only been syntax-checked and reviewed against Apple's documentation. Expect compile errors to fix on first build, and treat every camera behaviour below as untested until you have run it on a phone.

## Build

1. Open `Argent.xcodeproj` in Xcode 26 or later.
2. Select the Argent target → Signing & Capabilities → choose your team, and change the bundle identifier (`com.example.Argent`).
3. Run on an iPhone with iOS 26. The Simulator has no camera.

### Without a Mac: xtool (Linux, Windows via WSL, macOS)

The project is also a Swift package (`Package.swift`, `xtool.yml`) for [xtool](https://xtool.sh).

1. Install Swift 6.4, `usbmuxd` and xtool, and download Xcode.xip with your Apple ID, as in xtool's [Linux guide](https://xtool.sh/documentation/xtooldocs/installation-linux).
2. `xtool setup`: log in and point it at Xcode.xip.
3. Change `bundleID` in `xtool.yml` to one of your own.
4. From this folder: `sh Tools/xtool-build.sh` (compile only), `sh Tools/xtool-build.sh run` (install and launch on a connected iPhone), or `sh Tools/xtool-build.sh ipa`.

Differences from the Xcode build: Metal shaders are compiled on the phone at first launch (xtool has no Metal compiler), and the icon comes from `xtool.yml` instead of the asset catalog.

Unit tests for the framework-free code (need a Swift toolchain, any platform):

```
sh Tools/run-color-tests.sh
sh Tools/run-dng-tests.sh
```

## Video

Three engines, chosen in Settings → Engine:

| Engine | What it records | Where |
| --- | --- | --- |
| Apple pipeline | Apple Log / Apple Log 2 / HLG / Rec.709 from Apple's image pipeline, written as HEVC or ProRes. Other log curves are produced by an exact re-encode of Apple Log on the GPU. | Every iPhone (log needs a Pro that has Apple Log) |
| Sensor RAW | Bayer frames straight from the sensor, debayered by Argent into any log curve, or stored untouched as a CinemaDNG sequence with a WAV file. | Every iPhone, including base models |
| ProRes RAW | Apple ProRes RAW / RAW HQ. | iPhone 17 Pro family only |

Log encodings: Apple Log, Apple Log 2, ARRI LogC4, ARRI LogC3, Sony S-Log3 (S-Gamut3 and S-Gamut3.Cine), Panasonic V-Log, Fujifilm F-Log and F-Log2 (F-Gamut and F-Gamut C), ACEScct, DaVinci Intermediate, RED Log3G10.

Every encoding carries a badge so a profile is never passed off as something it is not:

- **NATIVE**: encoded by the iPhone's own pipeline.
- **EXACT**: mathematical re-encode of Apple Log scene data.
- **SENSOR**: built from Bayer sensor data by Argent.
- **SYNTH**: estimated from a tone-mapped source; not scene-accurate. Shown only when nothing better exists for that engine.

Open gate: 4:3 full-sensor formats are listed wherever the camera offers them (Apple pipeline), and Sensor RAW always reads the full sensor.

ProRes RAW limits: the picture comes from Apple's own preview layer, so zebras, false colour, peaking, the view-assist LUT, scopes and tap-to-focus are unavailable in that engine, and white balance locks while recording. This engine is the least verified part of the app: it follows Apple's documentation and developer-forum guidance but has never run on an iPhone 17 Pro.

Also: shutter angle or speed, shutter priority, manual ISO / white balance (Kelvin + tint) / focus, frame rates the format supports, timecode track, stabilisation modes, audio as AAC or linear PCM, recording to Photos, Files or an external drive, dropped-frame count.

## Photo

- RAW: Apple ProRAW where the iPhone has it; single-exposure Bayer DNG on every iPhone; optional JPEG XL compression inside the DNG.
- Developed files: HEIF (8 / 10-bit), JPEG, JPEG XL (8 / 16-bit), TIFF (8 / 16-bit).
- Processing: Apple's multi-frame pipeline, or **Natural**, a single RAW exposure developed by Argent with no fusion or sharpening.
- More than 8 bits always comes from RAW data: from ProRAW with Apple's processing, or from the sensor RAW with Natural. On iPhones without ProRAW, 10- and 16-bit files therefore use Natural.
- Film recipes apply to developed photos and to video.

## Film recipes

Twenty film simulations and a set of built-in recipes, plus an editor (tone, colour, grain, colour chrome, white-balance shift, exposure compensation) and `.cube` LUT import. The simulations are original approximations written for this app. They are inspired by classic film stocks and by Fujifilm's film simulation modes, but they are not Fujifilm's processing and Argent is not affiliated with Fujifilm, ARRI, Sony, Panasonic, RED or Blackmagic Design.

## Monitoring

Histogram, waveform, zebras, false colour, focus peaking, view-assist LUT for log, anamorphic de-squeeze, frame guides, grid, audio meters. In the Sensor RAW engine the histogram and waveform measure the camera's viewfinder stream, not the developed RAW signal.

## What a base iPhone (for example iPhone 14) cannot do

Hardware and iOS limits; the app works around each one where possible.

| Missing | What Argent does instead |
| --- | --- |
| Apple Log / Apple Log 2 from Apple's pipeline | Sensor RAW engine produces log from sensor data |
| Apple ProRes RAW | CinemaDNG sequence from the Sensor RAW engine |
| Apple ProRAW | Bayer DNG plus a developed file |
| Recording to an external SSD (needs USB-C, iPhone 15 or later) | Records to internal storage |

Sensor RAW limits on every phone: the frame rate is whatever the sensor's RAW still path can sustain (the app targets up to 30 fps and shows the measured rate; expect less at full resolution), zoom is fixed at 1×, and focus and white balance lock while recording.

## Layout

```
Argent/App        app entry, camera model (state the UI binds to), preview host
Argent/UI         SwiftUI screens and sheets
Argent/Capture    capture engine, device catalogue, recorders, Sensor RAW stream, DNG parser, storage
Argent/Photo      still capture, RAW develop, encoders
Argent/Render     Metal renderer, shaders, scopes
Argent/Color      transfer functions, gamuts, LUTs
Argent/Film       film simulations and recipes
Tools             Linux unit tests
```
