;;; toko-api.el --- The entry point of the agents: add and link cards  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; An agent that toko runs on this computer can change the board
;; through `emacsclient': the script skills/toko-board/toko-card calls
;; `toko-api' with string arguments.  `toko-api' is the only function
;; for the agents.  It has a short list of verbs, it checks each
;; argument, and it never reads or evaluates a text of an agent as
;; Lisp.  The errors are `user-error's: emacsclient prints them for
;; the agent.

;;; Code:

(require 'cl-lib)
(require 'toko)
(require 'toko-agent)
(require 'toko-stack)

(defconst toko-api--id-regexp "\\`[A-Za-z0-9_-]+\\'" "A good card ID.")

(defun toko-api--board (run &rest cards)
  "Return the open board buffer that has the card RUN and all CARDS.
RUN is the card of the agent run, TOKO_CARD: an agent changes only its
board.  A card is on a board when it has a node there, or a stack of
the board hides it.  Signal a `user-error' when no open board has them."
  (dolist (card (cons run cards))
    (unless (string-match-p toko-api--id-regexp card)
      (user-error "Not a card ID: %s" card)))
  (or (cl-find-if (lambda (b) (with-current-buffer b
                                (cl-every (lambda (c) (or (toko--card-node c) (toko-stack-hiding c)))
                                          (cons run cards))))
                  (toko--boards))
      (user-error "No open board has the card %s of the run%s" run
                  (mapconcat (lambda (c) (concat " and " c)) cards ""))))

(defun toko-api--tags (tags)
  "Return the list of the tags of TAGS, a comma separated text.
Each tag becomes a tag of toko (`toko-tag-normalize').  At most 5."
  (let ((list (delete-dups (delete "" (mapcar #'toko-tag-normalize (split-string tags ","))))))
    (when (> (length list) 5)
      (user-error "A card has 5 tags at most: %s" tags))
    list))

(defun toko-api--plan-spot (from w)
  "Return (X Y), the place of a new plan card W wide of the node FROM.
The plan cards of FROM make a column at the left of FROM: the answer of
each step goes at its right (`toko-agent--answer-spot').  The first one
goes `toko-agent--row-gap' under the lowest card of the chain of FROM
\(`toko-stack-chain').  A next one goes `toko-agent--row-gap' under the
lowest plan card of FROM.  Then the card goes down until it overlaps no
node."
  (let* ((node (rary-node from))
         (below (lambda (n) (+ (rary-node-y n) (rary-node-h n) toko-agent--row-gap)))
         (plans (cl-loop for e in (rary-node-edges from)
                         when (and (equal (rary-edge-from e) from) (equal (rary-edge-label e) "plan")
                                   (rary-node (rary-edge-to e)))
                         collect (rary-node (rary-edge-to e))))
         (x (rary-node-x node))
         (y (if plans
                (apply #'max (mapcar below plans))
              (cl-loop for id in (or (toko-stack-chain from) (list from))
                       maximize (funcall below (rary-node id))))))
    (list x (toko-agent--free-below x y w 120))))

(defun toko-api--card-add (run from title body tags)
  "Add a card TITLE, BODY, TAGS under the card FROM, with an edge from FROM.
The card goes on the board of the run RUN, and FROM must be on it.
See `toko-api--plan-spot' for its place.  Return its card ID."
  (let ((title (string-trim title))
        (tags (toko-api--tags tags)))
    (unless (<= 1 (length title) 200)
      (user-error "A title has 1 to 200 characters"))
    (when (> (length body) 20000)
      (user-error "A body has 20000 characters at most"))
    (with-current-buffer (toko-api--board run from)
      (let ((card (toko-card-create :title title :body body :tags tags)))
        (toko-stack-send-from
         from
         (lambda (from-id)
           (let* ((row (toko-card card))
                  (w (rary-node-w (rary-node from-id)))
                  (spot (toko-api--plan-spot from-id w))
                  (id (apply #'rary-add-node :x (car spot) :y (cadr spot) :w w :h 120
                             :data (list :card card :tags (plist-get row :tags))
                             (toko--node-plist row))))
             (unless (string-empty-p body)
               (rary-node-fit-height id))
             (rary-add-edge from-id id :label "plan"))))
        (toko-flush)
        (run-hooks 'toko-cards-changed-hook)
        card))))

(defun toko-api--card-link (run from to)
  "Add an edge from the card FROM to the card TO, on the board of the run RUN.
FROM and TO must be on it.  An edge that exists stays as it is."
  (with-current-buffer (toko-api--board run from to)
    (toko-stack-send-from
     (list from to)
     (lambda (ids)
       (unless (cl-find-if (lambda (e) (equal (rary-edge-to e) (cadr ids)))
                           (rary-node-edges (car ids)))
         (rary-add-edge (car ids) (cadr ids)))))
    (toko-flush)
    "ok"))

(defun toko-api--check (verb args n)
  "Return ARGS of VERB when they are N, else signal a `user-error'."
  (unless (= (length args) n)
    (user-error "%s takes %d arguments, not %d" verb n (length args)))
  args)

;;;###autoload
(defun toko-api (verb &rest args)
  "Run the VERB of an agent with ARGS, all strings.  Return a string.
This is the only function for the agents (see toko-card in
skills/toko-board).  RUN is the card of the agent run (TOKO_CARD): a
verb changes only its board.  The verbs:
- \"card-add\" RUN FROM TITLE BODY TAGS: add a card under the card FROM
  of the board of RUN, with an edge \"plan\" from FROM.  TITLE has 1
  to 200 characters, BODY 20000 at most, TAGS is a comma separated
  list of 5 tags at most.  Return the ID of the new card.
- \"card-link\" RUN FROM TO: add an edge from FROM to TO, two cards of
  the board of RUN.  Return \"ok\".
- \"agents\": return the names of the agents, one on each line.
An error is a `user-error'."
  (unless (and (stringp verb) (cl-every #'stringp args))
    (user-error "The arguments of toko-api are strings"))
  (pcase verb
    ("card-add" (apply #'toko-api--card-add (toko-api--check verb args 5)))
    ("card-link" (apply #'toko-api--card-link (toko-api--check verb args 3)))
    ("agents" (toko-api--check verb args 0)
     (mapconcat #'car (toko-agent-list) "\n"))
    (_ (user-error "Unknown verb %s: use card-add, card-link or agents" verb))))

(provide 'toko-api)
;;; toko-api.el ends here
