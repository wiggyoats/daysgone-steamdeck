# Days Gone on Steam Deck: 60 fps on screen, with a real upscaler

Days Gone has no FSR, DLSS or XeSS of its own, and on the Deck's default High settings it runs at about 32 fps. This sets up:

- a **real upscaler** in place of the game's anti-aliasing: HelixSR (NVIDIA's DLSS network, running on the Deck) or AMD's FSR 3.1;
- **AMD's frame generation, fixed**: 30 real frames a second shown as 60. Without the fix it runs badly on the Deck (see below);
- the graphics settings that were worth it: everything High, except shadows and fog on Medium, at the Deck's own 1280x800.

One script installs it, checks it and takes it out again.

## What to expect

Steam Deck LCD, Gaming Mode, SteamOS with Proton Experimental, December 2026.

| Standing in Copeland's camp | Shown on screen | Real frames | Whole-chip power |
|---|---:|---:|---:|
| The game as it comes, High, 1280x800 | 32 | 32 | |
| The mod's frame generation as it comes (HelixSR Balanced) | 42 | 21 | about 15 W |
| **The same with the fix in this repo** | **60** | **30** | **about 11 W** |
| **This guide's default** (HelixSR Quality) | **60** | **30** | **about 12 W** |

Walking around the camp, the default showed 57 to 59 fps, and 58.5 to 60 with the graphics clock held at 1600 MHz.

Honest limits:

- It is 30 real frames a second. The picture moves like 60, but the controls feel closer to 30.
- Most numbers come from one camp, which is an easy spot. In half an hour of real play, with Steam's recording on and the graphics clock held
  at 1600, it averaged 29 real fps (58 shown). A gunfight in the forest was the worst part, at about 25 real (50 shown).
  **Hordes are not tested yet.**
- One of my sessions had a few freezes of up to 0.4 seconds while walking. I don't know why yet. The others didn't.
- Only the Steam version, build 19221447 (patch 1.13), on an LCD Deck.

## Install

1. Start the game once without mods and quit, so its settings file exists.
2. Switch to **Desktop Mode** (Steam button > Power), open **Konsole** and run:

   ```bash
   git clone https://github.com/wiggyoats/daysgone-steamdeck
   cd daysgone-steamdeck
   ./install.sh
   ```

   It asks whether you want HelixSR (best picture, more to download, a few minutes to set up) or FSR 3.1.
3. In Steam: Days Gone > Properties > **Launch Options**:

   ```
   WINEDLLOVERRIDES="dxgi=n,b" %command%
   ```
4. Play in **Gaming Mode**. Turn off Lossless Scaling or any other frame generation for this game: two at once don't mix.
5. Optional, if it dips while you move: ... button > Performance > use a per-game profile > **Manual GPU Clock 1600**.
   It uses about 2 W more.

After you've played, `./install.sh --check` reads the logs and says whether everything worked.

Options: `--upscaler dlss|fsr`, `--quality quality|balanced|performance`, `--frame-gen on|off`, `--keep-settings`. Run it again to change your
mind. `./install.sh --uninstall` removes everything and puts your own files and graphics settings back (they are kept in
`~/days-gone-deck-backup`). Your saves are never touched.

## Why AMD's frame generation ran badly, and the fix

The Deck's processor and graphics chip share 15 W. AMD's frame generation spaces its frames by waiting in a tight loop: it asks "is it time
yet?" over and over. On the Deck that kept two threads at about 98% of a core each, doing nothing useful. The power they used came out of the graphics chip,
which dropped to about 730 MHz, and the game fell to 21 real frames a second.

AMD's code already has two switches that let it sleep instead (`allowHybridSpin` and `allowWaitForSingleObjectOnFence`). They are
off by default, and the mod doesn't set them. `dgfg/` is a small DLL that sits in front of AMD's loader and:

1. turns both switches on (42 shown becomes about 55);
2. rests for 0.1 ms at a time inside the one wait those switches don't cover, the wait for the graphics chip (55 becomes 60).

It changes nothing about how the frames are made. The source is `dgfg/dgfg.cpp`, `dgfg/build.sh` builds it, and `dgfg.ini` in the game folder
holds its settings. It should help other games with FSR 3.1 frame generation on the Deck, but I haven't tried any.

## What was tested to get here

At the camp with HelixSR, one setting at a time from High to Low:

| Setting lowered | Frame time saved | Kept at |
|---|---:|---|
| Shadows | 4.2 ms | Medium |
| Lighting | 1.8 ms | High |
| Geometry | 0.6 ms | High |
| Foliage | 0.2 ms | High |
| Fog | nothing | Medium (the game's default) |

Everything on Low still only reached about 45 fps there, so real 60 isn't on the table, and frame generation is the way to a smooth picture.
`Engine.ini` tweaks do nothing: this build ignores them.

Compared with [Lossless Scaling](https://store.steampowered.com/app/993090/Lossless_Scaling/) 2x at the same settings: Lossless Scaling held 60 slightly more steadily while walking, but distance markers doubled
and smeared when the camera moved. AMD's stayed clean, because the mod tells it how things move and which parts are the menu.

## Credits and licenses

- [Days Gone DLSS](https://github.com/teemupynnonen/days-gone-dlss) by Bustanity (MIT): the mod that makes all of this possible.
- [ReShade](https://reshade.me) by crosire (BSD 3-Clause).
- [HelixSR](https://github.com/lonewolf0622/HelixSR) by lonewolf0622 (freeware). The script downloads the official release and runs its own setup on
  your Deck. The DLL that setup builds contains NVIDIA's network: it is for your own Deck, **don't share it**.
- AMD FidelityFX FSR 3.1 (inside the mod's download), under AMD's license.

Nothing of theirs is in this repository. They aren't affiliated with it, so please report problems here, not to them. The script and `dgfg` are MIT licensed.
Not affiliated with Bend Studio, Sony Interactive Entertainment, Valve, AMD or NVIDIA.
