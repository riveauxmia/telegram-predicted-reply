# Suggested Reply — press Tab to answer

Typing a short answer is often slower than it should be: "sounds good", "9 works", "see you Sunday". This concept puts a
ready reply into the empty message field of Telegram for macOS:

* **A suggestion appears** in the empty field, in the placeholder's colour, as soon as a new message comes in. While it is
  on its way, the dots of "Write a message..." hop like Telegram's typing indicator.
* **Press Tab** to insert it. The text fills in from left to right, and a small Tab badge shows how many variants there are
  (`1/3 ⇥`).
* **Press Tab again** to switch to the next variant. The letters change one by one.
* **Press Enter** to send it with the usual send animation, or keep typing to edit it first.

Telegram concept for **macOS** (AppKit), built on top of the official sources. The replies are a local demo: a fixed list
for the demo chat, with no server or language model behind it.

| macOS |
|---|
| [Media/macos.mp4](Media/macos.mp4) |

## Repository

| Path | What |
|---|---|
| `macos/Feature/…` | New files, at the same paths as in telegram-macos. Copy the folder over a checkout. |
| `macos/Integration/telegram-macos.patch` | Hooks in existing telegram-macos files (`git apply`). |
| `macos/Demo/seed/` | Demo chat: avatars, a photo, a voice message, a sticker, animated emoji, the wallpaper pattern. |
| `macos/Demo/run.sh` | Launches the concept in an isolated offline profile with the demo chat. |
| `Media/` | The recording of the concept (1920×1920, 60 fps). |

## macOS

| File | What |
|---|---|
| `packages/InputView/Sources/InputView/PredictedReply.swift` | The suggestion in the field: the placeholder-coloured hint with a light sweep, the "thinking" dots, Tab to accept (left-to-right fill with the caret on its edge), Tab to cycle variants (letter-by-letter swap), the `1/3 ⇥` badge and its counter. |
| `packages/ChatUI/Sources/ChatUI/ConceptsPredictedReply.swift` | The launch flag, the demo replies for each incoming message, the link between the chat and the field, emoji in the send animation, and the demo script (next incoming message, reset back to the start). |
| `Telegram-Mac/app/ConceptsPredictedReplySeed.swift` | The demo chat with Mia Carter and the other chats in the list, for the offline profile. |
| `packages/TelegramContext/Sources/TelegramContext/ConceptsDemoClock.swift` | The demo clock: the chat shows 9:41 at launch. |

Hooks in existing files (see the patch):

* `ChatInputView.swift`: connects the chat to the suggestion. `ChatInputTextView.swift`: hosts the suggestion and hides
  the placeholder under it. `UIInputView.swift`: passes Tab to the suggestion; the demo emoji go in as animated custom emoji.
* `ChatTextSendFlight.swift`, `ChatCompactTextFlight.swift`, `ChatController.swift`: the suggestion's badge is cleared
  before the send animation; emoji fly with the text.
* `ChatLoomHistoryModel.swift`: a frame-by-frame scroll used when the demo resets to its start.
* `ChatCompactMediaChrome.swift`, `ChatHeaderBubblesView.swift`, `MainShellLoomLibrary.swift`: the offline demo shows
  messages as sent and hides the "connecting" status.
* `MediaAnimatedStickerView.swift`, `InlineStickerItemLayer.swift`, `LottiePlayer.swift`: the chat sticker and the
  emoji play at 60 fps for the recording.
* `AccountContext.swift`, `OfflineAccountSeed.swift`, `project.pbxproj`: the demo clock, the demo chat seed and the
  new file in the app target.

Base commit: `c364d063a568929a6ad1506c602b9a1d8dbbea6d` (TelegramMessenger/telegram-macos).

```sh
cd telegram-macos
git checkout c364d063a568929a6ad1506c602b9a1d8dbbea6d
cp -R /path/to/this-repo/macos/Feature/ ./
git apply /path/to/this-repo/macos/Integration/telegram-macos.patch
```

Build as usual. Then run the demo:

```sh
/path/to/this-repo/macos/Demo/run.sh /path/to/Telegram.app
```

Open the chat with Mia Carter. To send her next message (a new suggestion appears), run
`notifyutil -p concepts.predicted-reply.incoming`. To return to the start, run `notifyutil -p concepts.predicted-reply.reset`.

Without `TG_CONCEPT_PREDICTED_REPLY=1`, nothing changes: every new branch checks this flag.
