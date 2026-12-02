#!/bin/sh
# A fake agent for the demo and the tests.  It reads the prompt on its
# standard input and prints an answer in Markdown.
#
# With the argument "--output-format stream-json" it prints the stream
# of claude (an init object, text deltas, two tool uses and a result
# with the cost and the usage), and with "--mode json" the events of pi
# (text deltas, two tool executions and the final message with its
# usage).  The deltas come over the time of FAKE_AGENT_DELAY.  The session ID is
# the value after --resume or --session-id, else a new one
# (fake-session-N).  A fork (--fork-session of claude, --fork SESSION of
# pi) also gets a new one.  The answer says which turn of the
# conversation it is.
#
# Environment:
#   FAKE_AGENT_DELAY  the wait in seconds (default 2).  The JSON modes
#                     write their answer over this time.
#   FAKE_AGENT_FAIL=1 makes it fail with exit 3.
#   FAKE_AGENT_ERROR  a text: the JSON output is an error result with
#                     this text, and the exit code is 0.
#   FAKE_AGENT_STATE  a directory for the session counter and the turns.
#   FAKE_AGENT_LOG    a file: each run appends its arguments as one line.
#   FAKE_AGENT_HOOK   a program: it gets the prompt on its standard input
#                     and runs in the folder of the agent.  A non-empty
#                     output is the answer.
prompt=$(cat)
custom=
if [ -n "${FAKE_AGENT_HOOK:-}" ]; then
  custom=$(printf '%s\n' "$prompt" | "$FAKE_AGENT_HOOK")
fi
first=$(printf '%s\n' "$prompt" | head -n 1)

if [ -n "${FAKE_AGENT_LOG:-}" ]; then
  printf '%s\n' "$*" >>"$FAKE_AGENT_LOG"
fi

mode=markdown
session=
prev=
for arg in "$@"; do
  case "$prev:$arg" in
    --output-format:stream-json) mode=claude ;;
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

delay=${FAKE_AGENT_DELAY:-2}
if [ "$mode" = markdown ] || [ "${FAKE_AGENT_FAIL:-0}" = 1 ]; then
  i=0
  while [ "$i" -lt "$delay" ]; do
    printf 'Reading the card...\n' >&2
    sleep 1
    i=$((i + 1))
  done
fi
if [ "${FAKE_AGENT_FAIL:-0}" = 1 ]; then
  echo "fake-agent: the model is not available" >&2
  exit 3
fi

answer() {
  if [ -n "$custom" ]; then
    printf '%s' "$custom"
    return
  fi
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

# The answer in about 8 deltas over $delay seconds: one delta per line.
pause() {
  if [ "$delay" -gt 0 ]; then
    sleep "$(awk -v d="$delay" 'BEGIN { printf "%.2f", d / 8 }')"
  fi
}

# Print the deltas of the answer: claude stream events, or pi updates.
deltas() {
  answer | while IFS= read -r line || [ -n "$line" ]; do
    delta=$(printf '%s\n' "$line" | json_text)
    if [ "$mode" = claude ]; then
      printf '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"%s\\n"}},"session_id":"%s"}\n' "$delta" "$id"
    else
      printf '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","contentIndex":0,"delta":"%s\\n"}}\n' "$delta"
    fi
    pause
  done
}

if [ "$mode" = claude ]; then
  printf '{"type":"system","subtype":"init","session_id":"%s","model":"claude-fake-1","tools":["Read","Bash"]}\n' "$id"
  if [ -z "${FAKE_AGENT_ERROR:-}" ]; then
    printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"/tmp/project/src/parser.el"}}]},"session_id":"%s"}\n' "$id"
    pause
    printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t2","name":"Bash","input":{"command":"make test"}}]},"session_id":"%s"}\n' "$id"
    pause
    printf '{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}},"session_id":"%s"}\n' "$id"
    deltas
    printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"%s"}]},"session_id":"%s"}\n' "$text" "$id"
    printf '{"type":"result","subtype":"success","is_error":false,"duration_ms":38400,"num_turns":3,"result":"%s","session_id":"%s","total_cost_usd":0.0412,"usage":{"input_tokens":9800,"output_tokens":2300,"cache_creation_input_tokens":1200,"cache_read_input_tokens":40000}}\n' "$text" "$id"
  else
    printf '{"type":"result","subtype":"success","is_error":true,"result":"%s","session_id":"%s"}\n' "$text" "$id"
  fi
else
  printf '{"type":"session","version":3,"id":"%s"}\n' "$id"
  printf '{"type":"agent_start"}\n'
  if [ -n "${FAKE_AGENT_ERROR:-}" ]; then
    printf '{"type":"message_end","message":{"role":"assistant","content":[],"stopReason":"error","errorMessage":"%s"}}\n' "$text"
  else
    printf '{"type":"tool_execution_start","toolCallId":"c1","toolName":"read","args":{"path":"src/parser.el"}}\n'
    printf '{"type":"tool_execution_end","toolCallId":"c1","toolName":"read","result":{"content":[]},"isError":false}\n'
    printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"toolCall","id":"c1","name":"read"}],"model":"fake-pi-1","usage":{"input":1000,"output":200,"cacheRead":500,"cacheWrite":0,"totalTokens":1700,"cost":{"total":0.002}},"stopReason":"toolUse"}}\n'
    pause
    printf '{"type":"tool_execution_start","toolCallId":"c2","toolName":"bash","args":{"command":"make test"}}\n'
    printf '{"type":"tool_execution_end","toolCallId":"c2","toolName":"bash","result":{"content":[]},"isError":false}\n'
    pause
    printf '{"type":"message_update","assistantMessageEvent":{"type":"text_start","contentIndex":0}}\n'
    deltas
    printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"%s"}],"model":"fake-pi-1","usage":{"input":1500,"output":300,"cacheRead":800,"cacheWrite":100,"totalTokens":2700,"cost":{"total":0.003}},"stopReason":"stop"}}\n' "$text"
  fi
fi
