# Hark

A macOS 14+ menu bar app for dictation in Bengali, English or a mix of both. Built with SwiftUI and AVFoundation.

## Get started

With the Swift 6.2 or newer toolchain installed, run these commands from this directory.

* Run `swift test` for the offline tests.
* Run `Support/build-app` to create `.build/Hark.app`.
* Run `Support/Install-Hark.command` to build, replace the installed Hark in Applications and open it. Finish any pending dictation first. An existing Hark is backed up in .build. Set HARK_SIGN_IDENTITY to a local signing identity to keep permissions stable across builds.

In Settings, save a Google AI Studio key and grant microphone and Accessibility access. macOS may ask for permissions again after a rebuild. This version shares its bundle identifier, history and key with the previous Hark. Quit it before running this app.

Once setup is complete, Hark starts in the menu bar without opening a window or showing a Dock icon. Closing the window keeps the floating microphone and dictation shortcuts available. Click the waveform (microphone while recording) in the menu bar to open Hark, start or stop dictation, or choose **Quit Hark** to exit.

## Dictate

* Focus a text field, hold fn while speaking and release to paste. Settings also offers left Control or left Option.
* Double-tap the shortcut or click the floating black bar for continuous dictation. Tap once or click Stop to finish. Escape cancels pending insertion.
* Search History to copy text, retry failed recordings or reveal them in Finder. Dictionary accepts up to 80 spelling hints.

## Data

Google Gemini receives dictation audio, language instructions, spelling hints and the foreground app name. When pause transcription is enabled, sections can be sent before release. Each section, fallback or retry can count toward quota. Cancellation cannot retract an upload. Flash-Lite is optional.

The key, history of 100 entries and failed recordings are stored in ~/Library/Application Support/Hark. Hark uses the clipboard for paste. Text stays on the clipboard if Hark cannot identify a text field. Removing failed entries deletes the associated audio. See LICENSE and NOTICES.md for attribution.
