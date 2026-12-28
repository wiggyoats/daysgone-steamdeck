#!/usr/bin/env bash
# Days Gone on Steam Deck: a real upscaler and AMD frame generation that works, 60 fps shown at 1280x800
#
#   ./install.sh [options]                 install, or update what is there
#       --upscaler dlss|fsr                dlss = HelixSR (runs NVIDIA's DLSS network on the Deck, the best picture; asks first)
#                                          fsr  = AMD's FSR 3.1 (nothing extra to download). Without this option it asks.
#       --quality quality|balanced|performance      default: quality
#       --frame-gen on|off                 default: on (30 real frames a second shown as 60)
#       --keep-settings                    leave the game's own graphics settings alone
#       --helix-dll FILE                   use a HelixSR DLL you built earlier instead of building one
#       --game-dir DIR                     the "Days Gone" folder, if it is not found by itself
#   ./install.sh --check                   is everything in place, and did it work the last time you played?
#   ./install.sh --uninstall               take it all out and put your own files and settings back
#
# Close the game first. Your saves are not touched.
set -euo pipefail

APPID=1259420
MOD_URL='https://github.com/teemupynnonen/days-gone-dlss/releases/download/v1.7.2/DaysGoneDLSS-1.7.2.zip'
MOD_SHA='d3878983d37fbb4c6b131f4fe4674c1e93c567504214a05d7838e60f3897d1ef'
RESHADE_URL='https://reshade.me/downloads/ReShade_Setup_6.9.1_Addon.exe'
RESHADE_DLL_SHA='df86e94e6ed75c8cc19866a33064ca6467e6122f8bcdb595f8d234241540852b'   # ReShade64.dll inside it
HELIX_URL='https://github.com/lonewolf0622/HelixSR/releases/download/v1.8.1/HelixSR-1.8.1.zip'
HELIX_SHA='abab32b16acf2536b39663763c355f3cfd35c4876c90297d6b5481bd9ad03a19'
RAW='https://raw.githubusercontent.com/wiggyoats/daysgone-steamdeck/main'
DGFG_SHA='6530e254801bc12a8be192fbdae861db7c7972337914c18cc425f3c1b51d4e49'
AMD_LOADER_SHA='e2d85aa05a9bd9ed8b38'   # start of the SHA-256 of the AMD loader in the mod (never mistake ours for it)
LAUNCH='WINEDLLOVERRIDES="dxgi=n,b" %command%'

UPS=amd_fidelityfx_upscaler_dx12; LOADER=amd_fidelityfx_loader_dx12
# everything this script puts next to DaysGone.exe
OURS=(dxgi.dll DaysGoneDLSS.addon64 DaysGoneDLSS.ini DaysGoneDLSS nvngx_dlss.dll nvngx_dlssg.dll sl.common.dll sl.dlss_g.dll
      sl.interposer.dll sl.pcl.dll sl.reflex.dll amd_fidelityfx_framegeneration_dx12.dll $LOADER.dll ${LOADER}_amd.dll
      $UPS.dll $UPS.amd.dll dgfg.ini ReShade.ini)
LOGS=(dgfg.log DaysGoneDLSS.log ReShade.log helixsr.log)   # written while playing

say() { printf '\e[1m[days-gone-deck]\e[0m %s\n' "$*"; }
die() { printf '[days-gone-deck] error: %s\n' "$*" >&2; exit 1; }

UPSCALER=""; QUALITY=quality; FG=on; KEEP=0; HELIX_DLL=""; GAME_DIR=""; MODE=install
need() { [ $# -ge 2 ] || die "$1 needs a value"; }
while [ $# -gt 0 ]; do
    case "$1" in
        --upscaler) need "$@"; UPSCALER=$2; shift ;;
        --quality) need "$@"; QUALITY=$2; shift ;;
        --frame-gen) need "$@"; FG=$2; shift ;;
        --keep-settings) KEEP=1 ;;
        --helix-dll) need "$@"; HELIX_DLL=$2; UPSCALER=dlss; shift ;;
        --game-dir) need "$@"; GAME_DIR=$2; shift ;;
        --check) MODE=check ;;
        --uninstall) MODE=uninstall ;;
        -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "unknown option: $1 (see --help)" ;;
    esac
    shift
