# Changelog

All notable changes to toko.el are in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.4.0] - 2026-12-09

### Added

- The board as text: `x` on a board (`toko-board-text`), Board as text in the command palette, in the context menu of the board background and in the welcome panel show the board as a read-only Org outline in another window, `*toko text: NAME*`. Each node is a heading in reading order (from top to bottom, then from left to right), with the tags of the card as Org tags, its text indented under it, and a line `Links:` with a `toko:` link for each arrow. A stack shows its hidden cards as level 2 headings. isearch, occur, avy, ispell, imenu and screen readers such as Emacspeak read the cards there. In the outline, `RET` selects the card of the heading on the board, `o` opens its editor, `g` refreshes, `x` goes to the board and `q` closes the window. The outline follows the changes of the board after 0.3 seconds, a selection on the board moves its point, and it closes with its board. New file `toko-text.el`.
- Search the board: `C-s` and `C-r` on a board (`rary-search` of rary 0.3.1) search the titles and the texts of the cards as you type and select the match. Search the board... is in the command palette, in the context menu of the board background and in the welcome panel. When one card is selected, the echo area shows its title, for a screen reader (`rary-echo-selection`).
- The animation `docs/text.gif` shows these two features in the README and in the manual: `C-s` on the board, `TAB` with the title in the echo area, `x`, isearch in the outline and a click that moves its point. `make gif-text` records it again.

### Changed

- toko.el needs rary 0.3.1 (`Package-Requires` and `RARY_REF`).

### Fixed

- A board shows no line numbers, also with `global-display-line-numbers-mode` on, and its right part no longer goes outside the window. `RARY_REF` now has the rary commit with this fix.

## [0.3.1] - 2026-12-07

### Fixed

- toko.el needs rary 0.2.0: `Package-Requires` asked for rary 0.1.0, which does not have `rary-background-click-functions`, `rary-text-link-functions`, the panels and the toasts that toko.el uses. `RARY_REF` is the commit of the rary release `v0.2.0` in place of a commit without a tag.
- Tidy board removes the `:to-side` of an arrow that it puts in a block, so the arrow goes into the side of its target that faces it. rary 0.2.0 keeps the port of a drop as `:to-side`; before this change, an arrow kept that port after the tidy and could go around its target.

## [0.3.0] - 2026-12-06

### Added

