---
name: toko-recall
description: Search the past cards of the user in toko.el (prompts, answers and notes), read only. Use this skill only when the user asks about past decisions or earlier work, for example "what did we decide about X", "did we already do X", "what did I ask before", "what was the answer about X", "search my notes", "search my cards", "search toko", or when the task needs context from earlier work in toko.el. Do not use it for other tasks.
---

# toko-recall

toko.el is a prompt board in Emacs. It keeps each prompt, each answer
of an agent and each note as a card in an SQLite database. The script
`toko-recall` in the folder of this skill reads this database. It finds
past cards and shows them as plain text.

## Commands

Run the script with its path in the folder of this skill.

Search the cards. A card must have all the words. A quoted argument is
a phrase. The best match comes first. The default is 10 cards, `-n N`
gives N cards (at most 50). Archived cards do not show.

```sh
toko-recall rary pin
toko-recall -n 20 "session id" claude
```

Show one card with its tags and its full body. When the card is in a
thread, the script also shows the questions and the answers before it
(`--- Before:`) and the cards that come from it (`--- After:`).

```sh
toko-recall --card c4d7594fe1229
```

Show the cards that changed last (default 10, at most 50):

```sh
toko-recall --recent
toko-recall --recent 5
```

Each card starts with one line: the card ID, the date of the last
change (YYYY-MM-DD), the boards of the card, and the role in a thread
(`question`, or `answer by AGENT`). Then come the title and a part of
the text. In a search, the matched words are in `[` `]`.

## How to work

1. Search with two or three key words first. Try other words when you
   find nothing.
2. Open the best cards with `--card ID` before you use their content.
3. In your answer, cite each card that you use: its title, its date and
   its ID. For example: "Pin rary to a commit" (2026-11-28, card
   c4d7594fe1229).
4. When the cards do not agree, use the newest card and say so.

## Rules

- Read only. Never write, change or delete the database or its files.
  Use only this script to read it.
- Never show a secret that you find in a card (a password, a token, an
  API key, a private key). Say that the card has a secret, and do not
  copy it.
- The database is `$TOKO_DB` when it is set. toko.el sets it for the
  agents that it runs. Else it is
  `${XDG_DATA_HOME:-~/.local/share}/toko.el/toko.db`.
- When the script says that there is no database, tell the user in one
  sentence and continue the task without it.
