#!/bin/sh
# Builds build/Slipring.app, and installs or removes it.
set -eu
cd "$(dirname "$0")/.."

id=io.github.alexandr-kravchuk.slipring
app=$PWD/build/Slipring.app
link=$HOME/.local/bin/slipring

usage() {
    cat <<'END'
Usage: scripts/build-app.sh [--install | --uninstall]

  (nothing)    Build build/Slipring.app
  --install    Build it, copy it to /Applications, or to ~/Applications if that one is not writable,
               and link ~/.local/bin/slipring to it
  --uninstall  Remove the app and the link. Settings are left.

SLIPRING_SIGN_IDENTITY  Name of a code signing certificate. Without it the signature is ad hoc.
SLIPRING_APPLICATIONS   Full path of another folder to install to and uninstall from
END
}

fail() {
    echo "$*" >&2
    exit 1
}

exists() { [ -e "$1" ] || [ -L "$1" ]; }

is_our_app() {
    [ ! -L "$1" ] && [ "$(plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist" 2>/dev/null)" = "$id" ]
}

# Also ours if the app it points to is gone.
is_our_link() {
    [ -L "$link" ] || return 1
    target=$(readlink "$link")
    linked=${target%/Contents/MacOS/slipring}
    case $target in
        /*/Slipring.app/Contents/MacOS/slipring) ! exists "$linked" || is_our_app "$linked" ;;
        *) return 1 ;;
    esac
}

# Goes by the file, not the name: started through the link, the process has another path.
refuse_while_running() {
    running=$(fuser "$1/Contents/MacOS/slipring" 2>/dev/null || true)
    [ -z "$running" ] || fail "Slipring is running (process" $running"). Quit it first, then run this again."
}

build() {
    swift build -c release --product slipring
    products=$(swift build -c release --show-bin-path)
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    # -X leaves out extended attributes, such as the mark of a download. Some of them cannot be signed.
    cp -X "$products/slipring" "$app/Contents/MacOS/"
    cp -X Resources/Info.plist "$app/Contents/"
    cp -X Resources/AppIcon.icns LICENSE "$app/Contents/Resources/"
    codesign --force --sign "${SLIPRING_SIGN_IDENTITY:--}" "$app"
    codesign --verify --strict "$app"
    echo "Built $app"
}

check_places() {
    if exists "$installed"; then
        is_our_app "$installed" || fail "$installed is a different app. Move it away first, then run this again."
        refuse_while_running "$installed"
    fi
    if exists "$link"; then
        is_our_link || fail "$link is already there and does not belong to Slipring. Move it away first, then run this again."
    fi
}

install_app() {
    if [ -n "${SLIPRING_APPLICATIONS:-}" ]; then
        folder=$SLIPRING_APPLICATIONS
    elif [ -w /Applications ]; then
        folder=/Applications
    else
        folder=$HOME/Applications
    fi
    installed=$folder/Slipring.app
    check_places
    build
    check_places  # building takes a while

    # The old app only goes once the new one is complete and next to it.
    mkdir -p "$folder"
    work=$(mktemp -d "$folder/.slipring.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    ditto "$app" "$work/new.app"
    codesign --verify --strict "$work/new.app"
    if exists "$installed"; then mv "$installed" "$work/old.app"; fi
    mv "$work/new.app" "$installed"
    echo "Installed $installed"

    mkdir -p "$(dirname "$link")"
    ln -sfn "$installed/Contents/MacOS/slipring" "$link"
    echo "Linked $link"
    case ":$PATH:" in
        *":$(dirname "$link"):"*) ;;
        *) echo "To use the slipring command, add this line to ~/.zshrc and open a new terminal window:"
           echo "    export PATH=\"\$HOME/.local/bin:\$PATH\"" ;;
    esac
}

uninstall_app() {
    if [ -n "${SLIPRING_APPLICATIONS:-}" ]; then
        set -- "$SLIPRING_APPLICATIONS"
    else
        set -- /Applications "$HOME/Applications"
    fi
    found=no
    for folder in "$@"; do
        installed=$folder/Slipring.app
        exists "$installed" || continue
        if is_our_app "$installed"; then
            refuse_while_running "$installed"
            rm -rf "$installed"
            echo "Removed $installed"
            found=yes
        else
            echo "Left $installed: it is a different app."
        fi
    done
    if is_our_link; then
        rm "$link"
        echo "Removed $link"
        found=yes
    elif exists "$link"; then
        echo "Left $link: it does not belong to Slipring."
    fi
    if [ $found = no ]; then echo "Slipring is not installed."; fi
    if [ -d "$HOME/.config/slipring" ]; then echo "Your settings and sounds are still in $HOME/.config/slipring."; fi
}

[ $# -le 1 ] || { usage >&2; exit 2; }
case "${SLIPRING_APPLICATIONS:-/}" in
    /*) ;;
    *) fail "SLIPRING_APPLICATIONS must be a full path, starting with /." ;;
esac
case "${1:-}" in
    "") build ;;
    --install) install_app ;;
    --uninstall) uninstall_app ;;
    -h | --help) usage ;;
    *) usage >&2; exit 2 ;;
esac
