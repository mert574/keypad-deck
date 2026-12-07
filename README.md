# Keypad Deck

Turn a USB numpad into a macro pad for macOS. Remap an external keypad
to keyboard shortcuts, macros, and scripts while your main keyboard
works as usual.

**[Download Keypad Deck for macOS](https://github.com/mert574/keypad-deck/releases/latest)**

![Keypad Deck with a Copy and Paste sequence and shortcuts for apps, scripts, and desktops](docs/screenshots/macros.png)

## Build and install

Drag **Keypad Deck.app** from the disk image into Applications. The download
supports Apple silicon and Intel Macs running macOS 15 or later. This build
is ad hoc signed, so macOS may ask you to [approve it on first launch](https://support.apple.com/en-us/102445).

To build from source, install the Xcode Command Line Tools and run:

```sh
./build.sh "/Applications/Keypad Deck.app"
```

Open Keypad Deck, grant **Input Monitoring** and **Accessibility**, then
click **Start Deck**. macOS may ask for permissions again after an ad hoc
rebuild. Set `KEYPAD_DECK_SIGN_IDENTITY` to use your own signing identity.

- **App Switcher** uses the built-in macOS Command-Tab switcher and needs
  Accessibility. Tap the assigned key to open it and cycle through apps.
  Keypad Enter selects the app. On a learned layout, give Enter an
  assignment so Keypad Deck can capture it.
### Instant desktop switching

Install SpaceSnap using its [official installer](https://github.com/mettlive/SpaceSnap#install).

```sh
curl -fsSL https://raw.githubusercontent.com/mettlive/SpaceSnap/main/install.sh | bash
```

Give SpaceSnap Accessibility access and leave it running. Enable the
shortcuts you want in SpaceSnap, then assign them through Keypad Deck’s
**SpaceSnap** action.

## Set up your keypad

Choose your device in the keyboard menu. The LogiLink ID0120 has a preset.
For another standard USB keyboard or keypad, use **Learn Key** to add the
buttons you want. Bluetooth is outside the current scope.

Pick a button, choose an action, and save it. A button can run a shortcut,
a timed sequence, or a script. It can also type text or open an app.

Use **Toggle Hold** to hold a key or modifier with a tap and release it
with another. You can also give another button a rule to release the hold
and wait before running its usual action.

Use **Layout Page** to jump between sets of buttons or borrow another
page for one action. Close the editor to keep the deck running in the
background, or turn on **Launch at Login** to start it automatically.

| Temporary editing page | Instant desktop switching |
| --- | --- |
| ![Temporary page set to open the Editing layout while held](docs/screenshots/layouts.png) | ![SpaceSnap assignment for Desktop 1](docs/screenshots/spaces.png) |

[MIT license](LICENSE)
