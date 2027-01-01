<div align="center">
  <img src="Resources/AppIcon-Readme.png" width="96" height="96" alt="TextLens app icon">
  <h1>TextLens</h1>
  <p><strong>Fast, offline screen OCR for macOS.</strong></p>
  <p>Press a shortcut, drag over text, and paste. Copy text from screenshots, scanned PDFs, and paused videos.</p>
  <p><a href="#install"><strong>Install with Homebrew</strong></a> · <a href="https://github.com/MRZ07/TextLens/releases/latest">Download for Mac</a> · <a href="#quick-start">Quick start</a></p>
  <p>Requires macOS 14 Sonoma or later and an Apple silicon Mac.</p>
</div>

![TextLens selects the word TEST on screen and copies it so it can be pasted on a new line in TextEdit](Resources/TextLens-Workflow.gif)

## Install

**Homebrew**

```sh
brew tap MRZ07/textlens https://github.com/MRZ07/TextLens
brew trust --cask MRZ07/textlens/textlens
brew install --cask MRZ07/textlens/textlens
```

**Direct download**

Download the signed and notarized ZIP, unzip it, and drag **TextLens.app** to **Applications**. [Download the latest release](https://github.com/MRZ07/TextLens/releases/latest).

## Quick start

1. Open **TextLens** from Applications. The panel shows the current capture above your history. Reopen it anytime from **Open TextLens** in the menu bar.
2. Press <kbd>⌘</kbd><kbd>⌥</kbd><kbd>⇧</kbd><kbd>T</kbd> and drag around the text. On first use, allow screen recording if macOS asks.
3. Paste the recognized text with <kbd>⌘</kbd><kbd>V</kbd>.

| To do this | Use |
| --- | --- |
| Capture a region and keep its line breaks | <kbd>⌘</kbd><kbd>⌥</kbd><kbd>⇧</kbd><kbd>T</kbd> |
| Copy a region as one line | <kbd>⌘</kbd><kbd>⌥</kbd><kbd>⇧</kbd><kbd>L</kbd> |
| Copy text from a saved screenshot or photo | Menu bar → **Read Text from Image…** |
| Cancel the current capture | **Cancel Capture** in the TextLens panel or menu bar |
| Search and copy previous captures | **Capture History** in the TextLens panel |

Change either shortcut in **Settings → Shortcuts**. If automatic copying is off, use **Copy Text** in Capture History.

## Recognition and privacy

- **Offline OCR.** Apple Vision reads text on your Mac. TextLens discards temporary screenshots and keeps the 100 most recent text captures locally. Clear them at any time in **Settings → History**.
- **Multiple languages.** TextLens detects the language automatically by default. Use **Settings → Capture** to choose a language, use your system language, or enable spelling correction.
- **First capture.** TextLens loads Apple Vision in the background using a generated “TextLens” sample. The first capture may take longer while macOS prepares the model.
- **Small text and tight selections.** Accurate mode enlarges shallow selections and adjusts contrast before reading them. Clear lines usually need only one pass. Fast mode tries a quicker pass for supported languages and switches to Accurate when a result is uncertain.
- **Screen recording access.** Check or manage permission in **Settings → General**. If macOS asks, reopen TextLens after granting access. You can read saved images without screen recording permission.
- **Notifications and startup.** Manage text previews, sound, and launch at login in **Settings → General**. Text previews can appear on the Lock Screen.

## Feedback

If TextLens saves you time, give it a star on GitHub to help others find it. [Star TextLens](https://github.com/MRZ07/TextLens) · [Report an issue](https://github.com/MRZ07/TextLens/issues).

## Update or build from source

Homebrew updates run when you ask for them.

```sh
brew update
brew upgrade --cask MRZ07/textlens/textlens
```

To test and build a local app with Xcode and Swift:

```sh
swift test
./scripts/build-app.sh
open dist/TextLens.app
```

## Publish a release

Use `scripts/publish.sh` for every release. Set the next version in [VERSION](VERSION) and commit it with the app changes on `main`. Use a Mac with Xcode, a **Developer ID Application** identity, the `TextLensNotary` keychain profile, and an authenticated GitHub CLI with write access to this repository.

```sh
./scripts/publish.sh /path/to/release-notes.md
```

Omit the notes path to use GitHub-generated notes. The script runs the test suite, signs and notarizes the app, sets the Homebrew cask version and SHA-256, and creates a tagged GitHub release. It verifies the public ZIP before pushing the cask to `main`. If interrupted, rerun the same command from the same checkout.

After publishing, run the Homebrew update commands above to verify the upgrade on a Mac with the previous version installed.

## Credits

TextLens was inspired by TRex and is independently developed. [TRex by amebalabs](https://github.com/amebalabs/TRex). Global shortcuts use [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts).

There is currently no license file. Public visibility does not grant permission to reuse or redistribute the code or icon.
