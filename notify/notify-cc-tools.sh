#!/bin/bash
# Claude Code hook → CC Tools HTTP bridge
# Reads JSON from stdin, posts to the CC Tools app on localhost.
#
# Port resolution: reads ~/.config/cc-tools/port (written by the app),
# falls back to 18765 (the default).
set -euo pipefail

INPUT=$(cat 2>/dev/null) || exit 0
EVENT=$(printf '%s' "$INPUT" | jq -er '.hook_event_name // empty' 2>/dev/null) || exit 0

case "$EVENT" in
  Stop)             ENDPOINT="/hook/stop" ;;
  Notification)     ENDPOINT="/hook/notification" ;;
  StopFailure)      ENDPOINT="/hook/stopfailure" ;;
  UserPromptSubmit) ENDPOINT="/hook/userpromptsubmit" ;;
  *)                exit 0 ;;
esac

PORT_FILE="${CC_TOOLS_PORT_FILE:-$HOME/.config/cc-tools/port}"
PORT=18765
if [ -f "$PORT_FILE" ] && [ -r "$PORT_FILE" ]; then
  CANDIDATE=$(tr -d '[:space:]' < "$PORT_FILE")
  if [[ "$CANDIDATE" =~ ^[0-9]{1,5}$ ]] && (( 10#$CANDIDATE > 0 && 10#$CANDIDATE <= 65535 )); then
    PORT=$((10#$CANDIDATE))
  fi
fi

curl -s -o /dev/null -X POST "http://127.0.0.1:${PORT}${ENDPOINT}" \
  --noproxy '*' --connect-timeout 1 --max-time 2 \
  -H "Content-Type: application/json" \
  --data-binary "$INPUT" >/dev/null 2>&1 &

exit 0
