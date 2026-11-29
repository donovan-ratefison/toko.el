;;; tahiry-demo.el --- A demo database for tahiry  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; `tahiry-demo' makes a new temporary directory with a demo database:
;; two boards, cards with tags, a card on both boards, a group, an image
;; in a card and an answer card.  The demo agent is a small shell
;; script that prints a fixed answer.  Your own data does not change.

;;; Code:

(require 'tahiry)
(require 'tahiry-agent)
(require 'tahiry-library)

(defconst tahiry-demo--root (file-name-directory (or load-file-name buffer-file-name ""))
  "Directory of tahiry.")

(defconst tahiry-demo--cards
  '((parser "Refactor the parser" org ("prompt" "code")
            "Split =parse-line= in three functions:

- one for the headings,
- one for the lists,
- one for the tables.

Keep the public API.  Add a test for each function.")
    (release "Release checklist" org ("todo")
             "- [X] Changelog
- [X] Version number
- [ ] Tag the commit
- [ ] Announce the release")
    (review "Review of the sync code" markdown ("prompt" "review")
            "Read `tahiry-flush` and find the cases where **two boards** show one card.

Look at the *undo* of a delete too.")
    (answer "Answer: Review of the sync code" markdown ("answer")
            "## Findings

- A paste on the same board makes a copy of the card.
- A paste on another board places the same card.
- An undo of a delete brings the placement back.")
    (logo "The mark of rary" org ("design")
          "[[file:assets/logo.svg][The rary mark]]")
    (ideas "Ideas" markdown ("idea")
           "- A tag cloud in the library
- Export a board as an Org file")
    (paper "Read: force-directed layout" org ("reading")
           "Fruchterman and Reingold, 1991.  Note the cooling schedule.")
    (notes "Notes on FTS5" org ("reading" "code")
           "Prefix queries: =\"word\"*=.  The =snippet()= function marks the matches."))
  "Cards of the demo: (KEY TITLE FORMAT TAGS BODY).")

(defun tahiry-demo--fill ()
  "Fill the database of `tahiry-directory' with the demo boards and cards."
  (let ((ids (mapcar (pcase-lambda (`(,key ,title ,format ,tags ,body))
                       (cons key (tahiry-card-create :title title :format format
                                                     :tags tags :body body)))
                     tahiry-demo--cards))
        (inbox (tahiry-board-create "Inbox"))
        (research (tahiry-board-create "Research")))
    (cl-flet ((put (key x y w h &optional color)
                (let* ((card (tahiry-card (alist-get key ids))))
                  (apply #'rary-add-node :id (symbol-name key) :x x :y y :w w :h h
                         :data (list :card (plist-get card :id) :tags (plist-get card :tags))
                         (append (tahiry--node-plist card)
                                 (and color (list :color color))))
                  (rary-node-fit-height (symbol-name key)))))
      (with-current-buffer (tahiry-open-board research)
        (put 'paper 80 80 300 120)
        (put 'notes 80 240 300 130)
        (put 'review 460 120 320 170 #xdbeafe)
        (rary-group '("paper" "notes") "Reading")
        (rary-add-edge "notes" "review" :label "informs")
        (tahiry-flush))
      (with-current-buffer (tahiry-open-board inbox)
        (put 'parser 60 60 320 230 #xfef3c7)
        (put 'release 60 330 320 160)
        (put 'review 460 60 320 170)
        (put 'answer 860 60 340 220)
        (put 'logo 460 300 320 230)
        (put 'ideas 860 330 340 120)
        (rary-add-edge "review" "answer" :label "claude")
        (tahiry-flush)))
    ;; The boards open again from the database, and fit the view to the
    ;; window that shows them.
    (dolist (b (tahiry--boards))
      (kill-buffer b))
    (tahiry--exec "UPDATE boards SET view = NULL")))

;;;###autoload
(defun tahiry-demo ()
  "Open a demo of tahiry in a new temporary directory.
The demo agent \"demo agent\" is a script that prints a fixed answer."
  (interactive)
  (let ((dir (make-temp-file "tahiry-demo-" t)))
    (setq tahiry-directory (file-name-as-directory dir))
    (tahiry-close)
    (make-directory (expand-file-name "assets" dir) t)
    (copy-file (expand-file-name "docs/logo.svg" (tahiry-rary-directory))
               (expand-file-name "assets/logo.svg" dir) t)
    (setq tahiry-agents
          (cons (list "demo agent" (expand-file-name "scripts/fake-agent.sh" tahiry-demo--root))
                (tahiry-agent--defaults)))
    (tahiry-demo--fill)
    (tahiry)
    (message "Demo database in %s.  Select a card and press a to send it to the demo agent."
             (abbreviate-file-name dir))))

(provide 'tahiry-demo)
;;; tahiry-demo.el ends here
