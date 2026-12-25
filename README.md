# Slipring for macOS

**Teleport out of your Microsoft Teams calls**, or any other video call. Hold an open palm up to the camera for a second, and you vanish in a flash.
Your chair is empty, but everyone can still hear you. Do it again to come back.

![A drawn figure at a desk holds up an open palm, turns into a white flash and is gone, then comes back the same way](docs/media/demo.webp)

*A drawing, put through Slipring's real effect code. The effect has bright flashes.*

This is an unofficial native macOS port of [Slipring](https://github.com/AhsanAyaz/slipring) by Muhammad Ahsan Ayaz, which
runs on Linux with an NVIDIA card. The idea, the look, the sounds and the rules come from there; the code here is new, in Swift.

- **Gesture or hotkey** to vanish and appear. A bar on your own screen fills up while you hold the gesture, so you see it coming
- **Your outline, not a box:** a body-shaped flash, tracked live
- **Your voice stays live** while you are gone, and a label on your own screen keeps reminding you
- **Nothing to download but the app:** the models that find you and your hand are part of macOS
- **Everything stays on your Mac.** Slipring has no network code, and writes no pictures to disk

## Will it work for me?
| Needed | Notes |
|---|---|
| macOS 14 or later | See [what has been tested](#what-has-been-tested). An older or Intel Mac may be too slow for the flash |
| [OBS Studio](https://obsproject.com) 30 or later | Only for its virtual camera. macOS accepts virtual cameras from registered developers only, so Slipring borrows this one. OBS does not have to run |
| Permission to add a camera extension | A company that manages your Mac may forbid it; ask your IT department |
| Xcode 26.6 or later, or its Command Line Tools | There is no ready-made app yet: you build it, which takes about a minute |
| [BlackHole](https://existential.audio/blackhole/), optional | Lets the call hear the sounds, and lets Slipring mute your voice |

## Install
    git clone https://github.com/Alexandr-Kravchuk/slipring-macos && cd slipring-macos
    scripts/build-app.sh --install

Then follow [docs/setup.md](docs/setup.md) once, for the virtual camera and, if you want them, the sounds.

## Before a meeting (about a minute)
1. Set your lights and chair, then run `slipring run`, or open Slipring from the Applications folder.
2. Follow the label in the corner of your screen: sit still for a moment, step out of the picture, come back after the beep.
3. In Teams, under **Settings and more > Settings > Devices**, choose the camera **OBS Virtual Camera**. With BlackHole, also
   choose the mic **BlackHole 2ch**, and your headphones as the speaker, never BlackHole: the call would hear itself.

You start invisible. **Your mic is live the whole time.**

## In Microsoft Teams
- **Turn off Teams' own video effects**, such as background blur. They are added after Slipring, and would blur your empty room.
- **Turn off noise suppression** (Settings > Devices) if the others should hear the sounds. It may take them for noise.
- **Share a window, not the whole screen.** Slipring's label is on your screen, and would tell everyone that you are invisible.
- **Teams' mute button is separate from Slipring's.** Muted in Teams means that nothing is heard, the sounds included.
- **The camera is not in the list?** Quit Teams completely (⌘Q) and open it again. If that does not help, try Teams in the browser.

Other apps that let you choose a camera, such as Google Meet and Zoom, are set up in the same way.

## Controls
Everything is in the menu bar too, and so is the choice of the **camera**. Another camera needs a new room photo, so Slipring starts
over: step out of the picture once more.

| | | |
|---|---|---|
| An open palm towards the camera, fingers up, held still for a second | | Vanish or appear |
| `slipring toggle` | ⌃⌥X | The same, even if the gesture is not seen |
| `slipring retake` | ⌃⌥⇧X | New room photo; 30 seconds to step out |
| `slipring mute` | ⌃⌥M | Mute or unmute your voice; the effects are still heard. Needs BlackHole |
| `slipring status` | | What is happening now |
| `slipring quit` | | Stop |

The hand has to be still, so waving does not count. Holding up a hand to ask for the floor does, so use the button in the call for
that. [Zoom](https://it.cornell.edu/zoom/gesture-recognition-zoom) and
[Google Meet](https://support.google.com/meet/answer/10159750) can react to a raised hand themselves; leave that off.

**Show Preview** in the menu shows exactly what the call sees.

## If something goes wrong
- **Slipring stops during a call:** the call keeps your voice, and the label says so. Choose your real camera, or start Slipring again.
- **You quit Slipring during a call:** that ends the BlackHole voice as well. Choose your real mic in the call first.
- **The palm does nothing:** no bar on your screen means that Slipring does not see an open palm. Show all of the hand, wrist
  included, with the fingers up and at most an arm's length in front of you. The hotkey always works.
- **No beep after stepping out:** after 12 seconds, the label says what is in the way and where in the picture.
- **You moved something, or the light changed a lot:** take a new room photo.
- **The label asks to turn off Portrait, Background or Reactions:** macOS adds these to every camera picture, and they spoil the
  outline or the match with the room photo.

## Settings
`~/.config/slipring/config.toml`: sounds, hold time, where the label sits, camera, mic and hotkeys. Any audio file you have the
rights to can be a sound. Try a new one in a real call first: noise cancellation removes sounds that are unlike speech.

## What has been tested
Version 0.1 is new. This is how far it has come:

- **With a video in place of the camera**, on macOS 27.2.1 with an Apple M5 Pro: 30 pictures a second, and no person in any of the
  100 pictures per run that were checked because nobody may be in them. That is a sample, not a proof.
- **The gesture**, only with a drawn hand put into a video: held up 7 times and seen 7 times, and never while it waved. In 15 seconds of
  video of one person who did not show an open palm, none was seen. One person tried it in front of a real camera: at first the palm was
  mostly not accepted, and the limits were changed to fit. **How often it is seen since then is not known yet.** The hotkey always
  works.
- **Microsoft Teams** 26334 for Mac, with a real camera: one person tried it in the preview of Teams, and it worked. That was
  before the gesture became a palm.
- **Not yet:** a whole call, how often the gesture is seen in front of a real camera, and the voice through BlackHole. Nobody has
  tried the app on macOS 26 or older.

Did you try it? [Tell how it went](https://github.com/Alexandr-Kravchuk/slipring-macos/issues).

## How it works
```
camera ──> outline and hand (Vision) ──> effect (Metal) ──> OBS Virtual Camera ──> the call
mic ─────> companion process ──> BlackHole ──> the call
                    effects ───────^   also played to you
```
- 1920x1080 at 30 pictures a second. Capture, outline, gesture and output have their own threads, so that nothing slows the output.
- While you are gone, the call gets a photo of your empty room, with its brightness matched to the current light. The code that
  draws refuses live camera pictures for every moment that must not have one. If drawing fails, the call sees the empty room.
- The voice runs in a second small process, so it survives a crash of the first.

Tests: `scripts/test.sh`. End-to-end check with a video in place of the camera: `slipring rehearse video.mp4`.
Built with [Claude Code](https://claude.com/claude-code).

## Licence
Slipring for macOS is free software under the [GNU General Public License, version 3 or later](LICENSE), like the original: use
it, change it and share it. If you pass on a version, changed or not, it must come with its source under the same licence. It
comes with no warranty.

It is not affiliated with the original project, OBS Studio, BlackHole or Apple. OBS Studio and BlackHole are separate programs
under their own licences, and are not included.
