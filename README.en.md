<div align="center">

<img src="Resources/OwnClip.png" width="112" height="112" alt="OwnClip logo">

# OwnClip

**A native clipboard tool for the macOS menu bar.**

Find earlier clipboard items, save favorites, paste several items in order, and move Finder files with `⌘X` and `⌘V`.

Free to use, with publicly available source code. Requires macOS 14 or later.

![macOS](https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square&logo=apple)
![Swift](https://img.shields.io/badge/Swift-Native-F05138?style=flat-square&logo=swift&logoColor=white)
![Dependencies](https://img.shields.io/badge/Dependencies-0-307A59?style=flat-square)
[![Release](https://img.shields.io/github/v/release/Poole33/own-clip?style=flat-square)](https://github.com/Poole33/own-clip/releases/latest)

[Download the latest release](https://github.com/Poole33/own-clip/releases/latest) · [Interactive demo (Chinese)](https://poole33.github.io/) · [简体中文](README.md)

[Installation](#installation) · [Features](#features) · [Keyboard shortcuts](#keyboard-shortcuts) · [User guide (Chinese)](docs/usage.md) · [Developer guide (Chinese)](docs/development.md)

</div>

## Installation

OwnClip requires **macOS 14 or later**. Download the DMG for your Mac. Choose `arm64` for Apple silicon (M-series) or `x86_64` for Intel. [GitHub Releases](https://github.com/Poole33/own-clip/releases/latest)

1. Open the DMG, drag `OwnClip.app` into Applications, and launch it from there.
2. Follow OwnClip’s prompts to allow automatic paste in **System Settings → Privacy & Security → Accessibility**. When OwnClip confirms access, choose **Restart Now**.
3. If prompted, allow clipboard access so OwnClip can record history. Enable Input Monitoring if prompted when using Sequential Paste.

> [!NOTE]
> The current installers are self-signed and have not been notarized by Apple. If macOS blocks the first launch, follow the system prompts in **Privacy & Security** to allow it. [Installation help (Chinese)](docs/usage.md#安装)

### Try it

In Notes, copy two snippets separately and leave the cursor in an editable area. Press `⌘⇧V` to open Clipboard History, select the snippet you copied first, and press `Return` to paste it back into Notes.

## Features

The features below reflect the current source code. See [GitHub Releases](https://github.com/Poole33/own-clip/releases/latest) for available installers.

### Clipboard History

Press `⌘⇧V` to open Clipboard History. It supports plain text, rich text (RTF, RTFD, and HTML), links, images, videos, files, and colors. Search by content, filename, source app, or item type. Press `Return` to paste the selected item into the app you were using, or `⌘Return` to paste as plain text.

In Settings, you can show history as a strip along the bottom of the screen or as a floating list.

### Favorites

Select an item in Clipboard History or Sequential Paste and press `⌘F` to save it. Press `⌘⇧F` to open Favorites, or use the clock and bookmark buttons by the search field to switch between History and Favorites. Right-click a favorite to add a note you can search for later.

You can save up to **30 favorites**. They stay available when history expires or you clear it manually.

### Sequential Paste

Press `⌘⇧C` to open Sequential Paste, then copy several items in a row. Put the cursor in the target app and press `⌘V` to paste one item at a time. This works well for filling forms or organizing notes.

Choose **Remove after use** or **Loop**, or reverse the order. To add an item from History or Favorites, right-click it and choose **Add to Sequential Paste**. **Plain text** is on by default. Turn it off to preserve text formatting. When you close Sequential Paste, `⌘V` returns to normal paste.

### Cut files in Finder

Turn on **Finder file cutting** in **Settings → General** and grant Accessibility access if prompted. Select files in Finder, press `⌘X`, then open the destination folder and press `⌘V` to move them. The feature is off by default.

When editing text or a filename, `⌘X` still performs the standard macOS cut action.

## Keyboard shortcuts

| Action | Default shortcut | Where it works |
| --- | --- | --- |
| Open or close Clipboard History | `⌘⇧V` | Global |
| Open or close Favorites | `⌘⇧F` | Global |
| Open Sequential Paste | `⌘⇧C` | Global |
| Save the selected item to Favorites | `⌘F` | History, Sequential Paste |
| Paste the selected item | `Return` | History, Favorites |
| Paste as plain text | `⌘Return` | History, Favorites |
| Paste items 1 through 10 in the current results | `⌘1` through `⌘0` | History, Favorites |
| Paste the next item | `⌘V` | While Sequential Paste is active |
| Close the current window | `Esc` / `⌘W` | OwnClip windows |
| Mark files for moving / Move to the destination | `⌘X` / `⌘V` | When Finder file cutting is enabled |

Customize shortcuts in **Settings → Shortcuts**. `Esc` and `⌘W` remain standard window controls. The interface supports English and Simplified Chinese and follows your system language by default. You can also set OwnClip to launch at login.

## Local storage

Clipboard history and favorites stay on your Mac. Clipboard features work offline and require no account. OwnClip uses GitHub Releases to fetch release information and update packages.

- History and favorites are stored in `~/Library/Application Support/OwnClip`.
- History is kept for **1 day** by default. Choose **1–7 days** or clear it manually in Settings.
- Files copied in Finder, including videos, are stored as references to their originals. Images and videos copied as clipboard data are stored locally. OwnClip lets you know if a referenced file is unavailable.

## In-app updates

Choose **Check for Updates…** from the OwnClip menu bar menu, or click the version number at the bottom left of Settings. When a new version is available, click its version number in the menu or the download button in Settings. For updates that support in-app installation, OwnClip shows download progress and restarts after verifying and installing the update. You can also download a DMG from the release page to update manually. [GitHub Releases](https://github.com/Poole33/own-clip/releases/latest)

## Design principles

I built OwnClip for three things I do every day. I look up something I copied earlier, paste several pieces of information into a form, and move files between Finder folders. I wanted one small menu bar app that made all three easier.

OwnClip uses Swift, AppKit, and SwiftUI, with zero third-party dependencies. Its panels use system materials and selection colors, follow light and dark appearance, and respect the **Reduce transparency** setting.

> If OwnClip ever feels like something macOS already had built in, it’s doing its job.

## Build from source

Install the Xcode Command Line Tools on macOS, then run these commands from the repository root.

```bash
./Tools/setup-signing.sh
./build.sh
```

The signing script sets up a local code-signing certificate and private key in your keychain. macOS may ask you to confirm. Subsequent builds reuse the same signing identity.

The build produces `dist/OwnClip.app`, `dist/OwnClip-<version>-<architecture>.dmg`, and `dist/OwnClip.app.dSYM`. It defaults to your Mac’s architecture. Set `OWNCLIP_ARCH` to `arm64` or `x86_64` to choose a target. Run `./build.sh --app-only` to build the app and debug symbols without a DMG.

Run the regression checks with this command.

```bash
./Tools/smoke-test.sh
```

For the project layout, signing migration, and Developer ID notarization, see the [developer guide (Chinese)](docs/development.md).

## Feedback

For bug reports, include your macOS version, OwnClip version, and steps to reproduce. For feature requests, describe what you’re trying to do and how often you run into the problem. [GitHub Issues](https://github.com/Poole33/own-clip/issues)
