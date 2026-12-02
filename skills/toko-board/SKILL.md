---
name: toko-board
description: Add cards to the toko.el board of the user from an agent run of toko.el. Use this skill when the user asks you to make a plan on the board, to split a task into steps or cards, to put notes or cards on the board, or to give steps to agents. Also use it when you find a bug outside your task: add a card with the tag bug, and do not fix the bug. Use it only in an agent run of toko.el (the variable TOKO_CARD is set).
---

# toko-board

toko.el is a prompt board in Emacs. The user sent you a card of the
board. The script `toko-card` in the folder of this skill adds new
cards to that board, under the card of the user, with an arrow from it.
The user reads the cards, changes them, then sends them to agents.

## Variables

toko.el sets these variables for your run. The script uses them.

| Variable | Value |
|----------|-------|
| `TOKO_CARD` | The ID of the card that the user sent you. |
| `TOKO_AGENT` | Your agent name in toko.el. |
| `TOKO_AGENTS` | The names of all the agents, with `,` between them. |
| `EMACS_SOCKET_NAME` | The socket of the Emacs of the user. |

When the script says "toko-card works only in an agent run of
toko.el", tell the user in one sentence and give the plan as text in
your answer.

## Commands

Run the script with its path in the folder of this skill.

Add a card. The body comes on the standard input. The script prints
the ID of the new card.

```sh
toko-card add --title "Add the parser test" --tags agent-pi,test <<'EOF'
File: test/parser-test.el.
Add a test for an empty input.
Expected result: the test passes.
Test command: make test
EOF
```

- `--title` is required: 1 to 200 characters.
- `--tags` is optional: at most 5 tags, with `,` between them.
- `--from ID` puts the card under the card ID. The default is
  `$TOKO_CARD`. The card ID must be on the board of `$TOKO_CARD`.
- The body is optional (at most 20000 characters). Without a body,
  use `< /dev/null`.

Add an arrow from one card to another card of the board of
`$TOKO_CARD`:

```sh
toko-card link c4d7594fe1229 c2ce541483cdf
```

Show the names of the agents:

```sh
toko-card agents
```

## Agent tags

The tag of an agent is `agent-` and the agent name in lower case, with
`-` in place of a space. Get the names with `toko-card agents`. For
example, the agent `pi` has the tag `agent-pi`, and the agent `claude`
has the tag `agent-claude`. The user selects the cards and uses Send
each: toko.el sends each card to the agent of its tag.

## Example: a plan of 3 steps

```sh
toko-card agents
toko-card add --title "1. Add a failing test for the empty input" --tags agent-pi <<'EOF'
File: test/parser-test.el.
Add a test: (parser-parse "") returns nil.
Expected result: the new test fails, the other tests pass.
Test command: make test
EOF
toko-card add --title "2. Return nil for an empty input" --tags agent-claude <<'EOF'
File: parser.el, function parser-parse.
Return nil when the input is empty.
Expected result: all tests pass.
Test command: make test
EOF
toko-card add --title "3. Add the change to the README" --tags agent-pi <<'EOF'
File: README.md, section Parser.
Add one sentence: an empty input gives nil.
Expected result: the README has the sentence.
Test command: grep -n "empty input" README.md
EOF
```

## Rules

1. Write each step so that an agent can do it without the other steps:
   the files, the expected result and the test command.
2. Add at most 8 cards for one plan.
3. When you find a bug outside your task, add a card with the tag
   `bug`: the file, what is wrong, how to see it. Do not fix it.
4. Never put a secret (a password, a token, a key) in a card.
5. After the cards, end your answer with a short list of the card
   titles. Tell the user to select the cards and use Send each (key
   `E` on the board).
