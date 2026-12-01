;;; toko-demo.el --- A demo database for toko  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; `toko-demo' makes a new temporary directory with a demo database:
;; two boards, cards with tags, a card on both boards, a group, an image
;; in a card and an answer card.  The demo agent is a small shell
;; script that acts as claude: its answers say the turn of the
;; conversation, so a reply shows the memory.  Your own data does not
;; change.

;;; Code:

(require 'toko)
(require 'toko-agent)
(require 'toko-library)

(defconst toko-demo--root (file-name-directory (or load-file-name buffer-file-name ""))
  "Directory of toko.")

(defconst toko-demo--cards
  '((parser "Refactor the parser" org ("prompt" "code")
            "Split =parse-line= in three functions:

- one for the headings,
- one for the lists,
- one for the tables.

Keep the public API.  Add a test for each function.")
    (release "Release checklist" org ("todo" "urgent")
             "- [X] Changelog
- [X] Version number
- [ ] Tag the commit
- [ ] Announce the release")
    (review "Review of the sync code" markdown ("prompt" "review")
            "Read `toko-flush` and find the cases where **two boards** show one card.

Look at the *undo* of a delete too.")
    (answer "Answer: Review of the sync code" markdown ("answer")
            "## Findings

- A paste on the same board makes a copy of the card.
- A paste on another board places the same card.
- An undo of a delete brings the placement back.")
    (logo "The mark of rary" org ("design" "done")
          "[[file:assets/logo.svg][The rary mark]]")
    (ideas "Ideas" markdown ("idea")
           "- A tag cloud in the library
- Export a board as an Org file")
    (paper "Read: force-directed layout" org ("reading")
           "Fruchterman and Reingold, 1991.  Note the cooling schedule.")
    (notes "Notes on FTS5" org ("reading" "code")
           "Prefix queries: =\"word\"*=.  The =snippet()= function marks the matches."))
  "Cards of the demo: (KEY TITLE FORMAT TAGS BODY).")

(defconst toko-demo--tag-styles
  '(("todo" "teal" "todo") ("urgent" "rose" "urgent") ("done" "emerald" "done")
    ("idea" "violet" "idea") ("answer" "violet" nil) ("reply" "violet" "reply"))
  "Tag styles of the demo: (TAG COLOR PRESET).  PRESET nil keeps the default style.")

(defun toko-demo--fill ()
  "Fill the database of `toko-directory' with the demo boards and cards."
  (let ((ids (mapcar (pcase-lambda (`(,key ,title ,format ,tags ,body))
                       (cons key (toko-card-create :title title :format format
                                                     :tags tags :body body)))
                     toko-demo--cards))
        (_styles (pcase-dolist (`(,tag ,color ,preset) toko-demo--tag-styles)
                  (toko-tag-set tag :color color
                                :style (or (nth 2 (assoc preset toko-tag-presets))
                                           (plist-get (toko-tag tag) :style)))))
        (inbox (toko-board-create "Inbox"))
        (research (toko-board-create "Research")))
    (cl-flet ((put (key x y w h &optional color)
                (let* ((card (toko-card (alist-get key ids))))
                  (apply #'rary-add-node :id (symbol-name key) :x x :y y :w w :h h
                         :data (list :card (plist-get card :id) :tags (plist-get card :tags))
                         (append (toko--node-plist card)
                                 (and color (list :color color))))
                  (rary-node-fit-height (symbol-name key)))))
      (with-current-buffer (toko-open-board research)
        (put 'paper 80 80 300 120)
        (put 'notes 80 240 300 130)
        (put 'review 460 120 320 170 #xdbeafe)
        (rary-group '("paper" "notes") "Reading")
        (rary-add-edge "notes" "review" :label "informs")
        (toko-flush))
      (with-current-buffer (toko-open-board inbox)
        (put 'parser 60 60 320 230 #xfef3c7)
        (put 'release 60 330 320 160)
        (put 'review 460 60 320 170)
        (put 'answer 900 60 340 220)
        (put 'logo 460 300 320 230)
        (put 'ideas 900 330 340 120)
        (rary-add-edge "review" "answer" :label "demo agent")
        (toko-flush)))
    ;; The answer card is the first exchange of a conversation: Reply on
    ;; it continues the session fake-session-0 of the demo agent.
    (toko-thread-add (alist-get 'review ids) nil "question")
    (toko-thread-add (alist-get 'answer ids) (alist-get 'review ids) "answer" "demo agent"
                     "fake-session-0")
    ;; The boards open again from the database, and fit the view to the
    ;; window that shows them.
    (dolist (b (toko--boards))
      (kill-buffer b))
    (toko--exec "UPDATE boards SET view = NULL")))

(defconst toko-demo-sans-families '("Inter" "Noto Sans" "Cantarell" "DejaVu Sans")
  "The families that `toko-demo-sans-font' tries, in order.")

(defun toko-demo-sans-font ()
  "Give the face `variable-pitch' a real family when it has none.
A clean Emacs gives it \"Sans Serif\", which is not an installed
family.  Use the first installed family of `toko-demo-sans-families',
at the height of the default face.  Return the new family, or nil
when the face does not change."
  (let ((family (face-attribute 'variable-pitch :family)))
    (unless (and (stringp family) (member family (font-family-list)))
      (when-let* ((new (cl-find-if (lambda (f) (find-font (font-spec :family f)))
                                   toko-demo-sans-families)))
        (set-face-attribute 'variable-pitch nil :family new :height 1.0)
        new))))

(defcustom toko-demo-themes '(modus-operandi . modus-vivendi)
  "The light and the dark Emacs theme of the clean frame of toko: (LIGHT . DARK).
When one of them is on, the frame of `toko-demo-frame' takes the other
one when toko goes to the other state (`toko-dark-p')."
  :type '(cons symbol symbol)
  :group 'toko)

(defun toko-demo--look ()
  "Give the clean frame of toko the light or dark state of toko.
The Emacs theme of `toko-demo-themes' that has the state replaces the
other one.  The echo area, the fringes and the window borders get the
colors of the Toko look (`toko-look-colors'): they read as one surface
with the boards.  This is in `toko-look-changed-hook'."
  (let* ((dark (toko-dark-p))
         (want (if dark (cdr toko-demo-themes) (car toko-demo-themes)))
         (other (if dark (car toko-demo-themes) (cdr toko-demo-themes))))
    (when (memq other custom-enabled-themes)
      (disable-theme other)
      (load-theme want t))
    (set-face-attribute 'default nil :background (toko-look-color :paper dark)
                        :foreground (toko-look-color :ink dark))
    (set-face-attribute 'fringe nil :background (toko-look-color :paper dark))
    (set-face-attribute 'internal-border nil :background (toko-look-color :paper dark))
    (set-face-attribute 'vertical-border nil :foreground (toko-look-color :border dark))))

(defun toko-demo-frame ()
  "Make the selected frame a clean frame for toko.
This is for the clean Emacs of `make run' and `make demo'.  The frame
has no menu bar, tool bar or scroll bars, an internal border of 12
pixels that has the color of the board, the title \"toko.el\", and
85 percent of the screen at its center.  The echo area has no fringes
and no startup message.  The face `variable-pitch' gets a real
family (see `toko-demo-sans-font').  The frame has the colors of the
Toko look and follows the light or dark state of toko (see
`toko-demo--look')."
  (toko-demo--look)
  (add-hook 'toko-look-changed-hook #'toko-demo--look)
  (menu-bar-mode -1)
  (tool-bar-mode -1)
  (scroll-bar-mode -1)
  (modify-frame-parameters nil '((internal-border-width . 12) (title . "toko.el")))
  (set-window-fringes (minibuffer-window) 0 0)
  (message nil)
  (pcase-let ((`(,x ,y ,w ,h) (frame-monitor-workarea)))
    (set-frame-size nil (round (* w 0.85)) (round (* h 0.85)) t)
    (set-frame-position nil (+ x (round (* w 0.075))) (+ y (round (* h 0.075)))))
  (toko-demo-sans-font))

;;;###autoload
(defun toko-demo ()
  "Open a demo of toko in a new temporary directory.
The demo agent \"demo agent\" is a script that acts as claude."
  (interactive)
  (let ((dir (make-temp-file "toko-demo-" t)))
    (setq toko-directory (file-name-as-directory dir))
    (toko-close)
    (make-directory (expand-file-name "assets" dir) t)
    (copy-file (expand-file-name "docs/logo.svg" (toko-rary-directory))
               (expand-file-name "assets/logo.svg" dir) t)
    (setq toko-agents
          (cons (list "demo agent" :kind 'claude
                      :program (expand-file-name "scripts/fake-agent.sh" toko-demo--root))
                (toko-agent--defaults)))
    ;; The fake agent counts the turns of its conversations here.  The
    ;; session fake-session-0 of the demo answer has one turn.
    (make-directory (expand-file-name "fake-agent" dir) t)
    (with-temp-file (expand-file-name "fake-agent/turns" dir)
      (insert "fake-session-0\n"))
    (setenv "FAKE_AGENT_STATE" (expand-file-name "fake-agent" dir))
    (toko-demo--fill)
    ;; The board stays the current buffer: a caller of the demo uses it.
    (set-buffer (toko))
    (toko--tell "Select a card and press a to send it to the demo agent" :timeout 10)))

(provide 'toko-demo)
;;; toko-demo.el ends here