- A click on an empty place of a board (not on a card, without a drag) hides the windows around the board: the editors of the cards of this board save and close, and the other windows of the frame go, the side windows too. The windows of the boards stay, and the board keeps the focus. The buffers stay open, so a draft, a capture or a terminal keeps its state. The message "Hid 2 windows; their buffers stay open" gives the number of windows. The new option `toko-board-click-hides-windows` (default t) turns it off. The new hook `rary-background-click-functions` of rary runs it.
- The editor of a card saves by itself: one second after the last key (`toko-edit-autosave-delay`, default 1.0, nil for no automatic save), the card gets the title and the text, the editor stays open and point does not move. The editor of a card of a stack saves by itself too. One edit, from the open of the editor to its close, keeps one version in the history: the text of before the edit. Cancel (`C-c C-k`) undoes the edit: when the card changed after the open, it asks "Undo the changes of this edit?", and Yes puts back the title and the text of the open, as one undo step, then closes the editor. No keeps the editor open. A cancel never shows the Send dialog. A save with point in the title line does not move point to the start of the text any more.
- Images in the reply of a thread: in the composer, `C-y` pastes the image of the clipboard, and `C-c C-x i` or the new button Image inserts an image file. `M-x yank-media` pastes an image too. The image goes to `assets/` of `toko-directory`, and the link is the link of an image in a card. A first line with only an image gives a card without a title. The thread view shows the images, 480 x 360 pixels at most, and the agent gets the absolute path of the image.
- The time picker of a scheduled send and of a reminder (`toko-ui-read-time`): Date and time... in the Send dialog (tab Direct), in the tab herdr-core and in the panel Remind me shows a panel "Send at" or "Remind at". It has the quick times In 10 min, In 1 hour, Tomorrow 9:00 and Monday 9:00, a calendar of the month (a click selects a day, a double click chooses it, the arrows move the day) and the field Time. The field is empty at the start, and its detail shows the time and the delay, for example "Sat 5 Dec, 18:00 · in 3 h 20 min". It takes a time of day (`18:00`, `18h30`) on the day of the calendar, a delay (`in 10 min`, `10m`, `+2h`, `in 3 days`, `1w`; `+1m` is 1 minute) or an Org date (`fri 9:00`, `tomorrow 9:00`, `2027-01-15 9:00`). A new day of the calendar keeps the time. Cancel (Esc) and Choose (`RET`) go back to the dialog. The chips Pick a time... and At a time... are now Date and time..., and the fields Send at and Remind at are gone: after Choose, a button such as "Sat 5 Dec, 18:00 · Change..." under the chips shows the time picker again. Send later... (`A`) shows the long Send dialog, then the time picker.
- Scheduled sends are visible: the Tasks button of the toolbar shows while a send is scheduled, its badge counts the running, queued and scheduled sends, and its tooltip and the mode line give "N scheduled". After a schedule, a toast `Scheduled: AGENT gets "TITLE" at 18:00` has the button Change (`i`): it shows the panel Tasks with the row of the send selected, where Edit (`RET`) changes the time or the choices, Cancel (`k`) removes the send and Send now (`N`) starts it. `toko-tasks` takes the optional argument PICK, the row to select.
- Links to cards: the link type `toko:ID` (Org `[[toko:ID][Title]]`, Markdown `[Title](toko:ID)`) opens its card on its board: a click on the link in a card, `C-c C-o` on a board, `C-c C-o` or a click in Org. Copy link (`toko-copy-link`) in the More panel, the command palette and the Copy submenu of the context menu of a card puts the links of the selected cards in the kill ring. `org-store-link` on a board (one selected card) or in a thread (the message at point) stores the link of the card, and `C-c C-l` then `toko:` reads a card by its title. An archived card comes back from the archive. New file `toko-link.el` and new command `toko-open-card`.
- Bookmarks: `C-x r m` on a board or in a thread makes an Emacs bookmark ("NAME" for a board, "Thread: TITLE" for a thread). `C-x r b`, `list-bookmarks` and the bookmark commands of other packages open it again.
- Project boards: `M-x toko-project-board`, and "Toko board" (key `t`) in the menu of `C-x p p`, open the board whose agent directory is the root folder of the project. With no such board, toko asks, then makes a board with the name of the project and this folder for its agents.
- Completion categories with annotations: `toko-board` (the number of cards), `toko-card` (the boards and the date of the last change), `toko-tag` (the number of cards) and `toko-agent` (the kind, the last model and the directory). The annotations show in `*Completions*` and with Marginalia, and Embark can use the categories.
- Web capture: `org-protocol://toko?url=URL&title=TITLE&body=TEXT` makes a card on the board `toko-capture-board` with the title of the page, the selected text as a quote and a link to the page (`toko-capture-protocol`). The manual gives the setup and a bookmarklet.
- The thread view: `TAB` on the heading line of a message folds it, `S-TAB` folds all (or shows all when all are folded), `M-g i` (imenu) goes to a message, and the line of a file reference pulses when it opens. URLs and file references such as `src/main.py:12` are links: a file opens at its line, in the folder of the agent. The links of a thread follow the rules of the links in the cards.
- Three animations show these features in the README and in the manual: `docs/links.gif` (Copy link, an Org note, `C-c C-o`), `docs/thread.gif` (fold, imenu, a file reference) and `docs/emacs.gif` (the Org agenda and a project board). `make gif-links`, `make gif-thread` and `make gif-emacs` record them again.
- Calendar and Org agenda: the line `%%(toko-diary)` in the diary file or in an Org agenda file shows the reminders and the scheduled sends of each day with their time. In the Org agenda the title is a link to the card, and `g` shows the new items. `toko-diary` reads the database only.
- Move to board: `M` (`toko-move-to-board`), Move to board... in the context menu of a card (after Archive), the More panel and the command palette move the selected cards to another board, or to a new board. The cards go at the right of the cards of that board, one under the other; a card that the board already has keeps its place there. The nodes and their edges leave this board, as one undo step. The board can be open or closed.
- The welcome panel (`?`, `toko-help`) shows the animated logo of the Toko app at its top, in place of the help icon: three stones with an ember, and the word TOKO in the title color of the board. When the pointer goes on the logo, the K and the last O swap places (TOKO reads TOOK) and the two O blink and look left and right, and the fire between the stones grows. When the pointer goes away, the fire stays 0.8 s, then goes down to the ember in 25 s. The flames are violet, as the logo of Emacs. The panel uses the new `:banner` of rary panels. New file `toko-logo.el`.
- Go to latest card: `G` (`toko-goto-latest`), Go to latest card in the context menu of the board background (after Paste here) and in the command palette select the newest card of the board (the latest creation time) and zoom to it. Press `G` again at once to go to the next older card: the message is "Latest card: TITLE", then "Card 2 of N by date: TITLE". The archived cards that do not show on the board do not count.
- A file dialog key in the path prompts: Export board to, Import board, Capture file, Export to of a thread and Agent directory of this board show `C-c C-o` in the prompt. `C-c C-o` opens the file dialog of the system in the folder of the input; the chosen file is the answer, and Cancel goes back to the minibuffer. New function `toko-read-path`. `toko-browse-path` opens the dialog from a key too, and takes the argument NEW for a new file name.
- `make showcase`: a live tour of the herdr-core agents with a real claude session in hc (send and answer from `reply.md`, a question before a git commit, a When idle send in Planned, the answer with the key `1`). `SHOWCASE_SHOTS=DIR` saves screenshots.
- Browse... under the field Folder of New session (this computer only), and under the fields Directory and Program of Add an agent: the file dialog of the system (`toko-browse-path`) fills the field.
- Add a machine... in the tab herdr-core of the Send dialog: the fields SSH target (`TAB` completes the Host names of `~/.ssh/config`) and Name. Add runs `hc machine add --install` in the background (`toko-herdr-machine-add`), then lists the terminals again and shows the Send dialog. An error of hc shows under the field SSH target.
- herdr-core agents: a send to a session of claude or pi that you run in a terminal of hc (Herdr core), on this computer or on another machine. The Send dialog has the tabs Direct and herdr-core, and opens on the tab of your last choice. The tab herdr-core has a search field (name, place, folder, agent, machine; the arrows move, `RET` sends), the agent terminals of `hc ls` by machine with their status and the number of their queued sends, a dim line for a machine that hc cannot reach, When (Now, When idle, At a time...), Clear context first (`/clear` for claude, `/new` for pi), the context, and New session... (`hc run` of claude or pi in a new terminal, then the send). The command palette has a row "Send to herdr-core · PLACE" per agent terminal of the last list. The prompt ends with the sentence of `toko-agent-reply-instructions` for the file `~/.cache/toko/herdr/SEND/reply.md` on the machine of the terminal; the images of a remote terminal go there first (`hc put`). The live node shows `[working 2:14] claude · PLACE` and the last 10 lines of the screen, with Show details, Interrupt (Esc), Use screen reply, Open terminal (`hc attach` in a terminal buffer) and Stop waiting. toko reads the reply file when the terminal is idle or done and every 15 seconds (`toko-herdr-agent-poll`), and takes it only when its size is the same in two reads in a row. After 2 minutes of idle without a file (`toko-herdr-agent-fallback`), the reply is the last answer of the session file of a local claude or pi, else the screen text, with a toast. A busy terminal (working, blocked, or with a send of toko) keeps the send in its queue, the queue of the agent name `herdr-core:ADDRESS`. The answer card has this agent and the session ADDRESS: Reply and the choices go to the same terminal, Open in terminal attaches to it, and Review changes works for a local terminal. The new table `herdr_sends` (schema step 16) keeps the sends after their text went: a send that waits comes back when the database opens. Without hc, the tab says "hc is not installed" and no hc process runs. New file `toko-herdr-agent.el`.
- Needs you: a herdr-core agent that waits for an answer (status `blocked` or `error`) turns its live node amber, `[needs you 3:02]`, with the question of its screen: the text, the options `[1] Yes`..., and the tabs with a check when done. `1` to `9` on the selected live node choose an option; Answer... shows a panel next to the node (a click on an option, or a text); Esc and Open terminal are in the action bar. Off the board, the inbox gets an amber item "claude needs you" (`J` selects the live node), a toast with Answer shows on the board of the selected window, and a desktop notification shows when no frame has the focus. The item goes when the agent works again. The welcome panel lists the keys `1 to 9`.
- Planned sends in the Tasks panel: the panel has the sections Running, Planned and To see. Planned lists the queued sends (badge `when idle #N`, the place in the queue of the agent) and the scheduled sends (`at 23:00`, `at Mon 9:00`), with the card title, the agent and its directory. When the selected card has a planned send, its row is selected. On a planned send: Edit (`RET`) shows the Send dialog with its choices and Send replaces it (now, at a time or to another agent; a send to the same queue keeps its place), Edit text (`e`) opens the card in its editor (the send reads the card text when it starts), Send now (`N`) starts a scheduled send through the queue of its agent or moves a queued send to the head of its queue, Up and Down (`M-<up>`, `M-<down>`) move a queued send in its queue, and Cancel (`k`) removes the send. The card of a queued send shows the label `when idle #N`. `toko-runs` and `toko-scheduled` have Send now (`N`). Schema step 15 adds the column `queued.place`: the queue keeps its order over a restart. `toko-agent-queue-move` moves a queued send in its queue, and `toko-queue-planned` returns the planned sends.
- Filters in the search of the library: `tag:NAME` (repeat it for more tags), `board:NAME` or `board:"Name with spaces"` (the exact board name first, else a prefix, without case), `after:YYYY-MM-DD` and `before:YYYY-MM-DD` (the last change of the card). The other words are the full text search as before; filters with no word show all the cards of the filters, the last updated first. A bad date or an unknown board gives no row and a hint. The tag chips of the panel work together with `tag:`. A line under the empty search field shows the filters. `toko-search` takes the new keys `:board`, `:after` and `:before`, and `:tag` takes a list of tags too.
- Daily backup of the database: the first open of the database in a day (and a check each hour while Emacs stays open) copies it to `backups/toko-YYYY-MM-DD.db` of `toko-directory` with SQLite `VACUUM INTO`, before the schema steps. The new option `toko-backup-count` (7 by default) is the number of backups to keep; the older backups go, and 0 makes no daily backup. `M-x toko-backup-now` and the command palette row "Back up the database now" make a backup at once and say where it is. A failed backup only shows `toko: backup failed: REASON`; the database opens.
- Reminders on cards: `@` (`toko-remind`), Remind me... in the context menu (after Send), the More panel and the command palette show the panel Remind me for the selected cards: In 5 minutes, In 30 minutes, In 4 hours, Tomorrow 9:00 or Pick a time... (an Org date, for example `+2h` or `fri 9:00`). A card has one reminder; Clear reminder removes it. The card shows the label `remind 18:00`, then `reminder due`. At the time the reminder goes to the inbox, a toast "Reminder: TITLE" with Show (`J`) stays on the board of the selected window, and a desktop notification shows when no frame has the focus. Show opens the card and removes the reminder. The new table `reminders` (schema step 13) keeps them over a restart; the reminders that passed while Emacs was closed are due at the open, with one message. The labels of a card come from its scheduled sends and its reminder together.
- Tasks and inbox: the first toolbar button of each board, Tasks, shows while a send runs or waits, or while an answer waits. Its badge is the number of running and queued sends, else the number of items; a ring turns while sends run or wait, and a full ring tells that no send runs and items wait. The button is amber while sends run, green when an answer or a reminder waits, red when a failure waits. An answer or a failure that came while no frame with the focus showed its board goes to the inbox, and a toast "AGENT answered: TITLE" with Show (`J`) shows on the board of the selected window (else a message). `i` (`toko-tasks`, the Tasks button, the mode line, Tasks... in the Agents submenu of the background, the command palette) shows the panel Tasks: the sends, then the items; a click on an item opens its board, selects its card and removes the item. `J` (`toko-tasks-next`) opens the oldest item. A selection of the card, Mark all seen, `k` in `toko-runs`, or a delete of the card or of its board removes an item too. The mode line counts the items (`toko: 1 running, 1 answered`), has a spinner while a send runs, the color of the state and a click that shows `toko-tasks`. `toko-runs` lists the items after the sends. The toasts of an answer and of a failure moved from toko-agent.el to toko-queue.el.
- Export and import a board: Export... and Import... in the boards panel, Export board... and Import board... in the More submenu of the background, rows in the command palette, `M-x toko-export-board` and `M-x toko-import`. The file is JSON (`~/NAME.toko.json` by default): the board, its cards (archived too), places, edges, thread links, tags with their color and style, and the images of `assets/` that the cards show. The import makes a new board ("NAME (2)" when the name exists) in one transaction; a card keeps its ID and changes only when it is newer in the file. The history and the stacks are not in the file. `toko-import` reads this file and the files of the Toko app. The welcome panel button is now Import....
- Delete a card for good: `D` (`toko-delete-card`), Delete for good... in the More panel, the More submenu of the context menu and the command palette, and Delete... in the library panel. After a question, the cards leave the database, all boards and the library, with their history, thread links, scheduled sends and the edges of their nodes. A card with a running or a queued send does not go. The boards that had the cards lose their undo history, so no undo makes a card again.
- New card from a section, a buffer or a file: `toko-capture-section` (the region, else the Org subtree, the Markdown or outline section, the function in code, or the paragraph at point), `toko-capture-buffer` (all the buffer; the title is the Org `#+title:`, the buffer name for code, else the first line) and `toko-capture-file` (one card per file, the marked files in Dired; a large file asks first, an image or a binary file gives an error). On a board, Card from a buffer... and Card from a file... in the Add submenu of the background and the command palette put the card on that board. A capture command started on a board puts its card on that board. The title of an Org heading has no Org tags.

