# Sources
Hark is MIT licensed. It is a fork of **[OsmoDive](https://github.com/shreyvaughn/osmodive)** (MIT), changed a great deal since: Gemini speech for Bengali and mixed Bengali-English, Wispr Flow-style dictation, dictation history, and a new name. OsmoDive's license is in `LICENSE`.

OsmoDive itself builds on four MIT projects. Their license files are in `Support/` and ship inside the app.
- **[OpenSkydive by nafisfaysal](https://github.com/nafisfaysal/OpenSkydive)**: `Sources/Dive/Speech/` (copied and trimmed).
- **[OpenSkydive by Nexting](https://github.com/Nexting-ai/open-skydive)**: ideas in `Screen.swift` and `Input.swift` (check again before a click, tagged events, stop when the owner takes over).
- **[Freefall](https://github.com/walidboulanouar/freefall)**: command grammar in `Router.swift`, rules in `Safety.swift` (rewritten in Swift). Picture size and quality in `Glimpse.swift`. Ideas for the ChatGPT plan connection in `CodexSession.swift`.
- **[Opensky](https://github.com/saadkamal/opensky)**: spoken clean-up and follow-up scroll in `Router.swift` (rewritten in Swift). Ideas for the ChatGPT plan connection in `CodexSession.swift`.

Local speech recognition uses [whisper.cpp](https://github.com/ggml-org/whisper.cpp) (MIT, `Support/LICENSE.whisper`) and OpenAI's Whisper small model (MIT), which the app downloads from Hugging Face.

With local transcription off, speech is transcribed by Google Gemini through the user's own API key. Google's terms apply.

Hark is an independent project. It is not made or approved by OpenAI, Anthropic, Google or Apple, or by the OsmoDive authors.
