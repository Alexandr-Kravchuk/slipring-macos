# Setup

You need macOS 14 or later, and Xcode 26.6 or later, or the same version of Apple's Command Line Tools
(`xcode-select --install`).

## Build and install
    git clone https://github.com/Alexandr-Kravchuk/slipring-macos && cd slipring-macos
    scripts/build-app.sh --install

This puts Slipring in `/Applications`, or in `~/Applications` if you may not write to the first. It also links
`~/.local/bin/slipring` to it, for the terminal. It never uses `sudo`, and never replaces anything that is not Slipring.

To update, quit Slipring, then run `git pull` and the script again.

## Virtual camera
macOS only accepts virtual cameras from registered developers. Slipring therefore uses the one that comes with
[OBS Studio](https://obsproject.com). You set it up once:

1. `brew install --cask obs`, or download OBS 30 or later and move it to `/Applications`. It cannot install its camera from
   anywhere else.
2. Open OBS. If it asks what you want to use it for, choose the virtual camera. Slipring needs none of the permissions that OBS
   offers to ask for.
3. macOS says that a system extension was blocked. Allow it:
   - macOS 15 and later: **System Settings > General > Login Items & Extensions > Camera Extensions**
   - macOS 14: **System Settings > Privacy & Security**, under **Security**

   This is where OBS's own guide says it is. If you do not find it there, look under **Privacy & Security** too.
4. Quit OBS and open it again. Click **Start Virtual Camera**. If OBS shows no message, the camera works.
5. Click **Stop Virtual Camera** and quit OBS.

If your company manages your Mac, its rules may not allow the extension. Then ask your IT department.

OBS does not have to run after that. If you do use it, leave its virtual camera off while Slipring runs. The camera only takes
pictures from the program that came first, so the call would see OBS instead. Slipring warns you, and takes over within a few
seconds once OBS has stopped.

In the call, choose the camera **OBS Virtual Camera**. That is Slipring's picture. [Microsoft Teams](#microsoft-teams) below shows
where.

## Sounds in the call (optional)
Without this step the call uses your real mic, and only you hear the sounds. With
[BlackHole](https://github.com/ExistentialAudio/BlackHole), the call hears them too, and Slipring can mute your voice.

    brew install blackhole-2ch

Then restart the Mac. In the call, choose the mic **BlackHole 2ch** and **your headphones as speaker**. Never choose BlackHole as
speaker: the call would hear itself.

For a call without Slipring, choose your real camera and mic again.

## Microsoft Teams
This is about the new Teams for Mac. With Teams 26334 on macOS 27.2.1 and OBS 33.0.3, Slipring works in the preview of
Teams. **A whole call has not been tested yet**, so try it in a test call before a meeting that matters.

### Camera
In Teams, choose **Settings and more > Settings > Devices**. Under **Camera**, choose **OBS Virtual Camera**. The preview there
shows Slipring's picture. While Slipring does not run, it is black or shows the logo of OBS. **Mirror my video** only changes what
you see yourself.

If it is not in the list, quit Teams completely (⌘Q) and open it again: it may have started before the camera was there. If it is
still missing, use Teams in the browser.

Then turn off everything in Teams that changes the picture. Teams does this after Slipring, so it would blur your empty room or
cut the flash:
- In a meeting, **More actions > Video effects and settings > Video effects**: choose **None**.
- Under **Devices**: turn off **Adjust brightness**, **Soft focus** and **Green Screen**.

### Mic and speaker
Only with BlackHole. Otherwise choose your real mic.

Under **Devices**, choose the microphone **BlackHole 2ch** and your headphones as speaker. Do not choose **Microsoft Teams Audio**:
that is Teams' own device, for sharing the computer's sound.

If Teams does not offer BlackHole, set `call_audio = "none"` in Slipring's settings and choose your real mic in Teams. You only lose
the sounds in the call and Slipring's mute.

### Can the others hear the sounds?
Teams removes background noise, and may take the sounds for it. Under **Devices**, turn off **Noise suppression**, and
**Voice isolation** if you set that up. In a meeting, noise suppression is under **More actions > Settings > Audio settings**.

If the sounds are still missing, try **High fidelity music mode**: the arrow next to **Mic**, then **More audio settings**. Microsoft
means it for music, and advises against it for normal meetings.

With noise suppression off, the others also hear more of your room.

### During the meeting
- **Two mute buttons.** Teams' own mutes everything, the sounds included. Slipring's mutes only your voice, and needs BlackHole.
- **Share a window, not the whole screen.** Slipring's label is on your screen, and the others may see it. Since macOS 15, a program
  can no longer rely on hiding a window from screen sharing.

## Permissions
macOS asks for the **camera**, and for the **microphone** if you use BlackHole. It may also ask for the microphone if your speaker
has one, as headsets do; without BlackHole, Slipring never listens to it. If you said no, change it in
**System Settings > Privacy & Security**, under **Camera** and **Microphone**.

### Asked again after every update?
The script signs the app without a certificate ("ad hoc"). To macOS, every new build is then a different app, so it asks again. A
certificate that you make yourself avoids this. It is free, and only has to exist on your Mac:

1. Open **Keychain Access** (find it with Spotlight).
2. Choose **Keychain Access > Certificate Assistant > Create a Certificate**.
3. Name: `Slipring`. Identity type: **Self-Signed Root**. Certificate type: **Code Signing**. Click **Create**.
4. Install with it, now and after every update:

       SLIPRING_SIGN_IDENTITY="Slipring" scripts/build-app.sh --install

macOS may ask whether `codesign` can use the new key: choose **Always Allow**. It asks for the camera and microphone one last time.

## Hotkeys and settings
They are in `~/.config/slipring/config.toml`. Restart Slipring after a change.

| Setting | At first | |
|---|---|---|
| `toggle_key` | `"ctrl+opt+x"` | Vanish or appear |
| `retake_key` | `"ctrl+opt+shift+x"` | New room photo |
| `mute_key` | `"ctrl+opt+m"` | Mute or unmute your voice, with BlackHole |
| `hold` | `1.0` | Seconds to hold up an open palm, 0.4 to 2. Raise it if it ever fires by accident |
| `sounds` | `true` | `false` turns the sound effects off. Only the beep for the room photo stays, and only you hear it |
| `vanish_sound`, `arrive_sound` | files in `sounds/` | wav, mp3, m4a, aiff or flac; at most 5 seconds are used |
| `indicator_corner` | `"top-right"` | Where the label sits: `top-left`, `top-right`, `bottom-left` or `bottom-right` |
| `indicator_monitor` | `"all"` | Or the name of one screen, from **System Settings > Displays** |
| `camera`, `mic` | `""` | Names as macOS shows them. Empty means the default ones. The camera is easier to choose in Slipring's menu: no restart, only a new room photo |
| `call_audio` | `""` | Empty means BlackHole, if it is installed. `"none"` means the call uses your real mic |

A hotkey is one or more of `ctrl`, `opt`, `shift` and `cmd`, then a letter, a digit or `f1` to `f12`, joined with `+`. `""` turns
it off.

## Remove everything
Quit Slipring, then, from this folder:

    tccutil reset All io.github.alexandr-kravchuk.slipring    # forgets its permissions
    scripts/build-app.sh --uninstall                          # the app and the link
    rm -r ~/.config/slipring                                  # your settings and sounds
    rm -r ~/Library/Application\ Support/Slipring

If you installed these only for Slipring:

    brew uninstall --cask obs
    brew uninstall blackhole-2ch

Delete the certificate in Keychain Access, if you made one.