- One reply contract for all agents: a reply is Markdown that starts with a front matter (`title`, `status`, `choices`), or a JSON object with the same keys and `body`. `toko-agent-read-reply` reads it and returns `(:title :status :choices :body)`. The title of the reply is the title of the answer card (else "Answer: TITLE"). The status `needs-input` makes the edge amber until a reply, also without choices. The status `failed` makes the edge dashed red and puts a failure item for the answer card in the inbox. Schema step 14 adds the column `threads.status`, and the export of a board keeps it. `toko-agent-reply-instructions` gives the text for an agent that writes its reply to a file (`toko-agent-reply-file`), in the format of the new option `toko-reply-format` (`markdown` or `json`).

### Changed

- README: the second line of the header says that toko.el is the Emacs port of Toko, with a link, and two badges change: "any CLI coding agent" and "Desktop original: Toko".
- Markdown text in the card editor, the capture buffer, the reply composer and the history uses `markdown-mode` when the package is installed, else `markdown-ts-mode` when Emacs has tree-sitter and the Markdown grammars, else `text-mode` (`toko-format-mode`).
- The README is short. The full reference is in `docs/manual.md`, and the button Open the guide of the welcome panel shows it.
- The buttons of the header lines of toko (the card editor, the capture, the editor of a card in a stack) are flat text with a padding, as the buttons of the rary editor (face `rary-text-button`), in place of boxed buttons.
- The editor of a card has the look of a card: the text in the sans family of `variable-pitch`; the tables, the code and the Org metadata in `fixed-pitch` (also under a theme that removes it, such as Modus); the headings at the sizes of a card (1.44 and 1.2) in the ink color of the board (new face `toko-editor-heading`); a line spacing of 0.25 and fringes of 20 pixels in the paper color. The changes are local to the editor buffer.
- The editor of a card aligns its tables when it opens (`org-table-align`, `markdown-table-align`). The alignment changes only spaces and rule lines and is not a change of the card: the buffer stays not modified, and Cancel does not ask. The editor gets the width of its widest table (`rary-text-edit-width` of rary), up to about the width of the board window. A table that is wider than that keeps its text, and its long rows wrap as text.
- The tab herdr-core of the Send dialog has two columns: Terminal at the left (the search, the list, and the buttons New session... and Refresh), When and Context at the right. The group Recent shows the last 3 terminals of a send (the new setting `herdr-recent`). In each group, the ready terminals come first. A row has a status dot (green idle or done, blue working, amber needs you, gray unknown) and its title (the name, else the place, else the address) is not repeated in its detail. A group header gives the number of its terminals ("This computer · 5"); a machine that hc cannot reach shows its state and its short reason only. The tabs Direct and herdr-core have an icon and the same width: the short dialog is 860 pixels wide, the long one 968. New session... moved from the footer to the list.
- `toko-agent-reply-hint` (the old name `toko-agent-choices-hint` still works) asks claude and pi for the front matter: a title of 6 words or less, a status, and 2 to 5 choices only when the agent needs a choice. The old format still works: a first line `# TITLE` gives the title, and a `toko-choices` block at the end gives the choices. The import of the exchanges of a terminal reads the answers with `toko-agent-read-reply` too: title, choices and status.

