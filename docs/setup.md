# Setup

You need macOS 14 or later, and Xcode or Apple's Command Line Tools (`xcode-select --install`) with Swift 6.

## Build and install
    git clone https://github.com/Alexandr-Kravchuk/slipring-macos && cd slipring-macos
    scripts/build-app.sh --install

This puts Slipring in `/Applications`, or in `~/Applications` if you may not write to the first. It also links
`~/.local/bin/slipring` to it, for the terminal. It never uses `sudo`, and never replaces anything that is not Slipring.

To update, quit Slipring, then run `git pull` and the script again.

## Virtual camera
macOS only accepts virtual cameras from registered developers. Slipring therefore uses the one that comes with
[OBS Studio](https://obsproject.com). You set it up once:

1. `brew install --cask obs`, or download OBS and move it to `/Applications`. It cannot install its camera from anywhere else.
2. Open OBS. If it asks what you want to use it for, choose the virtual camera. Slipring needs none of the permissions that OBS
   offers to ask for.
3. macOS says that a system extension was blocked. Allow it:
   - macOS 15 and later: **System Settings > General > Login Items & Extensions > Camera Extensions**
   - macOS 14: **System Settings > Privacy & Security**, under **Security**
4. Quit OBS and open it again. Click **Start Virtual Camera**. If OBS shows no message, the camera works.
5. Click **Stop Virtual Camera** and quit OBS.

OBS does not have to run after that. If you do use it, leave its virtual camera off while Slipring runs: both would send pictures
to the same camera.

In the call, choose the camera **OBS Virtual Camera**. That is Slipring's picture.

## Sounds in the call (optional)
Without this step the call uses your real mic, and only you hear the sounds. With
[BlackHole](https://github.com/ExistentialAudio/BlackHole), the call hears them too, and Slipring can mute your voice.

    brew install blackhole-2ch

Then restart the Mac. In the call, choose the mic **BlackHole 2ch** and **your headphones as speaker**. Never choose BlackHole as
speaker: the call would hear itself.

BlackHole is silent when Slipring does not run. Choose your real mic again for calls without it.

## Permissions
macOS asks for the **camera**, and for the **microphone** only if you use BlackHole. If you said no, change it in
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
| `hold` | `0.4` | Seconds to hold the gesture, 0.4 to 0.8. Raise it if it ever fires by accident |
| `vanish_sound`, `arrive_sound` | files in `sounds/` | wav, mp3, m4a, aiff or flac; at most 5 seconds are used |
| `indicator_corner` | `"top-right"` | Where the label sits: `top-left`, `top-right`, `bottom-left` or `bottom-right` |
| `indicator_monitor` | `"all"` | Or the name of one screen, from **System Settings > Displays** |
| `camera`, `mic` | `""` | Names as macOS shows them. Empty means the default ones |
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

    brew uninstall --cask obs         # its virtual camera goes with it
    brew uninstall blackhole-2ch      # then restart the Mac

Delete the certificate in Keychain Access, if you made one.
