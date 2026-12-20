# swiftVision

Native macOS menu bar app (Swift, SwiftUI) that controls the Mac with hand gestures from the webcam. Apple Vision for hand/body/face tracking, Core ML for face recognition (SFace), CGEvent for mouse and keyboard. See README.md for the full gesture list.

## Build

```
xcodebuild -project handGesture/handGesture.xcodeproj -scheme handGesture -configuration Debug build
```

Always build after editing Swift files to catch compile errors. Testing gestures needs a person in front of the camera, so ask me to test anything behavioral.

## Files (handGesture/handGesture/)

- `MyApp.swift`: menu bar app, settings panel, UserDefaults defaults (`airMouse`, `showHUD` default true; everything else default false)
- `Camera.swift`: AVCapture at 640x480 / 15 fps, runs Vision, battery logic (pauses on lock/sleep/battery, idle frame skipping), wires engine status to the HUD
- `Gestures.swift`: `classify()` hand shape classifier, `OneEuroFilter`, `GestureEngine` (all gestures)
- `Actions.swift`: mouse/keyboard/scroll events, CoreAudio volume, media keys, AppleScript music control (Spotify/Music)
- `FaceLock.swift`: SFace via Core ML, enrollment, cosine match 0.40, links hands to the owner through body-pose wrists
- `HeadTracker.swift`: head-tilt scroll, look-away pause, walk-away lock
- `HUD.swift`: on-screen gesture label (non-activating NSPanel)

## How the gesture engine works

- Poses are debounced: a raw pose must repeat 6 frames before it becomes the stable pose. Fast actions (click, scroll end) read raw joints or `rawPose` instead, so they don't wait.
- Air mouse (right hand point/L): One Euro filter on cursor, click from raw thumb-index gap with hysteresis (`pinchOn` 0.40 / `pinchOff` 0.55), cursor freezes as fingers close, drag after 25 px, double/triple click via `mouseEventClickState`.
- Right pinch (not right after pointing): axis locks on first move. Up/down = volume, left/right = scrub song (AppleScript seek if Spotify/Music playing, else arrow keys).
- Left pinch = brightness. Both pinch = zoom. Both L = screenshot.
- Right two fingers = scroll (filtered, accelerated, 60 Hz smoothing timer, momentum). Two-finger horizontal swipe = app switcher (holds Cmd).
- Fist held 0.6 s = play/pause. Thumbs up/down = unmute/mute. Left hand 1-4 fingers held 1 s = desktops (Ctrl+1..4).
- Open palm held 2 s = pause/resume all gestures.
- `thumbOut` uses two checks: thumb tip farther from pinky knuckle than thumb IP joint, and tip > 0.45 hand sizes from the index knuckle.

## Conventions

- Camera image is NOT mirrored. User's right = smaller image x. The preview mirrors the whole view for display.
- Never leave Cmd or the mouse button held: `releaseEverything()` / `reset()` must release them.
- Build setting: Default Actor Isolation = nonisolated. App Sandbox off (needed for camera + CGEvent). Accessibility permission required.
- `SFace.mlpackage` and `.onnx` are gitignored. Face lock is optional; the app builds without the model.
- Plain comments explaining why, not what. No em dashes in docs.

## Known to-dos

- Lower Minimum Deployments from macOS 27.2 to 14.0 (check it builds) and update README requirements.
- Remove the unused onnxruntime package dependency (left from before the Core ML switch).
- README GIF, signed .dmg on GitHub Releases.
- Measure CPU/latency/battery in Instruments for real numbers.
- Ideas: per-app profiles (Keynote slides, YouTube), custom recorded gestures (nearest neighbor on normalized joints), settings sliders, tests for `classify()` with recorded joint JSON.
- Tried and dropped: wink to click (Vision eye landmarks didn't close reliably).