### Fixed

- A delay such as `in 1 minutes` in the time of a scheduled send or of a reminder gave a date in January of the next year: Org read the text as a date. toko reads a delay itself now (`toko-ui--parse-time`), and `+1m` is 1 minute, not 1 month as in Org.
- The header line of a thread, of the history and of the list of threads: the actions no longer touch the title or the agent name in a wide window (for example "claudeReply"). The room for the actions is the text area, without the window margins that center a thread.
- herdr-core agents: the folder of an agent terminal is the folder of its program now, not the folder where the terminal started. The Send dialog showed `~/dev/tadidy` for a claude that ran in `~/dev/admin-mx`, and Review changes took the git tree of the wrong folder. `hc ls` gives only the start folder, so `toko-herdr-list` reads the folder of each agent terminal with `hc get` (`foreground.cwd`).
- `make run` activates the package markdown-mode of your Emacs, when it is installed, and no other package. Before, the clean Emacs did not activate it, and the editor opened each Markdown card in text-mode.
- A reply, a capture or a terminal import whose first line is longer than 80 characters no longer loses its end: the title is cut, and the whole line stays at the top of the body (`toko-capture--split`). A one-line reply of the chat view lost all text after 80 characters.
- herdr-core: in the chat view of a thread, `r` and the reply line write to the terminal of the last answer, as for a direct agent. They asked for an agent in the minibuffer. The thread shows the label of the session (`claude · rary / Emacs-Toko`), not the key `herdr-core:t36`.
- herdr-core: a stop of the watcher (`toko-herdr-watch-stop`) no longer leaves an `hc events` process that toko does not know. `delete-process` runs the sentinels of the other processes, and a sentinel could start a new watcher during the stop.
- herdr-core: the board, the toasts, the Tasks rows and `toko-runs` show the label of the session (`claude · rary / Emacs-Toko`), not the key `herdr-core:t2g` (`toko-agent-display-name`). The question of a claude permission prompt shows its command (the dashed rules around it are skipped), and the live node shows the question from its top.
- The answer card of pi shows the answer again when the model sends the answer, uses a tool, then sends the toko-choices block alone: the card had only the choices. The answer of a send and the import of a terminal go back to the last text before the block (`toko-agent--answer-text`).

## [0.2.0] - 2026-12-02

### Added

