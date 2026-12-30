# Mirror for G80 Apps

Your iPhone's own screen on the 9.2-inch Genesis display, over the USB cable, **in Park only**. No CarPlay and no
dongle: it uses the iPhone's built-in USB screen sharing (the one QuickTime on a Mac uses).

An app for the [G80 Apps](https://github.com/VladislavEkimtcov/g80-platform) launcher.

| Status | |
|---|---|
| Car | 2016 Hyundai Genesis 3.8 Ultimate (DH, US, `DH.USA.SOP.10.031`), with G80 Apps 0.7.0 and CarPlay 1.11.1 |
| iPhone | iOS 27.3.1 |
| Tested in the car | portrait picture and sound (0.1.3); landscape fills the screen but is slow, about 5 fps (0.1.4) |
| Not yet tested in a car | 0.1.5 / 0.1.6 (faster landscape) |

**Beta.** Use it at your own risk. It is not made by, or connected with, Hyundai, Genesis, LG or Apple.

## Using it

1. Car in **P**. Open **Apps → Mirror**. (If CarPlay opened by itself when you plugged in the phone, open
   CarPlay, press MENU, choose **Stop CarPlay**, then open Mirror.)
2. Plug the iPhone into the console USB port and unlock it. The first time, tap **Trust** and enter the passcode.
3. Your iPhone's screen appears. Turn the phone sideways for videos so they fill the screen.
4. Shift out of P (including reverse): the picture stops at once and the phone is handed back. The reverse
   camera always gets the screen. Back in P, the picture comes back.
5. BACK closes Mirror. The phone goes back to normal; CarPlay can start again.

If the screen says **"No picture from the iPhone yet"** for more than 30 seconds, restart the iPhone.
A stalled session jams the iPhone's screen sharing until it restarts.

Touching the car screen does not control the phone.

## Installing

Download `mirror-<version>.g80pkg` from [Releases](../../releases) and add it with the G80 Apps installer, or add
the package source `https://raw.githubusercontent.com/caydog25/g80-source/main/index.json` (once it exists) in
**G80 Apps → Sources**. It goes on the map SD card next to CarPlay; it needs the console USB port, like CarPlay.

Logs go to `Documents/mirror/` on the card, together with the iPhone pairing record (`lockdown/`). **Keep that
folder private**: the pairing record lets the car talk to your iPhone. Don't post it in an issue.

## Files

| File | What it is |
|---|---|
| `mirror.c` | the app (C, g80-platform SDK): messages, the Park rule, the picture window |
| `bin/mirror_root.sh` | the root helper, started the way CarPlay starts its engine (factory updater route) |
| `bin/mirror_sink.sh` | the decoder: the car's own hardware H.264 decoder into the picture window |
| `bin/mirror_bench.sh`, `data/bench.h264` | picks the fastest way to turn a sideways picture; the clip is a generated test pattern (590x1280, 300 frames) |
| `bin/imirror` | PAPA-H's imirror (MIT, `LICENSE-imirror.txt`), patched; source in `imirror/`, see below |
| `data/config.txt` | options; a copy in `Documents/mirror/config.txt` on the card wins |

## Building

Like every G80 Apps app (see [g80-app-template](https://github.com/VladislavEkimtcov/g80-app-template)): clone
`g80-platform` and `g80-safety` next to this repo, then `./test.sh` (the app headless, the root helper with a fake
imirror, the car build) and `./package.sh`.

`bin/imirror` is prebuilt for the head unit (i386, old glibc). To rebuild it: `imirror/build_imirror.sh` (Linux,
root for the Debian wheezy i386 chroot). The build is reproducible: it should print the same SHA-256 as
`imirror/SHA256SUMS`.

## Credits

- [G80 Apps](https://github.com/VladislavEkimtcov/g80-platform) by Vladislav Ekimtcov (MIT).
- [imirror](https://github.com/PAPA-H/genesis-dh-carplay-androidauto) by PAPA-H (MIT).
- [Mbed TLS](https://github.com/Mbed-TLS/mbedtls) 2.28.8 (Apache-2.0), built into `bin/imirror`.
- Written with AI coding agents (Claude Code), tested in the car by caydog25.

MIT License, see `LICENSE`.
