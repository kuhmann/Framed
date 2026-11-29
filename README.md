# Halfstop

A personal iPhone camera for composed, film-toned photos. It's a native SwiftUI app, and you build and install it without a Mac.

## What it does

**Find a frame**
1. Tap the sparkle button. Halfstop widens to the ultra-wide lens so it can see more of the scene.
2. It maps where the eye goes, finds the subject (people first), and scores a few thousand possible frames. The scoring weighs rule of thirds, subject size, clean edges, and not cutting things in half.
3. The best frame appears as a rounded yellow outline, with a dot at its center and a dashed line to a crosshair at the center of the photo. The outline follows the subject as you move.
4. Move the phone until the dot sits on the crosshair. Hold still and Halfstop zooms to match the frame, then you fine-tune the pan.
5. Switching lenses keeps the frame when it still fits. When it no longer fits the new lens, Halfstop finds a new frame around the same subject.
6. When it locks, the frame glows yellow, the shutter ring turns yellow and the phone taps you.

Other ways to frame:
- **Tap a subject** to have Halfstop build the frame around it. The tap also sets focus and exposure there.
- **Drag across the viewfinder** to draw your own frame.
- If you shoot before the frame lines up, the lab offers it as a crop.

**Camera**
- Top bar: an aspect ratio menu (3:4, 4:5, 1:1 or 9:16), flash, an exposure ruler, and a menu for the grid and level.
- Below the viewfinder: one line of guidance, then lens buttons (.5×, 1×, 2× and telephoto, depending on the phone) with a live zoom readout.
- Bottom row: your last shot (opens the library), the shutter, and the sparkle button that finds a frame. The sparkle turns into ✕ while a frame is showing.
- A self-timer (3 or 10 seconds) and a live shutter speed and ISO readout.

**Lab**
- Every shot opens in the lab. You can also open any photo from your library.
- **Looks:** eight film looks. Tap the selected look again to set its strength. The looks are Plain, Harbor 200, Tidewater, Pastel 400, Velvet Slide, Afterglow, Quiet Mono and Grit Mono.
- **Adjust:** exposure, contrast, highlights, shadows, saturation, warmth, tint and fade.
- **Effects:** grain, glow, light leak and vignette.
- **Frames:** none, white, paper or black, plus a date stamp and the suggested crop.
- Touch and hold the photo to compare it with the original.
- Save full-resolution JPEGs to Photos, or share them.

## Build without a Mac

The Xcode project is generated from `ios/project.yml` with XcodeGen on a GitHub Actions macOS runner.

1. Push this folder to a GitHub repository.
2. Open **Actions → Build iOS app → Run workflow**. A push to `main` that changes `ios/` also starts it.
3. When the run finishes, it publishes the build as a release (`v1.0.<run number>`) and updates the store source. The IPA is also attached to the run as the `Halfstop-ipa` artifact.

## Automated tests

Every push to `main` also runs the tests in the iOS Simulator. A build is published only when the logic, frame finder and lab tests pass.

- **Logic:** aspect crops, preview mapping, and the guidance rules (direction, lock-in, zoom).
- **Coach:** a pretend camera pans and zooms across real photos, following each instruction until the frame locks in.
- **Lab:** crops, photo orientation, every look, every slider, borders, the date stamp and export.
- **Screens:** the camera and lab, driven with a stand-in feed that shows a photo instead of the camera. This feed exists only in debug builds.

Each run uploads a `test-artifacts` bundle with annotated photos, reports and screenshots. Test photos are CC0, listed in `ios/HalfstopTests/Fixtures/CREDITS.md`.

The simulator's saliency model returns the same heat map for every image, so subject detection on real scenes can only be judged on a phone.

## Install from a sideloading store

Add this source URL in FlareStore (or any store that reads AltStore sources):

```
https://kuhmann.github.io/Framed/source.json
```

Every build on `main` gets a new version number, so the store offers it as an update. The newest IPA is always at https://github.com/kuhmann/Framed/releases/latest/download/Halfstop.ipa.

If the build fails, the `build-log` artifact has the full compiler output.

## Install on your iPhone from Windows

1. Install [Sideloadly](https://sideloadly.io). Install iTunes and iCloud from Apple's website, not the Microsoft Store versions, so Sideloadly can reach the phone.
2. Connect the iPhone by cable and trust the computer.
3. Drag `Halfstop.ipa` into Sideloadly, enter your Apple ID, and press Start.
4. On the iPhone, turn on **Settings → Privacy & Security → Developer Mode** and restart when asked. Then trust your Apple ID under **Settings → General → VPN & Device Management**.

The signing period depends on your Apple account:
- **Free Apple ID:** the app runs for 7 days, then you re-sign it in Sideloadly. Sideloadly can refresh it automatically over Wi-Fi.
- **Paid developer account:** the app runs for a year.

## Project layout

```
ios/project.yml               XcodeGen spec (bundle id, iOS 17, permissions)
ios/Halfstop/App              App entry, root view, theme
ios/Halfstop/Camera           Capture session, composition coach, viewfinder, level
ios/Halfstop/Lab              Film looks, Core Image developer, lab screen
.github/workflows/ios.yml     Unsigned device build, release, and store source
.github/scripts/make_source.py  Writes the store source JSON
```

The sample photo is "Peranakan-style shophouses on Koon Seng Road, Singapore, 2019" by KAM. It comes from Wikimedia Commons, and its license terms are on its Commons file page.