- The thread view has Terminal in its header line and the key `t`: they open the conversation of the message at point in a terminal (`toko-thread-terminal`).
- Paste an image in a card: `C-y` on the board (`toko-yank`) with an image of another program on the clipboard (a screenshot as PNG data, an image file name, the copied files of a file manager) puts the image in `assets/` of `toko-directory` and a link at the end of the text of the one selected card, in one undo step; the card grows and a toast says `Image added to "TITLE"`. With no card selected, the image comes in a new card "Pasted image" under the pointer (or at the center of the view), not in an image node; Paste here of the background menu puts it at the click. Without an image, `C-y` pastes the copied cards as before. The context menu of a card has "Paste image into the card" when the clipboard has an image, and the command palette has the row too (`toko-paste-image`). The prompt of a send to a local agent has the absolute name of each relative image link of the cards (Org `[[file:assets/...]]` with or without a description, Markdown `![...](assets/...)`), so claude and pi read the image; the card text does not change, and an agent on another machine gets the links as they are. The agent guide has the section "Show a screenshot to the agent".
- Open in terminal (`toko-agent-open-terminal`: context menu and More panel of an answer, "Open the conversation in a terminal" in the command palette, `[Open in terminal]` under the last answer in the thread view) opens the conversation of an answer in the interactive mode of its agent, in the buffer `*toko term: AGENT TITLE*`: `claude --resume SESSION` or `pi --session-id SESSION`, with the `:args` of the agent without the options of the print mode, in the directory of the agent. The terminal is `toko-agent-terminal`: `auto` uses eat, else vterm, else `term`; under `emacs -Q` toko activates the installed packages first, and without eat and vterm it asks one time in a session to install eat (NonGNU ELPA). While the terminal runs, a send that continues its session (Send, reply, choice, queue) stops with a message and the card stays not sent; the terminal of a local agent gets the variables of a send (`TOKO_DB`, `TOKO_CARD`, `TOKO_AGENT`, `TOKO_AGENTS`, the socket of the Emacs server), so the skills toko-recall and toko-board work in it, and `--model MODEL` when the answer has a model. When the terminal ends, toko reads the new lines of the session file (claude: `~/.claude/projects/FOLDER/SESSION.jsonl`, pi: `~/.pi/agent/sessions/FOLDER/TIME_SESSION.jsonl`) and adds each exchange under the newest answer of the session: your message as a reply card with the tags `reply` and `terminal`, then the last text of the agent in that turn as its answer card (same agent and session, thread links, an arrow with the color of its state), in the column of the answers; tool uses, commands such as `/clear`, system messages and summaries are not cards, and a message says "N exchanges of the terminal added to the board". Without a readable session file toko says so and adds no card. An agent on another machine opens with eat or vterm, and its exchanges stay in the terminal; `term` is local only. A `plain` agent has no conversation to open.
- Tidy board (`Y`, Tidy board in the context menu of the background, "Tidy the board" in the command palette) puts the board, or the selected nodes, in order. Each conversation is a block with the rule of Tidy chain, its plan cards in a column under their card; a group, a collapsed stack and a card alone are blocks too, and a group keeps its inside. The blocks go in rows in their reading order, with one gap, on a grid of 20 units, from the top left corner of the nodes. The arrows of a block start at the right side of a card toward its column, and at the bottom toward a plan card. The nodes glide, the change is one undo step, and the view shows the result. Tidy chain and Tidy board share the column and the glide.
- The edge of a send shows the state of the send: `flow` with the accent stone while it runs, dashed gray in the queue, green when it answered, amber when the answer waits for a choice (choices and no reply), dashed red when it failed. Each color has a light and a dark tone of the Toko look. The colors change with the state, when a board opens and when toko goes light or dark. An edge color of the user never changes: the data key `:toko-color` of an edge keeps the color that toko gave. `toko-agent-status-colors` nil turns the colors off.
- A reply opens its Send dialog: after Reply (action bar, context menu, Write a reply of the panel Choose), `C-c C-c` in the editor of the new reply saves it, closes the editor and shows the Send dialog with the agent of the answer, so `RET` sends the reply in its conversation. No dialog for an empty reply, after Cancel, or for a reply with an answer or a run. The editor of a card has a Send button in its header line (`C-c C-x S`, `toko-edit-send`): it saves the card, closes the editor and shows the Send dialog. The Send dialog of a reply starts with the agent of its answer, not the last agent.
- A new card of the board (`n`, a double click on the background, New card of the command palette) opens its editor at once, at the last place that the user chose (floating, right side or bottom). A floating editor opens next to the card when there is room (rary). Cards that toko adds (answers, import, capture, plan) open no editor. The database keeps the place of the editors (setting `edit-place`): the next session opens them there. The editor of a card shows its title on the first line, in bold, and its text on the next lines; a new card (a new card of `n`, a reply) starts with an empty first line and the placeholder "Title". A save gives the card the first line as title (without the Org `*` or Markdown `#` mark, cut as in the capture) and the next lines as text (without one empty line after the title), in one undo step; the Send dialog of a reply shows this title. An empty first line keeps the title. A save without a change changes nothing and makes no version of the history. `C-x C-s` keeps the title line in the editor, and the header line of the editor shows the new title.
- The agent guide `docs/agents-guide.md` ("Work with agents: a simple guide"): the six agent features in simple words, each with the problem, the idea, a drawing of the board, steps to try and the limits. The README has the section "Agents that work with your board" with three GIFs (`docs/choices.gif`, `docs/review.gif`, `docs/plan.gif`), and each reference section links to its part of the guide. The welcome panel has the button Agent guide, and the command palette the row "Open the agent guide" (`toko-agent-guide`): both show the guide read only.
- `make gif-NAME` records the GIF of one feature in `docs/NAME.gif`: the scene `scripts/gif-NAME.el` plays after `scripts/gif.el`. `FAKE_AGENT_HOOK` of `scripts/fake-agent.sh` is a program that gives the fake agent a custom answer. The section Development of the README lists `make gif-NAME`.
- The board as a plan: the agent skill toko-board and its script `toko-card` let a local agent add cards to the board (`card-add` in a column under the question card with an edge "plan", so the answer of each step comes at its right, `card-link`, `agents`) through `toko-api`, which accepts only these verbs and never reads agent text as Lisp. A local run gets `TOKO_CARD`, `TOKO_AGENT`, `TOKO_AGENTS` and the socket of this Emacs (toko starts a server `toko-PID` when there is none; `toko-agent-board-access` nil turns it off). Send each (`E`, the context menu, the More panel, the command palette) sends each selected card to the agent of its tag `agent-NAME`, after one question for the cards without a tag and one confirmation. `toko-tag-normalize` is the tag rule of the import, now shared.
- Agents on another machine: an agent with a remote `:directory` (TRAMP, for example `/ssh:tower:/home/me/dev/app`) runs on that machine. The prompt goes to a temporary file of that machine (TRAMP cannot close the input of a remote process), the program is found on the PATH of that machine, and the first-run question shows the host. No `TOKO_DB` and no Review changes for a remote run.
- Review changes: a send takes a git snapshot of the project of the agent at its start and at its answer (a copy of the index: your index and your files do not change). When the files changed, the footer of the answer says "N files changed", and Review changes (More panel, context menu, command palette, a chip in the thread view) shows the diff in the Toko look of the history, with `C-u C-c C-a` to undo a hunk. Schema step 12 adds the table `changes`.
- Choices on an answer: an agent can end its answer with a `toko-choices` block (2 to 5 choices). The card shows them as a Choose list, the action bar has a Choose button (a panel with keys 1 to 5 and Write a reply), the context menu a Choose submenu, and the thread view a line of buttons under the last answer (keys 1 to 5). A choice becomes the reply card and goes to the same agent in the same conversation. `toko-agent-choices-hint` tells claude and pi the format (nil turns it off). Schema step 11 adds the column `threads.choices`.
- The agent skill toko-machines: claude and pi stay on this computer and run commands on another machine with `hc` (Herdr 2): short commands with `hc exec --on`, long jobs with `hc run --bg`, `hc wait` and `hc read`, and files with `hc file`. The agent asks before a command that deletes, overwrites or restarts something, and runs at most 3 jobs at the same time.
- Agent skills: `make install-skills` links the skills of `skills/` into `~/.claude/skills` and `~/.pi/agent/skills`. The skill toko-recall lets claude and pi search the past cards (prompts, answers, notes) of the database, read only: a search, one card with its thread, and the recent cards. An agent run gets the path of the database in `TOKO_DB`.
- The Toko look: the default look of a board, with the colors of the
  Toko app (the paper canvas, white cards and panels, zinc borders and
  text) and the stones of the logo for the arrows, the selection and
  the primary buttons. It is light or dark as the Emacs theme. The
  frame of `make run` and `make demo` has the same colors.
