# toko.el manual

This manual is the full reference of toko.el: each feature, key, command and option.
For a short overview, see the [README](../README.md).

## Contents

- [What it does](#what-it-does)
- [Agents that work with your board](../README.md#agents-that-work-with-your-board)
- [Install](#install)
- [First steps](#first-steps)
- [Help and the first run](#help-and-the-first-run)
- [Boards](#boards)
- [Command palette](#command-palette)
- [Archive](#archive)
- [Board look](#board-look)
- [Card format](#card-format)
- [Copy text and Copy image](#copy-text-and-copy-image)
- [Paste an image](#paste-an-image)
- [Library](#library)
- [Tags](#tags)
- [Capture](#capture)
- [Agents](#agents)
- [Agent skills](#agent-skills)
- [Threads](#threads)
- [Stacks](#stacks)
- [Reminders](#reminders)
- [History](#history)
- [Works with Emacs](#works-with-emacs)
  - [Links to cards](#links-to-cards)
  - [The board as text](#the-board-as-text)
  - [Search the board](#search-the-board)
  - [Bookmarks](#bookmarks)
  - [Project boards](#project-boards)
  - [Completion](#completion)
  - [The thread view](#the-thread-view)
  - [Capture from the web browser](#capture-from-the-web-browser)
  - [Calendar and Org agenda](#calendar-and-org-agenda)
  - [Markdown mode](#markdown-mode)
- [Export and import a board](#export-and-import-a-board)
- [Import from Toko](#import-from-toko)
- [Where the data lives](#where-the-data-lives)
- [Limits](#limits)
- [Development](#development)
- [License](#license)

## What it does

- **Your agents, on a board.** toko.el runs the agent program that you
  already use (`claude -p`, `pi -p` or another program), with your login
  and your settings, in the project directory that you choose. toko.el
  needs no API key.
- **Watch the answer come.** The live node of a send shows the answer
  of claude or pi as it streams, one short line for each tool use
  ("Read parser.el", "Ran make test") and the time of the run. The
  answer card shows the model, the duration, the tokens and the cost of
  the answer in its footer.
- **Conversations that continue.** A send resumes the session of the
  agent (`--resume` for claude, `--session-id` for pi). Reply on an
  answer card, or read the whole exchange as a chat in the thread view,
  with Fork and an export to Markdown or Org.
- **Control before each send.** The Send dialog sets the agent, the
  model, the context (this card, the last exchange or the whole chain),
  the permissions of claude (Ask, Plan, Accept edits, Skip all) and the time of
  the send (now, in 1 hour, at a time you give).
- **A queue for each agent.** An agent runs one send at a time. The
  other sends wait in order, also after a restart of Emacs. The Tasks
  panel lets you edit, reorder, send now or cancel a planned send. A
  notification tells you when an answer comes.
- **Prompts that you keep.** Cards are Org or Markdown text with tags,
  a full text search and a history. You capture a region from any
  buffer, fold a finished conversation into a stack, and archive what
  you do not need. The data is in one SQLite file.
- **Tags that you can see.** Each tag has a color and a style (the 10
  presets of Toko). The tag panel opens next to a card of the tag, and
  the card shows each change at once.
- **One key for all.** `C-k` shows the command palette: type a few
  letters to run an action, send to an agent, open a board or find a
  card.

toko.el is a client of [rary](https://github.com/donovan-ratefison/rary),
a node canvas for Emacs. The boards, the card editor, the images in
cards, the panels and the live nodes come from rary. The package prefix
is `toko-`. Status: experimental. toko.el needs a development build of
Emacs 32 with the canvas image type: the install script builds one.

## Install

toko.el needs Emacs 32 with the canvas image type and
[rary](https://github.com/donovan-ratefison/rary) with its Rust module.
toko.el uses rary features that are newer than the last rary release, so
it pins a rary commit: the file `RARY_REF` has its hash.

On Debian or Ubuntu, one command installs all of it:

```sh
git clone https://github.com/donovan-ratefison/toko.el.git
cd toko.el
scripts/install.sh --deps
```

The script:

1. Clones rary at the commit of `RARY_REF` into `../rary`, next to
   toko.el. When `../rary` exists, it uses it as it is and gives a
   warning when it is not at that commit.
2. Runs the install script of rary: it installs the missing packages
   (`--deps`, with `sudo apt-get`), builds Emacs with canvas into
   `~/.local/opt/emacs-canvas` (about 20 minutes, once), builds the rary
   module and runs the rary self test.
3. Writes `config.mk` with the paths of Emacs and rary. `make` reads it.
4. Runs a self test: it makes the demo boards in batch, in a temporary
   directory.

| Option | What it does |
|---|---|
| `--deps` | Installs the missing Debian or Ubuntu packages with apt. Without it, the script names the packages and stops. |
| `--emacs PATH` | Uses this Emacs with canvas and does not build one. |
| `--rary DIR` | Uses this rary checkout as it is. |

You need Rust 1.92 or later (`cargo` on the `PATH` or in
`~/.cargo/bin`). The rary script gives the `rustup` command when it
finds no `cargo`.

For agents: `claude` or `pi` on the `PATH`, or any program that reads a
prompt on its standard input (see [Agents](#agents)).

In your own Emacs, after the install:

```elisp
(add-to-list 'load-path "/path/to/rary")
(add-to-list 'load-path "/path/to/toko.el")
(require 'toko)
```

Then `M-x toko`.

## First steps

1. `make run` opens a clean Emacs on your data, with the board Inbox
   (`M-x toko` in your own Emacs). The frame has no menu bar, tool bar
   or scroll bars, the title "toko.el" and 85 percent of the screen.
   The first run shows the welcome panel. When the package
   markdown-mode is installed in your Emacs, `make run` activates it
   (and no other package): the Markdown cards open in markdown-mode.
   `make demo` opens a demo database in a temporary directory in place
   of your data.
2. `n` (or a double click on the background) adds a card and opens its
   editor. Write the title on the first line, then the text. `C-c C-c`
   saves the card.
3. In any buffer, select a region and press `C-c n` (`make run` binds
   it, see [Capture](#capture)): the region becomes a card on the board
   Inbox.
4. Select a card and press `a`. The Send dialog shows the agents and
   their options. `RET` sends. A live node shows the answer as it
   comes, then the answer card pops in with an arrow from the card and
   its cost in its footer.
5. Reply in the action bar of the answer adds a follow-up card. `a` on
   it continues the same conversation.
6. `DEL` archives the selected cards. Undo in the toast (or `C-/`)
   brings them back.
7. `s` or `/` shows the library panel: type to search all cards, then
   `RET` puts the first match on the board. `C-k` shows the command
   palette. `?` shows the help.

## Help and the first run

The first `M-x toko` on a new database (no card yet) shows the welcome
panel once: what toko.el is, the first keys, and the buttons Open the
guide (this file, read only), Agent guide
([docs/agents-guide.md](agents-guide.md), read only), Import...
(see [Export and import a board](#export-and-import-a-board)) and Close. The row "Open the agent guide" of the command palette
(`M-x toko-agent-guide`) also shows the agent guide. `?` on a
board, the help button (a question mark) at the top right of the
board, or `M-x toko-help` shows it again. The logo of toko is at the
top of the panel: put the pointer on it to light the fire. The keys are in two columns,
Cards and Boards and search, so the panel is low and wide. Each key
comes from the keymap of the board. The key list shows the key of
`toko-capture` when you bound one (`make run` binds
`C-c n`), else `M-x toko-capture`.

![The welcome panel: a short text, the keys of the cards at the left and the keys of the boards and the search at the right](welcome.png)

A board without cards shows "This board is empty", with the keys `n`
(new card), the capture key and `?` (help). The text goes when the
first card comes.

## Boards

![The Inbox board of the demo: the board title with its number of cards, the toolbar, cards with tag styles, an answer of an agent, an image and the minimap at the bottom right](board.png)

`M-x toko` opens the last board, or the board "Inbox" at the first
run. A board is a rary board: all keys and mouse actions of rary work.
Each change goes to the database 0.4 seconds after the last change, in
one transaction (`toko-save-delay`): text, title, position, size,
color, edges, groups, colors and background. The view is saved
when you change the board, when you kill its buffer and when Emacs
exits.

A board looks like an app, not like an Emacs buffer. It has no mode
line, no fringes and no scroll bars: the title pill gives the name of
the board and its number of cards. The thread and the history buffers
have no mode line either. The queue buffer keeps its mode line. When
the frame has an internal border (the frame of `make run` and
`make demo` has 12 pixels), the border gets the background color of
the board, also after a change of the board look.

A confirmation of an action shows as a toast at the bottom of the
board: "Copied the text of ...", "Card restored", "New boards get
this look", and the others. When no window shows the board (for
example after a capture from another buffer), the echo area shows it.
Errors stay in the echo area.

The text of the cards uses the face `toko-card`. It inherits from
`variable-pitch`: customize `toko-card` (`M-x customize-face`) for
another family or height. Code on the cards stays monospace. In the
clean Emacs of `make run` and `make demo`, when `variable-pitch` has
no installed family, it gets the first installed family of "Inter",
"Noto Sans", "Cantarell" and "DejaVu Sans". Your own Emacs
configuration does not change.

A board that you made with an older version of toko.el fits its cards
to the new font once, at its first open. A card that had the height of
its text gets the height of its text in the new font. A card that you
resized keeps its height. This fit is not an undo step.

- `n` (or a double click on the background) adds a new card and opens
  its editor at once, at the last place that you chose: floating,
  at the right side or at the bottom. A floating editor opens next to
  the card when there is room, so that the card stays in view. Cards
  that toko adds (answers, import, capture, plan) open no editor.
- The first line of the editor of a card is its title, in bold; the
  other lines are its text. A new card starts with an empty first
  line and the placeholder "Title". A save gives the card the first
  line as title, without its Org `*` or Markdown `#`, and the next
  lines as text, without an empty line after the title. An empty
  first line keeps the title. A save without a change changes
  nothing. `C-x C-s` saves and keeps the editor open, with its title
  line.
- `RET` opens the editor of the card. A save of the editor saves the
  card and keeps the old text in the history.
- The editor saves by itself. One second after your last key
  (`toko-edit-autosave-delay`, default 1.0), the card gets the title
  and the text of the editor. The editor stays open, and point does
  not move. Set the option to nil to stop the automatic save. The
  editor of a card of a stack saves by itself too.
- One edit keeps one version in the history: the text of the card
  before the edit. The edit starts when the editor opens and ends when
  it closes. The automatic saves and `C-x C-s` of the same edit add no
  other version (see [History](#history)).
- Cancel (`C-c C-k`) undoes the edit. When the title or the text of
  the card changed after the open of the editor, it asks "Undo the
  changes of this edit?". Yes puts back the title and the text of the
  open, as one undo step of the board, and closes the editor. No keeps
  the editor open. When the card did not change, Cancel closes the
  editor. It asks "Drop the changes of this node?" first when the
  editor has text that is not saved yet. Cancel never shows the Send
  dialog.
- Send in the header line
  of the editor (`C-c C-x S`, `toko-edit-send`) saves the card, closes
  the editor and shows the Send dialog of the card.
- The editor of a card has the look of a card: the text has the sans
  family of `variable-pitch`, the tables, the code and the Org metadata
  (keywords, drawers, dates) keep `fixed-pitch`, and the headings have
  the sizes of the headings of a card in the ink color of the board
  (face `toko-editor-heading`). The lines have more space, and the
  fringes have the color of the paper. These changes are local to the
  editor: your other Org and Markdown buffers do not change.
- At its open, the editor aligns each table of the card as a grid (Org
  mode or Markdown mode does it). This changes only the spaces and the
  rule lines of the table, and it is not a change of the card: Cancel
  does not ask, and the card gets the aligned table only at a save.
  The editor is wide enough for its widest table, up to about the width
  of the board window. A table that is wider than that keeps its text:
  the editor wraps long lines (Wrap), and a padded grid that wraps is
  harder to read than the text of the table.
- `C-c C-d` in an editor (or its Move button) moves it to its next
  place. toko keeps this place in the database, and the editors of the
  next sessions open there.
- A click on an empty place of the board (not on a card, without a
  drag) clears the selection and hides the windows around the board.
  The editors of the cards of this board save and close. The other
  windows of the frame go, the side windows too. The windows of the
  boards stay, and the board keeps the focus. The buffers of the
  windows stay open: a draft, a capture or a terminal keeps its state.
  The message "Hid 2 windows; their buffers stay open" gives the
  number of windows. Set `toko-board-click-hides-windows` to nil to
  keep the windows. The first click of a double click hides the
  windows too.
- The same card can be on several boards. An edit shows on all boards.
- A paste or a duplicate on the same board makes a copy of the card. A
  paste on another board puts the same card there.
- `DEL` archives the selected cards (see [Archive](#archive)): they
  leave the board and keep their place. `S-<delete>` removes the
  selection from the board, after a question: the card stays in the
  library. An empty new card ("New card" with no text) goes when it
  leaves its last board.

The title of the board shows at its top left: the board name and its
number of cards (the cards that a stack hides count too, the archived
cards do not). A click on
it, or `b`, shows the boards panel: a search field, one row per board
with its number of cards that are not archived, the open board
selected, and a row "New board...". The search field has the focus:
type to show only the boards whose name contains the text (the case
does not matter), and the first match is selected. `RET` in the search
field opens the first match; with no match, it shows the panel of a new
board with the text as its name. Open, or a double click on a row,
opens the selected board. `TAB` goes to the rows. Export... writes the
selected board to a file and Import... reads a board file (see
[Export and import a board](#export-and-import-a-board)).

"New board..." and Rename... show a small panel with a field Name and
the buttons Create (or Rename) and Cancel. The edit of the name starts
at once. `RET` in the field creates or renames. An empty name, or a
name of another board, shows its message in red under the field and
does nothing. Cancel shows the boards
again. `M-x toko-switch-board` reads a board with completion in the
minibuffer.

The toolbar at the top right of the board has, in this order: Tasks
(`i`, only while a send runs or waits, or while an answer waits: see
[Tasks and inbox](#tasks-and-inbox)), Board look (`B`), Tag legend, Library (`/`), Minimap (`m`), Show archived
cards (`H`) and Help (`?`), then the light and dark switch (`T`): it
switches all of toko (see [Light and dark](#light-and-dark)). Rest the
pointer on a button to see its name and its key. A button of a choice
that is on (Minimap, Show archived cards) has a light fill.

The minimap shows the whole board at the bottom right: the cards in
their colors and the visible part of the board as a rectangle in the
accent color. Press in the minimap to center the view on that point,
or drag in it to move the view. `m`, the Minimap button of the toolbar
and Minimap in the View submenu of the background menu show or hide
it. Each board keeps its choice in the database, also after a restart.
A new board, or a board with no choice of its own, follows the option
`toko-minimap` (default t: the minimap shows). The panels and the
toasts are above the minimap; in a narrow window, a long toast goes up
above it.

| Key | Command | Action |
|---|---|---|
| `b` | `toko-boards-panel` | Show the boards panel: open, rename, make, import or export a board. |
| `?` | `toko-help` | Show the welcome panel and the first keys. |
| `s`, `/` | `toko-library` | Show the library panel on the board: search all cards and put one on the board (see [Library](#library)). |
| `C-s`, `C-r` | `rary-search` | Search the text of the cards as you type and select the match (see [Search the board](#search-the-board)). |
| `x` | `toko-board-text` | Show the board as a read-only Org outline in another window, for search, spell check and screen readers (see [The board as text](#the-board-as-text)). |
| `j` | `toko-find` | Find a card by its title, with completion, and show it on the board. |
| `G` | `toko-goto-latest` | Select the newest card of the board and zoom to it. Press `G` again to go to the next older card. |
| `t` | `toko-set-tags` | Set the tags of the selected card. |
| `F` | `toko-set-format` | Give the selected cards the other format: Org or Markdown (see [Card format](#card-format)). |
| `#` | `toko-tags` | Show the tag list: order, color, style and favorite of each tag (see [Tag styles](#tag-styles)). |
| `C-k` | `toko-palette` | Show the command palette: search the actions, the agents, the boards and the cards (see [Command palette](#command-palette)). |
| `a` | `toko-send-to-agent` | Show the Send dialog of the selected card, or of the selected cards (see [Send dialog](#send-dialog) and [Several cards](#several-cards)). |
| `C-u a` | `toko-send-now` | Send the selected card at once with the last choices, without the dialog. |
| `A` | `toko-send-later` | Send the selected card to an agent at a later time. |
| `E` | `toko-send-each` | Send each selected card to the agent of its tag `agent-NAME` (see [Send each](#send-each)). |
| `R` | `toko-runs` | Show the list of the running and the queued sends. |
| `i` | `toko-tasks` | Show the tasks: the running sends, the planned (queued and scheduled) sends, and the answers, failures and reminders that wait (see [Tasks and inbox](#tasks-and-inbox)). |
| `J` | `toko-tasks-next` | Open the oldest answer, failure or reminder that waits. |
| `@` | `toko-remind` | Set a reminder on the selected cards (see [Reminders](#reminders)). |
| `S` | `toko-scheduled` | Show the list of the scheduled sends. |
| `h` | `toko-history` | Show the versions of the selected card: view, compare and restore (see [History](#history)). |
| `v` | `toko-thread` | Show the thread of the selected card as a chat (see [Threads](#threads)). |
| `V` | `toko-threads` | Show the list of the threads. |
| `K` | `toko-stack-collapse` | Collapse the chain of the selected card into a stack, or expand the selected stack (see [Stacks](#stacks)). |
| `y` | `toko-tidy-chain` | Put the chain of the selected card in the column layout of the answers (see [Tidy a chain](#tidy-a-chain)). |
| `Y` | `toko-tidy-board` | Tidy the board, or the selected nodes: conversations, groups and cards in rows (see [Tidy the board](#tidy-the-board)). |
| `B` | `toko-look` | Show the look panel of the board: the appearance of toko, the colors, background color and pattern of the board, and the format of new cards (see [Board look](#board-look)). |
| `T` | `toko-toggle-appearance` | Switch all of toko between light and dark: the boards, the threads, the history, the editors and the frame (see [Light and dark](#light-and-dark)). |
| `w` | `toko-copy-text` | Put the text of the selected card (title, empty line, body) in the kill ring and on the clipboard. |
| `W` | `toko-copy-image` | Put an image of the selected card on the clipboard, as image data (see [Copy text and Copy image](#copy-text-and-copy-image)). |
| `C-y` | `toko-yank` | Paste the image of the clipboard in the selected card, or in a new card. Without an image, paste the copied cards (see [Paste an image](#paste-an-image)). |
| `DEL`, `<delete>` | `toko-archive` | Archive the selected cards and delete the selected edges, as one undo step (see [Archive](#archive)). |
| `S-<delete>` | `toko-remove-from-board` | Remove the selection from the board, after a question. The cards stay in the library. |
| `M` | `toko-move-to-board` | Move the selected cards to another board, or to a new board (see [Archive](#archive)). |
| `D` | `toko-delete-card` | Delete the selected cards for good, after a question: they leave the database, all boards and the library. No undo. |
| `H` | `toko-toggle-archived` | Show or hide the archived cards of the board. |
| `m` | `toko-toggle-minimap` | Show or hide the minimap of the board. The board keeps the choice. |
| `U` | `toko-restore` | Bring the selected archived cards back from the archive. |

Other commands: `toko-archive-done` (archive the cards of the board
with the tag done), `toko-card-more`
(the More panel of the selected card: each action with its icon and
its key), `toko-rename-board`,
`toko-delete-board` (it asks
first; the cards stay in the library), `toko-set-board-directory`
(the directory of the agents of the board).

To open the board of a project, see [Project boards](#project-boards).
A board can be a bookmark: see [Bookmarks](#bookmarks).

The action bar of a card (rest the pointer on a card) has 6 buttons at
most, in this order:

1. Edit.
2. Send to agent.
3. Copy text.
4. Copy image, only when the card has an image.
5. One button for the kind of the card: Restore on an archived card,
   else Reply on an answer, else View thread on a card of a thread,
   else Collapse chain on a card with an arrow to another card. A plain
   card has none.
6. The format of the card: "Org" or "MD". A click gives the card the
   other format (see [Card format](#card-format)).
7. More.

A bar has 6 buttons at most: when a card has 7, Copy image goes (More
and the context menu have it).

| Card | Action bar |
|---|---|
| A plain card | Edit, Send, Copy text, Format, More |
| A card with an image | Edit, Send, Copy text, Copy image, Format, More |
| A card with an arrow (no thread) | Edit, Send, Copy text, Collapse chain, Format, More |
| A card of a thread (a question) | Edit, Send, Copy text, View thread, Format, More |
| An answer of an agent | Edit, Send, Copy text, Reply, Format, More |
| An archived card (shown with `H`) | Edit, Send, Copy text, Restore, Format, More |

More shows a panel next to the card with all the actions of the card
and their keys: Edit, Send to agent..., Send later..., Send each...
(on a card with an agent tag, or with two or more selected cards),
Remind me... (see [Reminders](#reminders)), Copy text, Copy image (dim when the card has no image), Duplicate,
Color..., Tags..., Format: Markdown (Format: Org on a Markdown card),
History, View thread (on a card of a thread), Reply (on an answer),
Open in terminal (on an answer with a conversation), Review changes
(on an answer that changed files), Collapse chain (on a card with an
arrow), Archive (Restore on an archived card), Remove from board...
(it asks first) and Delete for good... (it asks first). A click on a row runs it. The arrow keys move in the list
and `RET` runs the selected row. `Esc` closes the panel.

An image node has Copy image after View in its action bar.

The context menus have the layout of the Toko app: the frequent
actions at the top, in groups, and the other actions in submenus. Each
item keeps its key hint. The context menu of a card, More and the
command palette read one table of the card actions: an action has the
same label, the same key and the same condition in the three places.
A key shows as Emacs writes it, from the keymap of the board. The context menu of a card:

| Row | Items |
|---|---|
| Edit | Edit the card (`RET`). An answer also has Reply, a card of a thread View thread, a link under the pointer Follow link. |
| Send to agent... | The Send dialog (`a`). |
| Send | Send with the last choices (`C-u a`), Send later... (`A`). |
| Remind me... | The panel Remind me (`@`, see [Reminders](#reminders)). |
| Tags... | The tags of the card (`t`). |
| Color | The colors of the card. |
| Format | Org and Markdown, the current one marked (`F`). See [Card format](#card-format). |
| Paste image into the card | Only when the clipboard has an image: the image goes at the end of the card text (see [Paste an image](#paste-an-image)). |
| Copy | Copy text (`w`), Copy image (`W`, dim when the card has no image), Copy card, Cut card, Duplicate. |
| Arrange | Group, Link to a new node, Fit height to text, Zoom to node, Bring to front, and on a card with an arrow Collapse chain (`K`) and Tidy chain (`y`). |
| Archive | Archive the card (`DEL`), or Restore an archived card (`U`). |
| Move to board... | Move the selected cards to another board (`M`). |
| More | Rename..., Edit in side window, Edit at the bottom, History (`h`), Insert image into the card..., Remove from board... (`S-<delete>`), Delete for good... (`D`), and each other item. |

The context menu of the background:

| Row | Items |
|---|---|
| New card here, Paste here | A new card, or the copied cards, at the pointer. With an image on the clipboard, Paste here gives a new card with the image. |
| Go to latest card | Select the newest card of the board and zoom to it (`G`). |
| Add | Paste text as node, Add Org heading here..., Add file here..., Insert image..., New group, Live, Card from a buffer..., Card from a file... (see [Capture](#capture)). |
| Library..., Command palette..., Tag list... | The panels (`/`, `C-k`, `#`). |
| Board as text | The board as a read-only Org outline (`x`, see [The board as text](#the-board-as-text)). |
| Board look..., Tidy board | The look panel (`B`), and Tidy board (`Y`, see [Tidy the board](#tidy-the-board)). |
| View | Fit view, Select all, Lay out, Minimap (`m`, checked when it shows), Show (or Hide) archived cards (`H`), Legend..., Appearance (Auto, Light or Dark, for all of toko), Background. |
| Agents | Tasks... (`i`), Running sends (`R`), Scheduled sends (`S`), Clear agent context.... |
| More | Archive done cards, Export board..., Import board... (see [Export and import a board](#export-and-import-a-board)), Undo, Redo. |

An item that another package adds to these menus goes to More. The
menus of a stack, of a live node and of an edge do not change.

### Tidy the board

Tidy board puts the board in order: `Y`, Tidy board in the context
menu of the background, or Tidy board in the command palette.
With two or more selected nodes, only these nodes move. Else all the
nodes move.

1. Each conversation is a block, in the layout of Tidy chain (see
   [Tidy a chain](#tidy-a-chain)). Its first card (no arrow from
   another card comes to it) is at the left. The answers and the
   replies make a column at its right.
2. The plan cards of an agent (the arrows with the label "plan") make
   a column under their card. The answer of each plan card is at its
   right. A dashed arrow does not put a card in a block.
3. A group is one block: its cards keep their places in the group. A
   collapsed stack is one block, and a card alone is one block. A card
   of a group stays when its group is not in the selection.
4. The blocks go in rows, in their reading order (top, then left),
   120 units apart. A row is as wide as the window at zoom 1, or as the
   nodes before the tidy when they are wider. The top left corner of
   the nodes stays, and the blocks are on a grid of 20 units.
5. In a block, the arrow from a card to its column starts at the right
   side of the card, and the arrow to a plan card at the bottom. The
   arrow goes into the side of its target that faces it: a port that
   you chose at the target end goes. Tidy board does not change the
   kind or the color of an arrow.

The nodes glide to their places, then the view shows them all. The
change is one undo step (`C-/`).

## Command palette

`C-k` on a board (or Command palette... in the context menu of the
board background) shows a panel with a search field. The rows come in
groups, in this order. A row is one line (its title and a badge), so
12 rows show at a time; only a card has a second line.

1. Actions: the commands of the board, for example New card, Send to
   agent..., Tag list..., Library, Board look, Archive. The card
   actions (Tidy chain and Format too) have the labels of the context
   menu of a card. The badge is the key of the command on the board,
   as Emacs writes it (`S-<delete>`).
2. Agents: "Send to claude" sends the selected cards to that agent at
   once, with its default model. The badge gives the number of selected
   cards. Without a selected card, the row is off and its badge says
   "Select a card first".
3. Boards: open the board. The badge gives its number of cards that
   are not archived, as the title of the board, and "Open" for the
   board that shows ("6 cards · Open").
4. Cards: the cards that match the text, with the full text search of
   the library (8 cards at most). The detail is an excerpt of the
   match. `RET` on a card selects it when it is on this board ("On this
   board"), else puts it at the center of the board. The excerpt is
   plain text: the marks of Markdown and Org (emphasis, code, lists,
   check boxes, headings and links) do not show.

![The command palette with a search: actions with their keys, a board with its card count and cards with an excerpt](palette.png)

Each word that you type must start a word of the row (for example "tag
li" finds "Tag list..."). The case does not matter. With
an empty field, the palette shows the actions, the agents and the
boards.

| Key or mouse | Action |
|---|---|
| Typing | Filter the rows. |
| `<up>`, `<down>` | Select a row while you type. |
| `RET`, a click on a row | Run the row. |
| `<escape>`, `C-g` | Close the panel. |

With 500 cards, a key in the field takes about 1 to 3 ms.

## Archive

A board does not fill up: archive the cards that you do not need now.

- `DEL` (or Archive in the More panel and the context menu) archives
  the selected cards as one undo step. The cards leave the board and
  keep their placement: place, size and group. The selected edges go
  too. The edges of an archived card stay for its return. A selected
  stack archives its cards. Groups and frames go as with a delete of
  rary.
- A toast says "Card archived" (or "3 cards archived") with Undo.
  Undo brings the cards back at their place. `C-/` works too.
- `H` (or the archive box button of the toolbar) shows the archived
  cards of the board, faded, with the badge "Archived". `H` again
  hides them. Each board keeps this choice. The tip of the button
  gives the number of archived cards.
- On an archived card, `U` (or Restore in its action bar, the More
  panel and the context menu) brings it back. `DEL` on it shows the
  toast "This card is archived" with the button Restore.
- `M-x toko-archive-done` (Archive done cards in the context menu of
  the background) archives the cards of the board with the tag done,
  as one undo step.
- The title pill counts the cards that are not archived. A board with
  only archived cards says "All cards are archived" with the key `H`.
- `S-<delete>` (Remove from board...) removes the node and its
  placement after a question. The card stays in the library.
- `M` (Move to board... in the context menu, the More panel and the
  command palette) moves the selected cards to the board that you
  choose, or to a new board. The cards go at the right of the cards of
  that board, one under the other. A card that the board already has
  keeps its place there. The nodes and their edges leave this board,
  as one undo step: an undo brings the cards back here, and they stay
  on the other board too.
- `D` (Delete for good... in the More panel and in the More submenu of
  the context menu, Delete... in the library panel) deletes the
  selected cards from the database after a question. The cards leave
  all boards and the library, with their history, thread links,
  scheduled sends and the edges of their nodes. There is no undo: the
  boards that had the cards lose their undo history. A card with a
  running or a queued send does not go: stop the send first.
- Archive in the library panel archives the selected card, or Restore
  brings it back: the open boards hide or show its node at its place.
  A card that you place from the library comes back from the archive.
- An archived card without a placement on the board (an archive of an
  older version) stays off the board.
- An archived card of a stack stays in the stack, hidden, also with
  `H`. The badge, the list and Expand skip it. Restore brings it back
  at its place in the chain (see [Archived cards](#archived-cards)).

## Board look

![The look panel of a board: a preview of a new card at the left, then each appearance, colors, background color and pattern as a small card on a piece of board in that look](board-look.png)

Light or dark is one state for all of toko (see [Light and
dark](#light-and-dark)). Each board has its own colors (Toko or Emacs
theme), background color and pattern. toko saves them with the board,
and the board gets them again at the next open.

The default look is the Toko look: the colors of the Toko app. The
canvas is the paper of the app, the cards and the panels are white,
the borders and the text are the zinc grays of the app, and the arrows,
the selection and the primary buttons have the colors of the stones of
the logo. The Toko look has a light and a dark version. The canvas,
the cards, the panels, the toasts and the title pill all use it. In
the clean Emacs of `make run` and `make demo`, the frame (its border,
the echo area, the window borders) has the same colors, so the whole
frame is one surface. The colors are in `toko-look-colors`.

`B`, the palette button of the toolbar, Board look... in the context
menu of the background, or Look... in the boards panel shows the look
panel of the board. You see each choice before you pick it: each one
is a tile, a small card on a piece of board in that look. The panel has
two columns and fits a 1920x1080 screen without a scroll:

- Preview (left): a new card on the board, in the look of the board
  and in the format of new cards. It changes with each choice.
- New cards (left): Org or Markdown, the format of the new cards (see
  [Card format](#card-format)), with the same example text in the
  markup of that format under it.
- Appearance of Toko: Auto, Light or Dark, for all of toko (see [Light
  and dark](#light-and-dark)). Each tile shows a card in the Toko look
  of that state.
- Colors (this board): Toko (the default) or Emacs theme (the colors
  of the faces of your Emacs theme, with a blue accent when the theme
  gives a gray one). When the Emacs theme is light and toko is dark (or
  the reverse), a board with Emacs theme shows the Toko look. Each tile
  shows the card and the board in these colors, with the background
  color of the board.
- Background: Default (the color of the theme), Paper, Slate, Sage,
  Lavender, Rose, or Custom... (it shows the field Custom color and
  starts its edit). Each tile shows its color for the appearance of the
  board; the tile Custom... shows the custom color. The text of the
  field is a hex color such as `#e8e4da`: the board shows it as you
  type. Another text shows "Use #rrggbb" in red under the field, and
  the board keeps its color.
- Pattern: None, Dots, Grid, Cross or Lines, each tile with its
  pattern at its real size.

Each change shows on the board at once. `RET` (Done) keeps the look.
`Esc` (Cancel, or a click out of the panel) gives the board the look
that it had when the panel opened. Use for new boards saves the look
of the board in the setting `default-look`: each new board gets this
look (from the boards panel, `M-x toko-switch-board`, the capture, the
import of a Toko export, and the first board "Inbox").

The submenu Background of the context menu of the background (from
rary, in View) also changes the look, and toko saves it too. The
submenu Appearance sets the state of all of toko.

### Light and dark

![A board and its thread in the dark look, after one click on the moon button of the board](dark.png)

The sun or moon button at the top right of a board, `T`, the
Appearance submenu of the context menu (in View), the appearance in
the look panel and the row "Light or dark appearance" of the command
palette set the light or dark state of all of toko
(`toko-set-appearance`, `toko-toggle-appearance`):

- Auto (the default): toko follows the Emacs theme, light on a light
  theme, dark on a dark theme. A new theme changes toko at once.
- Light or Dark: toko keeps this state, whatever the Emacs theme is.

One click changes all the open boards, the threads and their composer,
the list of the threads, the history and its diffs, the card editors,
the capture and the editor of a card in a stack, the panels and the
toasts. The database keeps the state (the setting `appearance`): toko
opens in it the next time. Before this version, Light and Dark were
looks of one board: an old board with them shows the Toko look in the
state of toko. In the clean Emacs of `make run` and `make
demo`, the frame follows too, and the Emacs theme changes between
`modus-operandi` and `modus-vivendi` (`toko-demo-themes`), so the code
blocks and the echo area have colors for the state. A program can add
a function to `toko-look-changed-hook`: it runs after each change, and
`toko-dark-p` gives the state.

## Card format

A card is Org or Markdown text. The format decides how the card shows
on the board (the headings, the emphasis, the lists, the code) and the
major mode of its editor. To see the format of a card:

- the format button of its action bar (rest the pointer on the card)
  shows "Org" or "MD";
- the header line of its editor starts with the format, Org or
  Markdown;
- the library rows start their detail with Org or MD.

To change the format of a card, use one of these:

- `F` on the board (`toko-set-format`): the selected cards get the
  other format of the first one;
- the format button of the action bar;
- Format in the context menu of the card: Org or Markdown, the current
  one marked;
- Format: Markdown (or Format: Org) in the More panel, with the icon
  of that format ("MD" or "Org");
- in the editor, a click on the format in the header line, or `C-c C-x
  F` (`toko-edit-toggle-format`): the editor gets the major mode of
  the new format and keeps your text that is not saved.

A change only changes the format: the text stays the same, and the
card shows with the other format at once. It is one undo step (`C-/`
gives the format back). toko saves it in the database, and the other
boards that show the card show it in the new format too.

The format of new cards is `toko-default-format` (Org by default). New
cards in the look panel (`B`) shows it and changes it for all boards:
toko saves the choice in the database, and the saved choice wins over
the customized value when toko opens the database. `Esc` in the look
panel gives back the format of before.

## Copy text and Copy image

`w` (`toko-copy-text`, Copy text in the action bar, the More panel or
the context menu) puts the text of the selected card in the kill ring
and on the clipboard: the title, an empty line, then the body. `M-w`
still copies the selected nodes for a paste on a board.

`W` (`toko-copy-image`, Copy image in the action bar, the More panel or
the context menu) puts an image of the selected card on the clipboard
as image data: a paste in a chat, a mail or an image editor gives the
image. The images of a card are the local image files of the image
links of its text (Org `[[file:...]]`, Markdown `![...](...)`), in text
order. A card with several images shows a panel next to the card with
the name and the size of each image: a click (or `RET`) copies one. An
image node copies its image. A card with no image has no Copy image
button, and `W` says "This card has no image".

The clipboard gets `image/png`. A JPEG or another format becomes PNG
with `image-convert` (ImageMagick, GraphicsMagick or ffmpeg). An SVG
image gives `image/svg+xml`, and also `image/png` when `image-convert`
can make it. Under X and pgtk, Emacs keeps the image on the clipboard
itself. On another display, toko uses `wl-copy` (Wayland) or `xclip`
(X) when the program is installed.

## Paste an image

Take a screenshot, or copy an image in another program, then paste it
in a card:

- `C-y` on the board (`toko-yank`) with one card selected: the image
  goes at the end of the card text, and the card grows to show it. A
  toast says `Image added to "TITLE"`.
- `C-y` with no card selected (or more than one): a new card "Pasted
  image" with the image comes under the pointer, or at the center of
  the view. Paste here in the context menu of the background puts it
  at the pointer.
- Paste image into the card: in the context menu of a card (only when
  the clipboard has an image) and in the command palette (`C-k`).
- `C-y` in the editor of a card: the link goes at point.
- `C-y` in the composer of a reply in a thread: the link goes at
  point, on its own line (see [Reply and fork](#reply-and-fork)).

The clipboard image can be PNG data (a screenshot), the name of an
image file, or the copied image files of a file manager. toko writes
the image in `assets/` of `toko-directory` (a PNG file
`pasted-DATE-TIME.png`, or a copy of the file) and adds a link: Org
`[[file:assets/NAME.png]]`, Markdown `![NAME](assets/NAME.png)`. The
paste is one undo step. When the clipboard has no image of another
program, `C-y` pastes the cards that `M-w` copied, as before.

A send gives the image to the agent: see [Agents](#agents).

## Library

`s` or `/` on a board, the Library button of the toolbar (the list
icon), Library... in the context menu of the background, or
`M-x toko-library` shows the library panel on the board. It shows all
cards that are not archived, the last updated first.

![The library panel with a search: the field, the switch Show archived cards, and the matches with their tags, an excerpt and the date](library.png)

- The search field has the focus: type to search. The rows change at
  each key. Each word finds the words that start with it, in the
  title, the text and the tags.
- Filters in the search text: `tag:NAME` (the cards with that tag;
  two `tag:` filters give the cards with both tags), `board:NAME` (the
  cards on that board: the board with that name, else the first board
  whose name starts with NAME, without case), `after:YYYY-MM-DD` (the
  cards changed on that day or later) and `before:YYYY-MM-DD` (the
  cards changed before that day). Put a value with spaces in double
  quotes: `board:"Main board"`. The keys have no case. The other words
  are the search. Filters with no word show all the cards of the
  filters, the last updated first. A bad date or an unknown board
  gives no row and a hint, for example "No board named X". While the
  field is empty, a line under it shows the filters.
- A row shows the title of the card. Under it, the tags (`#prompt
  #code`), then an excerpt: the part of the text with the match, else
  the start of the text, on one line. The badge at the right is the
  date of the last change: the hour today, else the day, else the date.
- A card that a stack hides has "In stack BOARD" first. An archived
  card has the archive icon and "Archived" first.
- The section label gives the count: "8 cards · Last updated first", or
  "2 matches" during a search. A search with no match says so.
- Show archived cards: a switch that adds the archived cards.
- The tag filter (Show cards in the library, in the tag panel) shows as
  chips under the switch: `#tag` and All tags. All tags removes the
  filter.

| Key or mouse | Action |
|---|---|
| Typing, a click on the field | Search. `RET` in the field ends the search and puts the selected card on the board. |
| `TAB`, `S-TAB` | Go to the next or the previous part. |
| `<up>`, `<down>`, `1` to `9` | Select a row (the focus is on the list). |
| A click on a row, `RET` on the list, Place | Put the card at the center of the board, or show it there when the board has it (the button says Show). A card that a stack hides shows on the board of the stack: the board centers on the stack and the editor of the card opens. |
| History | Show the versions of the selected card (see [History](#history)). |
| Edit | Open the editor of the selected card (put it on the board first when it is not there). |
| Archive, Restore | Archive the selected card, or bring it back. The panel stays. |
| Delete... | Delete the selected card for good, after a question (see [Archive](#archive)). The panel stays. |
| `<escape>`, `C-g`, a click out of the panel | Close the panel. |

The panel stays fast with many cards: with 500 cards a search updates
the rows in about 20 ms.

`M-x toko-library-filter-tag` shows the panel with the cards of one
tag. From Lisp, `(toko-library-search TEXT)` shows it with a search.

## Tags

A card has tags like an Org heading: `:prompt:code:`. `t` reads them
with completion of the existing tags (a comma between two tags). A tag
has letters, digits and `_@#%-`. The card shows its tags on its last
line, as `#prompt  #code`: a tag with a color shows in its color, the
other tags are dim. The completion shows the favorite tags first.

Each tag has a row in the table `tags` of the database, with its color,
its style, its place in the order and its favorite mark. A new tag
gets a row at the end of the order, with no color and no style. The
tags `answer`, `agent-reply` and `bot-answer` get the style of the
agent answers of Toko (a bubble with a bot badge), and `reply` the
preset reply, when their row is made. An answer card of an agent gets
the tag `answer`, as a Reply card gets `reply`.

The option `toko-tag-colors` is obsolete. At the first start of this
version, its colors go to the table, as the nearest of the 8 tag
colors. Then set the colors in the tag list (`#`).

### Tag styles

A tag can change how its cards look on the boards, as in Toko: its
shape, its outline, a glow, a mark, a texture and its presence. All
open boards show a change at once.

![A board with styled cards and the tag panel of the tag urgent: a preview of its card and the style as small cards](tag-styles.png)

| Slot | Values |
|---|---|
| silhouette | `note`, `bubble-left`, `bubble-right`, `letter`, `ticket`, `tab` (the tab shows the tag name) |
| outline | `rail`, `dashed`, `double` |
| halo | on or off |
| mark | `stamp`, `sticker`, `badge`, `watermark`, with an icon: `check`, `lock`, `hourglass`, `exclamation`, `question`, `bot`, `lightbulb`, `star`, `flag`, `pin` |
| surface | `tint`, `lined`, `grid`, `hatched`, `striped` |
| presence | `faded`, `struck`, `raised`, `flat` |

The 10 presets of Toko: note, reply, mail, todo, ref, done, blocked,
waiting, urgent, idea. The 8 colors: orange, violet, amber, teal,
blue, rose, emerald, zinc, each with a tone for light boards and a
tone for dark boards.

When two tags of a card fill the same slot, the tag that is higher in
the order wins. The other slots stay with their own tags. The mark and
its icon come from one tag. A faded card has no halo. A style has one
color on the board: the color of the tag of the silhouette, else of the
outline, else of the mark, else of the first tag that fills a slot.

The tag list (`#` on a board, `M-x toko-tags`, Tag list... in the context
menu of the board background, or Tag list... in the legend) is a panel
on the board. It has one row per tag, in the order: a dot of the tag
color, `#name`, the style (a preset name such as Ticket, the slots, or
No style) and a badge with the number of cards ("Favorite · 3 cards"
for a favorite tag). A search field is at the top and takes the keys
at once: type to show only the tags whose name contains the text (the
case does not matter). The arrow keys move in the list while you type,
and `RET` opens the first tag that matches, or the selected tag.
Outside a board,
`M-x toko-tags` shows the tag list on a board that a window shows, else
on the last board.

![The tag list: a row per tag with its color, its style and its number of cards](tag-list.png)

A click on a tag, or `RET` (Edit) on the selected tag, opens the tag
panel. The panel has three columns and fits a 1920x1080 screen without
a scroll, also with a mark. The first column shows a preview of a card
with the style of the tag (the first card of the board with the tag,
else a sample card), drawn by the same code as the cards of the board,
then the order and the cards of the tag. The two other columns show
the color and the style. Each choice about a look shows that look: the
colors are swatches, and each preset and each value of a slot is a
small card in that style, in the color of the tag, with its name under
it. The panel is next to the first card of the board with the tag,
without a dimmed board, and each change shows at once on the preview
and on the cards of all open boards. When no card of the board has the
tag, the panel is at the center. The subtitle gives the style.

![The tag panel of the tag urgent: the preview of its card, the order and the cards at the left, the color swatches and the style as small cards at the right](tag-panel.png)

| Part | Action |
|---|---|
| Preview | The card with the style of the tag only, and the tag as its only tag. It changes with each choice. |
| Order | "Priority 4 of 11", the rule (when two tags style the same part of a card, the upper tag wins) and the tags above and below by name. Move up (`u`) and Move down (`d`) change the order at once; the panel stays. |
| Cards | "3 cards have this tag.", the card titles when there are 3 or fewer, and Show in library (`l`): the library panel with the tag filter. |
| Color | A row of color swatches: the 8 colors of Toko, or None. The section label names the color. |
| Preset | The 10 presets of Toko and None (no style), each as a small card. A change of one slot makes a custom style: no preset is selected. |
| Silhouette, Outline, Mark, Surface, Presence | The values of each slot as small cards, with None. A new mark gets the icon check. |
| Mark icon | The 10 icons of a mark, as icons. It shows when the tag has a mark; the section label names the icon. |
| Halo | A switch: a soft glow around the card. |
| Favorite | A switch: favorite tags come first in the tag completion. |
| Rename... | A name field. A name that exists, or a name with other characters than letters, digits and `_@#%-`, shows its error under the field. Rename changes the tag on all cards in one transaction. |
| Delete... | The panel asks first: "Remove #name from N cards?". Delete removes the tag from all cards and shows the tag list. |
| Back | Show the tag list, with the same tag selected. |
| Done, `<escape>` | Close the panel. |

`TAB` and `S-TAB` move between the parts, `<left>` and `<right>`
select in a row of small cards or of swatches, `SPC` turns a switch. The commands
`toko-tag-rename` and `toko-tag-delete` also work from `M-x`, with
completion of the tag names.

The legend of a board (the tags button at the top right of the board,
or Legend... in the context menu of the background) is a panel. It
lists the tags of the cards of this board that have a style or a color:
a dot of the tag color (the light or the dark color of the board look),
the style (or No style), and the number of cards. A tag without a
color has no dot. A click on a tag (or the arrow keys) selects its
cards on the board. Tag list... shows the tag list (`#`). With more
than 8 tags, a filter field comes first, with the focus: type to show
only the tags whose name contains the text (the case does not matter).
`TAB` goes to the tags.

![The legend of the demo board: a dot of the tag color, the style and the number of cards of each tag](legend.png)

## Capture

Make a card from any buffer, like the Quick note of the Toko app.  The
card goes to a board that does not show: your windows and your point
do not change.  The card is in the database at once, so the library
shows it.

To make a card from a page of your web browser, see
[Capture from the web browser](#capture-from-the-web-browser).

Suggested global keys:

```elisp
(keymap-global-set "C-c n" #'toko-capture)
(keymap-global-set "C-c N" #'toko-send-region)
```

### Commands

| Command | What it does |
|---|---|
| `toko-capture` | With an active region: the region becomes a card at once. Without a region: open the buffer `*toko capture*` at the bottom of the frame. |
| `toko-send-region` | The same, then send the new card to an agent of `toko-agents`. The answer comes as a linked card on the same board. |
| `toko-capture-section` | With an active region: as `toko-capture`. Else the section at point becomes a card: the Org subtree, the Markdown or outline heading with its subheadings, the function in a programming mode, else the paragraph. |
| `toko-capture-buffer` | All the text of a buffer becomes a card. The default is the current buffer (on a board: the other buffer). |
| `toko-capture-file` | Each file becomes a card. In Dired: the marked files, or the file at point. Else read a file name. A file of more than 200000 bytes asks first; an image or a binary file gives an error. A file that no buffer visits does not stay open. |
| `C-u M-x toko-capture` | Read the board first (completion, or "New board..."). This works with each capture command. |

The card goes to the board `toko-capture-board`. A capture command
that you start on a board (the command palette, Card from a buffer...
and Card from a file... in the Add submenu of the background) puts
the card on that board.

### A card from a region

- Title: the first non-empty line, without the Org or Markdown heading
  mark (`*`, `#`) and without the Org TODO keyword, cut at 80
  characters.  Body: the lines after the title line.
- Format: `org` in an Org buffer, `markdown` in a `markdown-mode` or
  `gfm-mode` buffer, else `toko-default-format`.
- Code: in a buffer of a programming mode, the title is `BUFFER:LINE`
  and the body is the region in a code block (`#+begin_src LANG` in
  Org, a fenced block in Markdown).
- When the buffer visits a file, the body ends with a link to the file
  and the line of the region start: `Source: [[file:PATH::LINE][NAME:LINE]]`
  (Org) or `Source: [NAME:LINE](file://PATH)` (Markdown).
- An Org section: the title has no Org tags (`:work:`).

### A card from a buffer or a file

- Title: the `#+title:` of an Org buffer (this line leaves the body),
  the buffer name for code, else the first non-empty line.
- Format, code block and `Source:` link (line 1): as for a region.

### The capture buffer

The first line is the title, the rest is the body.  The buffer is in
Org mode, or in the Markdown mode after `toko-default-format` (see
[Markdown mode](#markdown-mode)).

| Key | Mouse | Action |
|---|---|---|
| `C-c C-c` | Save (header line) | Save the card, close the window and the buffer. An empty buffer saves nothing. |
| `C-c C-k` | Cancel (header line) | Close without a card. With text in the buffer, ask first. |

### Options

| Option | Default | Meaning |
|---|---|---|
| `toko-capture-board` | `"Inbox"` | Name of the board of the captured cards. The capture makes the board when it does not exist. |
| `toko-capture-tags` | `nil` | Tags of the captured cards, for example `'("inbox")`. |
| `toko-capture-source-link` | `t` | Add the `Source:` link to a card from a file region. |

### org-capture

An entry of `org-capture-templates` can make a toko card: use the
target `(function toko-capture-org-target)`.  At `C-c C-c` the captured
text becomes a card on the board `toko-capture-board`: the first line
is the title.  `C-c C-k` makes no card.  No file changes.

```elisp
(with-eval-after-load 'org-capture
  (add-to-list 'org-capture-templates
               '("k" "Toko card" plain (function toko-capture-org-target)
                 "%?\n%i\n%a")))
```

## Agents

`a` on a card (or Send to agent in its menu or its action bar) shows
the Send dialog (see [Send dialog](#send-dialog)). A send gives the
card to an agent: the title, an empty line, then the text. A send
continues the conversation of the agent, as the direct agents of the
Toko app.

The image links of the card text (see [Paste an image](#paste-an-image))
name files of `toko-directory`, for example `assets/pasted-1.png`. The
agent runs in its own directory, so the prompt gets the absolute name
of each image: `[[file:/home/me/.local/share/toko.el/assets/pasted-1.png]]`.
claude and pi read the image from this file. The card text does not
change. An agent on another machine gets the links as they are: it
cannot read the files of this computer.

1. A live node of rary shows the run next to the card, with a `flow`
   edge. Its title is the agent and the model, after the state and the
   time of the run: `[running 0:42] claude · opus` (`Default model`
   when the send has no model). The time changes each second while a
   window shows the board, and a soft ring pulses on the node. The node
   shows the answer as it comes (claude and pi stream it), and one dim
   line for each tool that the agent uses: `› Read toko-agent.el`,
   `› Ran make test`, `› Edited README.md`. The command line, the
   error output and the JSON output never show in the node: Show
   details (action bar or context menu of the node) opens a buffer with
   the command, the directory, the conversation, the status, the error
   output and the output of the agent.
2. At the end of a good run, the answer becomes a new card
   (Markdown, `toko-agent-answer-format`), at the place of the live
   node. Its title is the title of the reply (see
   [Reply contract](#reply-contract)), else "Answer: TITLE" with the
   title of the question. The card has the tag `answer` and an edge
   from the question card. The answers of a conversation make a
   column (see [Tidy a chain](#tidy-a-chain)).
   The label of the edge is the agent name. The live node fades out,
   the card pops in and its edge draws itself from the question. The footer of the card
   gives the model, the duration, the tokens and the cost of the answer
   (see [Statistics of an answer](#statistics-of-an-answer)). When a
   window shows the board, a toast says "claude answered" with the
   action Show, which selects the answer card and shows it. Else the
   message `AGENT answered "TITLE" on board BOARD` shows.
3. When the program fails (an exit code that is not 0, or an error
   result in its output), the live node stays, with a red tint and a
   red dashed edge. Its
   title is "claude could not answer", and its text is one sentence: the
   error of the agent, or the exit code and the last line of the error
   output. Run again (action bar or context menu) runs the agent again
   with the same options, and Show details shows what happened. A
   toast "claude could not answer" with the action Details shows on a
   visible board. Stop the agent (context menu) stops a run. A delete of
   the live node stops the run too.

The edge of a send shows the state of the send in its color. Each
color has a light and a dark tone, for the light and the dark look:

| State | Edge |
|---|---|
| Running | `flow`, the accent stone of the Toko look |
| Queued (see [Queue](#queue)) | dashed, gray |
| Answered | green |
| Waits for you: an answer with choices or the status `needs-input`, and no reply | amber |
| Failed: a failed run, or an answer with the status `failed` | dashed, red |

The color changes with the state: when the answer comes, when you
reply to an answer with choices (a choice or Reply), when a board
opens and when toko goes light or dark. An edge color that you set
(the context menu of the edge) stays: toko changes only the colors
that it gave. `toko-agent-status-colors` nil turns the colors off;
the dashed and `flow` edges stay.

![A failed run keeps its live node: the title "claude could not answer", one sentence with the error, a red tint, and the toast with Details](agent-failed.png)

### Send dialog

`a` shows the Send dialog on the board. It is short: the agent, the
model and Send. Its bottom left gives the context and its size, for
example "This card · ~45 tokens". It starts with the last choices (see
[Remembered choices](#remembered-choices)), so `a` then `RET` sends at
once. `C-u a` sends at once with the same choices, without the dialog.
In the editor of a card, Send in the header line (`C-c C-x S`) saves
the card, closes the editor and shows the dialog. A save and close of
a new reply shows the dialog too (see [Reply](#reply)).

The dialog has two tabs: Direct, the agents of this section, and
herdr-core, the sessions of claude or pi that you run in the terminals
of hc (see [herdr-core agents](#herdr-core-agents)). It opens on the
tab of your last choice.

![The short Send dialog: the agents, the models, the context in the footer, and the buttons More options, Cancel and Send](send-short.png)

More options shows the same dialog with all the choices of a send:
the options, the time and the context, with the preview of the prompt
and the command line. It has two columns: the agents and the models at
the left, the options and the context at the right. Fewer options hides them again. The next dialog
of the Emacs session opens the way that you left it. The hidden
choices keep their values: a time that you set in More options still
counts in the short dialog (the button says Schedule and the bottom
left gives the time). Send later (`A`) and a field with a problem
(Extra arguments) show the long dialog. A bad time shows the time
picker (see [Send later](#send-later)).

![The Send dialog with More options: the agents and the models at the left; at the right the options with the permissions, the extra arguments and the time, then the context with the prompt and the command line](send-options.png)

The parts of the dialog (Options and Context are the parts of More
options):

| Part | What it shows |
|---|---|
| Agent | One row per agent: the name, then the kind, the directory and the conversation that the send continues ("Continues conversation c3039ab9", "Forks conversation ...", or "New conversation"). A badge shows `running` or `2 queued`. An agent whose program is not on the `PATH` is gray, with "Not installed: PROGRAM is not on the PATH". The last row is "Add an agent...". Under the rows, the models: Default model, the models of the agent, the custom models that you used with it, and "Custom...". "Custom..." shows the field Custom model under the models. A `plain` agent has Default model only. The models change with the agent. |
| Options | claude first has one row of choices for the permissions: Ask (the default, no flag), Plan, Accept edits, Skip all (see [Agent options](#agent-options)). With Skip all, a line "Caution: The agent runs every tool without asking. Use it only in a folder you trust." shows under the row. Then one switch per other preset of the agent kind (claude: High effort; pi: its 3 presets), without a detail. A `plain` agent has no presets. Then the switch Clear context first (the send starts a new conversation), the field Extra arguments, and the time (Send now, In 1 hour, Tomorrow 9:00, Date and time...). "Date and time..." shows the time picker (see [Send later](#send-later)). After Choose, a button with the time, for example "Sat 5 Dec, 18:00 · Change...", shows under the time: a click on it shows the time picker again. With another time than Send now, the button is Schedule, and the bottom left of the dialog shows the time of the send, for example "Sends Sat 5 Dec, 18:00". |
| Context | The label gives the number of cards and the tokens of the prompt, for example "Context · 5 cards · ~1.2k tokens". The choices: This card, Last exchange, Whole chain. A card without a thread has This card only. Under them, the first 2 lines with text of the prompt, then the exact command line of the send, with the presets and the extra arguments at their place. With several selected cards, this part is Cards: see [Several cards](#several-cards). |

The dialog fits in a 1920x1080 screen with all its rows open (Custom
model, the button of the time and the row Cards). The field Custom
model has no label: the choice above it ("Custom...") names it. The field Extra arguments has its name in the field
("Extra arguments: --flag value"). A red dot marks a dangerous choice,
for example Skip all. The other permissions have an icon (a question
mark for Ask, a list for Plan, a pencil for Accept edits), and each
context has an icon of the cards that it sends: one card, two linked
cards, a chain of three.

| Key or mouse | Action |
|---|---|
| `<up>`, `<down>`, `1` to `9` | Select an agent (the focus starts on the agent list). |
| `TAB`, `S-TAB` | Go to the next or the previous part. |
| `<left>`, `<right>` | Select the previous or the next model, permission, time or context. |
| `RET`, a printing character or a click on a field | Edit the field (see below). |
| `SPC` | Turn the focused switch (a preset, or Clear context first) on or off. |
| More options, Fewer options | Show or hide the options, the time and the context. |
| Click | Select a row, a segment or the switch. |
| `RET`, Send (or Schedule), a double click on an agent | Send. |
| `<escape>`, `C-g`, Cancel, a click out of the dialog | Close the dialog. Nothing is sent. |

A free text is a field of the dialog. The minibuffer edits it, and the
field shows the text and the caret as you type: all the editing keys
of Emacs work, with the history (`M-p`, `M-n`). `RET` ends the edit,
`TAB` ends it and goes to the next part, `C-g` gives back the text of
before. A problem shows at once in red under the field, and the box
border is red. Send refuses a field with a problem: the dialog stays, with the focus
on that field.

- Custom model ("Custom..." in the models): the edit starts at once.
  The history has the custom models of the agent. A bad model name
  (for example one that starts with `-`) shows "Not a valid model
  name".
- Extra arguments: the field starts with the extra arguments of the
  last send to the agent, and each agent has its own history. The
  placeholder is `--flag value`. Toko splits the text as a shell does:
  `"a b"` and `'a b'` are one argument. No shell runs. An empty field
  means no extra arguments. The command line changes at each key. A
  quote that is not closed, or an option that toko sets itself (see
  [Agent options](#agent-options)), shows its message under the field.

"Add an agent..." shows the panel Add an agent in place of the dialog,
in two columns (the kind and the name at the left, the models and the
directory at the right):

- Kind: `claude`, `pi` or `plain`, with a line about the kind.
- Program (`plain` only): a program on the `PATH`.
- Name: empty for the name in gray (the kind name, or the program, with
  a number when an agent has it).
- Models (not `plain`): a space between two models; empty for the
  default models.
- Directory: by default the board directory. When you keep it, the
  agent follows the agent directory of each board. A directory that
  does not exist shows "This directory does not exist".

A program that is not on the `PATH`, a name of an agent that exists or
a bad model name shows its message under its field. Add refuses it.
Add puts the agent in the table `agents` (see
[Agents added in toko](#agents-added-in-toko)) and goes back to the
Send dialog with the new agent selected. Cancel goes back with no
change.

### Several cards

![The Send dialog of 3 cards: the row Cards with Together and One per card, and the start of the prompt](send-dialog.png)

Select 2 or more cards, then press `a` or click Send in the action bar
of one of the selected cards. The dialog title is "Send 3 cards". The
selected groups and live nodes do not count: only the cards go. One
selected card sends as before. The cards come in reading order: top to
bottom, then left to right.

The row Cards is in More options. The short dialog gives the choice in
its footer, for example "3 cards in one prompt · ~115 tokens". The row
Cards has two choices:

- Together (the default): one send. The prompt has the cards in
  reading order, each under the heading `## Question` (or
  `## Answer (AGENT)` for an answer card), with an empty line between
  them, as in the context Whole chain. The first card is the question
  of the thread and of the conversation. The answer card gets an edge
  from each selected card. There is no Context row: the cards are the
  context. The label gives the size, for example
  "Cards · 3 in one prompt · ~115 tokens", and the preview shows the
  start of the prompt.
- One per card: one send per card, with the same options, in reading
  order, through the queue of the agent. The Context row shows. The
  label gives the number of sends and the tokens of all the prompts,
  for example "Cards · 3 sends · ~104 tokens". There is no preview:
  each card has its own prompt.

`C-u a` with several selected cards sends them Together, with the last
choices. Send later works for both choices: Together is one scheduled
send that keeps the list of its cards, One per card is one scheduled
send per card. Run again of a send of several cards sends the same
cards again.

### Send each

New to this? Read [the guide](agents-guide.md#the-board-becomes-a-plan).

Send each sends each selected card to the agent of its tag. The tag of
an agent is `agent-` and the agent name as a tag: lower case, with `-`
in place of a space and of the other characters that a tag cannot
have. For example, the agent `pi` has the tag `agent-pi`, and the agent
`My agent` has the tag `agent-my-agent`. The skill
[toko-board](#toko-board) gives these tags to the cards of a plan.

1. Select the cards, then press `E`, or use Send each in the context
   menu (with several cards selected, or on a card with an agent tag),
   in the More panel of a card with an agent tag, or in the command
   palette.
2. A card without an agent tag: toko asks one time for the agent of
   all these cards.
3. toko asks one time, for example "Send 3 cards: 2 to pi, 1 to
   claude?".
4. Each card goes in its own send (`toko-send-to-agent`, context This
   card), in reading order: top to bottom, then left to right. The
   queue of an agent runs its sends one at a time.

A tag `agent-NAME` that names no agent is an error that names the card
and the tag: no card goes.

### Agent definitions

The option `toko-agents` is an alist `(NAME . PLIST)`. You can edit it
with `M-x customize-option RET toko-agents`. The keys of PLIST:

| Key | Value |
|-----|-------|
| `:kind` | `claude`, `pi` or `plain`. |
| `:program` | The program. The default is the kind name. A `plain` agent needs it. |
| `:directory` | The working directory. The default is the agent directory of the board (`toko-set-board-directory`). A TRAMP name runs the agent on that machine (see [Agents on another machine](#agents-on-another-machine)). |
| `:args` | Extra arguments, after the arguments of toko. |
| `:models` | The models that a send can choose: a list of strings. The default for `claude` is `("opus" "sonnet" "haiku")`; `pi` and `plain` have none. |

The default has `claude` and `pi` when these programs are on the
`PATH`. The agents that you add in toko (see
[Agents added in toko](#agents-added-in-toko)) come after the agents of
`toko-agents`.

```elisp
(setq toko-agents '(("claude" :kind claude)
                    ("pi" :kind pi :args ("--thinking" "low"))
                    ("work" :kind claude :models ("opus" "sonnet")
                     :directory "~/dev/toko.el/")
                    ("aider" :kind plain :program "aider"
                     :args ("--message-file" "/dev/stdin" "--yes"))))
```

The command line of a run:

| Kind | Arguments after the program |
|------|-----------------------------|
| `claude` | `-p --output-format stream-json --verbose --include-partial-messages [--resume SESSION [--fork-session]] [--model MODEL] ARGS...` |
| `pi` | `-p --mode json [--session-id SESSION \| --fork SESSION] [--model MODEL] ARGS...` |
| `plain` | `ARGS...` (a `plain` agent has no model) |

A `plain` agent reads the card on its standard input. Its standard
output is the answer, and it has no conversation.

### Agents on another machine

New to this? Read [the guide](agents-guide.md#an-agent-on-another-machine).

A `:directory` on another machine (a TRAMP name) runs the agent on that
machine. toko sends the same prompt and reads the same output.

```elisp
(add-to-list 'toko-agents
             '("pi-tower" :kind pi :directory "/ssh:tower:/home/donovan/dev/x"))
```

- You need SSH access to the machine without a password prompt (a key
  or an agent), as for TRAMP.
- The agent program must be installed on that machine, on its `PATH`,
  and logged in there. Its sessions are on that machine: a send to
  `pi-tower` continues the conversations of pi on tower.
- toko looks for the program and the directory on that machine. The
  question before the first run shows the full directory, with the
  host.
- toko writes the prompt to a temporary file of that machine (mode
  600). The program reads it as its standard input, and the file goes
  before the program starts.
- The run gets no `TOKO_DB`: the skill
  [toko-recall](#toko-recall) cannot read your database from there.
- Review changes is not available: toko takes no snapshot of a remote
  folder.

The other way is the skill [toko-machines](#toko-machines): the agent
runs on your computer and runs only its commands on the other machine.

### herdr-core agents

Herdr core, the program `hc`,
runs claude and pi in terminals that stay alive, on this computer and
on other machines. You work in these sessions yourself. toko.el can
send a card to such a session and read its reply: the session is an
agent of the kind herdr-core. A Direct agent is a program that toko
runs for one send; a herdr-core agent is a session that you run.

**Send dialog.** The Send dialog has two tabs: Direct (the agents of
toko) and herdr-core. It opens on the tab of your last choice. The two
tabs have the same width, so the dialog does not move when you change
the tab. The tab herdr-core has two columns. At the left, Terminal:

- A search field. Type words of the name, the place (for example
  `rary / Emacs-Toko`), the folder, the agent or the machine. The
  arrows select a terminal, `RET` sends.
- The agent terminals of `hc ls`. Recent comes first: the last 3
  terminals that you sent to and that are still in the list. Then
  "This computer · N", then each machine (`tower · N`), with its other
  terminals. In a group, the ready terminals come first (idle, done),
  then the working ones, then the ones that need you.
- A row shows the name of the terminal (else its place, else its
  address), then the program, the place when the title is not the
  place, and the folder: `claude · ~/dev/app`. A dot and a badge give
  the status: green `idle` or `done` (the terminal takes a send), blue
  `working`, amber `needs you`, gray `unknown`. The badge also counts
  the queued sends, for example `working · 2 queued`.
- A machine that hc cannot reach is a dim line with its state and its
  short reason, for example "192.168.43.78 · unreachable" and "No route
  to host".
- New session...: a name, a folder, the program (claude or pi) and the
  machine. toko starts the program in a new terminal (`hc run`), then
  sends the card when the new agent is idle. Browse... under the field
  Folder opens the folder dialog of the system. It works for this
  computer only: on another machine, type the folder.
- Add a machine...: add a machine to hc (see below).
- Refresh: list the terminals of hc again.

At the right:

- When: Now, When idle, or Date and time... (the time picker, as in
  the tab Direct, see [Send later](#send-later)).
- Context: This card, Last exchange or Whole chain, as for a Direct
  agent (several selected cards go in one prompt), and Clear context
  first: toko sends `/clear` (claude) or `/new` (pi), waits until the
  agent does not work, then sends the card.

The dialog runs `hc ls` in the background when it shows the tab. The
command palette (`C-k`) has a row "Send to herdr-core · PLACE" for each
agent terminal of the last list, and it lists the terminals again in
the background when it opens.

**The send.** toko pastes the text of the card in the terminal
(`hc send`), then this sentence: write the final answer to the file
`~/.cache/toko/herdr/SEND/reply.md` (or `reply.json`, see
`toko-reply-format`) on the machine of the terminal, with the front
matter of the [reply contract](#reply-contract). The agent makes the
folder. A local terminal gets the absolute name of each image of the
card; a terminal on another machine gets a copy of each image there
(`hc put`) and the name of the copy.

**The live node.** The send has a live node, as a Direct send:
`[working 2:14] claude · rary / Emacs-Toko`, with the last 10 lines of
the screen of the terminal (every 2 seconds while the board shows).
Its action bar and its context menu have:

| Button | Action |
|---|---|
| Show details | The terminal, the machine, the folder, the reply file, the state and the sent text. |
| Interrupt (Esc) | Press Esc in the terminal: the agent stops its task. The send still waits. |
| Use screen reply | Make the answer card from the screen text now. |
| Open terminal | `hc attach ADDRESS` in a terminal buffer `*toko herdr: PLACE*` (eat, vterm or term, see `toko-agent-terminal`). `C-\` detaches. |
| Stop waiting | Forget the send. The agent goes on in its terminal. |

**The reply.** toko reads the reply file when the status of the
terminal becomes idle or done, and every 15 seconds while the send
waits (`toko-herdr-agent-poll`): an agent with background tasks writes
the file later. toko takes the file only when it has the same size in
two reads in a row, so it never reads a file that the agent still
writes. Then the answer card comes as for a Direct agent: its title,
status and choices, the edge color, the inbox, and the footer
`claude · rary / Emacs-Toko · 4 min 12 s` (no tokens). When the
terminal is idle for 2 minutes (`toko-herdr-agent-fallback`) and no
file exists, toko takes the last answer of the session file of a local
claude (`~/.claude/projects/FOLDER/`) or pi (`~/.pi/agent/sessions/`),
else the screen text. A toast says "No reply file: used the session
text" (or "the screen text"), with Details.

**Needs you.** When the agent waits for you (status `blocked`, or
`error`), the live node turns amber, `[needs you 3:02]`, and shows the
question of the screen: its text, the options `[1] Yes`, `[2] ...`,
and the tabs of a question of several parts, with a check on the tabs
that have an answer. To answer:

| Key or button | Action |
|---|---|
| `1` to `9` on the selected live node | Choose that option. |
| Answer... | A panel next to the node: a click on an option chooses it; a text in the field and `RET` answers with the text. |
| Esc | Press Esc in the terminal. |
| Open terminal | Answer in the terminal itself. |

A screen that toko cannot read shows its last lines with Answer...,
Esc and Open terminal. When the board does not show, an item "claude
needs you" goes to the inbox (amber), a toast "claude needs you:
TITLE" with Answer shows on the board of the selected window, and a
desktop notification shows when no frame has the focus (see
[Notifications](#notifications)). `J` opens the board and selects the
live node. The item goes when the agent works again.

**Queue.** A terminal is busy while it works or needs you, or while a
send of toko waits for its reply there. Now sends at once to a working
terminal (the agent reads the text after its task), but a send waits in
the queue of the terminal when the terminal needs you, has a send of
toko, or when you choose When idle or Clear context first. The next
queued send starts when the terminal is idle again and the send before
it has its answer. The queue of a terminal is the queue of the agent
name `herdr-core:ADDRESS`, for example `herdr-core:t2g` or
`herdr-core:tower/t12`: [Tasks and inbox](#tasks-and-inbox) shows these
sends with the other planned sends. Date and time... is a scheduled
send (see [Send later](#send-later)).

**A reply to the answer.** The answer card keeps the agent
`herdr-core:ADDRESS` and the session ADDRESS in its thread. Reply opens
the Send dialog on the tab herdr-core with that terminal, so `RET`
sends to the same session. A choice of the answer goes there too. Open
in terminal attaches to the terminal. Review changes works for a
terminal on this computer: toko takes the git tree of its folder before
the send and after the answer.

**Other machines.** A terminal of another machine has the address
`MACHINE/tN`. hc reaches the machine itself: toko reads the reply file
there (`hc file read --on MACHINE`), copies the images there, and
attaches to the terminal as for a local one.

To add a machine, use Add a machine... under the list of the tab
herdr-core (or `hc machine add TARGET` in a shell). The panel has:

- SSH target: how ssh reaches the machine, for example `tower` (a Host
  of `~/.ssh/config`: `TAB` completes these names), `user@10.0.0.7` or
  `user@host:2222`.
- Name: the name of the machine in the addresses (`NAME/t7`). Empty:
  the host name.

Add runs `hc machine add --install TARGET`. hc reaches the machine
with ssh, so the ssh key must work without a password. When the
machine has no hc (or an old one), hc copies itself there. Then the
list shows the machine and its terminals. When hc fails, the panel
shows its error under the field SSH target.

**A restart.** The table `herdr_sends` keeps each send after its text
went. A send that waits for its reply comes back when the database
opens: its live node at its place, the watcher, the reads of the reply
file. So a restart of Emacs does not lose a reply. The answered and the
stopped sends stay in the table as history. A board that you close
stops the sends of its live nodes, as for a Direct send.

**Without hc.** The tab herdr-core says "hc is not installed", and the
palette has no row for hc. No hc process runs while no send to hc runs
or waits and the dialog does not show the tab.

Limits:

- The watcher (`hc events`) runs while a send to hc runs or waits in a
  queue. A short "working" between two events is not lost: hc sends
  each change.
- The session text works only for a local claude or pi. The fallback
  of a remote terminal is the screen text.
- toko does not press `--force`: a send to a terminal that needs you
  waits in the queue.
- Now to a working agent types the text at once: the agent reads it
  after its task.

### Variables of a run

An agent run on your computer gets these environment variables. An
agent on another machine gets none of them.

| Variable | Value |
|----------|-------|
| `TOKO_DB` | The file of the database (`toko.db` in `toko-directory`). The skill [toko-recall](#toko-recall) reads it. |
| `TOKO_CARD` | The ID of the card of the send (the question). |
| `TOKO_AGENT` | The name of the agent. |
| `TOKO_AGENTS` | The names of all the agents, with `,` between them. |
| `EMACS_SOCKET_NAME` | The socket of the server of this Emacs (`EMACS_SERVER_FILE` for a TCP server). |
| `TOKO_EMACSCLIENT` | The `emacsclient` of this Emacs, when it is there. |

The option `toko-agent-board-access` (default `t`) gives the variables
from `TOKO_CARD` on. With them, the skill [toko-board](#toko-board)
adds cards to the board. When this Emacs has no server, the first such
run starts one, with the name `toko-PID` (PID is the process ID of
Emacs): it does not stop or replace the server of another Emacs. When
this Emacs has a server, the run uses it. With nil, toko starts no
server and the run gets only `TOKO_DB`.

### Conversations

Toko keeps the current session of each agent in the database, so a
conversation continues after a restart of Emacs. A send continues:

1. no session (a new conversation) when "Clear context first" is on;
2. the session of the answer that the card replies to, when that answer
   comes from the same agent. So a thread stays in its own
   conversation;
3. else the current session of the agent.

In case 2, when the answer already has an older follow-up, the send
continues a copy of the session (a fork): claude gets `--fork-session`,
pi gets `--fork SESSION` in place of `--session-id SESSION`. So the
session of the older follow-up does not change.

After a good run, the session of its output becomes the current
session of the agent.

### Context choice

The Context part of the Send dialog:

| Context | Prompt |
|---------|--------|
| This card | The card only. |
| Last exchange | The previous question and its answer in the thread, then the card. |
| Whole chain | All the cards of the thread from its first question that are not archived, then the card. |

With Last exchange and Whole chain, the prompt is Markdown: each
earlier card under `## Question` or `## Answer (AGENT)`, then the card
under `## Follow-up`.

### Clear context

Clear agent context... in the context menu of the board background (or
`M-x toko-agent-clear-context`) makes the next send to an agent start
a new conversation. The switch "Clear context first" of the Send dialog
does it for one send.

### Models

A send can give a model. Then `--model MODEL` comes after the
arguments of toko and before `:args`. Without a model, the agent uses
its own default model.

A model name is a letter or a digit, then at most 127 letters, digits
or `.`, `_`, `:`, `/`, `@`, `-`. So a model name is never an option and
has no space. Toko refuses another name.

A model that is not in the `:models` of the agent is a custom model.
Toko keeps the last 10 custom models of each agent, the newest first,
and shows them after the models of the agent.

### Agent options

A send can add arguments to the command of a `claude` or `pi` agent:
the presets (the Permissions choice and the Options switches), then the
extra arguments. They
come after `--model MODEL` and before the `:args` of the agent:

    claude -p --output-format stream-json --verbose --include-partial-messages \
      --resume SESSION --model opus \
      --dangerously-skip-permissions --add-dir ../shared --verbose

Here `--verbose` is in the `:args` of the agent.

The option `toko-agent-flag-presets` gives the presets of each kind, as
`(LABEL ARGS DETAIL &optional DANGER GROUP)`. The presets of one GROUP
exclude each other: the dialog shows them as one row of choices, and the
first preset of the group without ARGS is the default. The other presets
are switches. The defaults:

| Kind | Preset | Arguments | Meaning |
|---|---|---|---|
| claude | Permissions: Ask (default) | none | The agent uses the permission settings of its folder. |
| claude | Permissions: Plan | `--permission-mode plan` | The agent makes a plan and does not change files. |
| claude | Permissions: Accept edits | `--permission-mode acceptEdits` | The agent changes files without asking. Other tools still need a permission. |
| claude | Permissions: Skip all (dangerous) | `--dangerously-skip-permissions` | The agent runs every tool without asking. Use it only in a folder you trust. |
| claude | High effort | `--effort high` | The model thinks more before it answers. |
| pi | Read-only tools | `--tools read,grep,find,ls` | The agent can read the files but cannot change them. |
| pi | Trust project files | `--approve` | pi trusts the project-local files for this run. |
| pi | No context files | `--no-context-files` | pi does not load AGENTS.md and CLAUDE.md. |

Extra arguments are free arguments for the program. Toko refuses:

- an empty argument and an argument with a newline;
- for `claude` and `pi`, the options that toko sets itself: `-p`,
  `--print`, `--output-format`, `--resume`, `-r`, `--session-id`,
  `--mode`, `--fork`, `--fork-session` and `--model` (also as
  `OPTION=VALUE`). For `--model` the message is "toko sets --model
  itself: use the Model choice".

A `plain` agent takes extra arguments too, before its `:args`.

The card text never goes into the arguments: it goes to the standard
input. The arguments go to the program without a shell.

The presets and the extra arguments stay with the send: the live node
and `toko-runs` (column Arguments) show them, Run again and a queued
send keep them, and Send later saves them in the table `scheduled`
(column `extra`, a JSON list).

### Remembered choices

After each send, toko saves the agent, and for this agent the model,
the context, the clear choice, the presets that are on and the extra
arguments. The next Send dialog starts with them:

- the agent of the answer that the card follows (a reply), else the
  agent of the last send (or the first agent that is installed);
- the last model of this agent (or its default model);
- the last context of this agent, but This card when the card has no
  thread parent;
- the presets and the extra arguments of the last send to this agent;
- "Clear context first" off, and Send now.

A change of agent in the dialog takes the last model, context, presets
and extra arguments of that agent. `C-u a` sends with them too. Run
again uses the model, the context, the clear choice and the arguments
of the failed run.

### Agents added in toko

You can add an agent without a change to your init file: "Add an
agent..." in the Send dialog, or `toko-agent-add` from Lisp. Toko keeps
it in the table `agents` of the database. `M-x toko-agent-remove`
removes it, after a confirmation.

From Lisp:

```elisp
(toko-agent-add "reviewer" 'claude :directory "~/dev/app/" :models '("opus"))
(toko-agent-add "aider" 'plain :program "aider"
                :args '("--message-file" "/dev/stdin" "--yes"))
```

The dialog gives no arguments to a `plain` agent: use `toko-agent-add`
for a program that needs arguments. Browse... under the field Directory
opens the folder dialog of the system, and Browse... under the field
Program (a `plain` agent) the file dialog. You can still type a path
there (`C-l` in the GTK dialog).

The rules:

- The name is not empty, and no other agent has it.
- The kind is `claude`, `pi` or `plain`. A `plain` agent needs a
  program.
- The program (by default the kind name) must be on the `PATH`.
- The directory, when you give it, must exist.

The agents of `toko-agents` come first, then the agents of the table.
When an agent of the table has the name of an agent of `toko-agents`,
the agent of `toko-agents` wins.

### Reply

Reply on an answer card (its action bar, its context menu, or Write a
reply in the panel Choose) adds a new empty card under the answer, in
the column of the answers, with an edge from the answer and the tag
`reply`, and opens its editor. Write the follow-up, then `C-c C-c`
(Save in the header line): the editor saves and closes, and the Send
dialog opens with the agent of the answer. The first line of the
editor is the title of the reply, the next lines its text. The dialog
shows this title. `RET` sends the reply in
the conversation of the answer, also when the agent has moved to
another session. `Esc` keeps the reply on the board, not sent: `a`
sends it later. The dialog does not open when the reply stays empty,
after Cancel (`C-c C-k`), or when the reply has an answer or a run.

![A reply continues the conversation of its answer](agent-reply.png)

### Reply contract

All agents give their reply in one format: Markdown that starts with
a front matter.

```markdown
---
title: Toast fixed, tests green
status: done
choices:
  - Push now
  - Add a test first
---
Body in Markdown...
```

- toko adds the text of `toko-agent-reply-hint` at the end of each
  prompt to claude and pi: it asks for this front matter. A `plain`
  agent does not get it. Set the option to nil to remove the text.
  The old name `toko-agent-choices-hint` still works.
- The front matter counts only when the text starts with a line `---`
  (blank lines can come before it) and the next line `---` comes in
  the first 30 lines. Else all the text is the body.
- `title`: the title of the answer card. Without a title, the card is
  "Answer: TITLE" with the title of the question.
- `status`: `done`, `needs-input` (the agent waits for you) or
  `failed` (the agent could not do the task). Another value, or no
  value, is `done`. The table `threads` keeps the status. See
  [Status of an answer](#status-of-an-answer).
- `choices`: one choice on each line after `- `, under the line
  `choices:`. toko keeps the first 5 that are not empty. See
  [Choices](#choices).
- Other keys do not count. The front matter does not show on the card.
  The live node shows the stream of the agent as it comes, front
  matter included.
- The old format still works. Without a front matter, a first line
  `# TITLE` gives the title (the line leaves the body), and a
  `toko-choices` block at the end gives the choices. When a front
  matter and a block are both there, the choices of the front matter
  win, and the block leaves the body.
- A reply can also be a JSON object with a string `body`, and the
  keys `title`, `status` and `choices` (an array of strings).
- The import of the exchanges of a terminal (see
  [Open in terminal](#open-in-terminal)) reads the answers in the same
  way.
- A herdr-core agent writes its reply to a file
  (`toko-agent-reply-instructions` with the file): see
  [herdr-core agents](#herdr-core-agents).

For an agent that writes its reply to a file:

| Name | Meaning |
|------|---------|
| `(toko-agent-read-reply TEXT)` | Read a reply. The value is a plist `(:title STRING-OR-NIL :status SYMBOL :choices LIST :body STRING)`. |
| `(toko-agent-reply-instructions &optional FILE)` | Without FILE, `toko-agent-reply-hint`. With FILE, the text also asks the agent to write only its final answer to that file, with no log of its tools, after all its background agents and tasks end. |
| `(toko-agent-reply-file FILE)` | FILE with the extension of `toko-reply-format`: `.md` or `.json`. |
| `toko-reply-format` | `markdown` (the default) or `json`: the format that `toko-agent-reply-instructions` asks for in a reply file. |

### Status of an answer

- `needs-input`: the edge of the answer is amber until you reply, as
  an answer with choices. The contextual button is Reply.
- `failed`: toko makes the answer card (its body tells why), and its
  edge is dashed red. When no frame with the focus shows the board,
  the inbox gets a failure item "AGENT failed" for the answer card.
  Run again needs the live node of the run, and the live node goes
  when the answer comes: use Reply to ask again.

### Choices

New to this? Read [the guide](agents-guide.md#the-agent-asks-you-click).

An agent can ask you to choose before it continues. It puts the
choices in the front matter of its reply (see
[Reply contract](#reply-contract)), 2 to 5 short choices:

```markdown
---
title: Two ways to fix it
status: needs-input
choices:
  - Fast fix, small
  - Clean fix, 1 day
  - Stop
---
```

- The old block still works: a fenced code block with the language
  `toko-choices` at the end of the answer (blank lines can follow it),
  one choice on each line after `- `. A block at another place is
  normal text.
- The answer card shows the text, then the list **Choose:** with the
  choices. The table `threads` keeps the choices.
- On an answer with choices and no reply, the contextual button of the
  action bar is Choose in place of Reply. It shows the panel Choose
  next to the card: one row for each choice. A click on a row, its key
  `1` to `5`, or `RET` on the selected row sends that choice. Write a
  reply (`r`) adds an empty reply card, as Reply does. `Esc` closes the
  panel. After a reply, the button is Reply again.
- The context menu of the card has the submenu Choose, with one item
  for each choice.
- In the thread view, a line under the last answer shows the choices
  as buttons: `[1] Fast fix, small   [2] Clean fix, 1 day   [3] Stop`.
  A click on a button, or its key `1` to `5`, sends that choice.

A choice makes a reply card, with the tag `reply` and an edge from the
answer. Its title is the choice, cut at 60 characters. Its body is the
full choice when the title is shorter. toko sends the reply at once to
the agent of the answer, in the same conversation.

### Review changes

New to this? Read [the guide](agents-guide.md#see-what-the-agent-changed).

toko shows the files that an agent changed in one send. Before the
send starts, toko takes a snapshot of the folder of the agent; when the
answer comes, it takes a second snapshot. A snapshot is a git tree of
the work tree: the tracked files and the new files that `.gitignore`
does not exclude. toko adds the files to a copy of the git index:
your index and your files do not change.

- git runs in the background: Emacs does not wait for it. The agent
  gets its prompt when the first snapshot is there, so it changes no
  file before it.
- The folder must be in a git work tree on this computer. A remote
  folder (TRAMP) or a folder without git gives no snapshot.
- When the two snapshots differ, the table `changes` keeps them, and
  the footer of the answer card ends with the count, for example
  "opus · 38 s · 12k tokens · $0.04 · 2 files changed". The count comes
  a moment after the answer, when git ends.
- When another send ran in the same work tree during the send, the
  changes buffer starts with the line "Another send ran in this
  project at the same time: the diff can include its changes."
- Open the changes with Review changes in the context menu or the More
  panel of the answer, with the row "Review changes of the selected
  answer" of the command palette, with `M-x toko-review-changes`, or
  with the `[Review changes]` button under the answer in the thread
  view.
- The buffer `*toko changes: TITLE*` shows `git diff --stat`, then the
  `git diff` of the two snapshots, in the look of the history. Its
  folder is the top folder of the work tree.
- `C-u C-c C-a` (or Undo a hunk in the header line) undoes the hunk at
  point in its file: Emacs changes the buffer of the file, then you
  save it. `q` closes the buffer.

### Open in terminal

New to this? Read [the guide](agents-guide.md#continue-in-a-terminal).

Open in terminal opens the conversation of an answer in the
interactive mode of its agent, in an Emacs terminal buffer. Use it
when the agent asks for a permission, when you want to guide it step
by step, or for a long task that you want to watch.

- Open it with Open in terminal in the context menu or the More panel
  of an answer, in the command palette, in the header line of the thread
  view (key `t`, the message at point), with the `[Open in terminal]`
  button under the last answer in the thread view, or with `M-x
  toko-agent-open-terminal`. On a question card, toko uses the
  session of its answer.
- toko runs `claude --resume SESSION` or `pi --session-id SESSION`,
  with the `:args` of the agent without the options of the print mode
  (`-p`, `--output-format`, `--verbose`, `--include-partial-messages`,
  `--mode`), in the directory of the agent. It is the same session:
  the next send from the board continues what you did in the terminal.
- When the statistics of the answer have a model, the terminal gets
  `--model MODEL` (claude and pi), as a send.
- A local agent gets the variables of a send: `TOKO_DB`, `TOKO_CARD`
  (the answer), `TOKO_AGENT`, `TOKO_AGENTS` and the socket of the Emacs
  server. So the skills toko-recall and toko-board work in the
  terminal.
- The buffer is `*toko term: AGENT TITLE*`. When a terminal of toko
  runs on this session, toko shows it and does not start a second one.
- While the terminal runs, a send that continues its session stops
  with the message "The conversation is open in a terminal (BUFFER).
  Close it first.": the card is not sent. This is true for Send, a
  reply, a choice and the queue. Two programs on one session at the
  same time can break it.
- In the other direction, Open in terminal refuses a conversation that
  a running or a queued send continues, with the message "A send of
  toko continues this conversation now: wait for its answer".
- Quit the agent (or kill the buffer): the exchanges of the terminal
  come back to the board. At the open, toko notes the size of the
  session file: `~/.claude/projects/FOLDER/SESSION.jsonl` (or
  `$CLAUDE_CONFIG_DIR/projects/...`) for claude,
  `~/.pi/agent/sessions/FOLDER/TIME_SESSION.jsonl` (or
  `$PI_CODING_AGENT_DIR/sessions/...`) for pi. At the close, it reads
  the new lines. Each message that you wrote becomes a reply card with
  the tags `reply` and `terminal`. The last text of the agent in that
  turn (after its last tool use) becomes its answer card, with the
  title and the choices of its reply (see [Reply contract](#reply-contract)): same agent,
  same session, an arrow with the color of its state. The cards follow
  the newest answer of the session in its thread, in the column of the
  answers. Tool uses, tool results, commands (`/clear`, `/exit`),
  system messages and summaries do not become cards. A turn without
  text of the agent is not added. toko says "N exchanges of the
  terminal added to the board", or "The conversation continues from
  the board: the next send resumes it" when there is no new exchange.
- When toko cannot read the session file, it says so and adds no card.
  The exchanges of an agent on another machine stay in the terminal.
- A `plain` agent has no session: the command is not available.
- The terminal is `toko-agent-terminal`: `auto` (the default) uses eat,
  else vterm, else the terminal of Emacs (`term`). We recommend eat: it
  is fast, it needs no compiled module, and it is on NonGNU ELPA. Under
  `emacs -Q` (as `make run`), toko activates the installed packages
  first. When eat and vterm are not there, toko asks one time in a
  session: "Install the package eat (NonGNU ELPA)?". `n` uses `term`.
- An agent on another machine (TRAMP) opens on that machine with eat
  or vterm. `term` runs only on this computer: toko says "Open in
  terminal works only for a local agent".
- A `/clear` of claude in the terminal starts a new session: the
  exchanges after it are in another file and do not come back. The
  next send from the board continues the session of the answer.

### Tidy a chain

The answers of a conversation make a column at the right of the first
question:

- The first answer (and its live node before it) goes at the right of
  its question, at the same top, 120 units away.
- A reply goes under its answer, 60 units away. The answer of the
  reply goes under the reply, in the same column. A second send of the
  same question goes under the first answer.
- A node in the way pushes the new card down, never to the side: the
  column stays straight and no card covers another.

Tidy chain puts a whole chain in this layout: `y` on a card, or Tidy
chain in the context menu of a card with an arrow to another card.
The chain is the cards that arrows reach from the card (the same
chain as Collapse chain). Its first card stays in place. The other
cards glide to their places:

- The cards that arrows reach from a card make a column at its right,
  the oldest card first.
- The plan cards (the arrows with the label "plan") make a column
  under the first card, the oldest first. The answers of each plan
  card make a column at its right.
- The places are on a grid of 20 units from the first card.
- A group frame is not in the way: a chain in a group stays in it.

Tidy board, Expand on a stack and the place of a new plan card use the
same layout. The change is one undo step
(`C-/`). A key during the glide puts the cards at their end places
first: an undo then reverts the whole glide. A stack stays collapsed: Tidy chain does not move its cards.
To put the whole board in order, see [Tidy the board](#tidy-the-board).

![Tidy chain: the question at the left, the answer at its right, the reply under the answer](tidy-chain.png)

### Queue

An agent runs one send at a time: claude and pi cannot run two
prompts at the same time in one session. A send to an agent that runs
goes to the queue of the agent.

- The card shows a live node at once, with a dashed gray edge. When the
  send starts, the edge becomes a `flow` edge. The title of the node is
  `[queued N] AGENT · MODEL` (N is the place in the queue) and its text
  is "Waiting for AGENT:", then "N sends before this one."
- When the run before it ends (answer, failure or stop), the next send
  of the queue starts, in order. A failure does not stop the queue.
- A queued send that cannot start (for example, its conversation is
  open in a terminal) stays on the board as a failed run: the title
  "AGENT could not answer", the reason, and Run again.
- The session rule applies when the run starts, not when the send goes
  to the queue. So a queued follow-up continues the session that the
  run before it made.
- Remove from the queue (context menu of a queued node, a delete of
  the node, or Cancel in the Tasks panel) removes the send. The other
  sends move up.
- The card of a queued send shows the label `when idle #N` (N is the
  place in the queue) after its tags, in italic.
- The Tasks panel changes the queue (see [Tasks and inbox](#tasks-and-inbox)):
  Up and Down (`M-<up>`, `M-<down>`) move a send in the queue of its
  agent, and Send now (`N`) moves it to the head: it starts when the
  run before it ends. Send now in `toko-runs` (`N`) does the same.
- A queued send reads the text of its cards when it starts, not when
  it goes to the queue. Edit the card while the send waits: the agent
  gets the new text.
- There is one queue for each agent name, for all boards. Two agents
  run at the same time.
- The table `queued` keeps each queued send, so the queue survives a
  restart of Emacs, in its order (the column `place`). When toko opens
  its database, the queued sends come back in their order: each one opens the buffer of its board (no
  window shows it) and gets its queued live node back, and the first
  send of each agent starts. The message "toko: 2 queued sends resumed"
  shows. You accepted these sends before: they do not ask again. A send
  whose card is not on its board any more goes, with the message
  "toko: the send to AGENT did not start: The card is not on its
  board". A card that a stack hides sends from the stack. A send that
  runs when Emacs stops is not saved: start it again. A send with a
  dangerous preset asks first (see [Safety rules](#safety-rules)).
- A queued send leaves the table when it starts, when you remove it
  from the queue (context menu, Stop in `toko-runs`, Cancel in the
  Tasks panel, a delete of its live node), when you kill the buffer of
  its board, and when you delete its card or its board.

### Send later

When in the Send dialog (In 1 hour, Tomorrow 9:00, Date and time...)
sends the card at a time that you give. Send later... in the context
menu of a card, or `A` on a board, shows the long Send dialog and the
time picker over it at once. Choose the time, then press `RET` to
schedule: the button of the dialog is Schedule.

**The time picker.** Date and time... shows the panel "Send at". The
panel Remind me shows the same panel with the title "Remind at" (see
[Reminders](#reminders)). The panel has three parts:

- The quick times: In 10 min, In 1 hour, Tomorrow 9:00 and Monday 9:00
  (the next Monday, never today). A quick time gives the day and the
  time.
- The calendar of the month. Today has a ring, and the chosen day is a
  full disc. A click on a day selects it, and a double click on a day
  chooses it. A new day keeps the time. The two buttons next to the
  name of the month show the previous and the next month.
- The field Time. It is empty at the start and has the focus: type a
  time. The detail under the field shows the time and the delay, for
  example "Sat 5 Dec, 18:00 · in 3 h 20 min".

The first time is the time that the dialog had, else the next full
hour. The field Time accepts these texts:

| Text | Time |
|------|------|
| A time of day: `18:00`, `18h30`, `18` | This time on the day of the calendar. |
| A delay: `in 10 min`, `10m`, `+2h`, `in 3 days`, `1w` | The delay from now. The units are `m`, `min`, `minute`, `h`, `hr`, `hour`, `d`, `day`, `w` and `week`, also in the plural. `+1m` is 1 minute, not 1 month as in Org. |
| An Org date with a time: `fri 9:00`, `tomorrow 9:00`, `2027-01-15 9:00` | The date and the time. The calendar goes to the day. |

A text that toko cannot read shows "Cannot read this time: try 18:00,
in 10 min or fri 9:00" under the field. A time in the past shows "This
time is past", and Choose refuses it.

| Key or mouse | Action |
|---|---|
| `RET`, Choose, a double click on a day | Use the time. The dialog shows again. |
| `<escape>`, `C-g`, Cancel | Close the time picker. The dialog shows again with the time of before (Send now when it had no time). |
| `TAB`, `S-TAB` | Go to the quick times, the calendar or the field Time. |
| `<left>`, `<right>` | Select the previous or the next quick time. On the calendar: the previous or the next day. |
| `<up>`, `<down>` | On the calendar: the same day of the previous or the next week. |
| `<prior>`, `<next>` | On the calendar: the previous or the next month. |
| `<home>` | On the calendar: today. |

After Choose, the dialog shows a button with the time under the time
chips, for example "Sat 5 Dec, 18:00 · Change...". A click on it shows
the time picker again. The bottom left of the dialog shows the time
of the send, for example "Sends Sat 5 Dec, 18:00".

**What a scheduled send does.**

- The first run of the command in its directory asks now, not at the
  time of the send: you can be away then.
- The card shows the label `later 18:00` (with the date when the send
  is on another day) after its tags, in italic. The label is not a tag.
- At the time, the send opens the buffer of its board (no window shows
  it) and goes through the queue of its agent. A send that cannot start
  shows on the board as a failed run, with Run again.
- Sends with the same time start in the order in which you scheduled
  them (One per card: the reading order).
- The table `scheduled` keeps the send until it starts, so it survives
  a restart of Emacs. When toko opens its database, the timers come
  back. A send whose time passed while Emacs was closed starts at once,
  in the order of the times.
- A delete of the card or of the board also deletes its scheduled sends.
- The send reads the text of its cards at the time of the send.
- The diary and the Org agenda can show the scheduled sends: see
  [Calendar and Org agenda](#calendar-and-org-agenda).

**See, change or cancel a scheduled send.**

- After the schedule, a toast says
  `Scheduled: AGENT gets "TITLE" at 18:00`. Its button Change (`i`)
  shows the panel Tasks with the row of the send selected.
- The Tasks button of the toolbar shows while a send is scheduled, and
  the mode line counts it (`1 scheduled`). `i` shows the panel Tasks:
  the section Planned has the scheduled sends (see
  [Tasks and inbox](#tasks-and-inbox)).
- On the row of the send: Edit (`RET`) shows the Send dialog with its
  choices. Change the time with the button of the time, then press
  Schedule. Cancel (`k`) removes the send. Send now (`N`) starts it
  now.
- `S` lists the scheduled sends (see below).

`M-x toko-scheduled` (`S` on a board, or Scheduled sends in the context
menu of the board background) lists the scheduled sends: card, agent,
time and board.

| Key | Mouse | Action |
|-----|-------|--------|
| `RET` | Show (header line) | Show the card on its board. |
| `N` | Send now (header line) | Start the send at point now, through the queue of its agent. |
| `k` | Cancel (header line) | Cancel the send at point. Asks first. |
| `g` | Refresh (header line) | Read the list again. |
| `q` | Quit (header line) | Quit the window. |

### Running sends

The mode line shows the sends that run, wait or are scheduled, and the
inbox, for example `toko: 1 running, 2 queued, 1 scheduled, 1 answered`.
A count of zero does not show, and the text goes when no send runs,
waits or is scheduled and the inbox is empty. While a send runs, a
spinner turns before the text. The text has the color of the Tasks
button (see below), in bold while the inbox has items. The tooltip
lists the agent and the card title of each running or queued send and
of each item. A click (`mouse-1`) shows
`toko-tasks`. `M-x toko-agent-mode-line-mode` turns the
text off and on (on by default).

`M-x toko-runs` (`R` on a board, Runs list in the Tasks panel, or
Running sends in the context menu of the board background) lists the
running and the queued sends: agent, card, state (`running` or
`queued N`), time (since the start, or since the send went to the
queue) and the arguments of the Options and Extra arguments. Then it
lists the items of the inbox, with the state `answered`, `failed` or
`reminder` and the time they came. The list shows the new state when a
run starts or ends.

| Key | Mouse | Action |
|-----|-------|--------|
| `RET` | Show (header line) | Show the live node on its board and select it. On an item of the inbox, show its card and remove the item. |
| `N` | Send now (header line) | Move the queued send at point to the head of the queue of its agent. It starts when the run before it ends, or at once when its agent does not run. |
| `k` | Stop (header line) | Stop the send at point. A running send asks first. On an item of the inbox, remove the item, with no question. |
| `g` | Refresh (header line) | Read the list again. |
| `q` | Quit (header line) | Quit the window. |

### Tasks and inbox

The inbox keeps the answers and the failures that you did not see: they
came while no frame with the focus showed their board. An answer with
the status `failed` is a failure item (see
[Status of an answer](#status-of-an-answer)). The due
reminders go to the inbox too (see [Reminders](#reminders)). A stop is
not a failure.

- The Tasks button is the first button of the toolbar of each board. It
  shows while a send runs, waits or is scheduled, or while the inbox
  has items. Its badge is the number of running, queued and scheduled
  sends, else the number of items. Its tooltip gives the counts, for
  example "Tasks: 1 running, 1 scheduled". While sends run or wait, a
  ring turns around it, in amber. A scheduled send alone gives no
  ring.
  When no send runs and items wait, a full ring goes around it. The
  color is amber while sends run and no item waits, green when an
  answer or a reminder waits, and red when a failure waits. The mode
  line text has the same color.
- `i` (or a click on the Tasks button) shows the panel Tasks. It has
  three sections; a section without rows does not show:
  - Running: the sends that run. A click on a send shows its live node.
  - Planned: the queued sends, in the order of the queue of each agent
    (badge `when idle #N`), then the scheduled sends (badge `at 23:00`
    today, `at Mon 9:00` in the next 6 days, else `at 14 Dec 9:00`).
    Each row shows the card title, the agent and its directory.
  - To see: the items, the newest first. A click on an answer, a
    failure or a reminder opens its board, selects its card (the red
    live node of a failure) and removes the item.

  One row is selected in the three sections. When the selected card of
  the board has a planned send, its row is selected when the panel
  opens. Mark all seen empties the inbox, and Runs list shows
  `toko-runs`. Outside a board, `M-x toko-tasks` shows `toko-runs`.
- A click on a planned send selects it. The buttons under the section
  Planned act on it:

  | Key | Button | Action |
  |-----|--------|--------|
  | `RET` | Edit | Show the Send dialog of the send with its choices: agent, model, options, context, clear, extra arguments and time. Send replaces the planned send with the new choices (now, at a time, or to another agent); a send to the same queue keeps its place. Cancel keeps the planned send. |
  | `e` | Edit text | Open the card in its editor. The send reads the text of its cards when it starts. |
  | `N` | Send now | A scheduled send starts now, through the queue of its agent. A queued send goes to the head of its queue. |
  | `M-<up>` | Up | Move a queued send up in the queue of its agent. |
  | `M-<down>` | Down | Move a queued send down in the queue of its agent. |
  | `k` | Cancel | Remove the send from its queue or from the schedule, with its live node and its label. |
- `J` (`M-x toko-tasks-next` from any buffer) opens the oldest item.
- A selection of the card of an item on its board also removes the
  item. A delete of the card or of its board removes it too.

### Notifications

When an answer comes and a frame with the focus shows its board, a
toast "AGENT answered" with the action Show shows on the board (see
[Agents](#agents)). Else the answer goes to the inbox, and a toast
"AGENT answered: TITLE" with the action Show (`J`) shows on the board
of the selected window. When the selected window shows no board, the
message `AGENT answered "TITLE" on board BOARD` shows. A failure does
the same with "AGENT could not answer" (action Details) and "AGENT
failed: TITLE". A desktop notification (D-Bus) can also show, with the
title "AGENT answered" or "AGENT failed", the title of the question card
and the action Show. Show opens the board and selects the answer card
(or the question card of a failure), and removes the item of the inbox.

| Option | Default | Meaning |
|--------|---------|---------|
| `toko-agent-notify` | `hidden` | `hidden`: notify when no focused frame shows the board of the run. `always`: notify at each answer and failure. `never`: no notification. In batch mode the default is `never`. |

Without D-Bus, or when the notification fails, a message shows in its
place. A notification error never stops a run.

### Statistics of an answer

toko keeps the statistics of each answer: the model, the duration, the
input, output and cache tokens, and the cost in USD, when the agent
gives them (claude gives all of them; pi gives the tokens and the cost,
and toko measures the duration). They are in the column `stats` of the
table `threads` (a JSON object). The answer card shows them in its
footer, a dim line at its bottom: `opus · 38 s · 12k tokens · $0.04`.

| Function | Value |
|----------|-------|
| `(toko-agent-answer-stats CARD)` | A plist `(:model :duration-ms :input-tokens :output-tokens :cache-tokens :cost-usd)` of the answer CARD, or nil. A key without a value is not there. |
| `(toko-agent-card-footer CARD)` | The footer of the node of CARD: the label of its statistics, or nil. |
| `(toko-agent-stats-label STATS)` | A short text, for example `opus · 38 s · 12k tokens · $0.04`. The tokens are the input and the output tokens. A cost under one cent is `<$0.01`. |

### Safety rules

- The program runs without a shell (`make-process` with a list). The
  card text goes to its standard input, never into a command line.
- A session ID from an agent output is used only when it is a letter or
  a digit, then letters, digits, `.`, `_` or `-` (128 characters at
  most). So it is never an option.
- The first run of a command in a directory in a session asks first.
  The question shows the exact command (without the session and the
  model) and the directory. The extra arguments are part of the
  command: a new argument asks again.
- A send with a dangerous preset (Skip all) asks at each send,
  not once per session: "Run claude with --dangerously-skip-permissions
  in DIR? The agent can run any command without asking." A queued send
  asks when you send it, and a send later asks when you schedule it,
  not again when it starts.
- After a restart of Emacs, the queued and the scheduled sends with a
  dangerous preset wait, and toko asks one question for all of them:
  "2 sends from the last session use --dangerously-skip-permissions.
  Keep them?". Yes keeps them in the queue and in the schedule. No
  removes them, with the message "toko: 2 sends with Skip all removed".
  The other sends come back with no question.
- The directory is an option of the agent or of the board
  (`toko-set-board-directory`). The default is `~/`.
- Nothing runs when a board opens: the live nodes of the agents are not
  saved.
- A card text can contain anything. An agent like `claude -p` can read
  and change files in its directory. Choose the directory with care.
- An agent changes the board only through `toko-api` (the script
  `toko-card` calls it with emacsclient): add a card under a card of
  the board of the run, add an edge on that board, list the agents. Each argument is a string
  that toko checks. toko never reads or evaluates a text of an agent as
  Lisp. Only an agent on your computer gets the socket of the server
  (see [Variables of a run](#variables-of-a-run)). The socket lets
  any program of your account run Lisp in Emacs, as for all Emacs
  servers.

### Commands

| Command | Key or mouse | Action |
|---------|--------------|--------|
| `toko-send-to-agent` | `a`, action bar, context menu | Show the Send dialog of the selected card. With `C-u`, send at once with the last choices. |
| `toko-send-now` | `C-u a`, context menu | Send the selected card at once with the last choices. |
| `toko-agent-remove` | `M-x` | Remove an agent that you added in toko, after a confirmation. |
| `toko-agent-reply` | action bar and context menu of an answer | Add a reply card under the answer. |
| `toko-agent-choices-panel` | Choose in the action bar of an answer with choices | Show the panel Choose of the answer: a choice sends it as the reply. |
| `toko-agent-open-terminal` | context menu, More panel, command palette, thread view | Open the conversation of the selected answer in the interactive mode of its agent, in a terminal (see [Open in terminal](#open-in-terminal)). |
| `toko-review-changes` | context menu, More panel, command palette, thread view | Show the files that the send of the selected answer changed, as a diff (see [Review changes](#review-changes)). |
| `toko-agent-clear-context` | context menu of the background | Start a new conversation at the next send. |
| `toko-agent-run-again` | action bar and context menu of a failed run | Run the agent again. |
| `toko-agent-show-details` | action bar and context menu of a live node of a run | Show the command, the directory, the conversation, the status, the error output and the output of the run. |
| `toko-agent-stop` | context menu of a running run | Stop the run. |
| `toko-send-later` | `A`, context menu, More panel, command palette | Show the Send dialog of the selected card and the time picker (see [Send later](#send-later)). |
| `toko-send-each` | `E`, context menu, More panel, command palette | Send each selected card to the agent of its tag (see [Send each](#send-each)). |
| `toko-scheduled` | `S`, context menu of the background | List the scheduled sends. |
| `toko-runs` | `R`, Tasks panel, context menu of the background | List the running and the queued sends, then the inbox. |
| `toko-tasks` | `i`, Tasks button of the toolbar, mode line, context menu of the background, command palette | Show the running and planned sends and the inbox; edit, reorder, send now or cancel a planned send (see [Tasks and inbox](#tasks-and-inbox)). |
| `toko-tasks-next` | `J`, command palette | Open the oldest answer, failure or reminder of the inbox. |
| `toko-tidy-chain` | `y`, context menu of a card of a chain | Put the chain of the selected card in the column layout of the answers, as one undo step. |
| `toko-tidy-board` | `Y`, context menu of the background, command palette | Put the board, or the selected nodes, in rows of blocks, as one undo step (see [Tidy the board](#tidy-the-board)). |

### For a send dialog (Lisp)

These functions give a dialog all the data of a send:

| Function | Value |
|----------|-------|
| `(toko-agent-send NODE AGENT &key model context clear when)` | The one entry point of a send. `context` is `card`, `exchange` or `chain`; `when` is nil (now) or a float time. The Send dialog, `C-u a`, `A` and Run again call it. An AGENT `herdr-core:ADDRESS` is a terminal of hc (`toko-herdr-agent-send`): `when` can also be `idle`, and `model` does nothing. |
| `(toko-agent-send-options NODE)` | A plist: `:card`, `:board-directory`, `:agents` (name, kind, program found, directory, models, session, state `idle`, `running` or `(queued N)`, source `custom` or `table`), `:contexts` (for each context: available, cards, characters, tokens, the first 6 lines of the prompt) and `:defaults`. |
| `(toko-agent-send-defaults CARD)` | The remembered choices of a send of CARD. |
| `(toko-agent-describe-command AGENT MODEL CONTEXT CLEAR &optional CARD)` | The command line as a string, for example `claude -p --output-format stream-json --verbose --include-partial-messages --resume c3039ab9 --model opus`. |
| `(toko-agent-list)` | The agents: `toko-agents`, then the agents of the table. |
| `(toko-send-dialog NODE &optional LATER)` | Show the Send dialog of NODE, short or long as the last dialog of the session. With LATER, the dialog is long, the time is Date and time..., and the time picker shows over it at once. |

## Agent skills

A skill is a folder with a `SKILL.md` file that tells claude or pi how
to do one task. The folder `skills/` of this repository has the skills
of toko.el.

`make install-skills` links each folder of `skills/` in
`~/.claude/skills/` and in `~/.pi/agent/skills/`, when that folder
exists. It prints each link. A link follows the checkout: a `git pull`
also updates the skills. To remove a skill, delete its link, for
example `rm ~/.claude/skills/toko-recall`.

### toko-recall

New to this? Read [the guide](agents-guide.md#the-agent-remembers-your-old-cards).

The agent searches your past cards (prompts, answers and notes) in the
database of toko.el. It uses the skill when you ask about earlier work,
for example "What did we decide about the rary pin?" or "Did we
already fix the stack bug?". The agent cites each card that it uses
with its title, its date and its ID.

The skill has the script `skills/toko-recall/toko-recall`. You can also
run it yourself:

| Command | What it shows |
|---------|---------------|
| `toko-recall [-n N] WORDS...` | The cards with all the words, best match first, with the matched words in `[` `]`. A quoted argument is a phrase. Default 10 cards, at most 50. Archived cards do not show. |
| `toko-recall --card ID` | The card with its tags and its body, and its thread: the cards before it and the cards that come from it. |
| `toko-recall --recent [N]` | The N cards that changed last (default 10). |

The script reads `$TOKO_DB`, else `toko.db` in the default
`toko-directory`. toko.el sets `TOKO_DB` for each agent that it runs.
The script opens the database read only: it never changes your cards.
It needs the `sqlite3` program.

### toko-machines

New to this? Read [the guide](agents-guide.md#the-agent-uses-a-big-machine).

The agent stays on your computer and runs commands on another machine
through `hc` (Herdr 2). It keeps its context and your files on your
computer. It uses the skill when you ask for work on a machine by its
name, for example "Run the tests of myproject on tower", or when you
ask to move a build, a long test run or a Docker image to another
machine.

- The agent uses only a machine with the state `connected` in
  `hc machine ls`. Add a machine with `hc machine add` first.
- A command of less than 10 minutes runs with `hc exec`. A longer job
  runs in a terminal on the machine (`hc run --bg`). The agent waits
  for its end, reads its output and removes the terminal.
- The agent reads and writes the files of the other machine with
  `hc file`.
- The agent asks you before a command that deletes or overwrites
  files, restarts a service, or uses `docker` or `sudo`. The question
  ends with a `toko-choices` block: toko.el shows the choices as
  buttons (see [Choices](#choices)).
- The agent runs at most 3 jobs at the same time, and gives the
  machine, the folder, the command and the exit code of each step.

The skill has no script: it needs only `hc` on your `PATH`.

### toko-board

New to this? Read [the guide](agents-guide.md#the-board-becomes-a-plan).

The agent adds cards to your board: a plan with one card for each
step, notes, or a card with the tag `bug` for a bug that it finds
outside its task. It uses the skill when you ask, for example, "Make a
plan on the board to add the export", "Split this task into steps for
pi and claude" or "Put these notes on the board".

- Each card goes under the card that you sent, with an arrow
  labelled `plan`. The cards of one send make a column, from top
  to bottom, so the answer of each step comes at its right.
- A step has the tag of its agent (`agent-pi`, `agent-claude`). Check
  and change the cards, select them and press `E`: each card goes to
  the agent of its tag (see [Send each](#send-each)).
- The skill works only for an agent that toko runs on your computer,
  with `toko-agent-board-access` on (see
  [Variables of a run](#variables-of-a-run)).

The script `skills/toko-board/toko-card`:

| Command | What it does |
|---------|--------------|
| `toko-card add --title T [--tags a,b] [--from ID]` | Add a card with the body of the standard input, under the card ID (default `$TOKO_CARD`). Print the ID of the new card. A title has 1 to 200 characters, a body 20000 at most, 5 tags at most. |
| `toko-card link FROM TO` | Add an arrow from the card FROM to the card TO. |
| `toko-card agents` | Print the names of the agents, one on each line. |

The script passes each value as a Lisp string to `toko-api` through
`emacsclient`. Out of an agent run of toko, it stops with the message
"toko-card works only in an agent run of toko.el".

The script also passes `$TOKO_CARD`: `toko-api` adds cards and arrows
only on the board of that card. A `--from` card or an end of a link on
another board stops with an error.

This is not a sandbox. The agent runs as your user and gets
`EMACS_SOCKET_NAME`, so any command of the agent can run Lisp in Emacs
with `emacsclient --eval`.

## Threads

`v` on a card (or View thread in its action bar or its context menu, or
`M-x toko-thread`) shows its thread as a chat in the buffer
`*toko thread: TITLE*`. The thread goes from the first question to the
card, then follows the newest follow-up at each step. So a thread that
you open on a question also shows its answer and the replies after it.
A thread has one buffer: open it again and you get the same buffer.

![A thread as a chat: an answer with a heading, a list, inline code and a code block, a question, and the composer of a reply with its word and character counts](thread.png)

- Each card is one message. Its heading line has "You" or the agent
  name (in the color of the agent), the time (with the date when it is
  not today), and on an answer its statistics
  ("opus · 38 s · 12k tokens · $0.04"), its word count ("210 words")
  and the start of the session.
  A title shows in bold, except the default "Answer: ..." title of an
  answer.
- The bodies show formatted, as on the cards: headings, bold, italic,
  lists, inline code and links show without their Markdown or Org
  markup. A click on a link opens it. An image shows in the message,
  480 x 360 pixels at most. Without a graphic display, or when the
  file is not there, its name shows in gray. The prose uses the face
  `toko-card`. A code block stays monospace on a tint, with the colors
  of its language when Emacs has its major mode (as Org source blocks
  do), and the name of the language at its top. Long lines wrap.
- Your messages have a thin gray rule at the left. An answer is a white
  card with a rule in the color of its agent. The text is a column of
  96 characters at most, at the center of the window.
- The header line has the title of the thread, the agent, and the text
  actions Reply, Fork, Export, Show on board, Edit, Refresh and Close.
  The window has no mode line.
- The end of the buffer has the reply line "Reply to AGENT...", a field
  on the column of the messages: a click or `RET` on it writes a reply.
  While the composer is open, the reply line goes: the composer is the
  only input.
- A card with more than one follow-up is a fork point: it shows the
  flat chip "2 branches" and "branch 2 is shown". Click the chip and
  choose a branch to show it.
- During a run of the thread, the end of the buffer shows a card with
  the look of an answer: "AGENT is answering...". The answer shows when
  it comes, and point goes to it when point was at the end. A failed
  run shows a card with a red rule: "AGENT failed: ERROR. Run again
  from the board.".

| Key | Mouse | Action |
|---|---|---|
| `RET` | click the heading line, Show on board (header line) | Show the card on its board: reveal and select it. |
| `n`, `p` | | Go to the next or the previous message. |
| `r` | Reply (header line), the reply line at the end | Write a reply to the last answer, then send it. |
| `1` to `5` | a button of the line of choices | Send that choice of the last answer as the reply (see [Choices](#choices)). |
| `f` | Fork | Write a new question that forks the thread at the message at point, then send it. |
| `t` | Open in terminal | Continue the conversation of the message at point in a terminal (see [Open in terminal](#open-in-terminal)). |
| `e` | Export | Export the thread to a Markdown or Org file. `C-u e` puts the text in a new buffer. |
| `o` | Edit | Open the card at point in the card editor of its board. |
| `g` | Refresh | Read the thread again. |
| `q` | Close | Kill the thread buffer and its composer, and give the window back: the window shows the board again, or goes when the thread opened in a new window. Close asks first when the composer has text. |

A thread can be a bookmark, and `org-store-link` on a message gives an
Org link to its card: see [Bookmarks](#bookmarks) and
[Links to cards](#links-to-cards).

### Reply and fork

`r` opens the composer (the buffer `*toko reply*`) under the thread, in
the format of `toko-default-format`. The composer is one white card on
the column of the messages, with the same left edge and width:

- Its header line has "Reply to AGENT", the hint "The first line is
  the title." and the counts of the text, live as you type ("12 words ·
  64 chars").
- An empty composer shows the placeholder "Reply to AGENT...".
- Its last line has Image, Cancel `C-c C-k` and the primary button
  Send `C-c C-c`.

The thread scrolls to its end, so the last message sits on the
composer. The first line is the title, the rest is the body. A first
line with only an image gives a card without a title: all the text is
the body.

The composer takes images, as the editor of a card does:

- `C-y` pastes the image of the clipboard (see
  [Paste an image](#paste-an-image)). Without an image, `C-y` pastes
  the text, as before.
- `C-c C-x i`, or a click on Image, inserts an image file.
- `M-x yank-media` pastes an image of the clipboard too.

The image goes in `assets/` of `toko-directory`, and a link goes at
point, on its own line: Org `[[file:assets/NAME.png]]`, Markdown
`![NAME](assets/NAME.png)`. The thread shows the image in the message.
The send gives the agent the absolute path of the image.

`C-c C-c` (or Send) makes the card as Reply on the board does: the tag `reply`, a
place under the answer on the board of the answer, an edge from the
answer. Then it sends the card to the agent of the last answer, in the
session of that answer. `C-c C-k` (or Cancel) closes the composer
without a card; it asks first when the composer has text. The reply
line of the thread comes back.

`f` does the same for the message at point:

- On an answer, the new question follows that answer. When the answer
  already has a follow-up, the send forks its session (see
  [Conversations](#conversations)).
- On a question with a parent, the new question follows the same parent.
- On a first question, the new question starts a new thread, and its
  send uses "Clear context first".

### Export

`e` asks for the format (Markdown or Org) and the file (the default is
`TITLE.md` or `TITLE.org`), and asks before it overwrites a file. The
text has a top heading with the title of the first question, then one
heading per message ("You, DATE" or "AGENT, DATE") with the body. A
body in the other format goes in a block without a conversion: a
Markdown body in an Org file goes in a `#+begin_src markdown` block, an
Org body in a Markdown file goes in a fenced `org` block.

### List of the threads

`V` on a board (or `M-x toko-threads`) shows the threads in the buffer
`*toko threads*`: each first question that has an answer, with its
agent, the number of messages of its newest branch and the date of its
newest card. The newest thread comes first. `RET` (or a click on the
title, or Open in the header line) opens the thread, `g` (or Refresh)
reads the threads again, `q` (or Close) kills the list and gives the
window back.

The list has the look of a thread: the title and the text actions
Open, Refresh and Close in a flat header line, dim column names, bold
titles and no mode line.

## Stacks

A conversation with agents is a chain of cards with arrows: the
question, the answer, a reply, the next answer. A stack folds the chain
into one node, and the board gets its room back.

![A stack of 2 cards with the answer as its shown card, and the panel with the list of its cards](stack.png)

### Collapse a chain

On a card with an arrow to another card, `K`, the action bar button
Collapse chain (the layers icon) or the context menu item "Collapse
chain (N cards)" makes a stack. N is the number of cards. The same
context menu has Tidy chain (`y`): it puts the chain in the column
layout of the answers (see [Tidy a chain](#tidy-a-chain)).

- The chain is all cards of the board that edges of kind `arrow` or
  `flow` reach from the card, in both directions. A branch that you
  added by hand is in the chain. Dashed edges do not count: a dashed
  edge to another topic keeps that card out. The result is the same
  from any card of the chain.
- Live nodes, images and groups are not in a chain. A card is in one
  stack at most.
- The order of the cards is the order of the chain: from the first
  card along the edges and the threads, the oldest card first when two
  cards can come next.
- The stack takes the place of the first card. It shows the title of
  the first card, the agents of the answers and the time of the last
  card, a badge "N cards" and two sheets behind it. The style of the
  tags of the first card stays.
- An edge between a hidden card and a card on the board comes from the
  stack, or goes to it. An edge between two hidden cards does not show.
  A delete of an edge on the stack deletes the edge of the hidden card.
- An arrow that you draw to the stack or from it goes to the last card
  that the stack hides: the last card of the chain with Show: First or
  None, the card before the shown card with Show: Last. The arrow shows
  on the stack while it is collapsed, it stays after a reload, and it
  goes to that card after an expand. Undo removes it.
- Collapse is one undo step.

### Show: Last, First or None

- Last (the default): the last card stays visible as a normal card at
  the right of the stack. Edit it, reply to it, send it.
- First: the first card stays at its place, and the stack goes at its
  right.
- None: only the stack.

Each stack keeps its choice. A stack stays collapsed until you expand
it: a restart, a send, an answer, a reply in the thread buffer, an
import and `H` do not expand it. An answer or a reply that joins a
collapsed stack gets its place in the layout at the next expand.

### On the stack

| Action | Result |
|---|---|
| Double click, `RET`, Expand | Expand: the cards show again with their edges, in the layout of Tidy chain (see [Tidy a chain](#tidy-a-chain)). The first card stays at its place with Show: First, else it goes to the place of the stack. A node in the way pushes a card down. A chain in the layout after Tidy chain or Tidy board does not move. When the view does not show the cards, it moves to them. Expand is one undo step: undo (`C-/`) collapses the stack again. |
| Second click on the selected stack, List button | The list of the cards in a panel next to the stack, in chain order: title, then number, "You" or the agent and time, and "Shown" on the shown card. |
| Drag, `S-<arrow>` | The shown card moves with the stack. |
| Context menu > Show | Last, First or None. |
| Context menu > Open thread | The thread of the last card (see [Threads](#threads)). |
| Context menu > Archive all (N cards)..., `DEL` | The menu item asks first. Archives all cards of the stack and removes the stack, as `DEL` on cards does (see [Archive](#archive)). One undo step brings all back. |
| Context menu > Delete, Delete button | Removes the stack and shows the cards again, in the layout of Expand. No card is deleted. |

In the list, a click on a row (or the arrow keys, then `RET` or Open)
opens the card in an editor: the stack stays collapsed. The editor
saves by itself, as the editor of a card on the board. `C-c C-c` (or
the Save button) saves the card and closes the editor. `C-c C-k` (or
Cancel) closes the editor. When the card changed after the open, it
asks "Undo the changes of this edit?" first: Yes puts back the text of
the open. Expand expands the stack, Open thread shows the thread of its
last card, and Show (Last, First, None) changes the shown card.
`<escape>` or a click out of the panel closes it.

### Archived cards

An archived card stays a member of its stack, but it does not count.
The stack stays collapsed.

- The badge "N cards", the list of the cards, Archive all (N cards)
  and the title pill count only the cards that are not archived.
- An archive of the shown card (`DEL`, Archive done cards, the
  library) makes the next card the shown card: the card before it with
  Show: Last, the card after it with Show: First.
- A stack with one card or no card that is not archived ends: its last
  card shows at its place. A restore then puts the card back at its
  place on the board, not in a stack.
- Restore (the library, Undo, a place from the library) brings the
  card back at its place in the chain, with the right badge. When it
  is the last card, it is the shown card again.
- `H` does not show an archived card of a collapsed stack. Expand
  shows it, faded, when the board shows the archived cards.
- An archive or a restore while the board is closed shows at the next
  open.

### Growth

With Show: Last, a new card linked from the shown card joins the stack
and becomes the shown card, at the same place: the answer of an agent,
a Reply card, a follow-up of the thread buffer. The badge counts it.
With First and None, the new card stays out of the stack; Collapse
chain adds it later.

A scheduled send (Send later), a queued send or Run again of a card
that a stack hides runs: the stack stays collapsed. A send of several
cards (Together) runs too when one or more stacks hide some of its
cards. The live node shows with a flow edge from the stack of the
question card. The answer gets an arrow from each card of the send: the
stack of a hidden card shows it. The answer joins the stack at the end of the chain, with
the arrow from its question, whatever the Show choice: with Show: Last
it becomes the shown card.

A reply or a fork in the thread buffer (`r`, `f`) to a card that a
stack hides joins the stack at the end of the chain, with the arrow from
that card, and its answer joins too. A fork of a first question starts
a new thread: its card stays out of the stack.

### Search

The library panel shows "In stack BOARD" at the start of the detail of
a hidden card. Place (`RET` or a click on the row), and `toko-find`,
show the board of the stack, center it on the stack, pulse a ring
around it and open the card in an editor. The stack stays collapsed.

The library shows "In stack BOARD" and "Archived" on an archived card
of a stack. Place restores it in its stack.

A send with the context "Whole chain" follows the thread of the card:
a stack does not change it. An archived card is not in the context.

### Commands

- `toko-stack-collapse`, `toko-stack-expand`, `toko-stack-set-show`,
  `toko-stack-archive-all`, `toko-stack-delete`, `toko-stack-list`,
  `toko-stack-open-thread`.
- `toko-stack-chain` returns the node IDs of the chain of a card.

## Reminders

A reminder brings a card back at a time that you give. Select one or
more cards, then press `@` (or Remind me... in the context menu, the
More panel or the command palette). The panel Remind me has the
choices In 5 minutes, In 30 minutes, In 4 hours, Tomorrow 9:00 and Date
and time.... Date and time... shows the time picker "Remind at" (see
[Send later](#send-later)): a quick time, a day of the calendar, or a
text such as `18:00`, `in 2 h` or `fri 9:00`. After Choose, a button
with the time, for example "Sat 5 Dec, 18:00 · Change...", shows under
the choices: a click on it shows the time picker again. The footer
shows the time. `RET` (Set) sets the reminder, and a toast says
"Reminder set: Tue 1 Dec, 18:00".

- A card has one reminder. A new reminder replaces the old one. On a
  card with a reminder, the panel starts with its time, the footer says
  "Now: TIME", and Clear reminder removes it.
- The card shows the label `remind 18:00` (with the date on another
  day) after its tags, in italic, and `reminder due` after the time.
- At the time, the reminder goes to the inbox (see
  [Tasks and inbox](#tasks-and-inbox)). A toast "Reminder: TITLE" with
  Show (`J`) shows on the board of the selected window, and it stays
  until you act. When the selected window shows no board, a message
  shows. When no frame of Emacs has the focus, a desktop notification
  shows too (see `toko-agent-notify`).
- Show, `J`, a click in the panel Tasks or a selection of the card
  opens the card on its board (the last opened board with the card,
  else the last opened board) and removes the reminder.
- The table `reminders` keeps the reminders, so they survive a restart
  of Emacs. A reminder whose time passed while Emacs was closed is due
  when toko opens its database: one message says "3 reminders are due.
  Press J on a board.".
- A delete of the card also deletes its reminder. The export of a board
  does not keep the reminders.
- The diary and the Org agenda can show the reminders: see
  [Calendar and Org agenda](#calendar-and-org-agenda).

## History

`h` on a card (or History in its context menu, or History in the
library panel) shows the versions of its text in the buffer
`*toko history: TITLE*`.
An edit of the card keeps the old text in the history (the last 50
texts). One edit is one version, from the open of the editor to its
close: the automatic saves and `C-x C-s` of the edit add no other
version. The history keeps the text only, not the title or the tags.
A card has one history buffer: open it again and you get the same
buffer. The buffer shows each change of the card at once.

The history has the look of a thread: the card font on the paper of
the Toko look, no mode line, and a header line with the title of the
card, the number of versions and the actions with their keys. A click
(mouse-1 or mouse-2) on an action runs it. The selected row has a tint.

![The history of a card next to its board](history.png)

One row per version, the newest first:

| Column | Content |
|---|---|
| Saved | The time of the save that made the version, in words: `Today 14:02`, `Yesterday 09:10`, `Nov 28, 14:02`. `Earlier` when the history lost the time (the oldest version of a full history). |
| Change | What the save changed: `Added` (lines only added), `Removed` (lines only removed), `Edited`, or `Created` for the first version (`Oldest kept` when the history is full). The badge `Current` marks the text of the card now, the badge `Marked` the marked version. |
| Size | The change of the word count: `+12 words`, `-3 words`, `Same size`. The first version shows its word count. |
| Text | The first line that the save changed, as plain text. |

Two equal versions next to each other show as one row.

| Key | Header line | Action |
|---|---|---|
| `RET`, `v` | View | Show the version at point in a read-only buffer, in the format of the card (Org or Markdown, see [Markdown mode](#markdown-mode)), in the card font. `q` closes it. |
| `=` | Diff | Show the diff of the version at point against the current text (see below). |
| `e` | Ediff | Compare the version at point and the current text with `ediff`, in the same frame. The end of the session (`q`) kills the two buffers of the versions. |
| `m` | Mark | Mark the version at point (the badge `Marked` shows on its row), or remove the mark. With a mark, `=` and `e` compare the marked version and the version at point, in place of the current text. |
| `r` | Restore | Restore the version at point. It asks first. The current text goes to the history, so nothing is lost. All open boards show the restored text. |
| `g` | Refresh | Read the history again. |
| `n`, `p` | | Go to the next or the previous row. |
| `q` | Close | Kill the history, its previews and its diffs. Each window shows the board again, or goes when the history made it. |

The diff is a `diff-mode` buffer in the same look. The header line
names the two versions (`Today 14:02 → Current`). The text has the card
font. Added lines have a soft green tint, removed lines a soft red
tint, and the words that changed in a line a stronger tint (the refine
of `diff-mode`). The colors come from the Toko palette, light or dark
as toko (see [Light and dark](#light-and-dark)). A hunk starts with
`Line N`. The buffer text stays a unified diff, so the keys of
`diff-mode` work. `q` (or Close) kills the diff only.

![A diff of an old version against the current text](history-diff.png)

From Lisp, `(toko-history CARD)` takes a card ID or the node of a card.

## Works with Emacs

toko.el works with the built-in features of Emacs: Org links, the
board as text (isearch, occur, ispell, imenu and screen readers),
bookmarks, projects, completion, the diary, the Org agenda and
org-protocol. Each part below gives the setup when a feature needs one.

### Links to cards

![Links to cards: the context menu of the card "Release plan" copies its link, C-y pastes it as an Org link in notes.org, C-c C-o on the link selects the card on the board, and a click on the same link in another card selects it too](links.gif)

A link to a card has the type `toko:` and the ID of the card.

| Format | Link |
|---|---|
| Org | `[[toko:ID][Title]]` |
| Markdown | `[Title](toko:ID)` |

Copy link (`toko-copy-link`) puts the links of the selected cards in
the kill ring, one link per line, in the format of
`toko-default-format`. Copy link is in the More panel of a card, in the
group Actions of the command palette and in the Copy submenu of the
context menu of a card. It has no key. A toast says "Link copied:
TITLE", or "3 links copied" for 3 cards.

| Where | Key or mouse | Action |
|---|---|---|
| A card on a board | click the link, or Follow link in the context menu | Open the card of the link. |
| A board | `C-c C-o` | Open the card of the link of the selected card. When the card has more links, choose one first. |
| An Org buffer | `C-c C-o` on the link, or click the link | Open the card of the link. |

Store a link in Org, then insert it:

1. On a board, select one card. In a thread, put point on a message.
2. `M-x org-store-link` (the Org manual suggests the global key
   `C-c l`). Org keeps the link, with the title of the card as its
   description. With no selected card or with more than one, toko gives
   no link.
3. In an Org buffer, `C-c C-l` (`org-insert-link`), then `RET`: the
   last link that you stored is the default.

Choose a card by its title: in an Org buffer, `C-c C-l`, type `toko:`,
then `RET`. The prompt "Card: " shows the titles and the tags of the
cards that are not archived (500 at most, the last changed first).
`TAB` completes a title. Then Org reads the description of the link.

A link opens its card on one board:

1. When a stack hides the card: the board of the stack. The editor of
   the card opens.
2. On a board that has the card: this board.
3. Else the board with the card that you opened last.
4. A card on no board goes to the current board, else to the board
   that you opened last, else to a new board "Inbox".

From a board, the other board shows in the same window, as
`toko-switch-board`. From another buffer, for example an Org file, the
board shows in another window. The card is selected and shows in the
window. An archived card comes back from the archive first, as with
Restore. A link to a card that does not exist gives "No card with the
ID ID".

### The board as text

![The board as text: C-s and "quote" search the board and select "Fix the parser" [1/2], then "Write tests" [2/2], TAB moves the selection and the echo area shows the title of each card, x opens the Org outline of the board at the right, isearch "notes" and RET select "Release notes" on the board, and a click on a card moves point of the outline to its heading](text.gif)

A board is an image: isearch, occur, avy, ispell, imenu and screen
readers cannot read its cards. The board as text shows the same board
as a read-only Org outline in a second buffer, `*toko text: NAME*`.
These tools work in this buffer.

Open it from a board:

- `x`.
- Board as text in the command palette (`C-k`).
- Board as text in the context menu of the board background.
- `M-x toko-board-text`.

The buffer shows in another window. Point is on the heading of the
selected card, else on the first heading.

The outline has these parts:

- The first line is `#+title: NAME (N cards)`.
- Each node of the board is a level 1 heading, in reading order: from
  top to bottom, then from left to right. Nodes whose tops are within
  40 units are on the same row.
- The heading of a card is its title, or the first line of its text
  when it has no title. The tags of the card are Org tags (`:tag:`): a
  character that Org does not accept in a tag becomes `_`.
- The text of a card is under its heading, each line with 2 spaces at
  the start. A line of the card that starts with `*` does not become a
  heading.
- A card with arrows to other cards has a line `Links: [[toko:ID][Title]], ...`,
  with the label of the arrow after the title: `Title (label)`.
- A stack is the heading `Stack: TITLE`, with its hidden cards as
  level 2 headings, in the order of the stack.
- An image or another node has its title, or its file name, and no
  text. The archived cards that the board hides are not in the outline.

| Key | Command | Action |
|---|---|---|
| `RET` | `toko-text-select` | Select the card of the heading at point on the board, and go to the board. On an Org link, `RET` also selects the card. |
| `o` | `toko-text-edit` | Open the editor of the card at point. |
| `C-c C-o` | `org-open-at-point` | Open the link at point. |
| `g` | `toko-text-refresh` | Show the current state of the board. |
| `x` | `toko-text-board` | Go to the board. |
| `q` | `quit-window` | Close the window of the outline. |

The header line shows these keys. The tools of Emacs that work in the
outline:

| Tool | Key | Use |
|---|---|---|
| isearch | `C-s` | Search the text of all the cards. Then `RET` stops the search and `RET` again selects the card. |
| occur | `M-s o` | List the lines that match, from all the cards. |
| avy | your key of `avy-goto-char-timer` | Jump to a word of a card. |
| ispell | `M-x ispell-buffer` | Check the spelling of all the cards. The outline is read only: put point on the card, then `o` to fix the word in the editor. |
| imenu | `M-g i` | Go to a card by its title. |
| Emacspeak | the keys of Emacspeak | Read the cards aloud. The outline has no property drawers, so the screen reader reads only the titles, the tags and the text. |

The outline follows the board. A change of the board (a new card, a
move, an edit, an arrow) shows in the outline after 0.3 seconds
without a key. Point stays on the heading of the same card, else on the
same line. A selection on the board moves point in the window of the
outline to the heading of the card. When the board closes, its outline
closes too.

### Search the board

`C-s` on a board searches the titles and the texts of the cards as
you type. `C-r` starts at the last match. "Search the board..." in the
context menu of the board background and in the command palette does
the same.

1. Press `C-s`. The minibuffer shows "Search board: ".
2. Type a word. At each key, the board selects the first card that
   has the word, in reading order, and shows it. The end of the
   minibuffer gives the count and the title: `[2/5] Fix the parser`.
3. `C-s` goes to the next match, `C-r` to the previous one. `C-s` with
   no word uses the last word.
4. `RET` keeps the card selected. `C-g` puts back the selection and
   the view of before.

The case follows `case-fold-search`. A capital letter in the word
makes the search case sensitive, as in Isearch.

When you select one card, the echo area shows its title. A screen
reader such as Emacspeak reads the echo area, so you hear each card as
`TAB` and `M-<arrow>` move the selection. Set `rary-echo-selection` to
nil to turn it off. To read the text of all the cards, use
[The board as text](#the-board-as-text).

### Bookmarks

A board and a thread can be Emacs bookmarks.

| Key | Action |
|---|---|
| `C-x r m` | On a board or in a thread: make a bookmark (`bookmark-set`). |
| `C-x r b` | Open a bookmark (`bookmark-jump`). |
| `C-x r l` | List the bookmarks (`list-bookmarks`). |

- The default name of the bookmark of a board is the name of the
  board. The bookmark finds the board by its ID, so it works after a
  rename of the board.
- The default name of the bookmark of a thread is "Thread: TITLE",
  with the title of the first card of the thread.
- Each command that reads the Emacs bookmarks shows them too, for
  example `consult-bookmark` of the package Consult.

### Project boards

![The Org agenda of the day shows "Reminder: Call the client" and "Send to claude: Write the release notes" at their times, a click on the reminder selects its card on the board, then C-x p p and "t Toko board" make the board of the project invoice-app](emacs.gif)

The end of this animation shows a project board; its start shows the
[Org agenda](#calendar-and-org-agenda).

`M-x toko-project-board` opens the board of the current project: the
board whose agent directory is the root folder of the project. Outside
a project, Emacs asks for a project first. Agent directory of this
board... in the command palette (`toko-set-board-directory`) sets the
agent directory of a board: then `toko-project-board` finds this board
for the project of this folder.

`C-x p p` (`project-switch-project`) shows the menu of the commands of
a project. toko adds "Toko board" with the key `t` to this menu, when
`project-switch-commands` is a list (the default).

When no board has the project folder as its agent directory:

1. toko asks: `No toko board for ~/dev/app/.  Make the board "app" with
   this folder for the agents?`. The name is the name of the project
   (`project-name`), by default the name of its folder.
2. `y` makes the board, sets its agent directory to the project folder
   and opens the board. A toast says "Agents of this board run in
   ~/dev/app/". `n` does nothing.
3. When a board "app" exists already, toko reads the name of the new
   board. The default is "app 2". A name that exists gives an error.

### Completion

The prompts of toko give a completion category and an annotation to
each choice.

| Category | Prompts | Annotation |
|---|---|---|
| `toko-board` | A board: `toko-switch-board`, Move to board..., `C-u M-x toko-capture`, `toko-export-board` | The number of cards that are not archived: `6 cards`. |
| `toko-card` | A card: `toko-find` (`j`), the `toko:` links in Org | The boards of the card and the date of its last change: `Inbox, Ideas  4 Dec`. |
| `toko-tag` | A tag: Tags... (`toko-set-tags`), `toko-tag-rename`, `toko-tag-delete`, `toko-library-filter-tag` | The number of cards with the tag that are not archived: `12 cards`. |
| `toko-agent` | An agent: `toko-send-region`, `toko-send-each`, `toko-agent-clear-context`, `toko-agent-remove` | The kind of the agent, the model of the last send to it and its directory: `claude · opus · ~/dev/app`. |

- In plain Emacs, the annotations show after the choices in the
  buffer `*Completions*`.
- Marginalia has no annotator of its own for these categories, so it
  keeps the annotations of toko.
- Embark finds the type of a choice from its category: you can give a
  category your own actions in `embark-keymap-alist`. A choice of
  `toko-card` is the title and the tags of a card, not its ID.

### The thread view

![The thread view: v opens the thread of a card, TAB folds one message, S-TAB folds all of them and shows them again, M-g i lists the messages "claude: ..." and jumps to one, and a click on report.py:7 opens the file at line 7](thread.gif)

The thread view of a card (`v`, see [Threads](#threads)) works with
imenu, outline and goto-address of Emacs.

| Key or mouse | Action |
|---|---|
| `TAB` on the heading line of a message | Fold or show this message. A folded message shows its heading line only. |
| `S-TAB` on a heading line | Fold all the messages. When all are folded, show them all. The choices, the reply line and the line "is answering" stay visible. |
| `M-g i` (`imenu`) | Go to a message: the choices are "NAME: TITLE", for example "claude: Fix the parser". `consult-imenu` of the package Consult works too. |
| A click on a link | Open the link with the rules of the links in the cards: a web or mail link in the web browser, a file link in Emacs, a `toko:` link on its board (see [Links to cards](#links-to-cards)). Other link types give an error and never run. |
| A click on a URL | Open the URL in the web browser. A URL in code is a link too. |
| A click on a file reference | Open the file in another window, at the line and the column of the reference. |

- A file reference is a file name with a slash or an extension, with
  an optional line and column, for example `toko-thread.el:231`,
  `src/app/main.py:12:5` or `docs/manual.md`. It is a link only when
  the file exists in the folder of the agent of the answer (its
  directory, else the agent directory of the board), or when it is an
  absolute path that exists.
- An agent on another machine (a folder `/ssh:...`) gives no file
  references: the thread view makes no network call when it shows.
- A new answer or `g` shows the thread again, with all messages
  shown.


### Capture from the web browser

A link `org-protocol://toko` makes a card from the page of your web
browser.

- The title of the card is the title of the page, else its URL.
- The text of the card is the selected text of the page as a quote,
  then a link to the page. The format is `toko-default-format`: an Org
  `#+begin_quote` block, or Markdown lines that start with `>`.
- The card goes to the board `toko-capture-board`, with the tags
  `toko-capture-tags`. The board does not show. The Emacs frame comes
  to the front and says `Card "TITLE" is on board Inbox`.

Setup:

1. Start the Emacs server: `(server-start)` in your init file.
2. Set up the handler of the `org-protocol://` links of your desktop:
   it runs `emacsclient`. This is the standard setup of org-protocol:
   see [Protocols](https://orgmode.org/manual/Protocols.html) in the
   Org manual.
3. Load org-protocol in your init file, after toko:

   ```elisp
   (require 'toko)
   (server-start)
   (require 'org-protocol)
   ```

4. In the web browser, make a bookmark with this address:

   ```
   javascript:location.href='org-protocol://toko?'+new URLSearchParams({url:location.href,title:document.title,body:String(window.getSelection())})
   ```

Select text on a page, then click the bookmark. Without a selection,
the card has the link only.

### Calendar and Org agenda

The animation of [Project boards](#project-boards) starts with the
Org agenda of the day.

The diary of Emacs and the Org agenda can show the reminders and the
scheduled sends. Put this line in your diary file (`diary-file`), or
under a heading of a file of `org-agenda-files`:

```org
* toko
%%(toko-diary)
```

Each day then shows one line per reminder and per scheduled send, in
the order of the times:

```
10:30 Reminder: Refactor the parser
23:59 Send to claude: Write the docs
```

- The diary: `M-x diary`, or `d` on a day of `M-x calendar`.
- The Org agenda puts each line at its time in the time grid. The
  category of the line is the name of the Org file. A property
  `CATEGORY` on the heading changes it.
- In the Org agenda, the title is a link to the card. A click on the
  title, or `C-c C-o` on the line, opens the card on its board (see
  [Links to cards](#links-to-cards)). `RET` goes to the line
  `%%(toko-diary)` in the Org file.
- `g` in the Org agenda reads the reminders and the sends again.
- The lines are read only. To change a reminder, use `@` (see
  [Reminders](#reminders)). To change a scheduled send, use the Tasks
  panel (see [Tasks and inbox](#tasks-and-inbox)). `toko-diary` reads
  the database only: it starts no send and opens no board.

### Markdown mode

The buffers of toko with the text of a card (the card editor, the
editor of a card in a stack, the capture buffer, the reply composer of
a thread and the versions of the history) show Markdown text in
`markdown-mode` when the package is installed. Else they use
`markdown-ts-mode` when Emacs has tree-sitter and the grammars
`markdown` and `markdown-inline`. Else they use `text-mode`. The Emacs
that `scripts/install.sh` builds has no tree-sitter: install the
package markdown-mode for the Markdown look.

## Export and import a board

Export a board to a file, for a backup, another computer or another
user. Import the file to get the board back.

- Export: Export... in the boards panel (`b`), Export board... in the
  More submenu of the background, "Export this board..." in the
  command palette, or `M-x toko-export-board`. The default file is
  `~/NAME.toko.json`. A file that exists is overwritten only after a
  question.
- Import: Import... in the boards panel or in the welcome panel,
  Import board... in the More submenu of the background, the command
  palette, or `M-x toko-import`. The same command reads a file of the
  Toko app (see [Import from Toko](#import-from-toko)). The new board
  opens, and a toast gives its number of cards.

All the file and folder prompts of toko (Export board to, Import board,
Capture file, Export to of a thread, Agent directory of this board)
read the name in the minibuffer with completion, and show the key
`C-c C-o`. `C-c C-o` opens the file dialog of the system in the folder
of the name that you typed, and the file that you choose there is the
answer. Cancel in the dialog goes back to the minibuffer. In the
dialog, `C-l` shows a field where you can type a path. A command that
you start from a menu with the mouse shows the dialog at once.

The file is JSON (`app` "toko.el", `version` 1). It has the board (name,
view, look, agent directory), its cards (the archived cards too), their
places, sizes and groups, the edges, the thread links of the cards, the
tags of the cards with their color and style, and the images of
`assets/` that the cards show.

The import is one transaction: an error leaves the database as it was.

- The import always makes a new board. When the name exists, the name
  is "NAME (2)", then "NAME (3)".
- A card keeps its ID. A card that the database has stays one card:
  it changes only when it is newer in the file. So an import in the
  same database puts the same cards on a second board, without copies.
- A tag that you have keeps its color and its style when they are set.
- An image file that exists does not change.

Not in the file: the history of the cards, the stacks (their cards
show expanded after an import), the review changes of the answers.

## Import from Toko

`M-x toko-import` reads a JSON export of the Toko desktop app and adds
its boards and cards to toko.el. The export file and the data of the
Toko app do not change.

### Make the export in Toko

- All data: Settings > Data > Export all data. The file is
  `toko-export-YYYY-MM-DD.json`.
- One board: Export board in the menu of the board. The file is
  `toko-board-NAME-DATE.json`.

### The command

`M-x toko-import` reads the file name (the default directory is
`~/Documents/`, only `.json` files show). A board export of toko.el goes
to [Export and import a board](#export-and-import-a-board). A file that is not a Toko
export (no JSON, or no `app` "toko" with `version` 1) gives the error
"The file is not a Toko export".

The import is one transaction: an error leaves the database as it was.
Then the buffer `*toko import*` shows the counts: boards made or
updated, new, updated and unchanged cards, placements, groups, edges,
old texts in the history, board images, agent answers, comments, and
the skipped parts. Click a board name (or `RET` on it) to open the
board. `q` (or Quit in the header line) closes the summary.

An open board of an imported board reads its cards again. A 3 MB export
imports in less than one second.

### What is imported

| Toko | toko.el |
|---|---|
| Board | A new board with the same name. When the name exists, the name is "NAME (Toko)", then "NAME (Toko 2)". An import never merges into a board of yours. |
| Card | A Markdown card: title, text, tags, color, creation and update times, archived. A card on two Toko boards is one card on two boards. |
| Card text | The Markdown of Toko as you typed it (no `&amp;`, no `\_`; a code block does not change). The automatic title line of Toko leaves the text when it is the same as the title. |
| Tags | Lower case. A space or another character that a tag cannot have becomes `-`: "Code Review" becomes `code-review`. |
| Tag color, style, order, favorite | A new tag gets its Toko color, style and favorite mark, after the tags that you have, in the Toko order. A tag that you have keeps its color and its style when they are set. A Toko icon that rary does not have (mail, bookmark, bug, eye, x) becomes the check icon. |
| Color | The nearest color of `rary-colors` (teal becomes Green). |
| Revisions | The old texts in the history (`h`), the newest first, 50 at most. |
| Placement | The place and the size on the board. A card that has no height in Toko gets the height of its text, 200 at most (Toko shows such a card short). |
| Frame | A group (rary frame) with its title and color. Its cards are in the group. |
| Board link | An edge with its label. |
| Card link (merged from, variant of...) | A dashed edge with the relation as label, on each imported board that has the two cards. |
| Card image | A file `assets/toko-ID.png` (or `.svg`) and an image link at the end of the card text. A JPEG, GIF or WebP image becomes PNG (this needs ImageMagick, GraphicsMagick or ffmpeg). |
| Board image | A card "Image" with the image, at the place of the image. |
| Comments | At the end of the card text, under the heading "Comments", each with its date. toko.el has no comments, so they stay with the card and the search finds them. |
| Agent answer | A Herdr reply or a robot answer (origin `herdr` or `robot`) becomes the answer of a thread, after its question (the card of the link to the answer). The agent name comes from the Toko comment "Reply from AGENT". It has no session: Reply on it starts a new conversation. |

Skipped, and counted in the summary: labels, robots, dock items, board
groups, saved highlights, and images without image data. Board
backgrounds, views, ratings, reminders and the card status (other than
archived) are not imported.

### Import again

The table `imports` keeps the Toko ID of each imported board and card.
A second import of the same file makes no duplicates:

- A card changes only when its Toko update time is newer than its
  update time in toko.el. Its old text goes to the history. So a card
  that you changed in toko.el after the import keeps your text, unless
  it changed in Toko after your change.
- A board that you imported before gets the new cards, placements and
  edges. The cards that you moved keep their place.
- A board or a card that you deleted in toko.el comes back as new.

## Where the data lives

- `toko-directory` (default `~/.local/share/toko.el/`, or
  `$XDG_DATA_HOME/toko.el/`) has the database `toko.db` and the
  directory `assets/` for the images that you insert or paste in cards.
- Backups: the first open of the database in a day copies it to
  `backups/toko-YYYY-MM-DD.db` of `toko-directory` (SQLite
  `VACUUM INTO`). While Emacs stays open, toko checks each hour and
  makes the backup of a new day. Toko keeps the `toko-backup-count` newest backups
  (7 by default) and deletes the older `toko-YYYY-MM-DD.db` files of
  that folder. 0 makes no daily backup. `M-x toko-backup-now` (also in
  the command palette) makes a backup now: it replaces the backup of
  today and says where it is. A failed backup shows the message
  `toko: backup failed: REASON`, and toko opens the database. A copy
  of a database of 20 MB takes about 0.3 s.
- To restore a backup, close Emacs, then copy the backup file to
  `toko.db` of `toko-directory`.
- The database has the tables `cards` (with an FTS5 index that triggers
  keep in sync), `history` (the last 50 old texts of each card),
  `boards`, `placements` (a card or a group on a board, with its box)
  and `edges`. `PRAGMA user_version` is the schema version: a new
  version of toko adds steps, and refuses a database of a newer
  version.
- All SQL uses bound parameters. A search text is a list of quoted
  words for FTS5: no search can be an SQL or FTS5 command.
- The table `agent_sessions` has the current session of each agent
  (NULL: the next send starts a new conversation). The table `threads`
  has one row per question or answer card: its role, the card that it
  follows, and for an answer the agent and the session of the run, its
  statistics, its choices and its status (`needs-input`, `failed`, or
  NULL for `done`).
- The table `scheduled` has one row per send at a later time: the card,
  the board, the agent, the model, the context, the clear choice, the
  time, the extra arguments (presets included, a JSON list, or NULL)
  and the cards of a send of several cards (a JSON list, or NULL). A
  row goes when its send starts or when you cancel it.
- The table `queued` has one row per queued send, with the same values
  as `scheduled` (no time) and the time when it went to the queue. A
  row goes when its send starts or goes from the queue.
- The table `reminders` has one row per card with a reminder: the card
  and the time. A row goes when you clear the reminder, open it from
  the inbox, or delete the card.
- The table `settings` has one row per setting: a key and a JSON value.
  `last-agent` is the agent of the last send. `send:AGENT` has the last
  model, context and clear choice of AGENT. It also has `flags` (the
  labels of the presets that were on) and `extra` (the other extra
  arguments) when they are not empty. `models:AGENT` has its last
  10 custom models. `welcome-seen` is true after the first close of the
  welcome panel.
- The table `agents` has the agents that you add in toko: the name, the
  kind, the program, the directory, the arguments and the models (JSON
  arrays).
- The table `tags` has one row per tag: its color (a name of
  `toko-tag-palette`), its style (a JSON object of the slots, or NULL),
  its position in the order (0 first) and its favorite mark.
- The table `stacks` has one row per stack: its board, its node, its
  Show choice (`last`, `first` or `none`) and its place. The table
  `stack_members` has its cards and their positions in the chain. A
  hidden card keeps its placement, with `{"stack": ID}` in the
  placement data. A `stack-home` key of an old version goes away when
  toko saves the placement. A trigger takes a card out of its stack
  when it leaves the board.
- The table `changes` has one row per answer whose send changed files:
  the top folder of the git work tree, the git trees before and after
  the send, and the number of the changed files.
- The table `imports` has the Toko ID of each imported board, card
  and board image, and its ID in toko.el (see
  [Import from Toko](#import-from-toko)).

## Limits

- A restart of Emacs keeps the queued and the scheduled sends, not the
  sends that run: their live nodes go, and nothing saves their output.
- With 3 agents, More options, Custom model, a chosen time and Skip all at
  the same time, the Send dialog is 46 px taller than a 1920x1080 screen: its rows
  scroll (the line of the Skip all caution).
- A live node wraps a long line at a column, not at a word: a wrapped
  row can start with a space.
- The Time column of `toko-runs` changes at each start, end or `g`, not
  each second.
- The history keeps the last 50 texts of a card. When it is full, the
  save time of the oldest version is lost: its Saved column shows
  "before DATE".
- The live node of a failed run lives only in the session. A board that
  you open again does not show it.
- An answer card is 480 units high at most (`toko-agent-answer-max-height`):
  a longer answer is cut on the board. `C-c C-f` fits the height.
- The tags show on the last line of a card: a card that is too short
  cuts them. `C-c C-f` fits the height.
- The library shows 500 cards at most for one search.
- The z-order of all nodes of a board is written at each save.
- `toko-find` reads the titles of all cards that are not archived.
- `toko-import` reads the JSON exports of the Toko app only. There is
  no import from other tools. Labels, robots and saved highlights of
  Toko are not imported. A re-import adds the new revisions of Toko
  only to a new card, not to a card that exists. A re-import with an
  open board reloads that board: the live node of a running agent on
  it goes away.
- A bar has 6 buttons at most: a card shows one contextual button
  (Reply, View thread or Collapse chain). The other actions are in the
  More panel.
- A fork continues a copy of the whole session of the answer. When the
  older follow-up was sent first, the copy also has its turns: claude
  and pi cannot fork a session at an earlier turn.
- A tag style has one color on the board (rary takes one color per
  style): on a card with a ticket tag and an urgent tag, the urgent
  sticker has the color of the ticket tag.
- An expand restores the places, the sizes and the edges of the cards,
  but not their z-order: the cards come back on top.
- Outside the frame of `make run`, the faces of your Emacs theme stay:
  when toko is dark on a light theme, the syntax colors of a code block
  and the Org or Markdown colors of an editor are the colors of the
  light theme.
- With the colors Emacs theme, rary takes the accent color of a
  board from the face `region`. When that color is a gray (for example
  in `modus-operandi`), a board of toko takes the blue of the Toko app:
  a gray primary button looks disabled.
- A failed run makes no answer card, so it shows no changes.
- An agent on another machine (a remote `:directory`) has no Review
  changes and no `TOKO_DB`.
- Review changes compares the whole folder: when a second agent (or
  you) works in the same folder during the send, its changes are in
  the diff too.
- The snapshots are git objects that no commit keeps. `git gc` can
  delete them after 2 weeks (the default of `gc.pruneExpire`): then
  Review changes says that git does not have them any more.
- Only GNU/Linux was tested.

## Development

From the checkout, after `scripts/install.sh`:

| Command | What it does |
|---|---|
| `make run` | Opens a clean Emacs (your init file does not load) on your own data in `~/.local/share/toko.el/`, with the agents of your `PATH`. `C-c n` captures, `C-c N` captures and sends. Use `THEME=modus-vivendi` for the dark theme. |
| `make demo` | Opens a clean Emacs with a demo database in a new temporary directory: two boards, cards with tags, a card on both boards, a group, an image in a card and an answer card. Your data does not change. Select a card and press `a` to send it to the demo agent (a small script). |
| `make showcase` | A live tour of the [herdr-core agents](#herdr-core-agents) in a clean Emacs, with a temporary toko directory. It starts a claude session in hc (model `haiku`, or `SHOWCASE_MODEL`) in `out/showcase/project`, answers the trust question of claude, then plays four steps with a caption card: a send and its answer card from `reply.md` (title and choices), a question of claude before a git commit on the live node, a When idle send in the section Planned of Tasks, and the key `1` that answers the question. It needs hc and claude, and uses a few cents of tokens. The session stays in hc while Emacs runs (`hc attach toko-showcase-HHMMSS`); the end of Emacs ends it. `SHOWCASE_SHOTS=DIR` saves a screenshot after each step and quits at the end. |
| `make check` | Compiles with warnings as errors, runs the ERT tests and looks for the em dash character. The tests run in batch: they need no display. Each test uses a new temporary database. |
| `make test` | Runs the ERT tests only. |
| `make shots` | Plays the demo on a private X server (Xvfb) and writes screenshots and the video `agent-flow.mp4` in `out/`. `SHOTS_EL=scripts/docs-shots.el make shots` writes all the screenshots of this file in `out/`, cropped and ready for `docs/`, with the fake agent. |
| `make gif` | Records the GIF of the README on a private X server and copies it to `docs/toko.gif`. The run uses a temporary home directory and the fake agent `scripts/fake-agent.sh` as claude and pi. It needs Xvfb, xdotool and ffmpeg. |
| `make gif-NAME` | Records the GIF of one feature in `docs/NAME.gif`, for example `make gif-choices`, `make gif-review` or `make gif-plan`. The scene `scripts/gif-NAME.el` plays after `scripts/gif.el`, on the same private X server. `FAKE_AGENT_HOOK` gives the fake agent a custom answer (see `scripts/fake-agent.sh`). |

`make` reads the paths of Emacs and rary in `config.mk` (written by
`scripts/install.sh`, not in git). Without it, the defaults are
`~/.local/opt/emacs-canvas/bin/emacs` and `../rary`. A value on the
command line wins: `make check EMACS=/path/to/emacs RARY=/path/to/rary`.

The rules compile the Lisp files of rary in `out/elc`, through links to
the sources. Nothing is written in the rary repository.

The GitHub CI (`.github/workflows/ci.yml`) runs `scripts/install.sh --deps`
and `make check` on Ubuntu 24.04 at each push and pull request. It keeps
the Emacs build and the Rust build in its cache.

To move to a newer rary, put its commit in `RARY_REF`, run
`git -C ../rary checkout <commit>` and `make check`.

## License

GPL-3.0-or-later. See [LICENSE](../LICENSE).
