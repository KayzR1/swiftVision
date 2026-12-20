# swiftVision

Control your Mac with hand gestures through the webcam. It runs in the menu bar, works offline, and doesn't need any extra hardware.

Point to move the cursor, pinch to click, use two fingers to scroll, and swipe to switch tabs, apps and desktops. You can also change volume and brightness, control music, zoom, and take screenshots. With the optional face lock, the app only responds to your hands, so other people in the frame can't trigger anything.

Everything runs on your Mac with Apple's Vision and Core ML frameworks. No video is saved or sent anywhere.

This is a native rewrite of my earlier Python prototype, [hand-gesture](https://github.com/KayzR1/hand-gesture) (MediaPipe + OpenCV).

## Requirements

- A Mac with a built-in or USB webcam
- macOS 27.2 or later (the project's current minimum deployment target)
- Xcode 27 or later, to build it
- A free Apple ID in Xcode for signing (no paid developer account needed)

## Install

There is no prebuilt download yet, so you build it yourself in Xcode. It takes about five minutes.

1. Clone the repo and open the project:
   ```
   git clone https://github.com/KayzR1/swiftVision.git
   cd swiftVision
   open handGesture/handGesture.xcodeproj
   ```
2. Set your own signing team. In Xcode, click the **handGesture** project, select the **handGesture** target, open **Signing & Capabilities**, and choose your Apple ID under **Team**. If your Apple ID isn't listed, add it in Xcode > Settings > Accounts. If Xcode complains about the bundle identifier, change it to something unique, like `com.yourname.handGesture`.
3. Press **⌘R** to build and run. A hand icon appears in the menu bar.
4. Give it permissions when macOS asks:
   - **Camera:** click Allow.
   - **Accessibility:** this is what lets it move the mouse and press keys. Open System Settings > Privacy & Security > Accessibility and turn on **handGesture**. The menu panel shows "Accessibility: allowed" once it works.
   - **Automation** (only if you use the music features): allow control of Spotify or Music when asked.

To keep it running without Xcode, open the menu panel and turn on **Launch at Login**.

### Make desktop switching work

The "hold up 1 to 4 fingers" gesture presses Ctrl+1 to Ctrl+4, and macOS turns those shortcuts off by default. To turn them on:

1. Create at least as many desktops as you want to use (Mission Control, then the + at the top).
2. Go to System Settings > Keyboard > Keyboard Shortcuts > Mission Control and turn on **Switch to Desktop 1** through **Switch to Desktop 4**.

### Optional: face lock

Face lock needs the SFace face recognition model. It isn't included in the repo, so you convert it once:

1. Download `face_recognition_sface_2021dec.onnx` from [OpenCV Zoo](https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface) and put it in the repo folder.
2. Convert it to Core ML with Python 3:
   ```
   pip install torch==2.7.0 torchvision==0.22.0 onnx onnx2torch onnxruntime coremltools numpy
   python convert_sface.py
   ```
   At the end it prints `Match between ONNX and Core ML: 1.00000`, which confirms the converted model gives the same results as the original.
3. Drag the new `SFace.mlpackage` into the `handGesture` folder in Xcode, and check the **handGesture** target box.
4. Rebuild. In the menu panel, click **Enroll My Face** and look at the camera for a few seconds. Face lock turns on once you're enrolled.

Without the model, everything except face lock still works.

## Gestures

Hold your hand about an arm's length from the camera. A pose has to be steady for a moment before it counts, so you don't need to rush, but quick jerky moves get ignored.

### Right hand

| Gesture | Action |
|---|---|
| Point (index finger up) | Move the cursor |
| Point, then pinch thumb and index | Click |
| Pinch twice quickly | Double click (three times for a triple click) |
| Pinch and move | Drag |
| Two fingers up, move hand up or down | Scroll. Flick and drop your fingers to let it glide. |
| Pinch (without pointing first), move up or down | Volume |

### Left hand

| Gesture | Action |
|---|---|
| Pinch, move up or down | Screen brightness |
| Hold up 1, 2, 3 or 4 fingers still for 1 second | Go to desktop 1 to 4 |

### Either hand

| Gesture | Action |
|---|---|
| Open hand, swipe left or right | Previous or next browser tab |
| Open hand, swipe up | Mission Control |
| Open hand, swipe down | Minimize the window |
| Two fingers, swipe left or right | App switcher. Keep swiping to move through apps, lower your hand to pick one, or make a fist to cancel. |
| Three fingers, swipe left or right | Previous or next song |
| Fist, hold still | Play or pause |
| Fist, twist like a knob | Left or right arrow key (skip back or forward in most players) |
| Thumbs up or down | Unmute or mute |
| Open palm held still for 2 seconds | Pause or resume all gestures. Useful on video calls. |

### Both hands

| Gesture | Action |
|---|---|
| Both pinch, move hands apart or together | Zoom in or out (⌘+ and ⌘−) |
| Both make an L shape, hold still | Screenshot |

### Head (turn on in the menu panel)

| Setting | What it does |
|---|---|
| Scroll by tilting my head | Tilt your head up or down to scroll |
| Pause music when I look away | Pauses Spotify or Music after 2 seconds of looking away, and resumes when you look back |
| Lock my Mac when I walk away | Locks the screen after 15 seconds without a face in view |

### Desk keyboard (iPhone Desk View)

Type on a plain desk with no keyboard, and show it on screen as you go. This uses Desk View, the Continuity Camera feature where your iPhone's ultra wide camera looks down at your desk.

1. Mount your iPhone on top of your Mac's screen and connect it with Continuity Camera. Click **Set Up Desk View** in the menu panel once so macOS turns on the desk camera.
2. Turn on **Type on my desk (iPhone Desk View)**. A keyboard appears at the bottom of your screen, and hand gestures pause while it's on.
3. Rest both hands on the desk as if on the home row and hold still for a moment. Your left index finger becomes F and your right index finger becomes J, and the QWERTY layout is laid out around them.
4. Tap a finger down and back up to type the key under it. Tap a thumb for space. The row above the numbers has backspace, and the home row ends in return. ⇧ capitalizes the next letter.

The on-screen keyboard lights up each key you press and shows your fingertips, so anyone watching your screen share or recording can see you type. If the keys stop lining up with your fingers, click **Recalibrate**.

The camera sees no depth, so it spots a tap from the fingertip moving and coming back. Clear, deliberate taps work best. Fast touch typing won't keep up. The thresholds are at the top of `DeskKeyboard.swift`.

A small label at the top of the screen shows each gesture as it happens, like "Volume 40" or "Desktop 2." You can turn it off in the menu panel.

## Battery

The camera turns off on its own when the screen locks or the Mac sleeps. When no hands are in view it checks fewer frames: about 3 per second after a few seconds, and 1 per second after two minutes. It runs at half speed in Low Power Mode. You can also set it to pause whenever you're on battery.

## How it works

- **Hand tracking:** Apple Vision finds 21 joints on each hand at 15 frames per second. A hand shape is classified from which fingers are extended and how far the thumb is from the index finger. The distances are divided by hand size, so it works at any distance from the camera.
- **Cursor smoothing:** The cursor position goes through a One Euro filter ([Casiez et al., CHI 2012](https://gery.casiez.net/1euro/)). It's a low-pass filter whose cutoff rises with speed, so the cursor holds steady when your hand is still and doesn't lag when you move quickly.
- **Clicks:** Clicks read the raw thumb-to-index gap on every frame, with separate thresholds for pressing and releasing so it doesn't flicker. The cursor freezes as your fingers close, so the click lands where you were aiming.
- **Scrolling:** The scroll speeds up for fast movements, gets spread over 60 small steps per second so it looks smooth even at 15 camera frames per second, and keeps gliding after a flick.
- **Face lock:** SFace turns a face into a 128-number vector. Faces count as the same person when their vectors are similar enough (cosine similarity of 0.40 or more). Body pose tracking then links hands to the enrolled person through their wrists. The SFace model was converted from ONNX to Core ML so it runs natively, and the conversion was checked against the original. Your face data is saved only on your Mac, at `~/Library/Application Support/HandGesture/`.

## Project layout

```
handGesture/handGesture/
  MyApp.swift         menu bar app and settings panel
  Camera.swift        camera, frame rate and battery handling, runs Vision
  Gestures.swift      hand shape classifier and every gesture
  Actions.swift       mouse, keyboard, scroll, volume and music control
  FaceLock.swift      face enrollment and matching (SFace via Core ML)
  HeadTracker.swift   head tilt scroll, look-away pause, walk-away lock
  HUD.swift           on-screen gesture label
  DeskKeyboard.swift  desk typing with the iPhone Desk View camera
  KeyboardOverlay.swift  on-screen keyboard that shows your desk typing
convert_sface.py      one-time SFace ONNX to Core ML conversion
```

## Tuning

Most thresholds are constants with comments next to them in `Gestures.swift`:

- `pinchOn` / `pinchOff`: how close your fingers must be to click
- `scrollGain`: scroll speed
- `OneEuroFilter(minCutoff:beta:)`: cursor smoothing. Lower `minCutoff` if the cursor jitters when still, and raise `beta` if it lags when you move fast.

## Troubleshooting

- **The camera works but nothing happens.** Accessibility isn't allowed. Each rebuild can count as a new app to macOS, so if it stops working after a rebuild, remove **handGesture** from the Accessibility list with the minus button and add it again.
- **"No camera found."** Make sure no other app is using the camera, then quit and reopen the app.
- **Desktop switching does nothing.** Turn on the Ctrl+number shortcuts (see "Make desktop switching work" above).
- **Gestures fire while you talk on video calls.** Hold an open palm still for 2 seconds to pause, and turn on face lock if other people are in frame.

## Uninstall

1. Turn off **Launch at Login** in the menu panel, then quit the app.
2. Delete the app, and remove it from System Settings > Privacy & Security > Accessibility.
3. Delete `~/Library/Application Support/HandGesture/` to remove your saved face data.

## Credits

- [SFace](https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface) face recognition model from OpenCV Zoo
- One Euro filter: Géry Casiez, Nicolas Roussel and Daniel Vogel, "1€ Filter: A Simple Speed-based Low-pass Filter for Noisy Input in Interactive Systems," CHI 2012
