**English** | [日本語](README.ja.md)

<img src="docs/icon.png" width="128" alt="Hey Yo Key icon">

# Hey Yo Key

A tiny macOS menu bar app that shows whether your keyboard is connected to this Mac. It is made for people who share one NuPhy keyboard between two Macs and keep typing into the wrong one.

This is an unofficial app. It is not affiliated with or endorsed by NuPhy.

<img src="docs/screenshot.png" width="366" alt="YOSHIO saying Hey Yo! under the menu bar keycap">

## What it does

- **A keycap in the menu bar.** Mint means the keyboard is on this Mac. Salmon means it has switched away. An outline means it is not connected, or the app does not know yet.
- **YOSHIO pops out of the keycap** when you start typing after a pause (15 seconds by default), when the keyboard switches away, and when it comes back.
- **A "hey yo"** plays when the keyboard comes back. You can turn sounds off in the menu.
- **A bigger warning** when you return to this Mac's mouse or trackpad after 5 seconds or more while the keyboard is on the other Mac.

You can change the typing pause (5 to 60 seconds) under 「YOSHIO を出す間隔」 in the menu. It does not affect the warning.

![Typing, coming back, switching away, and the warning](docs/scenes.png)

The menus and messages are in Japanese only for now.

## Supported keyboards

| Keyboard | Status |
| --- | --- |
| NuPhy Air65 V3 JIS with the 2.4 GHz receiver | Tested |
| Other NuPhy keyboards with a 2.4 GHz receiver | Not tested. Works if the receiver sends the same signal |
| Bluetooth keyboards of any brand | Not tested. Should detect a disconnect after you register the keyboard from the menu |
| 2.4 GHz receivers of other brands | Switching away cannot be detected from one Mac alone |

Good to know:

- When the keyboard comes back over 2.4 GHz, the app notices at the first key press. Pressing Shift should be enough.
- Over Bluetooth, the app says "hey yo" as soon as the keyboard connects. This can also happen when the keyboard wakes from sleep.
- Turning the keyboard off is not detected over 2.4 GHz, so the keycap keeps its last color.

## Requirements

macOS 14 or later, on Apple silicon or Intel. It has only been tested on macOS 27 with Apple silicon.

## Install

Download `HeyYoKey-<version>.zip` from [Releases](https://github.com/nakagaw/hey-yo-key/releases).

The app is not notarized by Apple, so macOS blocks it the first time:

1. Unzip it and move **HeyYoKey.app** to your Applications folder.
2. Open it. When macOS warns you, click **Done**.
3. Open **System Settings > Privacy & Security**, scroll down, and click **Open Anyway**.
4. Open the app again and confirm.

### Allow Input Monitoring

The app needs **Input Monitoring** to see which keyboard a key press came from. Turn on **Hey Yo Key** in **System Settings > Privacy & Security > Input Monitoring**. If the keycap does not turn mint when you type, quit the app and open it again.

After installing a new version, you may need to remove the app from that list and add it again.

## Privacy

- The app checks which keyboard sent a key press and when. It does not record, save, or send which keys you type.
- It stores only its settings, in macOS user defaults.
- It makes no network connections by default.

### Linking two Macs (optional, off by default)

If you run the app on both Macs, you can turn on 「もう一方のMacと知らせ合う」 in the menu. The Macs then find each other on the local network with Bonjour and tell each other when a key is pressed or the mouse moves, along with the Mac's name and whether the keyboard is connected to it. Key contents are never sent.

**This link is not encrypted, and the app does not verify the other side.** Use it only on a network you trust.

With the link on, you can also turn on 「誤爆ガード」. It blocks the first keys you type on this Mac while you are using the mouse on the other one. It needs **Accessibility** permission.

## Build from source

You need Swift 5.9 or later (Xcode).

```bash
git clone https://github.com/nakagaw/hey-yo-key.git
cd hey-yo-key
./scripts/build-app.sh
open build/HeyYoKey.app
```

- `scripts/build-app.sh` builds a universal app. It signs ad hoc, or with `CODESIGN_IDENTITY` if you set it.
- `scripts/make-release.sh` writes the release zip to `dist/`, always signed ad hoc.
- `scripts/make-icon.sh` redraws the app icon.
- `tools/make-sound.py` regenerates the "hey yo" sound. It is synthesized in code, with no recordings or samples.

## How switching is detected

When an Air65 V3 JIS switches from 2.4 GHz to another connection, its receiver sends a set of empty reports at once, although no key was released: the 6-byte mouse report and the 19-byte keyboard report. A normal key release sends only the 8-byte report. The app watches for that set.

## License

The source code is [MIT](LICENSE). The YOSHIO character and images are not: see [LICENSE-ARTWORK.md](LICENSE-ARTWORK.md).
