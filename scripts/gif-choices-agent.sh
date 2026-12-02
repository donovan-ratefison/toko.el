#!/bin/sh
# The answers of the fake agent in the GIF docs/choices.gif
# (scripts/gif-choices.el).  It reads the prompt on its standard input.
# The reply "Fast fix, small" gets a short answer.  Another prompt gets
# an answer that asks for a choice.
if grep -q "Fast fix"; then
  printf 'Done. The board opens 3 times faster.\n\nOne query loads all the cards now.'
  exit 0
fi
cat <<'ANSWER'
The board reads each card with its own query: 400 queries for 400 cards.

I found two ways to fix it. Which one do you want?

```toko-choices
- Fast fix, small
- Clean fix, 1 day
- Stop
```
ANSWER
