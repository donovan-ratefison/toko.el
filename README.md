<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/toko-logo-dark.svg">
    <img src="docs/toko-logo-light.svg" alt="Toko: three hearth stones with a violet fire, and the word TOKO" width="420">
  </picture>
</p>

<p align="center">
  <b>A prompt board for coding agents, in Emacs.</b><br>
  The Emacs port of <a href="https://github.com/donovan-ratefison/toko">Toko</a>, the desktop app.
</p>

<p align="center">
  <a href="https://github.com/donovan-ratefison/toko.el/releases/latest"><img src="https://img.shields.io/github/v/release/donovan-ratefison/toko.el?color=6B3FA0" alt="Latest release"></a>
  <a href="https://github.com/donovan-ratefison/toko.el/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/donovan-ratefison/toko.el/ci.yml?branch=main&label=CI" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--or--later-6B3FA0" alt="License: GPL-3.0-or-later"></a>
  <img src="https://img.shields.io/badge/Emacs-32%20with%20canvas-6B3FA0" alt="Emacs 32 with canvas">
  <img src="https://img.shields.io/badge/agents-any%20CLI%20coding%20agent-6B3FA0" alt="Agents: any CLI coding agent">
  <a href="https://github.com/donovan-ratefison/toko"><img src="https://img.shields.io/badge/desktop%20original-Toko-6B3FA0" alt="Desktop original: Toko"></a>
  <a href="https://github.com/donovan-ratefison/rary"><img src="https://img.shields.io/badge/engine-rary-6B3FA0" alt="Engine: rary"></a>
</p>

## See it

<p align="center">
  <a href="docs/toko.mp4"><img src="docs/toko.gif" alt="A board with colored cards and tag styles: the action bar of a card, the Send dialog with the model opus, the live node with the answer as it comes and two tool lines, the answer card with its cost footer, the thread of the card with a reply and its answer, the chain of 4 cards collapsed into one stack, the command palette, and the tag panel with its preview, color swatches and style tiles" width="720"></a>
</p>

<p align="center">
  A card goes to claude, the answer comes as a card, then the thread view, a stack, the command palette and the tag panel.<br>
  <a href="docs/toko.mp4">Watch the video (53 s, MP4)</a> · <a href="docs/manual.md">Read the manual</a>
</p>

## What toko.el is