done
case "$UPSCALER" in ''|dlss|fsr) ;; *) die "--upscaler must be dlss or fsr" ;; esac
case "$QUALITY" in quality|balanced|performance) ;; *) die "--quality must be quality, balanced or performance" ;; esac
case "$FG" in on|off) ;; *) die "--frame-gen must be on or off" ;; esac
[ -z "$HELIX_DLL" ] || [ -f "$HELIX_DLL" ] || die "no such file: $HELIX_DLL"

# --- find the game (internal drive or SD card) and its settings ---
STEAM="${DGDECK_STEAM:-$HOME/.local/share/Steam}"
[ -d "$STEAM/steamapps" ] || STEAM="$HOME/.steam/steam"
libs() { printf '%s\n' "$STEAM"; { grep -o '"path"[[:space:]]*"[^"]*"' "$STEAM/steamapps/libraryfolders.vdf" 2>/dev/null || true; } | cut -d'"' -f4; }
if [ -z "$GAME_DIR" ]; then
    while read -r lib; do
        if [ -f "$lib/steamapps/common/Days Gone/BendGame/Binaries/Win64/DaysGone.exe" ]; then GAME_DIR="$lib/steamapps/common/Days Gone"; break; fi
    done < <(libs)
fi
[ -n "$GAME_DIR" ] || die 'game not found: pass --game-dir "/path/to/Days Gone"'
WIN64="$GAME_DIR/BendGame/Binaries/Win64"
[ -f "$WIN64/DaysGone.exe" ] || die "no DaysGone.exe in $WIN64"
INI=""
while read -r lib; do
    f="$lib/steamapps/compatdata/$APPID/pfx/drive_c/users/steamuser/AppData/Local/BendGame/Saved/Config/WindowsNoEditor/GameUserSettings.ini"
    if [ -f "$f" ]; then INI="$f"; break; fi
done < <(libs)
BACKUP="${DGDECK_BACKUP:-$HOME/days-gone-deck-backup}"
DATA="${XDG_DATA_HOME:-$HOME/.local/share}/days-gone-deck"
say "game: $GAME_DIR"
sha() { sha256sum "$1" | cut -d' ' -f1; }

# --- check ---
if [ $MODE = check ]; then
    bad=0
    row() { if [ "$1" = 1 ]; then printf '  ok    %s\n' "$2"; else printf '  LOOK  %s\n' "$2"; bad=1; fi; }
    has() { [ -f "$WIN64/$1" ] && echo 1 || echo 0; }
    grep_log() { grep -aiqE "$2" "$WIN64/$1" 2>/dev/null && echo 1 || echo 0; }
    echo "Files:"
    row "$(has dxgi.dll)" "ReShade (dxgi.dll)"
    row "$(has DaysGoneDLSS.addon64)" "Days Gone DLSS mod"
    fg=$(grep -s '^frame_generation=' "$WIN64/DaysGoneDLSS.ini" | cut -d= -f2 | tr -d '\r' || true)
    echo "        settings: $(grep -sE '^(upscaler|quality|frame_generation)=' "$WIN64/DaysGoneDLSS.ini" | tr -d '\r' | paste -sd' ')"
    if [ "$fg" = fsr ]; then row "$( [ -f "$WIN64/${LOADER}_amd.dll" ] && [ -f "$WIN64/dgfg.ini" ] && echo 1 || echo 0)" "frame generation fix (dgfg)"; fi
    echo "The last time the game ran:"
    if [ ! -f "$WIN64/DaysGoneDLSS.log" ]; then
        row 0 "the mod has not run yet: set the launch options, then start the game once:  $LAUNCH"
    else
        row "$(grep_log DaysGoneDLSS.log 'FSR runs version')" "upscaler: $(grep -aoiE 'FSR runs version.*' "$WIN64/DaysGoneDLSS.log" | tail -1 | tr -d '\r')"
        if [ "$fg" = fsr ]; then
            row "$(grep_log dgfg.log 'AMD loader loaded')" "the fix loaded AMD's frame generation"
            row "$(grep_log dgfg.log 'pacing settings: result 0')" "AMD accepted the two switches"
            r=$(grep -aoE 'real fps [0-9.]+' "$WIN64/dgfg.log" 2>/dev/null | tail -6 | cut -d' ' -f3 | paste -sd' ' || true)
            [ -z "$r" ] || echo "        last real frame rates (double them for what you see): $r"
        fi
    fi
    exit $bad
