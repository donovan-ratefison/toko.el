#!/bin/sh
# The GIF of toko (docs/toko.gif) on a private X server.
# Usage: scripts/gif.sh OUT EMACS ARGS...
# OUT gets toko.mp4, toko.gif and toko-messages.txt (the time of each
# step).  Copy toko.gif to docs/ when it is good.
# Emacs runs with HOME in a new temporary directory (your data does not
# change) and with the fake agent as claude and pi (no real agent runs).
set -eu
out=$(realpath -m "$1")
shift
emacs=$1
shift
mkdir -p "$out"
root=$(pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/toko-gif.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
ln -s "$root/scripts/fake-agent.sh" "$tmp/bin/claude"
ln -s "$root/scripts/fake-agent.sh" "$tmp/bin/pi"
# The fonts keep the cache of the real HOME: a new cache takes seconds.
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
export HOME="$tmp" PATH="$tmp/bin:$PATH" GIF_OUT="$out/toko"
export FAKE_AGENT_DELAY=2 FAKE_AGENT_STATE="$tmp/fake-agent"
rm -f "$out/toko.mp4"
# -Q comes first: Emacs reads it only as its first argument.  GitHub
# shows the GIF about 880 pixels wide: a screen of 1024x640 keeps the
# text of the cards readable.
GDK_BACKEND=x11 WAYLAND_DISPLAY= xvfb-run -a -s "-screen 0 1024x640x24" \
  "$emacs" -Q "$@" \
  --eval "(progn (menu-bar-mode -1) (tool-bar-mode -1) (scroll-bar-mode -1) (setq inhibit-startup-screen t))" \
  --eval "(load-theme 'modus-operandi t)" -l "$root/scripts/gif.el"
test -s "$out/toko.mp4"
# One palette of 256 colors for the whole GIF, without a dither, 8
# frames a second: the tag colors stay true (64 or 128 colors make
# teal and green grey) and the GIF stays under 6 MB.
ffmpeg -y -loglevel error -i "$out/toko.mp4" -vf \
  "fps=8,split[a][b];[a]palettegen=max_colors=256:stats_mode=diff[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" \
  "$out/toko.gif"
ls -l "$out/toko.mp4" "$out/toko.gif"