toko.el is the Emacs port of [Toko](https://github.com/donovan-ratefison/toko).
You write prompts as cards, you send them to Claude Code, pi or
another command line agent, and the answers come back as cards on the
same board. Each send continues the conversation of the agent, so the
board becomes the map of your work with your agents.

## Agents that work with your board

An agent does more than answer a card. It can ask you to choose, show
the files that it changed, and put a plan on the board. It can also
search your old cards and use another machine.
[Work with agents: a simple guide](docs/agents-guide.md) explains each
feature in a few steps.

### Choose with one click

![Animation: an answer card asks to choose between three fixes, the panel Choose sends "Fast fix, small", and the agent answers the reply](docs/choices.gif)

The answer ends with three choices. A click in the panel Choose sends a
reply to claude in the same conversation. Guide:
[The agent asks, you click](docs/agents-guide.md#the-agent-asks-you-click).

### See what the agent changed

![Review changes: an agent fixes report.py, the answer card shows "2 files changed", and the diff buffer shows the fix in red and green](docs/review.gif)

The footer of the answer ends with "2 files changed". Review changes
shows the changed lines in red and green. Guide:
[See what the agent changed](docs/agents-guide.md#see-what-the-agent-changed).

### The board as a plan

![A board with the prompt card "Add a CSV export": claude puts a plan of 3 step cards under it with the tags agent-pi and agent-claude, then the 3 cards are selected, E sends each one to the agent of its tag, and the 3 answers come back on the board](docs/plan.gif)

claude adds 3 step cards with the tag `agent-pi` or `agent-claude`.
`E` (Send each) sends each card to the agent of its tag. Guide:
[The board becomes a plan](docs/agents-guide.md#the-board-becomes-a-plan).

### More in the guide

- [The agent remembers your old cards](docs/agents-guide.md#the-agent-remembers-your-old-cards):
  the skill toko-recall searches your past cards, read only.
- [The agent uses a big machine](docs/agents-guide.md#the-agent-uses-a-big-machine):
  the skill toko-machines runs the commands of the agent on another
  machine with `hc`.
- [An agent on another machine](docs/agents-guide.md#an-agent-on-another-machine):
  with a folder `/ssh:tower:...`, the agent program runs on that
  machine.
- [Show a screenshot to the agent](docs/agents-guide.md#show-a-screenshot-to-the-agent):
  `C-y` pastes the image of the clipboard in the card, and the agent
  reads it.

## Part of Emacs

Cards, boards and threads work with the built-in features of Emacs.
[Works with Emacs](docs/manual.md#works-with-emacs) in the manual
gives each feature and its setup.

### Links to cards

![Links to cards: the context menu of the card "Release plan" copies its link, C-y pastes it as an Org link in notes.org, C-c C-o on the link selects the card on the board, and a click on the same link in another card selects it too](docs/links.gif)

Copy link in the context menu of a card, `C-y` in an Org note, then
`C-c C-o` on the link opens the card. Manual:
[Links to cards](docs/manual.md#links-to-cards).

### The board as text

![The board as text: C-s and "quote" search the board and select "Fix the parser" [1/2], then "Write tests" [2/2], TAB moves the selection and the echo area shows the title of each card, x opens the Org outline of the board at the right, isearch "notes" and RET select "Release notes" on the board, and a click on a card moves point of the outline to its heading](docs/text.gif)

`x` on a board shows its cards as a read-only Org outline, in reading
order. isearch, occur, ispell, imenu and screen readers such as
Emacspeak read the cards there, and `RET` on a heading selects its card
on the board. On the board, `C-s` searches the text of the cards as you
type, and the echo area tells the selected card to a screen reader.
Manual: [The board as text](docs/manual.md#the-board-as-text),
[Search the board](docs/manual.md#search-the-board).

### A thread you can fold

![The thread view: v opens the thread of a card, TAB folds one message, S-TAB folds all of them and shows them again, M-g i lists the messages "claude: ..." and jumps to one, and a click on report.py:7 opens the file at line 7](docs/thread.gif)

`TAB` and `S-TAB` fold the messages, `M-g i` goes to one, and a file
reference opens at its line. Manual:
[The thread view](docs/manual.md#the-thread-view).

### Your agenda and your projects

![The Org agenda of the day shows "Reminder: Call the client" and "Send to claude: Write the release notes" at their times, a click on the reminder selects its card on the board, then C-x p p and "t Toko board" make the board of the project invoice-app](docs/emacs.gif)

The line `%%(toko-diary)` puts the reminders and the scheduled sends
in the Org agenda. "Toko board" in `C-x p p` opens the board of a
project. Manual: [Calendar and Org agenda](docs/manual.md#calendar-and-org-agenda),
[Project boards](docs/manual.md#project-boards).

## What it does

- **Your agents, on a board.** toko.el runs `claude -p`, `pi -p` or another program, with your login. It needs no API key.
- **Watch the answer come.** The live node shows the answer as it streams, with one line for each tool use.
- **Conversations that continue.** A send resumes the session of the agent. The thread view shows it as a chat.
- **Control before each send.** The Send dialog sets the agent, the model, the context, the permissions of claude and the time.
- **A queue for each agent.** The sends wait in order, also after a restart of Emacs.
- **Prompts that you keep.** Cards are Org or Markdown text with tags, a full text search and a history.
- **Tags that you can see.** Each tag has a color and a style (the 10 presets of Toko).
- **One key for all.** `C-k` shows the command palette.
- **Part of Emacs.** Links to cards in Org, bookmarks, project boards, the Org agenda and a capture from the web browser with org-protocol. See [Works with Emacs](docs/manual.md#works-with-emacs).

toko.el is a client of [rary](https://github.com/donovan-ratefison/rary),
a node canvas for Emacs. Status: experimental.

## Install

On Debian or Ubuntu, one command installs Emacs 32 with canvas, rary
and toko.el:

```sh
git clone https://github.com/donovan-ratefison/toko.el.git
cd toko.el
scripts/install.sh --deps
```

The first run builds Emacs (about 20 minutes, once). You need Rust 1.92
or later. For agents, put `claude` or `pi` on the `PATH`. The options
of the script and the setup in your own Emacs are in the manual:
[Install](docs/manual.md#install).

## First steps

1. `make run` opens a clean Emacs on your data, with the board Inbox
   (`M-x toko` in your own Emacs). The first run shows the welcome panel.
2. `n` adds a card and opens its editor. `C-c C-c` saves the card.
3. In any buffer, select a region and press `C-c n` (`make run` binds
   it): the region becomes a card on the board Inbox.
4. Select a card and press `a`. The Send dialog opens. `RET` sends. The
   answer card comes with an arrow from the card.
5. Reply in the action bar of the answer adds a follow-up card. `a` on
   it continues the same conversation.
6. `DEL` archives the selected cards. `C-/` brings them back.
7. `s` or `/` shows the library panel to search all cards. `C-k` shows
   the command palette. `?` shows the help.

## Documentation

- [The manual](docs/manual.md): the full reference.
  - [Boards](docs/manual.md#boards)
  - [Tags](docs/manual.md#tags)
  - [Capture](docs/manual.md#capture)
  - [Agents](docs/manual.md#agents) and the [Send dialog](docs/manual.md#send-dialog)
  - [Threads](docs/manual.md#threads) and [Stacks](docs/manual.md#stacks)
  - [Where the data lives](docs/manual.md#where-the-data-lives)
  - [Limits](docs/manual.md#limits)
- [Work with agents: a simple guide](docs/agents-guide.md)
- [CHANGELOG](CHANGELOG.md)

## Development

`make check` compiles, runs the ERT tests and looks for the em dash
character. `make run` opens toko.el on your data, and `make demo` on a
demo database. All the commands: [Development](docs/manual.md#development).

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).
