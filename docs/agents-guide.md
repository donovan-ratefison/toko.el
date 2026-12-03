# Work with agents: a simple guide

This guide shows nine things that an agent can do on your board, with
one short example for each.

## The picture: a cork board

Think of a cork board. You pin a note on it with a task. You give the
note to a helper. The helper does the task, then pins a new note with
the answer next to your note. A string goes from your note to the
answer.

```
  Your board
  +------------------------+           +------------------------+
  | Fix the login page     |  claude   | Answer: Fix the login  |
  | The button does not    | --------> | page                   |
  | work on a phone.       |           | Done. The button had a |
  |                        |           | fixed width. I removed |
  +------------------------+           | it.                    |
     your note                         | #answer                |
                                       +------------------------+
                                          the note of the helper
```

In toko, a note is a **card**, and a helper is an **agent** (claude,
pi or another program). The string is an arrow with the name of the
agent. Its color shows the state of the work: green when the answer
came, amber when the answer waits for your choice, red when the agent
failed. This guide says "card" and "agent" from here.

To add a card: press `n`. Its editor opens. Write the title on the
first line and the text on the next lines, then press `C-c C-c` to
save it.

To give a card to an agent: select the card, press `a`, then press
`RET` in the Send dialog. The answer card comes next to your card.

Each card has an **action bar** above it when you select it. Its
buttons show their name when the pointer is on them:

```
  [Edit] [Send to agent] [Copy text] [Reply] [MD] [More actions]
  +------------------------------------------------------------+
  | Answer: Fix the login page                                 |
  | ...                                                        |
```

One button changes with the card: for example Reply on an answer, and
Choose on an answer with choices. MD (or Org) is the format of the
card. More actions shows the More panel, with all the actions of the
card.

## Before you start

Three features use a **skill**. A skill is a folder of instructions
for the agent. Run this command one time, in the folder of toko.el:

```sh
make install-skills
```

It links the three skills for claude and pi:

- `toko-recall`: the agent searches your old cards. It never changes
  them.
- `toko-machines`: the agent runs commands on another machine with
  the program `hc`.
- `toko-board`: the agent adds cards to your board, for example a
  plan.

The other four features (choices, Review changes, an agent on another
machine, a screenshot for the agent) need no skill.

## The agent asks, you click

**The problem.** Sometimes the agent needs a decision before it
continues. Then you must write a reply card and send it.

**The idea.** All agents reply in one format: Markdown that starts
with a short front matter. The front matter gives a title for the
answer card, a status, and, when the agent needs a decision, a short
list of choices. You click one choice. toko writes the reply card and
sends it for you.

```markdown
---
title: Two ways to fix it
status: needs-input
choices:
  - Fast fix, small
  - Clean fix, 1 day
  - Stop
---
I found two ways to fix it. Which one do you want?
```

- `title` becomes the title of the answer card (6 words or less).
  Without it, the title is "Answer: " and the title of your card.
- `status` is `done`, `needs-input` (the agent waits for you: amber
  edge) or `failed` (the agent could not do the task: red dashed edge,
  and a failure in the inbox).
- `choices` has 2 to 5 short choices, only when the agent needs your
  choice.

```
       [Edit] [Send to agent] [Copy text] [Choose] [MD] [More actions]
  +-------------------+ claude +-----------------------------------+
  | The board opens   | -----> | Two ways to fix it                |
  | slowly            |        | I found two ways to fix it. Which |
  +-------------------+        | one do you want?                  |
                               |                                   |
                               | Choose:                           |
                               | - Fast fix, small                 |
                               | - Clean fix, 1 day                |
                               | - Stop                            |
                               +-----------------------------------+
                                  | click Choose
                                  v
  panel Choose
  +--------------------------------------------------------------+
  | Choose                                                claude |
  |   Fast fix, small                                          1 |
  |   Clean fix, 1 day                                         2 |
  |   Stop                                                     3 |
  |             [Cancel Esc]  [Write a reply r]  [Choose RET]    |
  +--------------------------------------------------------------+
     a click on "Fast fix, small": a reply card "Fast fix, small"
     comes under the answer and goes to claude
```

