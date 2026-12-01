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

(defun toko-api--board (card)
  "Return the open board buffer that has CARD, or signal a `user-error'.
The card has a node there, or a stack of the board hides it."
  (unless (string-match-p toko-api--id-regexp card)
    (user-error "Not a card ID: %s" card))
  (or (cl-find-if (lambda (b) (with-current-buffer b
                                (or (toko--card-node card) (toko-stack-hiding card))))
                  (toko--boards))
      (user-error "The card %s is not on an open board" card)))

(defun toko-api--tags (tags)
  "Return the list of the tags of TAGS, a comma separated text.
Each tag becomes a tag of toko (`toko-tag-normalize').  At most 5."
  (let ((list (delete-dups (delete "" (mapcar #'toko-tag-normalize (split-string tags ","))))))
    (when (> (length list) 5)
      (user-error "A card has 5 tags at most: %s" tags))
    list))

(defun toko-api--plan-spot (from w)
  "Return (X Y), the place of a new plan card W wide of the node FROM.
The plan cards of FROM make a row.  The first one goes under the chain
of FROM (`toko-stack-chain'), at the left of FROM, `toko-agent--row-gap'
under the lowest card of the chain.  A next one goes at the right of
the last plan card of FROM, `toko-agent--row-gap' away, at its top.
Then the card goes down until it overlaps no node."
  (let* ((node (rary-node from))
         (plans (cl-loop for e in (rary-node-edges from)
                         when (and (equal (rary-edge-from e) from) (equal (rary-edge-label e) "plan")
                                   (rary-node (rary-edge-to e)))
                         collect (rary-node (rary-edge-to e))))
         (last (car (last (sort plans (lambda (a b) (< (rary-node-x a) (rary-node-x b)))))))
         (x (if last (+ (rary-node-x last) (rary-node-w last) toko-agent--row-gap) (rary-node-x node)))
         (y (if last
                (rary-node-y last)
              (+ toko-agent--row-gap
                 (cl-loop for id in (or (toko-stack-chain from) (list from))
                          for n = (rary-node id)
                          maximize (+ (rary-node-y n) (rary-node-h n)))))))
    (list x (toko-agent--free-below x y w 120))))

(defun toko-api--card-add (from title body tags)
  "Add a card TITLE, BODY, TAGS under the card FROM, with an edge from FROM.
The card goes on the board of FROM.  See `toko-api--plan-spot' for its
place.  Return its card ID."
  (let ((title (string-trim title))
        (tags (toko-api--tags tags)))
    (unless (<= 1 (length title) 200)
      (user-error "A title has 1 to 200 characters"))
    (when (> (length body) 20000)
      (user-error "A body has 20000 characters at most"))
    (with-current-buffer (toko-api--board from)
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

(defun toko-api--card-link (from to)
  "Add an edge from the card FROM to the card TO, on the board of FROM.
TO must be on the same board.  An edge that exists stays as it is."
  (with-current-buffer (toko-api--board from)
    (unless (eq (toko-api--board to) (current-buffer))
      (user-error "The cards %s and %s are not on the same open board" from to))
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
skills/toko-board).  The verbs:
- \"card-add\" FROM TITLE BODY TAGS: add a card under the card FROM of
  an open board, with an edge \"plan\" from FROM.  TITLE has 1 to 200
  characters, BODY 20000 at most, TAGS is a comma separated list of 5
  tags at most.  Return the ID of the new card.
- \"card-link\" FROM TO: add an edge from FROM to TO, two cards of the
  same open board.  Return \"ok\".
- \"agents\": return the names of the agents, one on each line.
An error is a `user-error'."
  (unless (and (stringp verb) (cl-every #'stringp args))
    (user-error "The arguments of toko-api are strings"))
  (pcase verb
    ("card-add" (apply #'toko-api--card-add (toko-api--check verb args 4)))
    ("card-link" (apply #'toko-api--card-link (toko-api--check verb args 2)))
    ("agents" (toko-api--check verb args 0)
     (mapconcat #'car (toko-agent-list) "\n"))
    (_ (user-error "Unknown verb %s: use card-add, card-link or agents" verb))))

(provide 'toko-api)
;;; toko-api.el ends here
