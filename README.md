# tahiry

tahiry is a card workspace for Emacs. You write cards (Org or Markdown
text with tags), you put them on boards, you find them again in a
library with a full text search, and you send a card to a command line
agent. The answer comes back as a new card, linked to the first one.

tahiry is a client of [rary](https://github.com/donovan-ratefison/rary),
a node canvas for Emacs. The boards, the card editor, the images in
cards and the live nodes come from rary. The name is Malagasy for
"store, archive".

![The Inbox board of the demo](docs/board.png)

## Requirements

- Emacs 32 built with the canvas image type (see the rary README).
- rary with its module `rary-core` built (`make build` in rary, or
  `M-x rary-build-module`).
- SQLite with FTS5 in Emacs (`sqlite-available-p`). The usual builds
  have it.
- For agents: `claude` or `pi` on the `PATH`, or any program that
  reads a prompt on its standard input (see [Agents](#agents)).

## Quick start

From the checkout, with rary in `/home/donovan/dev/rary` (or set
`RARY=/path/to/rary`):

| Command | What it does |
|---|---|
| `make demo` | Opens a clean Emacs with a demo database in a new temporary directory: two boards, cards with tags, a card on both boards, a group, an image in a card and an answer card. Your data does not change. Select a card and press `a` to send it to the demo agent (a small script). |
| `make test` | Runs the ERT tests. Each test uses a new temporary database. |
| `make check` | Compiles with warnings as errors, runs the tests and looks for the em dash character. |
| `make shots` | Plays the demo on a private X server (Xvfb) and writes screenshots and the video `agent-flow.mp4` in `out/`. |

The rules compile the Lisp files of rary in `out/elc`, through links to
the sources. Nothing is written in the rary repository.

In your Emacs:

```elisp
(add-to-list 'load-path "/path/to/rary")
(add-to-list 'load-path "/path/to/tahiry")
(require 'tahiry)
```

Then `M-x tahiry`.

## Boards

`M-x tahiry` opens the last board, or the board "Inbox" at the first
run. A board is a rary board: all keys and mouse actions of rary work.
Each change goes to the database 0.4 seconds after the last change, in
one transaction (`tahiry-save-delay`): text, title, position, size,
color, edges, groups, appearance and background. The view is saved
when you change the board, when you kill its buffer and when Emacs
exits.

- `n` (or a double click on the background) adds a new card.
- `RET` opens the editor of the card. A save of the editor saves the
  card and keeps the old text in the history.
- The same card can be on several boards. An edit shows on all boards.
- A paste or a duplicate on the same board makes a copy of the card. A
  paste on another board puts the same card there.
- A delete on the board removes the card from the board only. The card
  stays in the library. An empty new card ("New card" with no text)
  goes when it leaves its last board.

| Key | Command | Action |
|---|---|---|
| `b` | `tahiry-switch-board` | Show another board, or make a new one ("New board..."). |
| `s`, `/` | `tahiry-library` | Show the library. |
| `j` | `tahiry-find` | Find a card by its title, with completion, and show it on the board. |
| `t` | `tahiry-set-tags` | Set the tags of the selected card. |
| `a` | `tahiry-send-to-agent` | Send the selected card to an agent. |
| `h` | `tahiry-history` | Show the old texts of the selected card, the newest first. |

Other commands: `tahiry-rename-board`, `tahiry-delete-board` (it asks
first; the cards stay in the library), `tahiry-set-board-directory`
(the directory of the agents of the board).

The action bar of a card (rest the pointer on a card) has Edit, Send to
agent, Tags, Insert image, Color and Delete. The context menu of a card
adds Send to agent..., Tags... and History.

## Library

`s` or `/` on a board (or `M-x tahiry-library`) shows the buffer
`*tahiry library*` in a side window at the right. It shows all cards
that are not archived, the last updated first.

![The library with a search](docs/library.png)

| Key | Action |
|---|---|
| `s`, `/` | Search. The list changes at each key. Each word finds the words that start with it, in the title, the text and the tags. The Match column shows the matches. |
| `t` | Show only the cards with one tag. An empty tag shows all cards. |
| `c` | Clear the search and the tag. |
| `RET` | Put the card at the center of the current board, or show it when it is there. |
| `o` | Open the editor of the card (put it on the board first when it is not there). |
| `a` | Archive the card, or bring it back. |
| `A` | Show or hide the archived cards. |
| `g` | Read the cards again. |
| `S` | Sort by the column at point (a key of `tabulated-list-mode`). |

## Tags

A card has tags like an Org heading: `:prompt:code:`. `t` reads them
with completion of the existing tags (a comma between two tags). A tag
has letters, digits and `_@#%-`. The card shows its tags on its last
line, dim, as `#prompt  #code`. The option `tahiry-tag-colors` gives a
color to a tag:

```elisp
(setq tahiry-tag-colors '(("todo" . "#d9480f") ("prompt" . "#2f6fed")))
```

## Agents

`a` on a card (or Send to agent in its menu or its action bar) runs an
agent with the card text as the prompt: the title, an empty line, then
the text.

1. A live node of rary shows the output next to the card, with a `flow`
   edge. Its title is the state: `claude: running`.
2. When the program exits with 0, its standard output becomes a new
   card "Answer: TITLE" (Markdown, `tahiry-agent-answer-format`), at
   the place of the live node, with an edge from the question card. The
   label of the edge is the agent name. The live node goes.
3. When the program fails, the live node stays. Its title shows the
   exit code, and it shows the error output. Run again (context menu or
   action bar) runs the agent again. Stop the agent (context menu)
   stops a run. A delete of the live node stops the run too.

![A failed run keeps its live node](docs/agent-failed.png)

The option `tahiry-agents` is an alist `(NAME PROGRAM ARG...)`. Its
default has `claude -p` and `pi -p` when these programs are on the
`PATH`:

```elisp
(setq tahiry-agents '(("claude" "claude" "-p")
                      ("pi" "pi" "-p")
                      ("aider" "aider" "--message-file" "/dev/stdin" "--yes")))
```

Safety rules:

- The program runs without a shell (`make-process` with a list). The
  card text goes to its standard input, never into a command line.
- The first run of a command in a directory in a session asks first.
  The question shows the exact command and the directory.
- The directory is an option of the board
  (`tahiry-set-board-directory`). The default is `~/`.
- Nothing runs when a board opens: the live nodes of the agents are not
  saved.
- A card text can contain anything. An agent like `claude -p` can read
  and change files in its directory. Choose the directory of a board
  with care.

## Where the data lives

- `tahiry-directory` (default `~/.local/share/tahiry/`, or
  `$XDG_DATA_HOME/tahiry/`) has the database `tahiry.db` and the
  directory `assets/` for the images that you insert or paste in cards.
- The database has the tables `cards` (with an FTS5 index that triggers
  keep in sync), `history` (the last 50 old texts of each card),
  `boards`, `placements` (a card or a group on a board, with its box)
  and `edges`. `PRAGMA user_version` is the schema version: a new
  version of tahiry adds steps, and refuses a database of a newer
  version.
- All SQL uses bound parameters. A search text is a list of quoted
  words for FTS5: no search can be an SQL or FTS5 command.

## Limits

- The live node of a failed run lives only in the session. A board that
  you open again does not show it.
- An answer card is 480 units high at most (`tahiry-agent-answer-max-height`):
  a longer answer is cut on the board. `C-c C-f` fits the height.
- The tags show on the last line of a card: a card that is too short
  cuts them. `C-c C-f` fits the height.
- The library shows 500 cards at most for one search.
- The z-order of all nodes of a board is written at each save.
- `tahiry-find` reads the titles of all cards that are not archived.
- There is no import from Toko or from other tools.
- rary cuts the action bar at 6 buttons, and gives 6 to a card. tahiry
  replaces Copy and Duplicate by Send and Tags with an advice on a
  private function of rary (`rary-actions--buttons`). The assets
  directory of a board also uses a private variable of rary
  (`rary-image--temp`).
- Only GNU/Linux was tested.

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).
