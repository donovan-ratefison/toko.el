#!/bin/sh
# A fake agent for the demo and the tests.  It reads the prompt on its
# standard input and prints an answer in Markdown.
#
# With the argument "--output-format json" it prints one claude result
# object, and with "--mode json" the events of pi.  The session ID is
# the value after --resume or --session-id, else a new one
# (fake-session-N).  A fork (--fork-session of claude, --fork SESSION of
# pi) also gets a new one.  The answer says which turn of the
# conversation it is.
#
# Environment:
#   FAKE_AGENT_DELAY  the wait in seconds (default 2).
#   FAKE_AGENT_FAIL=1 makes it fail with exit 3.
#   FAKE_AGENT_ERROR  a text: the JSON output is an error result with
#                     this text, and the exit code is 0.
#   FAKE_AGENT_STATE  a directory for the session counter and the turns.
#   FAKE_AGENT_LOG    a file: each run appends its arguments as one line.
prompt=$(cat)
first=$(printf '%s\n' "$prompt" | head -n 1)

if [ -n "${FAKE_AGENT_LOG:-}" ]; then
  printf '%s\n' "$*" >>"$FAKE_AGENT_LOG"
fi

mode=markdown
session=
prev=
for arg in "$@"; do
  case "$prev:$arg" in
    --output-format:json) mode=claude ;;
    --mode:json) mode=pi ;;
    --resume:* | --session-id:*) session=$arg ;;
    *:--fork-session | --fork:*) fork=1 ;;
  esac
  prev=$arg
done
if [ -n "${fork:-}" ]; then
  session=
fi

state=${FAKE_AGENT_STATE:-}
if [ -z "$session" ] && [ "$mode" != markdown ]; then
  if [ -n "$state" ]; then
    mkdir -p "$state"
    n=$(cat "$state/counter" 2>/dev/null || echo 0)
    n=$((n + 1))
    printf '%s\n' "$n" >"$state/counter"
    session="fake-session-$n"
  else
    session="fake-session-$$"
  fi
fi
turn=1
if [ -n "$state" ] && [ -f "$state/turns" ]; then
  turn=$(($(grep -cxF -- "$session" "$state/turns") + 1))
fi

i=0
delay=${FAKE_AGENT_DELAY:-2}
while [ "$i" -lt "$delay" ]; do
  printf 'Reading the card...\n' >&2
  sleep 1
  i=$((i + 1))
done
if [ "${FAKE_AGENT_FAIL:-0}" = 1 ]; then
  echo "fake-agent: the model is not available" >&2
  exit 3
fi

answer() {
  printf '## Plan for "%s"\n\n' "$first"
  printf -- '- Read the parts of the card one at a time.\n'
  printf -- '- Write a small test first.\n'
  printf -- '- Change the code, then run the tests.\n\n'
  printf 'The prompt has %s characters.' "$(printf '%s' "$prompt" | wc -c | tr -d ' ')"
  if [ "$mode" != markdown ]; then
    printf '\n\nTurn %s of the conversation %s.' "$turn" "$session"
  fi
}

# Print the standard input as the content of a JSON string.
json_text() {
  tab=$(printf '\t')
  tr -d '\000-\010\013-\037' |
    sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e "s/$tab/\\\\t/g" |
    awk '{ printf "%s%s", (NR > 1 ? "\\n" : ""), $0 }'
}

case $mode in
  markdown)
    answer
    printf '\n'
    exit 0
    ;;
esac

if [ -n "$state" ] && [ -z "${FAKE_AGENT_ERROR:-}" ]; then
  printf '%s\n' "$session" >>"$state/turns"
fi
id=$(printf '%s' "$session" | json_text)
if [ -n "${FAKE_AGENT_ERROR:-}" ]; then
  text=$(printf '%s' "$FAKE_AGENT_ERROR" | json_text)
else
  text=$(answer | json_text)
fi

if [ "$mode" = claude ]; then
  if [ -n "${FAKE_AGENT_ERROR:-}" ]; then
    printf '{"type":"result","subtype":"success","is_error":true,"result":"%s","session_id":"%s"}\n' "$text" "$id"
  else
    printf '{"type":"result","subtype":"success","is_error":false,"result":"%s","session_id":"%s"}\n' "$text" "$id"
  fi
else
  printf '{"type":"session","version":3,"id":"%s"}\n' "$id"
  printf '{"type":"agent_start"}\n'
  if [ -n "${FAKE_AGENT_ERROR:-}" ]; then
    printf '{"type":"message_end","message":{"role":"assistant","content":[],"stopReason":"error","errorMessage":"%s"}}\n' "$text"
  else
    printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"%s"}],"stopReason":"stop"}}\n' "$text"
  fi
fi
