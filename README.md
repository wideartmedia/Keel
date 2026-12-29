<p align="center"><img src="docs/assets/github-banner.png" alt="Keel" width="100%"></p>

# Keel

Keel is an app for macOS and Windows that stabilizes FPV footage from the DJI O4 Air Unit and O4 Pro and corrects lens distortion. It reads the gyro data stored in the clip, syncs it with the image and repairs the glitches produced by the newer gyro version.

**Download:** [macOS (.dmg)](https://github.com/wideartmedia/Keel/releases/latest) | [Windows 10/11 x64 (.exe or .zip)](https://github.com/wideartmedia/Keel/releases/latest)

![Stabilization stage](docs/assets/showcase-ui.png)

## Features

- Automatic gyro sync and lens profile, read from the clip
- Gyro glitch repair, checked against the image
- Rolling shutter compensation, horizon lock and a zoom limit
- Split, side-by-side and toggle comparison
- Export queue: HEVC and H.264, on macOS also ProRes
- English, Polish, German and Spanish interface
- Works offline. Nothing is uploaded and there is no analytics, see the [privacy policy](PRIVACY_POLICY.md)

![Before and after, newer gyro version](docs/assets/showcase-compare-new-gyro.png)

Keel has been tested with O4 Pro clips (4K 4:3, 50 and 60 fps) from both gyro versions. The O4 Lite, 16:9 and 4K/120 modes are supported in code, but have not been tested with real footage yet.

The Windows version uses the same analysis and stabilization code. Its decoding, rendering, export and interface are tested automatically on Windows Server with a generated H.264 clip. It has not been tested yet with O4 recordings on a computer with a graphics card.

## Requirements

**macOS**

- Mac with Apple silicon
- macOS 14 or later

**Windows**

- Windows 10 (version 1903 or later) or Windows 11, 64-bit
- Graphics card with DirectX 11
- HEVC Video Extensions from the Microsoft Store to open O4 recordings, which use HEVC. Many computers already have them. If they are missing, Keel says so
- Media Feature Pack on the N editions of Windows

## Installation

### macOS

1. Download `Keel-1.0.0-macOS.dmg` from [Releases](https://github.com/wideartmedia/Keel/releases/latest) and open it.
2. Drag Keel to Applications.
3. Open Keel. The app is not notarized by Apple, so macOS blocks the first launch. Close the message, open **System Settings > Privacy & Security**, scroll down and click **Open Anyway**.

### Windows

1. Download `Keel-1.0.0-Windows-x64-Setup.exe` from [Releases](https://github.com/wideartmedia/Keel/releases/latest) and run it.
2. The file has no digital signature, so SmartScreen may show "Windows protected your PC". Click **More info**, then **Run anyway**.

The installer does not need administrator rights. It copies Keel to `%LOCALAPPDATA%\Programs\Keel` for your account only and does not change `PATH` or system folders. Uninstalling also removes the settings and temporary files.

To run Keel without installing it, download `Keel-1.0.0-Windows-x64.zip`, extract it to any folder and open `Keel.exe`.

## Building

### macOS

Requires Xcode 16 or later.

```bash
scripts/build_dmg.sh
```

### Windows

Requires Swift 6.4, Visual Studio 2022 or later with the C++ tools, the .NET SDK and Inno Setup 6.

```powershell
powershell -ExecutionPolicy Bypass -File windows\build.ps1 -Test
```

The finished files are saved in `dist/`. On macOS, `swift run -c release keelinspect clip.MP4` prints the camera, gyro and sync analysis of a clip.

## Author

Sebastian Jętczak. All rights reserved, see [LICENSE](LICENSE).