fi

pgrep -x DaysGone.exe >/dev/null && die "close the game first"

# --- uninstall ---
if [ $MODE = uninstall ]; then
    [ -f "$BACKUP/installed" ] || die "nothing to remove: no backup in $BACKUP, so this script has not installed anything here"
    for f in "${OURS[@]}" "${LOGS[@]}"; do rm -rf "${WIN64:?}/$f"; done
    cp -a "$BACKUP/Win64/." "$WIN64/"
    if [ -f "$BACKUP/GameUserSettings.ini" ] && [ -n "$INI" ]; then cp "$BACKUP/GameUserSettings.ini" "$INI"; fi
    mv "$BACKUP" "$BACKUP-$(date +%Y%m%d-%H%M%S)"
    say "removed. Your own files and graphics settings are back."
    say "Now clear the launch options in Steam. If you used HelixSR, its files are in $DATA and"
    say "${XDG_DATA_HOME:-$HOME/.local/share}/HelixSR: delete those folders if nothing else on your Deck uses HelixSR."
    exit 0
fi

# --- which upscaler? ---
DROPIN="$DATA/HelixSR-1.8.1/fsr3-drop-in/$UPS.dll"
built() { [ -f "$1" ] && [ "$(tail -c 32 "$1" | head -c 8 | tr -d '\0')" = HXSRNET1 ]; }
[ -z "$HELIX_DLL" ] || built "$HELIX_DLL" || die "$HELIX_DLL is not a HelixSR DLL with its network built in"
if [ -z "$UPSCALER" ] || { [ "$UPSCALER" = dlss ] && [ -z "$HELIX_DLL" ] && ! built "$DROPIN"; }; then
    cat <<EOF

HelixSR runs NVIDIA's DLSS network on the Deck. It gave the best picture in my tests and costs about 1 ms more per frame
than FSR 3.1. Setting it up downloads, each from its own official page:
  - HelixSR 1.8.1, free but closed source, by lonewolf0622 (56 MB)
  - NVIDIA's DLSS file, which HelixSR's own setup turns into its network, then deletes.
    It is NVIDIA's, under NVIDIA's license: https://github.com/NVIDIA/DLSS/blob/v310.7.0/LICENSE.txt
  - the tools for that: Microsoft's shader compiler, and Python (67 MB) if the Deck has no suitable one
The file it builds is for your own Deck only. Never share it. HelixSR is not made or endorsed by NVIDIA or AMD.

EOF
    r=n
    if [ -t 0 ]; then read -r -p "Use HelixSR, and accept those licenses? [y/N] (N = AMD's FSR 3.1) " r || r=n; else say "not run in a terminal, so I can't ask: using FSR 3.1"; fi
    case "$r" in y|Y|yes|YES) UPSCALER=dlss ;; *) UPSCALER=fsr ;; esac
fi

