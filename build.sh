#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
DESTINATION="$PWD/Meet Recorder.app"
if [[ ! -s signing/identity.sha1 ]]; then
    print -u2 'Persistent identity missing. Run zsh setup-signing.sh once. Refusing ad-hoc signing.'
    exit 1
fi
SIGNING_IDENTITY="$(tr -d '\n' < signing/identity.sha1)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf -- "$BUILD_DIR"' EXIT
APP="$BUILD_DIR/Meet Recorder.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cat Main.swift App.swift Notes.swift Ask.swift Board.swift API.swift MeetingDetection.swift Settings.swift Theme.swift DocumentFormatter.swift Startup.swift Workstream.swift Integrations.swift > "$BUILD_DIR/main.swift"
xcrun swiftc -swift-version 5 -O -target arm64-apple-macosx15.0 "$BUILD_DIR/main.swift" -o "$BUILD_DIR/MeetRecorder" -framework Cocoa -framework ScreenCaptureKit -framework AVFoundation -framework CoreMedia -framework Security -framework CoreAudio -framework ServiceManagement
# A binary that cannot build its own window is never installed: AppKit swallows that failure at launch.
if ! "$BUILD_DIR/MeetRecorder" --ui-self-test; then
    print -u2 'The workspace window failed to build. The installed app was left as it was.'
    exit 1
fi
if pgrep -x MeetRecorder >/dev/null; then
    print -u2 'Quit Meet Recorder before replacing the app.'
    exit 1
fi
cp "$BUILD_DIR/MeetRecorder" "$APP/Contents/MacOS/MeetRecorder"
cp Info.plist "$APP/Contents/Info.plist"
cp tokens.css "$APP/Contents/Resources/"
cp mom_pipeline.py transcribe_local.py mom.schema.json remote_api.py "$APP/Contents/Resources/"
if [[ -f assets/MeetRecorder.icns ]]; then cp assets/MeetRecorder.icns "$APP/Contents/Resources/"; fi
if [[ -f assets/MeetRecorder-256.png ]]; then cp assets/MeetRecorder-256.png "$APP/Contents/Resources/MeetRecorder.png"; fi
PYTHONDONTWRITEBYTECODE=1 MEET_RUNTIME_DIR="$PWD" MEET_APP_DIR="$APP" .venv/bin/python - <<'PY'
import json,os,shutil
from pathlib import Path
p=Path(os.environ['MEET_RUNTIME_DIR'])
(Path(os.environ['MEET_APP_DIR'])/'Contents/Resources/runtime.json').write_text(json.dumps({
    'python':str(p/'.venv/bin/python'), 'model':str(p/'models/whisper-turbo-q4'),
    'codex':shutil.which('codex') or '', 'ffmpeg':shutil.which('ffmpeg') or ''
},indent=2))
PY
# Nothing may appear inside the bundle after the seal, including Python byte code from a previous run.
find "$APP" -name __pycache__ -prune -exec rm -rf {} +
codesign --force --sign "$SIGNING_IDENTITY" --timestamp=none "$APP"
codesign --verify --strict --verbose=2 "$APP"
codesign --verify -R "=identifier \"local.thaisight.meetrecorder\" and certificate leaf = H\"$SIGNING_IDENTITY\"" "$APP"
# Stage and verify the whole bundle before replacing the installed copy.
if pgrep -x MeetRecorder >/dev/null; then
    print -u2 'Quit Meet Recorder before replacing the app.'; exit 1
fi
if [[ -d "$DESTINATION" ]]; then mv "$DESTINATION" "$BUILD_DIR/previous.app"; fi
if ! mv "$APP" "$DESTINATION"; then
    if [[ -d "$BUILD_DIR/previous.app" ]]; then mv "$BUILD_DIR/previous.app" "$DESTINATION"; fi
    exit 1
fi
printf '%s\n' "$DESTINATION"
