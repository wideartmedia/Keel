<p align="center"><img src="docs/assets/github-banner.png" alt="Keel, stabilization app for DJI O4 and O4 Pro FPV footage" width="100%"></p>

# Keel: DJI O4 Pro stabilization and gyro fix for macOS and Windows

Keel stabilizes FPV footage from the DJI O4 Pro and DJI O4 (Lite) Air Unit on macOS and Windows. It reads the gyro data and lens profile stored in the clip, syncs them with the image, corrects fisheye distortion and exports 10-bit 4K video. Everything runs offline.

Clips from many O4 Pro units made in 2026 look smooth in the goggles but jitter after stabilization, because the new gyro (1469D, ICM-40609-D) reports rotations that did not happen. Keel detects these readings, compares them with the image and repairs the gyro data of the recorded clip.

**[Download the latest release](https://github.com/wideartmedia/Keel/releases/latest)** for macOS (.dmg) or Windows 10/11 x64 (.exe or .zip) | **[Website and FAQ](https://wideartmedia.github.io/Keel/)**

[![Play the video: DJI O4 Pro footage before and after stabilization in Keel](docs/assets/video-poster.jpg)](https://www.youtube.com/watch?v=jX0iNOf3ZSY)

*[Watch Keel in 30 seconds on YouTube](https://www.youtube.com/watch?v=jX0iNOf3ZSY)*

![Keel stabilizing a DJI O4 Pro 4K clip, with smoothness, lens correction and horizon lock controls](docs/assets/showcase-ui.png)

## Features

| Feature | What it does |
| --- | --- |
| Gyro sync | Aligns gyro data with the image automatically |
| Gyro repair | Removes false readings of the new O4 Pro gyro, checked against the image |
| Lens correction | Straightens the fisheye image with the lens data stored in the clip, from 0 to 100% |
| Rolling shutter, horizon lock, zoom limit | Corrects sensor readout, keeps the view level and controls the crop |
| Comparison | Split, side-by-side, toggle and crop views, BEFORE/AFTER clip export |
| Batch export | Queue with HEVC and H.264, on macOS also ProRes 422 HQ |
| Offline | Nothing is uploaded and there is no analytics, see the [privacy policy](PRIVACY_POLICY.md) |
| Languages | English, Polish, German and Spanish |

![DJI O4 Pro footage from the new gyro before and after stabilization in Keel](docs/assets/showcase-compare-new-gyro.png)

## Supported DJI O4 cameras

| Camera | Recording mode | Status |
| --- | --- | --- |
| O4 Pro | 4K 4:3, 50 and 60 fps, 10-bit HEVC, including D-Log M | Tested on macOS with clips from both gyro versions |
| O4 Pro | Other 4K 4:3 frame rates, 4K 16:9 up to 120 fps, 2.7K, 1080p | Supported in code, not tested with real footage yet |
| O4 (Lite) | 4K up to 60 fps, 1080p up to 120 fps | Supported in code, not tested with real footage yet |

Record with RockSteady off and the field of view set to Wide, otherwise the camera does not save gyro data. Clips without gyro data can be stabilized from the image alone.

The Windows version uses the same analysis and stabilization code. Its decoding, rendering, export and interface are tested automatically on Windows Server with a generated H.264 clip. It has not been tested yet with O4 recordings on a computer with a graphics card.

The website has a [comparison with Gyroflow, RockSteady and other tools](https://wideartmedia.github.io/Keel/#compare) and [answers to common questions](https://wideartmedia.github.io/Keel/#faq).

## Requirements

### macOS

- Mac with Apple silicon
- macOS 14 or later

### Windows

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