# --- downloads (nothing in the game folder changes until they are all here and checked) ---
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
fetch() {   # fetch URL FILE SHA256 ; DGDECK_CACHE=DIR uses files you already have
    if [ -n "${DGDECK_CACHE:-}" ] && [ -f "$DGDECK_CACHE/$(basename "$1")" ]; then cp "$DGDECK_CACHE/$(basename "$1")" "$2"
    else say "downloading $(basename "$1")"; curl -fL --retry 3 --progress-bar -o "$2" "$1" || die "download failed: $1"; fi
    [ -z "$3" ] || [ "$(sha "$2")" = "$3" ] || die "$(basename "$1") is not the file this script was tested with (checksum differs)"
}
unzip_to() {   # like unzip: Python's own extractall forgets which files are programs, and HelixSR's setup runs some of its own
    python3 -I - "$1" "$2" <<'PY'
import os, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
for i in z.infolist():
    path, mode = z.extract(i, sys.argv[2]), (i.external_attr >> 16) & 0o777
    if mode and not i.is_dir(): os.chmod(path, mode | 0o600)
PY
}

fetch "$MOD_URL" "$TMP/mod.zip" "$MOD_SHA"
mkdir "$TMP/mod"; unzip_to "$TMP/mod.zip" "$TMP/mod"
MOD=$(dirname "$(find "$TMP/mod" -name DaysGoneDLSS.addon64 | head -1)")
[ -f "$MOD/$LOADER.dll" ] || die "the mod's zip does not look as expected"
case "$(sha "$MOD/$LOADER.dll")" in "$AMD_LOADER_SHA"*) ;; *) die "AMD's loader in the mod is not the version the fix was made for" ;; esac

fetch "$RESHADE_URL" "$TMP/reshade.exe" ""
python3 -I - "$TMP/reshade.exe" "$TMP/dxgi.dll" <<'PY' || die "could not unpack ReShade"
import sys, zipfile
open(sys.argv[2], "wb").write(zipfile.ZipFile(sys.argv[1]).read("ReShade64.dll"))
PY
[ "$(sha "$TMP/dxgi.dll")" = "$RESHADE_DLL_SHA" ] || die "ReShade is not the version this script was tested with (checksum differs)"

HERE=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)
if [ -f "$HERE/dgfg/$LOADER.dll" ]; then cp "$HERE/dgfg/$LOADER.dll" "$TMP/dgfg.dll"; else fetch "$RAW/dgfg/$LOADER.dll" "$TMP/dgfg.dll" ""; fi
[ "$(sha "$TMP/dgfg.dll")" = "$DGFG_SHA" ] || die "the frame generation fix has the wrong checksum: download the repository again"

if [ $UPSCALER = dlss ] && [ -z "$HELIX_DLL" ]; then
    if ! built "$DROPIN"; then
        fetch "$HELIX_URL" "$TMP/helix.zip" "$HELIX_SHA"
        mkdir -p "$DATA"; rm -rf "$DATA/HelixSR-1.8.1"; unzip_to "$TMP/helix.zip" "$DATA"
        chmod +x "$DATA/HelixSR-1.8.1/helixsr-setup.sh"
        say "HelixSR's own setup now builds its network. This takes a few minutes on the Deck."
        # no keyboard: it builds the DLL, then skips its questions about installing into your other games
        "$DATA/HelixSR-1.8.1/helixsr-setup.sh" --yes </dev/null || true
        built "$DROPIN" || die "HelixSR could not be built (see above). Nothing was changed. Try again, or use --upscaler fsr"
    fi
    HELIX_DLL="$DROPIN"
fi

# --- backup, once: running this again never overwrites your originals ---
if [ ! -f "$BACKUP/installed" ]; then
    mkdir -p "$BACKUP/Win64"
    for f in "${OURS[@]}"; do if [ -e "$WIN64/$f" ]; then cp -a "$WIN64/$f" "$BACKUP/Win64/"; fi; done
    [ -z "$INI" ] || cp "$INI" "$BACKUP/GameUserSettings.ini"
    date > "$BACKUP/installed"
    say "backed up your own files to $BACKUP"
