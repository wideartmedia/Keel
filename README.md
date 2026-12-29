<p align="center"><img src="docs/assets/github-banner.png" alt="Keel" width="100%"></p>

# Keel

Keel is a macOS app that stabilizes FPV footage from the DJI O4 Air Unit and O4 Pro and corrects lens distortion. It reads the gyro data stored in the clip, syncs it with the image and repairs the glitches produced by the newer gyro version.

![Stabilization stage](docs/assets/showcase-ui.png)

## Features

- Automatic gyro sync and lens profile, read from the clip
- Gyro glitch repair, checked against the image
- Rolling shutter compensation, horizon lock and a zoom limit
- Split, side-by-side and toggle comparison
- Queue with parallel export: HEVC, ProRes or H.264
- English, Polish, German and Spanish interface
- Works offline. Nothing is uploaded and there is no analytics, see the [privacy policy](PRIVACY_POLICY.md)

![Before and after, newer gyro version](docs/assets/showcase-compare-new-gyro.png)

Keel has been tested with O4 Pro clips (4K 4:3, 50 and 60 fps) from both gyro versions. The O4 Lite, 16:9 and 4K/120 modes are supported in code, but have not been tested with real footage yet.

## Requirements

- Mac with Apple silicon
- macOS 14 or later

## Installation

1. Download `Keel-1.0.0-macOS.dmg` from **Releases** and open it.
2. Drag Keel to Applications.
3. Open Keel. The app is not notarized by Apple, so macOS blocks the first launch. Close the message, open **System Settings > Privacy & Security**, scroll down and click **Open Anyway**.

## Building

Requires Xcode 16 or later.

```bash
scripts/build_dmg.sh
```

The disk image is saved in `dist/`.

`swift run -c release keelinspect clip.MP4` prints the camera, gyro and sync analysis of a clip.

## Author

Sebastian Jętczak. All rights reserved, see [LICENSE](LICENSE).
