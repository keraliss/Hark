# Hark

A macOS 14+ menu bar app for dictation in Bengali, English or a mix of both. Built with SwiftUI and AVFoundation.

## Get started

With the Swift 6.2 or newer toolchain installed, run these commands from this directory.

* Run `swift test` for the offline tests.
* Run `Support/build-app` to create `.build/Hark.app`.
* Run `Support/Install-Hark.command` to build, replace the installed Hark in Applications and open it. Finish any pending dictation first. An existing Hark is backed up in .build. Set HARK_SIGN_IDENTITY to a local signing identity to keep permissions stable across builds.

In Settings, download the local model (190 MB) and grant microphone access. To use Gemini instead, turn off **Transcribe on this Mac** and save a Google AI Studio key. The floating mic and menu bar work without Accessibility. Each completed segment replaces the clipboard with the accumulated transcript. Paste once with ⌘V after stopping. macOS may ask for permissions again after a rebuild. This version shares its bundle identifier, history and key with the previous Hark. Quit it before running this app.

Once setup is complete, Hark starts in the menu bar without opening a window or showing a Dock icon. Closing the window keeps the floating microphone and dictation shortcuts available. Click the waveform (microphone while recording) in the menu bar to open Hark, start or stop dictation, or choose **Quit Hark** to exit.

## Local transcription

Hark transcribes on this Mac by default with Whisper small through [whisper.cpp](https://github.com/ggml-org/whisper.cpp). It needs no key or network after the download, uses about 550 MB of memory while loaded, and unloads after five idle minutes. A failed clip stays in History and is never sent to Google. English works well. The stock model often writes Bengali in the wrong script, so use Gemini for Bengali until a fine-tuned model is available.

Run `HARK_TEST_AUDIO=a.wav:b.wav swift test --filter localModel` to print transcripts, timing and memory for 16 kHz mono WAV files.

## Gemini Transcribe Live 1

Live streams 16 kHz mono audio while you speak. It uses the built-in microphone even when a headset is connected, and falls back to the input in Sound settings when the lid is closed or the Mac has no microphone. In Settings, enable **Gemini Transcribe Live 1** and click **Test** to check the connection without sending audio. With local transcription off, Live is the default unless you previously disabled early transcription, chose Flash-Lite first or set a custom model. Turn Live off to compare the previous engine.

Bengali + English hints both languages. Auto-detect leaves language selection to Google. Live uses verbatim transcription, so fillers may remain. Hold the shortcut for a single paste or use continuous mode for insertion at pauses. Long recordings start a new session after nine minutes. Failed segments stay in History as WAV files. Enable **Retry Live failures automatically** to resend failed speech clips to standard Gemini once before delivery. This is off by default because additional requests can incur charges. Quota pauses, explicit rejections and cancellations skip recovery. History still offers manual retry.

Home estimates Live audio input at 25 tokens per second sent from this Mac. The bar compares the last 60 seconds with the published free tier of 50,000 input tokens per minute. Latest groups pauses in one dictation. Today resets at local midnight. Neither includes vocabulary overhead, standard retries or other clients. Google’s last reported input count, when available, is shown separately. Use Project limits for your actual tier.

Bengali + English restores common English technical terms locally after Live transcription. Add a Bengali spelling to Dictionary to keep it unchanged.

Google applies [project quotas](https://aistudio.google.com/docs/rate-limits) and may charge billed projects. Avoid sensitive, personal or confidential audio on the [unpaid service](https://ai.google.dev/gemini-api/terms).

When Google reports a rate limit, exhausted quota or billing issue, Hark pauses new requests, including retries and key tests. Check your project in AI Studio before choosing Resume. This does not upgrade your account. Already submitted requests may still complete. A billed project can charge from the first request, so use an unbilled project for free-only use. The local estimate is not a billing cap.

## Dictate

* Optional Input Monitoring enables passive modifier shortcuts without automatic paste. Hark listens for modifier changes only in this mode and cannot suppress the Globe action.
* Optional automatic paste requires system-wide Accessibility (System & App Protection Override on macOS 27) and event posting. Per-app grants alone keep Hark in copy mode. With automatic paste, focus a text field, hold fn while speaking and release to paste. Settings also offers left Control or left Option.
* If double-Fn also starts Apple Dictation, open System Settings → Keyboard, choose Do Nothing for the Globe key and change the Dictation shortcut. Alternatively, select left Control in Hark.
* Double-tap the shortcut or click the floating black bar for continuous dictation. Tap once or click Stop to finish. Escape cancels pending insertion in automatic paste mode.
* Search History to copy text, retry failed recordings or reveal them in Finder. Dictionary accepts up to 80 spelling hints.

## Data

With local transcription, audio, transcripts and spelling hints stay on this Mac. With Gemini, Google receives dictation audio, language instructions and spelling hints. When pause transcription is enabled, sections can be sent before release. Each section, fallback or retry can count toward quota. Cancellation cannot retract an upload. Flash-Lite is optional.

The key, history of 100 entries and failed recordings are stored in ~/Library/Application Support/Hark. Manual copy replaces the clipboard without reading it. Automatic paste temporarily reads existing clipboard contents to restore them when possible. Text stays on the clipboard if Hark cannot identify a text field. Removing failed entries deletes the associated audio. See LICENSE and NOTICES.md for attribution.

## Beta release preview

GitHub Actions checks main after a push and daily. It only reports a candidate in the job summary. It cannot build, publish, notify users or install anything. Run `node --test Tests/beta-plan.test.mjs` and `node Support/beta-plan.mjs` for a local main snapshot without GitHub labels.

Each first-parent change since the last annotated `vX.Y.Z-beta.N` tag counts once. App changes start at 1 point. The highest matching PR label wins. Use `beta:fix` or `beta:performance` for 2, `beta:feature` for 3, and `beta:transcription` for major speech improvements worth 4. Documentation, CI and test-only changes score zero. At 5 points or 14 days since the oldest pending app change, recommend a beta after a 48-hour cooldown. `beta:critical`, `release` or a manual preview bypass the wait when app changes exist.

For repeat local builds, choose an existing code signing identity from `security find-identity -v -p codesigning` and run `git config --local hark.signingIdentity "IDENTITY"` once. HARK_SIGN_IDENTITY takes precedence. Without one, builds remain ad hoc. Transitioning to a stable identity may require granting permissions again. A certificate-signed installation is checked against its previous designated requirement before replacement.

The planned updater will show release notes and offer Skip Version, Later and Update Now. Downloads and installation will require Update Now, even for critical releases.
