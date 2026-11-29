#!/bin/sh
# A fake agent for the demo and the tests.  It reads the prompt on its
# standard input and prints an answer in Markdown.  The environment
# variable FAKE_AGENT_DELAY sets the wait in seconds (default 2), and
# FAKE_AGENT_FAIL=1 makes it fail with exit 3.
prompt=$(cat)
first=$(printf '%s\n' "$prompt" | head -n 1)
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
printf '## Plan for "%s"\n\n' "$first"
printf -- '- Read the parts of the card one at a time.\n'
printf -- '- Write a small test first.\n'
printf -- '- Change the code, then run the tests.\n\n'
printf 'The prompt has %s characters.\n' "$(printf '%s' "$prompt" | wc -c | tr -d ' ')"