- The command palette (`C-k`, or Command palette... in the context menu
  of the background): a search field over the actions with their keys,
  the agents ("Send to claude"), the boards and the cards (the full
  text search). `RET` or a click runs a row.
- The tag panel: a click on a tag of the tag list opens a panel next to
  a card of the tag, with color swatches, the presets, each style slot,
  Halo, Favorite, Move up, Move down, Show cards in the library, Rename
  and Delete. Each change shows at once on the cards of all open
  boards.
- Tidy chain (`y`, or the context menu of a card of a chain) puts a
  chain in the column layout of the answers, with a short glide, as
  one undo step. A collapsed stack stays collapsed.
- The Library button in the toolbar of a board, and Library... in the
  context menu of the background.

- The card format shows and changes: the action bar of a card has a
  format button ("Org" or "MD", a click gives the other format), the
  header line of the editor starts with the format (a click or `C-c C-x
  F` changes it), and the library rows start with Org or MD. `F` on the
  board, Format in the context menu (Org and Markdown, the current one
  marked) and the More panel change the selected cards. A change keeps
  the text, is one undo step, goes to the database and shows on all
  boards of the card.
- New cards in the look panel shows and sets the format of new cards
  (`toko-default-format`), with a line of example markup. The database
  keeps the choice.
- The look panel shows each choice before you pick it: each
  appearance, background color and pattern is a tile (a small card on
  a piece of board in that look), and a preview shows a new card in the
  look of the board and in the format of new cards.
- Icons in the dialogs: the permissions Ask, Plan and Accept edits and
  the three contexts of the Send dialog, and each action of the More
  panel (Format has the icon of the format that it gives).
- The minimap on a board: it shows at the bottom right by default
  (`toko-minimap`, default t). `m`, a Minimap button in the toolbar
  ("Minimap (m)") and Minimap in the View submenu show or hide it, and
  each board keeps its choice in the database (the table settings, no
  schema change). A press in the minimap centers the view, a drag
  moves it. The command palette has the row "Show or hide the
  minimap".
- `RARY_REF` is a rary commit where a toast goes up above the minimap
  when they would meet in a narrow window.
- One light or dark state for all of toko: the sun or moon button of a
  board, `T` (`toko-toggle-appearance`), the Appearance submenu, the
  look panel and the command palette change all the open boards, the
  threads and their composer, the list of the threads, the history and
  its diffs, the card editors, the capture, the editor of a card in a
  stack and the frame of `make run`. Auto follows the Emacs theme. The
  database keeps the state (setting `appearance`). `toko-dark-p` gives
  it and `toko-look-changed-hook` runs after a change.

### Changed

