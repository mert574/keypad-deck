# Keypad Deck

Turn a USB numeric keypad into a macro pad for macOS. Assign its buttons
to shortcuts, key sequences, scripts, apps, or layout changes while your
main keyboard keeps working as usual.

Requires macOS 15 or later and the macOS Command Line Tools. The LogiLink
ID0120 USB receiver has a built-in 18-key layout and is the tested device.
Other external USB keyboards and keypads use the standard USB keyboard
interface. Bluetooth devices and proprietary media or vendor keys are
outside the current scope.

## Build and install

Run `./build.sh` to build `build/Keypad Deck.app`. To install directly
in Applications, run:

```sh
./build.sh "/Applications/Keypad Deck.app"
```

By default the build is signed ad hoc. macOS may ask you to grant privacy
permissions again after a rebuild. Set `KEYPAD_DECK_SIGN_IDENTITY` to use
an existing code-signing identity. If you already have a dedicated
Keypad Deck signing directory, `KEYPAD_DECK_SIGNING_DIR` can point to it.
Keep personal signing files outside the repository.

## Set up

Open the app and choose **Request Input Monitoring** if shown. Follow
the macOS prompt. The adjacent **Settings** button opens Input Monitoring
directly. Reopen Keypad Deck if macOS asks. Choose
**Open Accessibility** to enable keyboard playback, then **Start Deck**
to capture the keypad. You can save assignments before enabling permissions.
If macOS leaves a stale permission entry after a rebuild, remove the old
entry and add the current app bundle using the plus button.

Choose an external device in the keyboard menu. For a standard USB device,
click **Learn Key** and press a key on that device. Repeat for each key you
want to configure. Use the key-set arrows once you have more than 20
learned keys. On the LogiLink preset, the 18 buttons are already shown.

Select a tile, choose an action, and save it. Standard USB keys with no
assignment on any layout page keep their original behavior. Each device
has its own layout pages. For a device without a USB serial number,
reconnect it to the same USB port to find its saved profile.

- **Shortcut** offers presets for common editing commands and media controls.
  Pick a preset or record a custom chord. A standalone **Fn**, **Control**,
  **Option**, **Command**, or **Shift** preset holds that modifier until you
  release the keypad button. For a single unmodified key or a modifier,
  enable **Toggle Hold**. A quick tap latches it and the next tap releases it.
  Holding for at least 250 ms releases it when you let go. Pausing,
  quitting, or unplugging the receiver releases held keys.
- **Key sequence** captures consecutive keypresses after you click
  **Record Sequence**. For Copy followed by Paste, press Command+C and
  Command+V, then click **Save Assignment**. New steps use a 10 ms hold and
  a 10 ms gap. Under **Timing**, adjust individual steps or use
  **Use Fast Timing for All** to update an existing sequence.
- **Type text** types the exact text you enter into the focused app.
- **Open app** opens or activates the application you select.
- **Run script** runs the entered shell code with zsh in your home directory.
  The status bar shows its exit status.

### Latch overrides

Enable **Toggle Hold** on a shortcut and add a rule under **Overrides while
held**. Choose a keypad trigger, whether to release this latch, and what
to do next. You can run the trigger's usual assignment, run another key's
assignment from the latch's page, or consume the press. Enter the delay
in milliseconds. If several active latches match, the newest one wins.

### App Switcher

Assign **App Switcher** to a keypad button. Press it to open the macOS
Command-Tab switcher and press again to advance. Keypad Enter releases
Command to select the highlighted app. A keypad button assigned a plain
Escape cancels. Outside the switcher, keypad Enter uses its normal
assignment and any configured latch override.

### Layout pages

Use **Add Page** to create a named 18-button layout. The editor can show
one page while the deck uses another. **Activate Page** makes the page
you are editing live. Existing assignments are imported into **Main**.

Assign **Layout Page** to a keypad button to move to the next or previous
page (wrapping at the ends), jump to a named page, or visit one temporarily.
A temporary visit returns after the next assigned action finishes and its
physical key is up. A latched output delays the return until it is released.
**Tap** arms the visit, **While Held** cancels an unused visit on lift,
and **Toggle** lets you cancel an unused visit with a second trigger press.

### SpaceSnap integration

Install and open SpaceSnap separately using the [official instructions](https://github.com/mettlive/SpaceSnap#install).
Grant SpaceSnap Accessibility access. In Keypad Deck, choose a button,
select **SpaceSnap** under **Action**, pick a command, and save. Keypad
Deck uses SpaceSnap's current hotkey settings. SpaceSnap must be running to
switch Spaces, and it tracks the active Space as macOS moves between them.

Closing the editor hides Keypad Deck and leaves the deck active. Reopen
`Keypad Deck.app` from Applications to show the editor again. **Launch at
Login** starts the deck in the background without showing the editor.
To restore normal keypad input, choose **Pause Deck** or **Quit Keypad
Deck**. Assignments are saved locally.

The app listens to the receiver's keyboard interface and uses a temporary,
device-specific macOS mapping to suppress its original key events. A separate
helper cleans up that mapping if the app exits unexpectedly. Existing
third-party mappings for the receiver must be cleared before the deck can
claim it. If needed, unplugging and reconnecting the USB receiver resets its
temporary mapping.

## License

[MIT](LICENSE).