fi
if [ -n "$INI" ] && [ ! -f "$BACKUP/GameUserSettings.ini" ]; then cp "$INI" "$BACKUP/GameUserSettings.ini"; fi

# --- install ---
for f in "${OURS[@]}"; do case "$f" in DaysGoneDLSS.ini|ReShade.ini) ;; *) rm -rf "${WIN64:?}/$f" ;; esac; done
for f in "$MOD"/*; do [ "$(basename "$f")" = DaysGoneDLSS.ini ] || cp -r "$f" "$WIN64/"; done
cp "$TMP/dxgi.dll" "$WIN64/dxgi.dll"
# without this, ReShade keeps a "Press Home to start the tutorial" banner over the top of the game
if grep -qs '^TutorialProgress=' "$WIN64/ReShade.ini"; then sed -i 's/^TutorialProgress=[0-9]*/TutorialProgress=4/' "$WIN64/ReShade.ini"
else printf '[OVERLAY]\r\nTutorialProgress=4\r\n' >> "$WIN64/ReShade.ini"; fi
if [ $UPSCALER = dlss ]; then   # HelixSR takes the place of AMD's upscaler; the mod still calls it "FSR"
    mv "$WIN64/$UPS.dll" "$WIN64/$UPS.amd.dll"; cp "$HELIX_DLL" "$WIN64/$UPS.dll"
fi
if [ $FG = on ]; then           # the fix goes in front of AMD's frame generation loader
    mv "$WIN64/$LOADER.dll" "$WIN64/${LOADER}_amd.dll"; cp "$TMP/dgfg.dll" "$WIN64/$LOADER.dll"
    printf 'hybrid=1\nfence=1\nrelax=100\n' > "$WIN64/dgfg.ini"
fi
rm -f "$WIN64/dgfg.log" "$WIN64/DaysGoneDLSS.log"
python3 -I - "$WIN64/DaysGoneDLSS.ini" upscaler=fsr "quality=$QUALITY" "frame_generation=$([ $FG = on ] && echo fsr || echo off)" <<'PY'
import os, sys
path, want = sys.argv[1], dict(x.split("=", 1) for x in sys.argv[2:])   # keeps the other settings (sharpness ...)
old = open(path).read().splitlines() if os.path.exists(path) else ["indirect_lighting=1"]
keep = [l for l in old if l.split("=", 1)[0].strip() not in want]
open(path, "w").write("\n".join([f"{k}={v}" for k, v in want.items()] + keep) + "\n")
PY

if [ $KEEP = 1 ]; then :
elif [ -z "$INI" ]; then
    say "the game has not saved its graphics settings yet. Start it once, quit, and run this again to set them."
else   # High, with Medium shadows and fog, at the Deck's own resolution (0 = Low, 1 = Medium, 2 = High)
    python3 -I - "$INI" LightingQuality=2 GeometryQuality=2 FoliageDrawDistance=2 ShadowQuality=1 CloudAndFogQuality=1 \
        ResolutionSizeX=1280 ResolutionSizeY=800 FullscreenMode=1 bUseVSync=False <<'PY'
import re, sys
raw = open(sys.argv[1], "rb").read().decode("utf-8-sig")
for kv in sys.argv[2:]:
    k, v = kv.split("=", 1)
    raw, n = re.subn(rf"(?m)^{k}=[^\r\n]*", f"{k}={v}", raw)
    if not n: print(f"[days-gone-deck] note: no {k} in the game's settings file, left alone")
open(sys.argv[1], "wb").write(raw.encode())
PY
fi

cat <<EOF

Installed: $([ $UPSCALER = dlss ] && echo "HelixSR (DLSS network)" || echo "FSR 3.1"), $QUALITY, frame generation $FG.

Now, in Steam: Days Gone > Properties > Launch Options:

  $LAUNCH

Then play in Gaming Mode. If it dips while you ride or run: ... button > Performance > Manual GPU Clock > 1600.
Afterwards, "bash install.sh --check" tells you whether everything worked.
EOF