- The command palette counts the cards of a board that are not archived, as the board title does.
- A tag name that is not valid gives the same message in the tag panel and in `toko-tag-rename`.
- Code: toko-agent.el is split into toko-agent.el, toko-tidy.el (layout, Tidy chain, Tidy board, glide) and toko-term.el (Open in terminal). One table `toko-agent--kinds` holds the command lines, sessions and default models of claude, pi and plain. Tables for the toolbar and the menus. About 470 lines less.
- Expand always puts the chain in the layout of Tidy chain, from the place of the stack, in one undo step: undo collapses the stack. The cards keep no place from before the collapse.
- One layout on a grid of 20 units for Tidy chain, Tidy board, Expand, Delete of a stack and the plan cards of card-add.
- The git snapshots of Review changes run in the background. The agent gets its prompt after the first snapshot. The footer shows "N files changed" when git ends.
- Review changes says when another send ran in the same project at the same time.
- One table of the card actions: the card menu, the More panel, the command palette and the action bar have the same labels, keys and conditions. The keys come from the keymap.
- One name per action: Open in terminal, Tag list... (`toko-tags`), Tidy board, Collapse chain, View thread. The palette has Tidy chain, Format, Reply and Paste.
- The help panel reads its keys from the keymap.
- Expand tidies a stack whose cards are not in order. When a card of the chain is not at its place in the layout of Tidy chain (more than 4 units away), the cards glide to that layout after the expand: the first card at its place, the other cards in a column at its right. A chain in that layout does not move. The tidy is a second undo step: the first undo puts the cards back to their places before the tidy (the stack stays expanded), the second undo collapses the stack. Delete of a stack and the expands that toko does for a send or an answer do not tidy.
- The thread is a chat: the Markdown and the Org of the messages show
  formatted without their markup, in the font of the cards. Code blocks
  are monospace on a tint, with the colors of their language. Each
  message has a heading line with the author, the time and the
  statistics of an answer. An answer is a white card with a rule in the
  color of its agent. The header line is flat, with text actions, and
  the thread has no mode line. The reply buffer opens at the bottom of
  the thread, with Cancel and Send.
- The Send dialog is short: the agent, the model and Send, with the
  context and its size in the footer. More options shows all the
  choices (presets, extra arguments, time, context, preview, command
  line), and Fewer options hides them. The next dialog of the Emacs
  session opens the same way. Send later and a field with a problem
  show the long dialog.
- The library is a panel on the board: a search field (the search runs
  at each key), the switch Show archived cards, the tag filter as
  chips, and rows with the title, the tags, an excerpt with the match
  and the date. A click or `RET` puts the card on the board. History,
  Edit and Archive (Restore) act on the selected row.
- The tag list (`#`) is a panel on the board: one row per tag with its
  color, its style and its number of cards, and a filter field with
  more than 8 tags.
- The answers of a conversation make a column: the first answer goes
  at the right of its question, at the same top. A reply goes under its
  answer, and the next answer under the reply. A node in the way
  pushes the new card down, never to the side.
- The look panel has the appearances Toko (the default, it replaces
  Auto), Emacs theme (the colors of your Emacs theme), Light and Dark.
- `M-x toko-tag-rename` and `M-x toko-tag-delete` complete the tag
  names. The question of a delete says "1 card", not "1 cards".
- `RARY_REF` is rary 249a8ee: the panel chips with a color, the
  search field of a list, and the toast of a dark theme.
- The list of the threads (`V`) has the flat header line of a thread
  (Open, Refresh, Close as text actions), dim column names, bold
  titles and no mode line.
- The command palette shows the key of a modified command in words
  ("Shift Del"), and the card excerpts of the palette and of the
  library are plain text (`toko-excerpt`).
- The library rows are a menu: the selected row has the light fill of
  rary, without a radio mark.
- In the dark look, a toast has a dark surface and light text.
- In a narrow window, the header line of a thread shows the first
  actions that fit; the other actions keep their keys.
- All screenshots of docs/ and the GIF show the Toko look and the new
  features. The GIF also shows the command palette and the tag panel.
- The composer of a thread is one card on the column of the messages:
  the header line has "Reply to AGENT", the title hint and the word and
  character counts of the text, live as you type; the last line has
  Cancel and Send. An empty composer shows a placeholder. While it is
  open, the reply line of the thread goes, so there is one input, and
  the thread scrolls to its end.
- The heading line of an answer in a thread shows its word count after
  its statistics ("429 tokens · 210 words").
- The fork point of a thread shows "2 branches" as a flat chip, not as
  a web link. A running answer and a failed run show as cards with the
  look of an answer.
- docs/thread.png shows the composer with its counts.
- The tag list (`#`) always has a search field at the top, and the
  field takes the keys at once: type to filter the tags by name (the
  case does not matter), `RET` opens the first tag that matches.
- The tag panel has three columns and fits a 1920x1080 screen without
  a scroll. A preview of a card shows the style of the tag, drawn by the
  code of the cards, and changes with each choice. Each preset and each
  value of a slot is a small card in that style, in the color of the
  tag, with its name under it; the mark icons are icons. The order is
  in plain words ("Priority 4 of 11", the rule, the tags above and
  below) with Move up and Move down next to it, and the cards of the tag
  show with their number, their titles (3 or fewer) and Show in
  library.
- `RARY_REF` is a rary commit with panel columns, the preview item,
  tiles (chips with a card), icon chips and the buttons item.

- The context menus have the layout of the Toko app: a card menu of
  10 rows (Edit, Send to agent..., Send, Tags..., Color, Format, Copy,
  Arrange, Archive, More) and a background menu of 10 rows (New card
  here, Paste here, Add, Library..., Command palette..., Tags..., Board
  look..., View, Agents, More), in groups, with the other actions in
  submenus. Before: 22 rows on a card and 26 on the background.
- The look panel shows its colors: a dot of each appearance and of each
  background tint, and the custom color. It has no subtitle, and the
  pattern is under the colors.
- The Send dialog marks a dangerous preset (Skip all) with a red dot,
  and the field Extra arguments has its name in the field: the long
  dialog is 20 pixels shorter.
- The panel Add an agent is shorter: the field Models has its hint in
  the field. The welcome panel has a shorter text and the key `F`.
- The long Send dialog has two columns (the agents and the models at
  the left, the options and the context at the right): 572 pixels high,
  before 830. The welcome panel has its keys in two columns (406, before
  618), the panel Add an agent has two columns (310, before 480), and
  the rows of the command palette are one line, except the cards (612,
  before 756).
