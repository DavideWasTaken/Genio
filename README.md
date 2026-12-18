<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Genio icon">
</p>

<h1 align="center">Genio</h1>

<p align="center">
  <b>A hands-free coach for Ray-Ban Meta glasses.</b><br>
  Press the button on your glasses, say what you're doing, and Genio walks you through it step by step, watching through the camera, checking your progress and speaking up when you're done or about to get it wrong.
</p>

<p align="center">
  <img alt="iOS 18+" src="https://img.shields.io/badge/iOS-18%2B-black">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-SwiftUI-orange">
  <img alt="Meta DAT SDK 1.0" src="https://img.shields.io/badge/Meta%20DAT%20SDK-1.0-blue">
  <img alt="GPT-Live 1.2" src="https://img.shields.io/badge/GPT--Live-1.2-14866D">
  <img alt="Gemini Live" src="https://img.shields.io/badge/Gemini-Live-4285F4">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-green">
</p>

---

## What it does

- **One button.** Press the capture button on your glasses: GENIO wakes up and you just talk ("I'm making coffee with a moka pot", "help me assemble this shelf"). Say "Genio stop" to put it to sleep. The task is saved, even if you close the app, so the next press picks up where you left off.
- **A natural conversation.** Genio uses GPT-Live 1.2 by default. You can switch to [Gemini Live](https://ai.google.dev/gemini-api/docs/live-api) in Settings. Talk through the glasses and let Genio turn on the camera when it needs to see.
- **Step by step.** The model proposes a plan of 3 to 12 short steps. Genio's task engine validates it and guides you one step at a time. Say "done", "back", "new task", or ask "which screw?" or "is this right?".
- **It checks your work.** A step moves on when you say so, or when the camera shows it done *consistently*. A separate Gemini vision coach can check progress every few seconds and flag mistakes. It's included with Gemini Live and optional with GPT-Live.
- **It looks closely.** With the Gemini coach enabled, Genio can take a sharper photo to read a label or inspect a small part.
- **It remembers.** Say "new task" to set the current task aside. "Let's pick up the bookshelf" resumes it at the step you left. Tell Genio "I'm left-handed" and it can remember that in later conversations. See [Privacy](#privacy) for what the selected provider receives.
- **Web search.** Gemini uses Google Search. GPT-Live can delegate questions about current facts and model manuals to GPT-6 Luna with web search.
- **A quiet screen.** The phone shows only what matters: GENIO's state, the glasses and, during a task, its name. The steps, like the rest of the conversation, happen in your ears.
- **English and Italian.** The app's screens follow your iPhone's language; the voice language is set in the app.
- **Your credentials.** Gemini works directly with your API key. GPT-Live uses a [private session broker](server/README.md) so the OpenAI API key stays on your server.

## How it works

```mermaid
flowchart LR
  G["Ray-Ban Meta<br/>camera · button · mic · speakers"] -- "DAT SDK: camera, button" --> A["Genio<br/>iPhone app"]
  G <-- "Bluetooth HFP: mic in, voice out" --> A
  A <-- "WebSocket: audio 16 kHz in, 24 kHz out,<br/>JPEG ≤ 1 fps, function calls" --> L["Gemini Live<br/>gemini-3.8-live"]
  A <-- "HTTPS: session setup" --> B["Private broker"]
  B <-- "session offer / answer" --> O["OpenAI<br/>GPT-Live 1.2"]
  A <-- "WebRTC: audio, H.264 video, events" --> O
  A -- "frame + step, opt-in for GPT-Live" --> C["Vision coach<br/>Gemini flash (REST)"]
  L -- "propose plan / completion / revision" --> T["TaskEngine<br/>(source of truth)"]
  O <-- "app tools and results" --> T
  C -- "verdict + evidence" --> T
  T -- "accepted / refused, events" --> L
```

- **GlassesManager**: the DAT SDK session, the camera stream (only the latest frame is kept) and the capture button.
- **LiveConversationEngine** runs the selected session. Gemini uses a WebSocket with PCM audio and JPEG frames. GPT-Live uses WebRTC with native microphone capture, send-only H.264 video from the glasses and a data channel for events and tools.
- **AudioManager** tracks which microphone iOS selected and handles standby, hardware tests and Gemini audio.
- **TaskEngine** (in `Packages/GenioCore`) checks proposals from both providers through `TaskTools`. Only the engine changes a task and saves it to disk.
- **CoachEngine**: the periodic vision coach, separate from the conversation, on its own Gemini model.

More in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). Next on the roadmap: a bridge to Claude Code and Codex on your computer, designed in [docs/BRIDGE-DESIGN.md](docs/BRIDGE-DESIGN.md).

## Requirements

- A Mac with **Xcode 26.4+** and an iPhone on **iOS 18+**
- **Ray-Ban Meta** glasses with up-to-date software, paired with the iPhone as a Bluetooth audio device, and the **Meta AI** app with **Developer Mode** on (Meta AI → Settings → App Info → tap the version number 5 times → Developer Mode)
- For **GPT-Live 1.2**, a [private HTTPS session broker](server/README.md) with an OpenAI project key and a separate app token. You can use GPT-Live without a Gemini key.
- For **Gemini Live** or optional Gemini visual checks, a [Gemini API key](https://aistudio.google.com/apikey).

## Build and run

```bash
brew install xcodegen
git clone https://github.com/DavideWasTaken/Genio.git
cd Genio
cp Config/Local.xcconfig.example Config/Local.xcconfig   # then put your Team ID and a bundle id in it
xcodegen generate
open Genio.xcodeproj
```

Pick your iPhone in Xcode and press **Run**. Your Team ID is in Xcode → Settings → Accounts. A free Apple account works; the app then lasts 7 days on the phone before you reinstall it. `Config/Local.xcconfig` is git-ignored.

In the app:

1. **Link with Meta AI**: Meta AI opens to approve Genio.
2. **Connect glasses**: wear them and approve the camera in Meta AI. *Button* turns green; *Camera* stays off until Genio needs to see.
3. Open **Settings → Live provider** with the call off. Genio selects **GPT-Live 1.2** unless you already saved a provider choice. Updating the app preserves that choice.
   - For **GPT-Live 1.2**, follow [the server setup](server/README.md) first. Open **Session server**, enter your full HTTPS endpoint (e.g. `https://genio.example.org/api/session`) and paste `GENIO_SESSION_TOKEN` into **Private app token**. Tap **Save**. Never enter your OpenAI API key on the phone. Changing the address requires entering the token again.
   - **Use Gemini for visual checks** is off by default with GPT-Live. Turn it on and add a Gemini key only if you want the separate coach and close-up photos.
   - To use **Gemini Live** for conversations, select it, open **Gemini API key**, paste your key, tap **Save** and pick a voice.
4. Choose **Voice language** and the **Glasses** button press. Run **Test audio and camera** to check the Bluetooth route.
5. Press the button on your glasses and say what you're doing. GPT-Live has no start or stop chime.

## Tests

The Swift package tests both live protocols, the task engine, tools and media pacing. It uses scripted WebSocket and WebRTC sessions without a network connection.

```bash
cd Packages/GenioCore
swift test
```

Run `node --test` from `server/` for the broker tests. Both providers need [physical iPhone and glasses tests](docs/HARDWARE-TEST-CHECKLIST.md), especially WebRTC audio routing, video and background calls.

## Talking to Genio

There are no fixed commands: talk as you would to a person. These work in English and Italian:

| | English | Italiano |
| --- | --- | --- |
| Start a task | "help me fix the coffee machine" | "aiutami a pulire il filtro" |
| Next step | "done", "next" | "fatto", "avanti" |
| Previous step | "go back" | "torna indietro" |
| Start over | "new task" | "nuovo compito" |
| Pick up an earlier task | "let's pick up the bookshelf" | "riprendiamo la libreria" |
| Remember something | "remember I'm left-handed" | "ricordati che sono mancino" |
| Switch off | "Genio stop" | "Genio stop", "basta Genio" |
| Questions | "which screw?", "is this right?", "I can't find the button" | "quale vite?", "è giusto così?", "non trovo il pulsante" |
| Read something small | "what does the label say?", "what model is this?" | "cosa c'è scritto qui?", "che modello è?" |

"Done", "back" and "new task" only count if the microphone transcript shows you said them. You can also end the call using the iPhone's call controls.

## Cost

Gemini Live is billed per token of audio, video and text (see [ai.google.dev/pricing](https://ai.google.dev/pricing)); while a step is in progress, the vision coach adds one small image request every few seconds and Genio sends a short "is the step done?" check to Gemini Live every 10 s of silence. A close look is one more image request, with a full-resolution photo. Settings → *Log* shows the session's tokens as Gemini reports them while GENIO is on.

GPT-Live sessions, delegated requests and web searches can incur OpenAI charges. Check your project's usage. The GPT-Live session counter in **Settings → Log** shows connected seconds only. Opting into Gemini visual checks adds separate Gemini requests.

## Status and caveats

Genio is an early, personal project. Things to know:

- **Not a safety device.** Warnings are best effort and cautious; Genio can miss things or be wrong.
- **Personal prototype authentication.** The app uses your Gemini API key directly from the phone. That is fine for your own builds; a public release should mint short-lived [ephemeral tokens](https://ai.google.dev/gemini-api/docs/live-api/ephemeral-tokens) on a small backend instead of shipping or storing long-lived keys.
- **Bluetooth audio while the camera streams** must be checked on your hardware: some glasses or firmware may move audio between profiles while DAT streams video. The audio test in Settings and the on-screen microphone indicator show what iOS really uses.
- **Inputs is experimental** in DAT SDK 1.0: fine for development and beta builds, not yet allowed in App Store releases. That's why Genio is built and installed from source.
- **The glasses' own software must be current.** An older DAT component on the glasses refuses the session (`datAppOnTheGlassesUpdateRequired`); Genio shows an update button.
- **Button to start, voice to stop.** While the camera streams (GENIO on), the glasses keep the capture button for their own photo and video actions and do not pass the press to the app. So the button starts GENIO, and "Genio stop" (or hanging up the "Genio" call in the Dynamic Island) switches it off.
- **Battery.** The glasses' camera starts off. Genio can turn it on for a task and turns it off when the task ends.
- **In the background.** A GENIO session runs as a call (CallKit): iOS only lets an app switch the microphone on from the background during a call, so the glasses' button can start GENIO with the phone in a pocket. You see "Genio" as a call in the Dynamic Island; hanging up there switches GENIO off. With GENIO on, Genio keeps working with the screen locked. With GENIO off and the glasses connected, Genio keeps a silent audio session open (mixed with your music) so iOS does not suspend it and the glasses' button still works; it costs a little phone battery. iOS can still end the app (low memory, force-quit); the task is saved either way.
- **Sessions.** Gemini Live can reconnect and resume a session. GPT-Live has no automatic reconnection. After a drop, start a new call to continue the saved task.

## Privacy

Genio saves tasks and remembered facts on the phone. The selected live provider receives microphone audio, camera images when enabled, task and memory context and tool results. The same saved context can follow you when you change providers. The on-screen *Log* stays on the phone unless you share it.

- **Gemini Live** connects directly to Google. The Gemini key stays in the iPhone keychain between calls.
- **GPT-Live** sends the app token, WebRTC session offer and language to your [broker](server/README.md) over HTTPS. Audio, video and data-channel events travel directly between your phone and OpenAI. Genio stores the endpoint and private app token together in the iPhone keychain.
- **Optional Gemini checks during GPT-Live** also send images, task details and close-up questions to Google. The result goes back to the conversation. With this switch off, GPT-Live can still see the glasses' live video.

## Project layout

| File | What it does |
| --- | --- |
| `Genio/GlassesManager.swift` | DAT SDK: registration, device session, camera (latest frame, off-main JPEG, close-look photo), button |
| `Genio/LiveConversationEngine.swift` | Live session, media, transcripts and function calls |
| `Genio/LiveProvider.swift` | Provider selection, visual checks and broker configuration |
| `Genio/LiveRTCTransport.swift` | GPT-Live peer connection, WebRTC audio, glasses video and data channel |
| [`server/`](server/README.md) | Private HTTPS session setup for GPT-Live |
| `Genio/AudioManager.swift` | Audio session and engine: HFP two-way audio, echo cancellation, playback, route checks |
| `Genio/CoachEngine.swift` | The periodic vision coach |
| `Genio/GenioController.swift` | GENIO on/off, wiring, task events |
| `Genio/CallSession.swift` | GENIO sessions as CallKit calls, so the microphone can start from the background |
| `Genio/Keychain.swift` | Gemini and broker credentials in the iPhone keychain |
| `Genio/Voice.swift` | Chimes, and the iOS voice for lines Gemini cannot say (no key, no connection) |
| `Genio/ContentView.swift` · `SettingsView.swift` · `Theme.swift` | SwiftUI screens, audio and camera tests |
| `Genio/Localizable.xcstrings` | Italian translation of the UI |
| `Packages/GenioCore/Sources/GenioCore/Task` | `TaskEngine`, `CompletionVerifier`, `GenioTask`, memory (`MemorySummary`), persistence |
| `Packages/GenioCore/Sources/GenioCore/Live` | `GeminiLiveSession`, `GPTLiveProtocol`, `TaskTools`, instructions, `VoiceStop`, `StepCheckPolicy`, `RemarkDelivery` |
| `Packages/GenioCore/Sources/GenioCore/Coach` | `GeminiVisionCoach` and `GeminiCloseLook` (REST), model selection |
| `Packages/GenioCore/Sources/GenioCore/Media` | `FramePacer`, PCM helpers, `Sharpness` |
| `tools/make_icon.py` | Draws the app icon |

## Credits

- Built on the [Meta Wearables Device Access Toolkit](https://github.com/facebook/meta-wearables-dat-ios). Using it means agreeing to the [Meta Wearables Developer Terms](https://wearables.developer.meta.com/terms) and [Acceptable Use Policy](https://wearables.developer.meta.com/acceptable-use-policy).
- Conversation, voice and vision by [Google Gemini](https://ai.google.dev) and [OpenAI](https://openai.com).
- Inspired by [VisionClaw](https://github.com/Intent-Lab/VisionClaw) (no code from it is used).

Genio is an independent project with no affiliation with or endorsement from Meta, Ray-Ban, Google or OpenAI.

## License

[MIT](LICENSE)
