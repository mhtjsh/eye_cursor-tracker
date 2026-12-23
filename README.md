# Saccade: use your Mac with your eyes and voice

Look at something and say “click”. Say “close”, “minimize”, “enlarge”, “click Save”, “scroll down” or “dictate”. Or just nudge the trackpad and the cursor is already there. Saccade uses the built-in camera, runs entirely on your Mac, and needs no special hardware.

*(A saccade is the quick jump your eyes make from one thing to the next.)*

<img src="docs/setup.png" width="300"> <img src="docs/settings.png" width="300">

## Install

1. Download the DMG from [Releases](https://github.com/mhtjsh/eye_cursor-tracker/releases) and drag Saccade to Applications. Needs an Apple silicon Mac with macOS 14 or later.
2. The app isn't notarized by Apple yet, so a downloaded copy is blocked the first time. Open it once, then go to System Settings › Privacy & Security and choose **Open Anyway**.
3. Allow the camera and follow the dot for about a minute.

## Using it

| | |
|---|---|
| **Jump** (default) | Look somewhere and nudge the trackpad. The cursor jumps there and your hand does the last bit. |
| **Follow** | The cursor goes where you look and rests there. Turn or tilt your head slightly to fine-tune it. If you correct it with the trackpad, it stays put until you look elsewhere. |
| `⌃⌥Space` | Bring the cursor to where you're looking |
| `⌃⌥G` | Turn tracking (and the camera) on or off |
| **Voice control** | Say a command, then pause. Say “help” for the full list. Needs macOS 26 or later. |
| **Hands-free clicking** | Optional, in Follow: rest your eyes on a target, or blink slowly |

Your hand always wins: Saccade never moves the cursor while you are moving it or holding a button.

**Accuracy.** A webcam can't match an infrared eye tracker. Saccade tells you your own figure after calibration, measured on dots the model never trained on. Light on your face, sitting closer and clean glasses help most. Recalibrate if you change how you sit or tilt the screen.

**Voice.** Recognition runs on your Mac with Apple's speech model. A phrase counts only if all of it is a command, and only while someone is in front of the camera, so normal conversation is ignored. Say “click Save” to click by name, or “show numbers” to label everything. “Dictate” hands over to [OpenWhispr](https://github.com/OpenWhispr/openwhispr) if it's running with its default Globe-key hotkey; otherwise Saccade types what you say.

**Permissions.** Only the camera for moving the cursor. Voice control needs the microphone. Voice control and hands-free clicking also need macOS's *System & App Protection Override* (macOS 27.3 or later; *Accessibility* before that), because macOS requires it for any app that clicks, types or manages windows for you.

**Privacy.** Video and sound are processed in memory and never saved. Saccade contains no networking code. The App Store build is also sandboxed without network access; the DMG build can't be, because the sandbox forbids controlling other apps. Your calibration (eye measurements and, if that model wins, 32×16-pixel eye thumbnails) stays in the app's own folder, and Settings can delete it. See the [privacy policy](PRIVACY.md).

## How it works

1. **Face and iris landmarks.** Google's MediaPipe Face Landmarker (Apache 2.0), converted to Core ML for the Neural Engine. 478 points per frame.
2. **Head-independent features.** A 3D head fit separates "the head turned" from "the eyes turned". Calibration includes dots where you move your head, so the model learns the difference.
3. **A contest on your own eyes.** 82 model configurations from three families (linear, curved 3D geometry, geometry plus eye appearance) are cross-validated on your calibration, always on unseen dots. The best one is used.
4. **Learning from clicks.** People look at what they click, so each click gently corrects drift. Old corrections fade.
5. **Fixation filter.** Holds still while your eyes rest and moves at once when they jump.

Measured on a MacBook Air (M5): typically 2 to 7 ms of processing per camera frame, depending on how fast the chip is running at the time, and under a second of training. Late frames are dropped rather than queued, and the camera slows to 15 fps in Low Power Mode or when the Mac is hot.

The choice of networks is deliberate. Stronger pretrained gaze networks exist (UniGaze, for example), but the ones checked are licensed for non-commercial use only.

## Build

```bash
brew install xcodegen
./scripts/build_dmg.sh            # → build/Saccade-<version>.dmg   (add --install to copy to /Applications)
cd macos/GazeCore
swift test -c release -Xswiftc -enable-testing --parallel
swift run -c release gazebench --simulate
```

The tests check the pipeline against Google's reference output on a real photo and run a whole calibration with a simulated person. Simulated numbers test the maths, not accuracy on real eyes.

| Folder | |
|---|---|
| `macos/App` | The app |
| `macos/GazeCore` | Tracking, training and cursor logic, tests, benchmark |
| `appstore` | App Store guide, store text and screenshots |
| `tools` | Model conversion, icon |
| `windows-python` | The original Windows/Python prototype |

## License

MIT. See [third-party notices](THIRD_PARTY_NOTICES.md).