- The editor of a card adds its format button with the hook
  `rary-text-edit-functions` of rary in place of an advice on
  `rary-text-edit`, and a major mode change by hand (for example
  `M-x org-mode`) keeps the button.
- The GIF shows the tag list search and the tag panel with its preview
  and its tiles. A panel that is wider than the board shows smaller
  (rary), so the tag panel fits the 1024x640 screen of the GIF.
- `RARY_REF` pins rary with the look keys of a sample, the hook of the
  editor and the panels that fit the width of the board.
- The history of a card has the look of a thread: the card font on
  the Toko paper, no mode line, and a flat header line with the title,
  the number of versions and the actions with their keys (mouse-1 and
  mouse-2 run them). The rows show the time in words ("Today 14:02"),
  the change of the save (Added, Removed, Edited, Created), the change
  of the word count ("+12 words") and the changed line as plain text,
  with the badges Current and Marked. The selected row has a tint.
- The diff of two versions has the card font and soft green and red
  tints from the Toko palette, light and dark, with a stronger tint on
  the changed words. The lines --- and +++ do not show, a hunk starts
  with "Line N", and the header line names the two versions. The
  preview of a version has the same look.
- Close and `q` in the history kill the list, its previews and its
  diffs, and give the windows back to the board. In a diff, they kill
  the diff only.
- The look panel has Appearance of Toko (Auto, Light, Dark, for all of
  toko) and Colors (Toko or Emacs theme, for the board) in place of
  one Appearance of the board. Light and Dark are no longer looks of
  one board: an old board with them shows the Toko look in the state
  of toko. The frame of `make run` changes its Emacs theme between
  `modus-operandi` and `modus-vivendi` with the state
  (`toko-demo-themes`).

### Fixed

- A queued or scheduled send that cannot start stays on the board as a failed run, with Run again. It is no longer lost.
- Open in terminal refuses a conversation that a queued send continues.
- An error while toko makes the answer card leaves no run and no card without its node.
- Tidy chain and Expand keep a chain inside its group: a group frame does not push the cards.
- Tidy board, then collapse, then Expand moves no card, also a plan card.
- `toko-card` changes only the board of the card of the run (`$TOKO_CARD`): a `--from` or a link end on another board is an error.
- An answer or a reply that came while its stack was collapsed went to a strange place after Expand: far at the right of the column, or 60 units to its left, because it kept its place near the stack node (Show: Last). Now a card that joins a collapsed stack gets its place in the expanded chain, under the card before it in the column of the answers, without overlap; the cards of the stack go home first. After Expand, the view moves to the cards when it does not show them.
- An old chain that was not in order kept its disorder after a new collapse and Expand: Expand tidied only when a card did not get its place back, or when a card joined the stack while it was collapsed. Now Expand tidies each chain that is not in the layout of Tidy chain, and one undo gives back the places before the tidy.
- An undo during the glide of a tidy collapsed the stack while the cards still moved: the glide stopped with an error. Now a key during a glide puts the cards at their end places first, and the undo reverts the whole glide.
- The panel Choose is wider (420 px): its three buttons went out of the panel.
- The README gave `$XDG_DATA_HOME/toko/` as the folder of the data: it is `$XDG_DATA_HOME/toko.el/`.
- The buttons of the tag list did nothing on a click: the echo area
  said "<header-line> <mouse-2> is undefined".
- At the open of the tag list, each button said "No tag here".
- A color name could not be typed in the color question of a tag: the
  question refused each name. The tag panel has color swatches.
- Delete of a tag after a click opened a modal dialog box. The tag
  panel now asks in the panel.
- Cards (show the cards of a tag) put library rows into the tag list
  and failed with "Args out of range".
- Restore in the library brings back a card that you archived just
  after you put it on a board: the placement goes to the database
  before the archive.
- A click on a header line button of a tabulated list (the scheduled
  sends, the running sends, the history) said "<header-line> <mouse-2>
  is undefined": the buttons now run their command on `mouse-2` too.
- A window that showed a thread kept the margins of the thread when it
  showed a board after it: the board was narrow.
- The edge label "demo agent" of the demo board was cut by the review
  card.
- Close (and `q`) in a thread left the thread buffer and the reply
  buffer: they now go, and the window shows the board again (or goes
  when the thread opened in a new one). `q` in the list of the threads
  kills the list too.
- The reply line of a thread stayed on the screen with a text cursor
  under it while the reply buffer was open: it looked like a second
  input.
- The reply buffer did not line up with the column of the thread: it
  had fringes, and a rule and an empty band separated it from the
  chat.
- An archived card of a stack still counted in its stack (issue #2):
  the badge said "3 cards" and the list showed the card. The card now
  stays a hidden member of the stack and does not count in the badge,
  the list, Archive all, the shown card and Expand. An archive of the
  shown card shows the next card. Restore and Undo bring the card back
  at its place in the chain. Whole chain does not send an archived
  card.

### Removed

- `toko-all-tags` (no caller).
- The buffer `*toko library*` (`toko-library-mode`, a tabulated list in
  a side window), its keys and the option `toko-library-width`.
- The tabulated tag list (`toko-tags-mode`), its header line buttons
  and the preview window, with the commands that read the tag at
  point (`toko-tags-move-up`, `toko-tags-move-down`,
  `toko-tags-preset`, `toko-tags-slot`, `toko-tags-color`,
  `toko-tags-favorite`, `toko-tags-quit`).
- The face `toko-thread-bar`.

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

[Unreleased]: https://github.com/donovan-ratefison/toko.el/compare/v0.4.0...HEAD
[0.4.0]: https://github.com/donovan-ratefison/toko.el/releases/tag/v0.4.0
[0.3.1]: https://github.com/donovan-ratefison/toko.el/releases/tag/v0.3.1
[0.3.0]: https://github.com/donovan-ratefison/toko.el/releases/tag/v0.3.0
[0.2.0]: https://github.com/donovan-ratefison/toko.el/releases/tag/v0.2.0
[0.1.0]: https://github.com/donovan-ratefison/toko.el/releases/tag/v0.1.0
