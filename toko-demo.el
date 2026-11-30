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
        (put 'answer 860 60 340 220)
        (put 'logo 460 300 320 230)
        (put 'ideas 860 330 340 120)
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
    (toko)
    (message "Demo database in %s.  Select a card and press a to send it to the demo agent."
             (abbreviate-file-name dir))))

(provide 'toko-demo)
;;; toko-demo.el ends here
