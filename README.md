# M916 Control

M916 Control is an independent, native macOS configuration utility for the **Redragon M916-PRO-4K (2986-G1, PAW3395)**. It runs on Apple silicon and Intel Macs with **macOS 14 or later**.

## Install

### Homebrew

You can install the app with the following command.

```sh
brew install --cask MHD912/m916/m916-control
```

### Download the DMG

Download the latest DMG from [GitHub Releases](../../releases), open it, and drag **M916 Control** into **Applications**.

### Build from source

Follow the [build instructions](#build-and-run) below.

The prebuilt releases are ad-hoc signed and have not been notarized by Apple. When macOS blocks the first launch, open **System Settings → Privacy & Security** and choose **Open Anyway**, then confirm.

To uninstall a manual copy, turn off **Open at login** in the app’s Settings if enabled, quit the app, then move `M916 Control.app` to the Trash. Hold **Command** while double-clicking its Spotlight result to reveal the particular copy in Finder. Homebrew users can run `brew uninstall --cask m916-control`.

For a full cleanup, copy any backups or macros you want to keep from `~/Library/Application Support/M916 Control` before removing the folder. Remove `~/Library/Preferences/local.m916.control.plist` to reset preferences. Remove any remaining entries for the app from **Login Items & Extensions** and **Input Monitoring** in System Settings. The mouse retains its onboard settings.

## App preview

![Sensitivity tab showing DPI stages, indicator effects, tracking, and sensor power](docs/screenshots/sensitivity.png)

| Buttons | Macros |
| --- | --- |
| [![Mouse button assignments](docs/screenshots/buttons.png)](docs/screenshots/buttons.png) | [![Macro library with controls to create or import macros](docs/screenshots/macros.png)](docs/screenshots/macros.png) |

| Receiver | Device |
| --- | --- |
| [![Receiver settings for wireless range and pairing](docs/screenshots/receiver.png)](docs/screenshots/receiver.png) | [![Device connection, firmware versions, and surface calibration](docs/screenshots/device.png)](docs/screenshots/device.png) |

## Build and run

Install Xcode with Swift 6 or later and select its command-line tools. From the repository root, run:

```sh
./scripts/build-app.sh
open 'dist/M916 Control.app'
```

The script builds a universal app and signs it locally. For a native-architecture debug bundle, run `./scripts/build-app.sh debug`.

1. Connect the mouse by USB or plug in its receiver and wake the mouse.
2. If the app requests Input Monitoring, allow **M916 Control** in **System Settings → Privacy & Security → Input Monitoring**, then quit and reopen the app. A locally rebuilt app can need a new grant.
3. Edit settings and click **Apply to Mouse**. The app’s Settings window includes the **Open at login** option.

## Features and compatibility

- Configure DPI stages and indicator colors, polling rate, debounce, tracking and sensor power.
- Remap the five editable buttons. Record macros, assign them to buttons, and import or export Windows macro text files.
- Switch among four onboard profiles and import or export Windows `.bin` profiles.
- Pair the receiver and change its range mode.
- Read device and receiver firmware versions. The app does not update firmware.

Direct USB (`F54D`) and the 4K receiver (`F54F`) were tested on Apple silicon. The standard 2.4 GHz receiver (`F54C`) is covered by simulated tests. Configuration over Bluetooth is unsupported. The 4,000 Hz setting was verified through device readback. Existing X/Y movement records round-trip in profile and macro files, but the tested 4K receiver emitted no pointer movement during macro playback.

## Backups and recovery

Before Apply, the app saves the current profile and device status to `~/Library/Application Support/M916 Control/Backups`. Factory reset first saves all four onboard profiles. To recover a profile, select its slot, import the corresponding `.bin` file, and click **Apply to Mouse**. **Back Up Settings** saves a Windows-compatible profile to a location you choose.

## Contributing

Run the automated tests before opening a pull request. The tests use a simulated HID transport and do not require a mouse.

```sh
swift test
```

- `Sources/M916Core` contains the HID protocol, settings transactions, and Windows file formats. Start here for device or importer changes.
- `Sources/M916App` contains the SwiftUI interface, profile editing, macro recording, and local storage.
- `Tests` covers report framing, file interchange, settings readback, rollback, and app behavior. Add a focused test for protocol or data-format changes.
- `Packaging` contains localization, metadata, and the generated app icon source. UI strings go in the matching localization files.

For a device issue, include the macOS version, connection type, USB product ID if available, and steps to reproduce. For protocol changes, describe the evidence behind new report bytes or field offsets. Keep personal backups, proprietary installers, and raw captures out of issues and pull requests. Hardware write tests should use a profile backup and verify restoration after testing.

[Protocol notes](docs/reverse-engineering.md) · [MIT license](LICENSE)
