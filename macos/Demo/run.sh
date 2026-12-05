#!/bin/bash
# Launches the concept in an isolated offline profile with the demo chat (your own account is not touched).
#   macos/Demo/run.sh /path/to/Telegram.app
# Then open the chat with Mia Carter and send her next message from another terminal:
#   notifyutil -p concepts.predicted-reply.incoming
# Back to the starting chat:
#   notifyutil -p concepts.predicted-reply.reset
APP="${1:?path to the built Telegram.app}"
SEED="$(cd "$(dirname "$0")" && pwd)/seed"
TG_ISOLATED_PROFILE=predicted-reply-demo \
TG_OFFLINE_SEED="$SEED" \
TG_CONCEPT_PREDICTED_REPLY=1 \
TG_CONCEPT_PREDICTED_REPLY_DELAY=1.3 \
"$APP/Contents/MacOS/Telegram" -AppleLanguages '(en)'
