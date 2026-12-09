# scripts/install.sh writes the paths of your install in config.mk.
-include config.mk
EMACS ?= $(HOME)/.local/opt/emacs-canvas/bin/emacs
RARY ?= $(abspath ../rary)
THEME ?= modus-operandi

# rary is not compiled in $(RARY).  The rules compile the files of
# rary that toko loads in $(ELC), through links to the sources:
# nothing is written in $(RARY).  With load-prefer-newer, a newer
# source wins over an old .elc file.
ELC = out/elc
RARY_EL = rary-motion rary rary-fx rary-actions rary-image rary-group rary-text rary-live rary-panel
EL = toko.el toko-library.el toko-tidy.el toko-agent.el toko-term.el toko-herdr.el toko-herdr-agent.el toko-demo.el toko-capture.el toko-thread.el toko-history.el toko-queue.el toko-remind.el toko-import.el toko-export.el toko-tags.el toko-stack.el toko-ui.el toko-logo.el toko-palette.el toko-api.el toko-link.el toko-text.el
LOAD = -L . -L $(ELC) -L $(RARY) --eval "(setq load-prefer-newer t)"

# A clean Emacs: no init file, theme $(1), and a clean frame for toko
# (see `toko-demo-frame').
clean-emacs = $(EMACS) -Q $(LOAD) \
  --eval "(setq inhibit-startup-screen t)" \
  --eval "(load-theme '$(1) t)" -l toko-demo -f toko-demo-frame

.PHONY: test elc compile demo run check shots video gif install-skills showcase

test:
	$(EMACS) -Q --batch $(LOAD) -L test $(foreach f,$(wildcard test/*-test.el),--eval "(require '$(basename $(notdir $(f))))") -f ert-run-tests-batch-and-exit

# The Lisp files of rary, without its module.
elc:
	mkdir -p $(ELC)
	for f in $(RARY_EL); do ln -sf $(RARY)/$$f.el $(ELC)/$$f.el; done
	ln -sfn $(RARY)/icons $(ELC)/icons
	$(EMACS) -Q --batch $(LOAD) -f batch-byte-compile $(foreach f,$(RARY_EL),$(ELC)/$(f).el)

# Compile toko with warnings as errors, then delete its .elc files:
# a stale .elc file never hides a newer .el file.
compile: elc
	$(EMACS) -Q --batch $(LOAD) --eval "(setq byte-compile-error-on-warn t)" \
	  -f batch-byte-compile $(EL) $(wildcard test/*-test.el); \
	  status=$$?; rm -f *.elc test/*.elc; exit $$status

# A demo database in a new temporary directory: your data does not change.
demo: elc
	$(call clean-emacs,$(THEME)) --eval "(run-with-timer 0.5 nil 'toko-demo)"

# Your toko, without a change to your Emacs configuration: a clean Emacs
# on your data in ~/.local/share/toko.el/ (or $$XDG_DATA_HOME/toko.el/),
# with the agents of your PATH, and C-c n / C-c N for the capture.
# The markdown-mode package of your Emacs, when it is installed, opens
# the Markdown cards; no other package becomes active.
run: elc
	$(call clean-emacs,$(THEME)) \
	  --eval "(progn (require 'package) (package-initialize t) (package-activate 'markdown-mode))" \
	  --eval "(keymap-global-set \"C-c n\" 'toko-capture)" \
	  --eval "(keymap-global-set \"C-c N\" 'toko-send-region)" \
	  --eval "(run-with-timer 0.5 nil 'toko)"

check: compile test
	! grep -rnIP '\x{2014}' --exclude-dir=out --exclude-dir=.git .

# Link each skill of skills/ in the skills folder of claude and of pi,
# when that folder exists.  Delete a link to remove its skill.
install-skills:
	@for dir in $(HOME)/.claude/skills $(HOME)/.pi/agent/skills; do \
	  [ -d $$dir ] || continue; \
	  for skill in $(patsubst %/,%,$(wildcard $(CURDIR)/skills/*/)); do \
	    ln -sfn $$skill $$dir/$$(basename $$skill) && echo "$$dir/$$(basename $$skill) -> $$skill"; \
	  done; \
	done

# A live tour of the herdr-core agents: a claude session in hc (model
# $(SHOWCASE_MODEL), haiku by default), a temporary toko directory and
# four steps with a caption card.  It needs hc and claude, and uses a
# few cents of tokens.  SHOWCASE_SHOTS=DIR saves screenshots and quits.
showcase: elc
	$(call clean-emacs,$(THEME)) -l scripts/showcase.el

# Screenshots and a video of the agent flow on a private X server, in out/.
shots: elc
	scripts/shots.sh out $(EMACS) $(LOAD)

# The GIF of the core loop in docs/toko.gif, with the fake agent and a
# temporary home directory, on a private X server.
gif: elc
	scripts/gif.sh out/gif $(EMACS) $(LOAD)
	cp out/gif/toko.gif docs/toko.gif

# The GIF of one feature in docs/NAME.gif: scripts/gif-NAME.el plays it
# on the same private X server, after scripts/gif.el.
gif-%: elc
	GIF_SCENE=$* scripts/gif.sh out/gif $(EMACS) $(LOAD)
	cp out/gif/$*.gif docs/$*.gif
