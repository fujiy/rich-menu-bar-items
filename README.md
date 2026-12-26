# Rich Menu Bar Items

Show the time, battery level, volume, CPU and GPU usage, memory usage, disk activity, and network traffic in the macOS menu bar. Customize how each widget looks on the built-in display and external displays independently.

**Built-in display**

![Two-row menu bar with network speed, Codex usage, RAM, GPU and CPU history, battery power, volume, and date and time](widget-preview.png)

**External display**

![Single-row menu bar with Wi-Fi, Codex, RAM, GPU and CPU temperatures, battery, volume, and time](widget-preview-external.png)

## Build and run

Build the app from source on your Mac. This project does not publish prebuilt binaries.

### Requirements

- macOS 15 or later. The app has been tested on Apple silicon with macOS 27.3 and Swift 6.4.4.
- Xcode or Command Line Tools with a Swift 6 compiler and the macOS 15 SDK or later. To install Command Line Tools, run `xcode-select --install` in Terminal.

Clone the repository or choose **Code → Download ZIP** on GitHub and extract the archive. In Terminal, change to the directory containing the Makefile and run the following commands.

```sh
make
open "Rich Menu Bar Items.app"
```

You can also run `make run` to build and launch the app in one step. The build uses ad hoc signing for local use. You don't need any third-party packages or an Apple Developer account.

## Settings and updates

- **Customize widgets.** Right-click any widget in the menu bar to open Settings. Use the switches in the sidebar to show or hide widgets. Drag widgets to reorder them.
- **Launch at login.** Quit the app, move it to a permanent location such as `/Applications`, and open it from there. Turn on **General → Launch at login**. If macOS asks for approval, follow the instructions in Settings.
- **Update the app.** Quit the app and run `make -B` from the latest source directory. If you moved the app, replace the copy in that location with the new build. Reopen it and check its permissions and login item status.

## Permissions and data

- **Wi-Fi and Bluetooth.** The app uses Location Services to show nearby Wi-Fi network names and Bluetooth permission to connect to or disconnect from paired devices. Bluetooth power controls and SMC sensor readings rely on private interfaces and may be unavailable on some Mac models or macOS versions.
- **Battery history.** The app imports battery history from `pmset` logs and stores it in `~/Library/Application Support/Rich Menu Bar Items/BatteryHistory.json`.
- **Codex.** The Codex widget is off by default. When enabled, it looks for the Codex CLI in `ChatGPT.app`, `Codex.app`, `/opt/homebrew/bin`, and `/usr/local/bin`, in that order. It uses your signed-in CLI session to fetch usage limits, typically every five minutes.

## Development

`Sources/` contains the Swift source files. `Resources/` contains English and Japanese localization files.

Run `make test` to compile and run the checks using `Tests/main.swift` in place of the app's entry point. The test executable and module cache go in `.build/`.

## License

[MIT License](LICENSE)
