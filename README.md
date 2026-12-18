# Kisa

A small CleanShot-inspired screenshot tool for macOS 15+, living in the menu bar.

## Build & run

```sh
./build.sh run        # builds build/Kisa.app and launches it
swift test            # stitching + edge-detection tests
```

On first capture macOS asks for **Screen Recording** permission (System Settings → Privacy & Security →
Screen & System Audio Recording), then relaunch. Auto-scroll additionally needs **Accessibility**.
To start it again without rebuilding: `open build/Kisa.app`.

Permissions are tied to the code signature. Without a certificate the build is ad-hoc signed and macOS asks
again after every rebuild. To keep the grant, create a certificate once in **Keychain Access → Certificate
Assistant → Create a Certificate…**: name `Kisa Dev`, Identity Type *Self Signed Root*, Certificate Type
*Code Signing*. `build.sh` uses it automatically (or pass `SIGN_IDENTITY="Other Cert"`).

## Sharing

```sh
./build.sh dist       # universal (Apple Silicon + Intel) build → dist/Kisa-<version>.zip
```

The zip contains `Kisa.app` and `How to install.txt` (from `Resources/HowToInstall.txt`). The app is
self-signed, not notarized, so the recipient opens it once via System Settings → Privacy & Security →
**Open Anyway**, then grants Screen Recording. Keep signing with the same certificate so updates keep
their permissions. Kisa was called Shutter before; on first launch it moves over Shutter's settings,
shortcuts and history.

### Releasing an update

Kisa checks `github.com/ofurtumi/kisa` releases once a day (and via **Check for Updates…** in the menu).
When the latest release is newer than the running version, it shows an alert with the release's
"What's new" section. **Install and Relaunch** downloads the release's `Kisa-*.zip`, checks the app
inside is signed by the same certificate as the installed copy, swaps it in and reopens Kisa, so
permissions and settings carry over. If it can't (app not in a writable folder, run from Downloads,
signature mismatch, ad-hoc signed build), it offers the release page instead.

Always build releases with the same certificate (`Shutter Dev`): the updater refuses anything else.

1. Bump `CFBundleShortVersionString` (and `CFBundleVersion`) in `Resources/Info.plist`.
2. `./build.sh dist`
3. Commit and push, then `gh release create vX.Y.Z dist/Kisa-X.Y.Z.zip --notes-file notes.md`.
   Start the notes with a `## What's new` section; that part is shown in the alert.

To test the alert, launch an older-looking build: `open build/Kisa.app --args -KisaPretendVersion 0.0.1`.

## Shortcuts

| Shortcut | Action |
|---|---|
| ⌃⇧4 | Capture area (screen freezes; drag, or click for the whole screen) |
| ⌃⇧1 | Repeat last area (captures the last selected area again straight away) |
| ⌃⇧2 | Capture window (click a window; it's captured on its own, even where others cover it) |
| ⌃⇧3 | Capture fullscreen (screen under the pointer) |
| ⌃⇧5 | Scrolling capture (press again to finish) |
| ⌃⇧6 | Start / stop screen recording (.mov); clicks show as circles (turn off in Settings → Recording) |
| ⌃⇧7 | Measure |
| ⌃⇧E | Edit last capture (the newest thumbnail, or the newest screenshot in the history) |
| ⌃⇧H | Capture history |

These are the defaults. Change them in **Settings…** (⌘, from the menu): click a shortcut and press new keys,
Esc cancels, ⌫ clears. macOS ignores global shortcuts that only use ⌥/⇧, so a shortcut needs ⌘ or ⌃
(bare F-keys work too). Settings also holds the after-capture options, the save folder and the
**cat photographer**: a cat pops up and takes a flash photo after each screenshot (purely decorative;
it runs after the capture and is never in the image; off with Reduce Motion). With `Resources/Cat.usdz`
the cat can also be 3D: a scan of a real squishy toy that pops up and, when the flash fires, gets
crushed in an (invisible) hand and slowly puffs back into shape like memory foam. Pick a cat in
Settings → **Cat Photographer** (No Cat, Classic or Squishy); clicking a card shows it on screen. The crush is a soft-body simulation baked into `Resources/CatSquish.bin`;
without that file the 3D cat just pops up. Any USDZ works (scale and origin are normalised); it should
be Y-up and face +Z, which is what an iPhone Object Capture scan gives. See `Tools/Cat3D` to clean up a
new scan and bake its squish.

While selecting: **⇧** square selection · **Space** switch between an area and picking a window ·
**R** the last area again · **M** toggle measure · **Esc** cancel.
While measuring: hover shows distances to the nearest edges · drag for a ruler (⇧ snaps) · click copies `W × H`.

After a capture a thumbnail appears bottom-left: hover for **Copy / Save / Edit / Close**, or drag it into any app.
Kisa never takes focus from the app you're in; press **Edit Last Capture** (⌃⇧E) to open the newest one in the
editor without reaching for the mouse. ⌘W closes the editor, and focus goes back to where you were.

## Capture history

Every screenshot and recording is listed in **Capture History** (⌃⇧H, press again to close it), grouped
by day, for 30 days.
Hover a capture for Copy / Edit / Show in Finder / Remove, double-click to open, or drag it out.
Screenshots are stored in `~/Library/Application Support/Kisa/History`; recordings stay in the save
folder and are only referenced. Turn it off with **Keep History** in the menu.

## Editor

Tools (key): Select V · Arrow A · Line L · Rectangle R · Ellipse O · Pen P · Highlighter H · Text T ·
Counter N · Pixelate B · Crop C (Return applies). ⇧ constrains shapes / angles, Delete removes the
selection, arrow keys nudge, ⌘Z / ⇧⌘Z undo/redo, ⇧⌘C copy, ⌘S save. Double-click text to edit it.

## Layout

- `Sources/KisaCore` – pure algorithms: `ScrollStitcher` (overlap matching with sticky header/footer
  detection), `EdgeScanner` (measuring), `PixelBuffer`.
- `Sources/Kisa/Capture` – ScreenCaptureKit helpers and the frozen-screen selection/measure overlay.
- `Sources/Kisa/Scrolling` – scrolling capture session + HUD.
- `Sources/Kisa/Recording` – `SCStream` + `SCRecordingOutput` recorder, click overlay.
- `Sources/Kisa/Editor` – annotation model, renderer, canvas and editor window.
- `Sources/Kisa/History` – history store (30-day cleanup) and history window.
- `Sources/Kisa/UI` – Quick Access thumbnails, hotkeys, output/prefs.
