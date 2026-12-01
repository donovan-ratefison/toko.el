# Changelog

All notable changes to toko.el are in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.0] - 2026-11-30

The first release: Toko in Emacs, on rary boards.

### Install

- `scripts/install.sh --deps` installs toko.el in one command: rary at
  the pinned commit of `RARY_REF`, Emacs with canvas, the rary module,
  `config.mk` and a self test.
- `make run` opens a clean Emacs on your data, `make demo` on a demo
  database in a temporary directory.
- The frame of `make run` and `make demo` is clean: no menu bar, tool
  bar or scroll bars, the title "toko.el", 85 percent of the screen and
  a 12 pixel border in the color of the board.
- A GitHub CI runs the install and `make check`.

### Cards and boards

- Cards in SQLite: Org or Markdown text, title, tags, color, with a
  full text search (FTS5).
- Boards are rary boards. Each change goes to the database in one
  transaction, 0.4 seconds after the last change.
- The same card can be on several boards. An edit shows on all boards.
- A board has no Emacs chrome: no mode line, no fringes and no scroll
  bars.
- The text of the cards uses the proportional face `toko-card`
  (`variable-pitch`); code stays monospace. A board of an older version
  fits its cards to the new font once.
- Confirmations of actions show as toasts at the bottom of a visible
  board, else in the echo area.
- The board title shows the name and the number of cards. The boards
  panel (`b`) opens, makes, renames and searches boards.
- The look of a board (`B`): appearance, background color, pattern and a
  default look for new boards.
- The action bar of a card: Edit, Send, Copy text, Copy image, one
  button for the kind of the card, and More with all the actions.
- Copy text (`w`) and Copy image (`W`) of a card to the clipboard.
- The library (`s`, `/`): all cards, a search at each key, a tag
  filter, the place of a card on the board.
- `toko-find` (`j`) finds a card by its title.

### Capture

- `toko-capture` makes a card from the region or from a capture buffer,
  on the board Inbox, without a change to your windows.
- A region of code becomes a code block with a link to its file and
  line.
- `toko-send-region` captures and sends to an agent.
- `toko-capture-org-target` makes a card from an org-capture template.

### Agents

- Send a card to claude, pi or any program that reads a prompt on its
  standard input. A live node shows the run. The answer comes back as
  a new card, linked to the question.
- claude runs in stream-json mode and pi in its JSON mode: the live
  node shows the answer as it comes, with one short line for each tool
  use ("Read parser.el", "Ran make test").
- The live node shows the agent, the model and the time of the run
  (`[running 0:42] claude · opus`), with a soft pulse. The command and
  the error output are not in the node any more.
- Show details (action bar and context menu of a live node) shows the
  command, the directory, the conversation, the status, the error
  output and the output of a run.
- The answer card pops in and its edge draws itself from the question.
  On a visible board, a toast "claude answered" with Show replaces the
  echo area message.
- The footer of an answer card gives the model, the duration, the
  tokens and the cost of the answer (`opus · 38 s · 12k tokens ·
  $0.04`). The database keeps these statistics.
- A send continues the conversation of
  the agent, or of the answer that the card replies to. A fork copies
  the session.
- The context of a send: This card, Last exchange or Whole chain.
- Models per agent, custom models, presets (permissions, effort, pi
  tools) and extra arguments, remembered per agent.
- Agents added in toko (Add an agent... or `toko-agent-add`), kept in
  the database.
- Reply on an answer card adds a follow-up in the same conversation.
- A failed run keeps its live node with a red tint, the title "claude
  could not answer", one sentence about the error, Run again and Show
  details, and a toast with Details.
- Desktop notifications of the answers and the failures.
- Safety: no shell, the card text on the standard input only, a
  question before the first run of a command and before each
  dangerous preset.
- After a restart, the queued and scheduled sends with a dangerous
  preset (Skip all) wait for one question: keep them or remove them.

### Queue

- One send at a time per agent, with a strict queue for each agent.
- The queue survives a restart of Emacs.
- Send later: an Org time, saved in the database, with timers that come
  back at the next start.
- The running and queued sends in the mode line and in `toko-runs`
  (`R`), the scheduled sends in `toko-scheduled` (`S`).

### Threads

- `toko-thread` (`v`) shows the thread of a card as a chat, with the
  answer as it comes.
- Reply, fork and export to Markdown or Org from the thread buffer.
- `toko-threads` (`V`) lists the threads.

### History

- A save of a card keeps the old text: the last 50 texts.
- `toko-history` (`h`) lists the versions with their size and line
  changes, and views, diffs, ediffs, compares two marked versions and
  restores a version.

### Tags and stacks

- Tags with a color, a style (the slots and the 10 presets of Toko), an
  order and a favorite mark, in the tag list (`#`).
- The legend of a board shows a dot of the tag color and the style of
  each tag, and selects the cards of a tag.
- Stacks (`K`): Collapse chain folds a chain of cards into one node
  with Show Last, First or None, the list of its cards, expand, and
  growth by the answers and the replies.
- Arrows to and from a stack are saved. Expand puts a card whose place
  is taken at the nearest free place.
- A scheduled or queued send of a card that a stack hides runs, and its
  answer joins the stack.
- A Together send, a queued or scheduled send and Run again run when one
  or more stacks hide cards of the send: each stack expands for the
  start and collapses again. The answer gets an arrow from each card,
  also from a card that a stack hides.

### Archive

- `DEL` archives the selected cards and keeps their place. A toast
  gives Undo.
- `H` shows the archived cards of a board, faded. `U` and Restore bring
  them back.
- Archive done cards archives the cards with the tag done.

### Import

- `toko-import` reads a JSON export of the Toko app: boards, cards,
  tags and their styles, placements, frames, links, images, old texts
  and agent answers, in one transaction.
- A second import of the same file makes no duplicates.

### Panels and dialogs

- The Send dialog shows all the choices of a send: agent, model,
  options, time, context, the prompt and the command line.
- The Send dialog sends 2 or more selected cards Together (one prompt)
  or One per card.
- Text fields in the panels: Custom model, Extra arguments, Send at,
  board names, custom colors and filters, with the error under the
  field.
- The minibuffer edit of a field without a label shows the name of its
  value: "Custom model: ", "Send at: ", "Search boards: ", "Filter tags: ".
- The welcome panel at the first run and with `?`.

### Fixed

- A late mouse release on a board no longer says "Mark set" or yanks
  the primary selection.
- View thread and the other buttons of the action bar that open a
  buffer in another window no longer fail with "Not a rary board"
  (issue #1).
- A collapsed stack stays collapsed until you expand it: a reply in the
  thread buffer to a card that the stack hides joins the stack, an
  import into an open board shows its stacks, and Edit in the library
  opens a hidden card.

[0.1.0]: https://github.com/donovan-ratefison/toko.el/releases/tag/v0.1.0
