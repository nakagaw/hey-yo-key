**English** | [日本語](README.ja.md)

<img src="docs/icon.png" width="128" alt="Hey Yo Key icon">

# Hey Yo Key

A tiny macOS menu bar app that shows whether your keyboard is connected to this Mac. It is made for people who share one NuPhy keyboard between two Macs and keep typing into the wrong one.

This is an unofficial app. It is not affiliated with or endorsed by NuPhy.

<img src="docs/screenshot.png" width="366" alt="YOSHIO saying Hey Yo! under the menu bar keycap">

## What it does

- **A keycap in the menu bar.** Mint means the keyboard is on this Mac. Salmon means it has switched away. An outline means it is not connected, or the app does not know yet.
- **YOSHIO pops out of the keycap** when the keyboard switches away and when it comes back. Turn on 「打ち始めに YOSHIO を出す」 in the menu to also see it when you start typing after a pause (15 seconds by default).
- **A "hey yo"** plays when the keyboard comes back. You can set its volume in the menu.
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

## Troubleshooting

**The app does not open**
Click **Done** on the warning, then click **Open Anyway** near the bottom of **System Settings > Privacy & Security**. If the button is not there, you can run this in Terminal instead. Use it only for the app you downloaded from this repository's Releases.

```bash
xattr -dr com.apple.quarantine /Applications/HeyYoKey.app
```

**Nothing happens when you type, or it stopped working after an update**
Remove Hey Yo Key from the **Input Monitoring** list, add it again, turn it on, and reopen the app. The switch can look on even when the permission belongs to the old version.

**Input Monitoring is on, but the keycap color does not change**
Open 「見つかったキーボード」 (keyboards found) in the menu and check that your keyboard has a check mark. If not, choose 「キーボードを登録」 (register keyboard) and press one key on it.

**The two Macs do not link**

- Check that both Macs are on the same network and the app is running on both. Guest and office Wi-Fi may block traffic between devices.
- Turn on Hey Yo Key in **System Settings > Privacy & Security > Local Network**.
- Use the same version on both. 1.1.0 does not link with 1.0.0.
- If the menu says 「覚えていないネットワークなので休み中」 (paused on an unknown network), choose 「このネットワークでも知らせ合う」. You also need this after replacing your router.
- If it still fails, unpair both Macs and pair again with a new code.

**macOS asks about the keychain after an update**
The app is reading its pairing key. Choose **Always Allow** and it should not ask again until the next update. If you would rather not, deny it and pair again.

## Privacy

- The app checks which keyboard sent a key press and when. It does not record, save, or send which keys you type.
- It stores its settings in macOS user defaults and the pairing key in your login keychain.
- It tells networks apart by the router's IP and MAC address, and saves only a keyed hash of them. It does not use Wi-Fi names or your location.
- It makes no network connections until you pair two Macs.

### Linking two Macs (optional)

If you run the app on both Macs, you can pair them so they tell each other when a key is pressed or the mouse moves. If you start typing into the wrong Mac, the one you are looking at warns you.

1. On one Mac, choose 「もう一方のMacとペアリング…」 (pair) in the menu, then 「コードを作る」 (create a code).
2. On the other Mac, choose 「コードを入力」 (enter a code) and type the same code.

Once the two Macs link, the app remembers that network. **From then on it looks for the other Mac only on networks it remembers.** Anywhere else, such as an office or a cafe, it pauses by itself and sends nothing.

- To use it somewhere new, choose 「このネットワークでも知らせ合う」 (link on this network too) in the menu while you are there.
- On a remembered network, if the other Mac does not turn up within 10 minutes, the app stops advertising itself and waits. It links automatically when the other Mac comes back.

The Macs send: that a key was pressed, whether it was the start of typing, whether input was blocked, that the mouse moved, whether the keyboard is connected, and the Mac's name. Key contents are never sent.

- **Only Macs with the same code can link.** Connections with a different code, and replayed traffic, are dropped.
- **Traffic is encrypted** with keys that change on every connection (X25519, HKDF-SHA256, ChaCha20-Poly1305). The protocol is custom and has not been independently reviewed.
- **What others on the network can see, only on remembered networks and where you are pairing:** while a Mac is looking for its partner, they can see that a Mac is running Hey Yo Key, a random ID that changes each time, and that Mac's host name. This stops once the two Macs link, or after 10 minutes. While waiting, only the lookup requests are visible. While linked, they can see that the two Macs are communicating, and when.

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
- `swift test` runs the tests. Set `HEYYO_NET_TEST=1` to include the ones that use the local network and the keychain.
- `scripts/make-icon.sh` redraws the app icon.
- `tools/make-sound.py` regenerates the "hey yo" sound. It is synthesized in code, with no recordings or samples.

## How switching is detected

When an Air65 V3 JIS switches from 2.4 GHz to another connection, its receiver sends a set of empty reports at once, although no key was released: the 6-byte mouse report and the 19-byte keyboard report. A normal key release sends only the 8-byte report. The app watches for that set.

## License

The source code is [MIT](LICENSE). The YOSHIO character and images are not: see [LICENSE-ARTWORK.md](LICENSE-ARTWORK.md).