![Animation: an answer card asks to choose between three fixes, the panel Choose sends "Fast fix, small", and the agent answers the reply](choices.gif)

**Try it.**

1. Add a card with this text: "Find why the board opens slowly. Give
   me 2 or 3 ways to fix it, and let me choose one."
2. Press `a`, then `RET`. The card goes to the agent.
3. Wait for the answer card. It ends with the list **Choose:**.
4. Click Choose in the action bar of the answer. The panel Choose
   opens next to the card.
5. Click a choice, or press its number (`1` to `5`). The reply card
   comes under the answer and goes to the same agent.

You can also use Choose in the context menu of the card, or the
buttons under the last answer in the thread view (`v`).

Write a reply (`r`) in the panel opens the editor of an empty reply
card. Write a title on the first line and your answer on the next
lines, then press `C-c C-c`: the Send dialog opens
with the agent of the answer. `RET` sends the reply.

**What it does not do.**

- toko tells only claude and pi the format (`toko-agent-reply-hint`).
  Another agent does not know it.
- The live node shows the front matter while the answer comes. The
  answer card does not show it.
- An answer shows 5 choices at most.

Details: [Reply contract](../README.md#reply-contract) and
[Choices](../README.md#choices).

## See what the agent changed

**The problem.** An agent can change many files in one send. You want
to see each change before you keep it.

**The idea.** toko takes a snapshot of the project folder before the
send and after the answer. The footer of the answer card tells how
many files changed. Review changes shows the changes, line by line.

```
  +--------------------------------------------+
  | Answer: Refunds count twice                |
  | Fixed: a refund was subtracted twice in    |
  | monthly_total. Added a test case.          |
  | #answer                                    |
  | opus · 38 s · 12k tokens · $0.04 ·         |
  | 2 files changed                            |
  +--------------------------------------------+
     [More actions] -> More panel -> Review changes
                                        |
                                        v
  *toko changes: Answer: Refunds count twice*
  +----------------------------------------------------------------+
  | Answer: Refunds count twice  2 files  Undo a hunk  C-u C-c C-a |
  | @@ -6,4 +6,4 @@ def monthly_total(invoices, refunds):          |
  | -    return total - sum(r.amount for r in refunds)     (red)   |
  | +    return total                                      (green) |
  +----------------------------------------------------------------+
     q closes the buffer
```

![Review changes: an agent fixes report.py, the answer card shows "2 files changed", and the diff buffer shows the fix in red and green](review.gif)

**Try it.**

1. Use a project folder with git. Give it to the board with the row
   "Agent directory of this board..." of the command palette (`C-k`).
2. Add a card with this text: "Refunds count twice in monthly_total
   of report.py. Fix it and add a test."
3. Press `a`, then `RET`.
4. Read the footer of the answer card. It ends with "2 files changed"
   (or another number).
5. Click More actions in the action bar of the answer, then Review
   changes. Read the changes, then press `q` to close them.

To undo one block of changes, put the cursor in it and press
`C-u C-c C-a`. Then save the file.

**What it does not do.**

- No Review changes for a folder without git, or for an agent on
  another machine.
- The changes are all the changes in the folder during the send:
  also the changes of another agent, or your own. When another send
  ran in the same project at the same time, the changes buffer says it
  on its first line.

Details: [Review changes](../README.md#review-changes).

## The board becomes a plan

**The problem.** A big task has many steps. You want to check each
step before an agent does it, and give each step to the right agent.

**The idea.** The agent writes its plan on your board: one card for
each step, in a column under your card, with an arrow labelled `plan`. Each step
card has the tag of an agent, for example `agent-pi`. You check the
cards, select them and press `E` (Send each). Each card goes to the
agent of its tag.

```
  +---------------------+  claude  +----------------------------+
  | Add a CSV export    | -------> | Answer: I put a plan of 3  |
  | Make a plan on the  |          | steps on the board. Check  |
  | board in 3 steps.   |          | the cards, then press E.   |
  +---------------------+          +----------------------------+
     | plan (one arrow to each step card)
     v                             after E, the answers come here
  +---------------------+   pi     +----------------------------+
  | 1. Write the CSV    | -------> | Done: csv_writer.py writes |
  | writer   #agent-pi  |          | the invoices.              |
  +---------------------+          +----------------------------+
  +---------------------+   pi     +----------------------------+
  | 2. Add the Export   | -------> | Done: the Export button    |
  | button   #agent-pi  |          | downloads the CSV file.    |
  +---------------------+          +----------------------------+
  +---------------------+  claude  +----------------------------+
  | 3. Test the export  | -------> | Done: test_export.py       |
  | #agent-claude       |          | passes.                    |
  +---------------------+          +----------------------------+

  Click the first step card, Shift+click the others, press E:
  "Send 3 cards: 2 to pi, 1 to claude?"  y
```

![A board with the prompt card "Add a CSV export": claude puts a plan of 3 step cards under it with the tags agent-pi and agent-claude, then the 3 cards are selected, E sends each one to the agent of its tag, and the 3 answers come back on the board](plan.gif)

**Try it.**

1. Run `make install-skills` one time (see
   [Before you start](#before-you-start)).
2. Add a card with this text: "Users want the invoices of a month as
   a CSV file. Make a plan on the board in 3 steps. Give each step to
   an agent."
3. Press `a`, then `RET`. The step cards come under your card.
4. Read each step card. Press `RET` to change a step, or `t` to change
   its tags.
5. Click the first step card, then Shift+click the other step cards.
   Press `E`, then `y`. Each card goes to the agent of its tag.

**What it does not do.**

- The agent does not send the step cards. You send them with `E`.
- It works only for an agent that runs on your computer.
- The agent adds cards and arrows only on the board of the card that
  you sent.
- It is not a sandbox. The agent runs as your user and gets the socket
  of your Emacs, so any command of the agent can run Lisp in Emacs.

Details: [toko-board](../README.md#toko-board) and
[Send each](../README.md#send-each).

## The agent remembers your old cards

**The problem.** You made a decision weeks ago, in a card. A new
conversation with an agent does not know it.

**The idea.** The agent searches your old cards: your prompts, the
answers and your notes. It reads them and never changes them. It tells
you which cards it used, with their title, date and ID.

```
  +----------------------+  claude  +-------------------------------+
  | What did we decide   | -------> | Answer: ...                   |
  | about the rary pin?  |          |                               |
  +----------------------+          | ... Source: "Pin rary to a    |
                                    | commit" (2026-11-28, card     |
                                    | c4d7594fe1229).               |
              the agent searches    +-------------------------------+
              your old cards              ^
                     |                    |
                     v                    |
              +---------------------------+
              | toko.db (read only)       |
              | "Pin rary to a commit"    |
              | "Move to rary 0.4"        |
              +---------------------------+
```

**Try it.**

1. Run `make install-skills` one time (see
   [Before you start](#before-you-start)).
2. Add a card with this text: "What did we decide about the rary
   pin? Search my old cards."
3. Press `a`, then `RET`.
4. Read the answer card. It gives each source card with its title,
   date and ID.
5. To see a source card, press `/` and type words of its title.

**Example.**

```
  +--------------------------------------------------+
  | What did we decide about the rary pin?           |
  | Search my old cards.                             |
  +--------------------------------------------------+
                          | claude
                          v
  +--------------------------------------------------+
  | Answer: What did we decide about the rary pin?   |
  | We pin rary to one commit. The file RARY_REF     |
  | has its hash. We move to a newer commit only     |
  | after make check passes.                         |
  |                                                  |
  | Source: "Pin rary to a commit" (2026-11-28,      |
  | card c4d7594fe1229).                             |
  | #answer                                          |
  | opus · 24 s · 9k tokens · $0.03                  |
  +--------------------------------------------------+
```

**What it does not do.**

- It does not search the archived cards.
- An agent on another machine cannot read your cards.

Details: [toko-recall](../README.md#toko-recall).

## The agent uses a big machine

**The problem.** A build or a long test run is slow on your computer.
You have a stronger machine, for example `tower`.

**The idea.** The agent stays on your computer. It sends only its
commands to the other machine, with the program `hc`. Your files and
the conversation stay on your computer.

```
   Your computer                            tower
  +------------------------------+         +-----------------------+
  |  +------------------------+  |  hc     |                       |
  |  | Run the tests of       |  | ------> |  dev/myproject        |
  |  | myproject on tower     |  | command |  $ make test          |
  |  +------------------------+  |         |                       |
  |  claude runs here            | <------ |  exit code 0          |
  |  the answer card comes here  | output  |                       |
  +------------------------------+         +-----------------------+
```

**Try it.**

1. Install `hc` (Herdr 2) on your computer. Add the machine with
   `hc machine add`. `hc machine ls` must show it as `connected`.
2. Run `make install-skills` one time (see
   [Before you start](#before-you-start)).
3. Add a card with this text: "Run the tests of myproject on tower."
4. Press `a`, then `RET`.
5. Read the answer. For each step, it gives the machine, the folder,
   the command and the exit code.

**Example.**

```
  +--------------------------------------------------+
  | Run the tests of myproject on tower.             |
  +--------------------------------------------------+
                          | claude
                          v
  +--------------------------------------------------+
  | Answer: Run the tests of myproject on tower.     |
  | - tower, ~/dev/myproject, git pull --ff-only:    |
  |   exit code 0.                                   |
  | - tower, ~/dev/myproject, make test (long job    |
  |   tower/myproject-test): exit code 0, 214 tests  |
  |   pass. The terminal is removed.                 |
  | #answer                                          |
  | opus · 4 min 12 s · 15k tokens · $0.05           |
  +--------------------------------------------------+
```

**What it does not do.**

- The agent does not run a command that deletes files, restarts a
  service, or uses `docker` or `sudo` before you agree. It asks with a
  Choose list (see [The agent asks, you click](#the-agent-asks-you-click)).
- It runs 3 jobs at the same time at most.

Details: [toko-machines](../README.md#toko-machines).

## An agent on another machine

**The problem.** Your project and its tools are on another machine.
You want the agent to work there, with the files and the tools of
that machine.

**The idea.** You give the agent a folder of the other machine, for
example `/ssh:tower:/home/me/dev/app`. toko starts the agent program
on that machine. The answer comes back to your board as a normal
card.

```
   Your computer                            tower
  +------------------------------+  ssh    +-----------------------+
  |  +------------------------+  | ------> |  pi runs here, in     |
  |  | Why does the nightly   |  | prompt  |  /home/me/dev/app     |
  |  | job fail?              |  |         |  with the files, the  |
  |  +------------------------+  |         |  tools and the        |
  |  the answer card comes here  | <------ |  sessions of tower    |
  |                              | answer  |                       |
  +------------------------------+         +-----------------------+
```

Compare with [The agent uses a big machine](#the-agent-uses-a-big-machine):
there, the agent stays on your computer and only its commands run on
the other machine.

**Try it.**

1. Check that `ssh tower` works without a password prompt (an SSH key
   or an SSH agent).
2. Install the agent program (for example pi) on tower, and log in
   to it there.
3. Add the agent to your Emacs init file, then evaluate the form:

   ```elisp
   (add-to-list 'toko-agents
                '("pi-tower" :kind pi
                  :directory "/ssh:tower:/home/me/dev/app"))
   ```

4. Add a card with this text: "Why does the nightly job fail? Read
   logs/nightly.log."
5. Press `a`, select the agent pi-tower, then press `RET`. The first
   send asks a question with the folder and the host: answer `yes`.

**Example.**

```
  +--------------------------------------------------+
  | Why does the nightly job fail? Read              |
  | logs/nightly.log.                                |
  +--------------------------------------------------+
                          | pi-tower
                          v
  +--------------------------------------------------+
  | Answer: Why does the nightly job fail?           |
  | The job stops at 02:14: the disk /data is full   |
  | (logs/nightly.log, line 88). Delete the old      |
  | backups in /data/backup, or move them.           |
  | #answer                                          |
  | 52 s · 18k tokens · $0.06                        |
  +--------------------------------------------------+
```

**What it does not do.**

- No Review changes: toko takes no snapshot of a folder on another
  machine.
- The skills `toko-recall` and `toko-board` do not work there: they
  need your computer.

Details: [Agents on another machine](../README.md#agents-on-another-machine).

## Show a screenshot to the agent

**The problem.** The bug is easy to see and hard to describe: a
broken layout, a strange error dialog.

**The idea.** You paste the screenshot in the card. When you send the
card, the agent gets the full name of the image file, and claude or
pi reads the image.

```
  +--------------------------------------+
  | The menu is cut on a phone           |   a
  | +----------------------------------+ | -------> claude reads the
  | |  [screenshot of the cut menu]    | |          image file
  | +----------------------------------+ |
  +--------------------------------------+
```

**Try it.**

1. Take a screenshot to the clipboard (for example `PrtSc`, then copy).
2. Select a card on the board, then press `C-y`. The image goes at the
   end of the card text. With no card selected, `C-y` adds a new card
   "Pasted image".
3. Press `a`, then `RET`. The prompt names the image with its full
   name, for example
   `/home/me/.local/share/toko.el/assets/pasted-20261202-101500.png`.

`C-y` in the editor of a card puts the image at point.

**What it does not do.**

- An agent on another machine cannot read the image: the files stay on
  your computer.
- A `plain` agent gets the name, but reads the image only when the
  program can.

Details: [Paste an image](../README.md#paste-an-image).

## Continue in a terminal

**The problem.** The agent stops and asks for a permission. Or you
want to guide it step by step, or watch a long task. A card cannot do
that.

**The idea.** You open the conversation of an answer in a terminal
of Emacs. The agent runs there in its normal interactive mode, with
the same conversation. When you quit it, your messages and the
answers of the agent come back to the board as cards. The next send
knows what you said in the terminal.

```
  Your board                              *toko term: claude Fix...*
  +------------------------+   Open in    +------------------------+
  | Answer: Fix the login  |   terminal   | > Run the tests        |
  | page                   | -----------> | Tests pass.            |
  | #answer                |              |                        |
  +------------------------+              +------------------------+
             |                                        |
             v                quit the agent:         |
  +------------------------+  the cards come back     |
  | Run the tests          | <------------------------+
  | #reply #terminal       |
  +------------------------+
             |
             v
  +------------------------+
  | Answer: Run the tests  |
  | Tests pass.            |
  +------------------------+
```

**Try it.**

1. Select an answer of claude or pi.
2. Open More actions, then Open in terminal. In the thread view
   (`v`), click Open in terminal in the header line, or press `t`.
3. The first time, toko can ask: "Install the package eat (NonGNU
   ELPA)?". Answer `y` for the best terminal, or `n` to use the
   terminal of Emacs.
4. Write to the agent in the terminal. Quit it when you are done.
5. Your messages and the answers come under the answer, with the tag
   terminal. Send a reply from the board: the agent remembers the
   terminal.

**What it does not do.**

- While the terminal runs, a send of the same conversation stops with
  a message: close the terminal first.
- The tool uses and the commands (`/clear`, `/exit`) do not become
  cards: only your messages and the last text of each answer.
- An agent on another machine needs eat or vterm, and its exchanges
  stay in the terminal.
- A `plain` agent has no conversation to open.

Details: [Open in terminal](../README.md#open-in-terminal).

## Send to a session that you run

**The problem.** You work with claude or pi in a terminal of Herdr
(`hc`), maybe on another machine. You want to give it a card of the
board and get its answer back as a card. But the session is yours:
toko does not run it, and its screen is not an answer.

**The idea.** The Send dialog has the tab herdr-core: the sessions of
hc. toko pastes the card in the session, with one more sentence: write
the final answer to a reply file. The agent writes the file when it is
done. toko reads the file and makes the answer card, as for the other
agents.

```
  Your board                      terminal t2g (claude)
  +--------------------+  paste   +-------------------------------+
  | Fix the login page | -------> | > Fix the login page          |
  +--------------------+          |   ... When you finish, write  |
            |                     |   your final answer to the    |
            v                     |   file ~/.cache/toko/herdr/   |
  +--------------------+  read    |   h1a2b3/reply.md             |
  | Login page fixed   | <------- |                               |
  | #answer            |  reply.md+-------------------------------+
  +--------------------+
```

The reply file has the same format as the other answers (the front
matter with title, status and choices): see
[The agent asks, you click](#the-agent-asks-you-click). The file is
`~/.cache/toko/herdr/SEND/reply.md` on the machine of the session (or
`reply.json` with `toko-reply-format` set to `json`). The agent makes
the folder. toko reads the file when the agent is idle or done, and
every 15 seconds: an agent with background tasks can write it later.
toko takes the file only when its size is the same in two reads in a
row, so a file that the agent still writes does not become a card.

When the agent asks a question (a permission, a choice), the live node
turns amber and shows the question. Press `1` to `9` on the selected
live node, or use Answer... in its action bar.

**Try it.**

1. Run claude in a terminal of hc, for example `hc run claude`.
2. Select a card and press `a`. Click the tab herdr-core.
3. Type a word of the session (its folder, its name), then `RET`.
4. The live node shows the screen of the session. Work in the session
   if you want: the send waits.
5. When the agent writes its reply file, the answer card comes.
   Reply on the answer goes to the same session.

**What it does not do.**

- An agent that does not write the file: after 2 minutes of idle,
  toko takes the last answer of the session file (claude or pi on this
  computer), else the screen text, and a toast says so. Use screen
  reply in the action bar does it at once.
- toko does not press Enter in a question for you: you choose.

Details: [herdr-core agents](../README.md#herdr-core-agents).

## Which feature for which need

| You want to | Feature | Key or phrase |
|---|---|---|
| Answer a question of the agent with one click | [Choices](#the-agent-asks-you-click) | Choose in the action bar, then a choice or `1` to `5` |
| See the files that an agent changed | [Review changes](#see-what-the-agent-changed) | More actions, then Review changes |
| Split a big task into steps for several agents | [A plan on the board](#the-board-becomes-a-plan) | "Make a plan on the board in 3 steps. Give each step to an agent.", then `E` |
| Find an old decision | [toko-recall](#the-agent-remembers-your-old-cards) | "What did we decide about ...? Search my old cards." |
| Run a slow build or test on a big machine | [toko-machines](#the-agent-uses-a-big-machine) | "Run the tests of myproject on tower." |
| Answer a permission request, or guide the agent step by step | [Continue in a terminal](#continue-in-a-terminal) | More actions, then Open in terminal |
| Work in a project of another machine | [An agent on another machine](#an-agent-on-another-machine) | `:directory "/ssh:tower:..."` in `toko-agents` |
| Show a bug on the screen to the agent | [A screenshot](#show-a-screenshot-to-the-agent) | `C-y` on the card, then `a` |
| Send a card to a session of claude or pi that you run in Herdr | [A session that you run](#send-to-a-session-that-you-run) | `a`, then the tab herdr-core |
