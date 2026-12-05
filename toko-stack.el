;;; toko-stack.el --- Stacks: a chain of cards as one node  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; A conversation with agents is a chain of cards with arrows: the
;; question, the answer, a reply, the next answer.  `toko-stack-collapse'
;; (`K' on a board) folds the chain of the selected card into one stack
;; node.  The stack takes the place of the first card.  With Show:
;; Last, the last card stays visible at the right of the stack; with
;; First, the first card stays; with None, only the stack shows.
;;
;; The hidden cards keep their placements, with {"stack": ID} in the
;; placement data.  An expand puts the chain in the layout of Tidy
;; chain, from the place of the stack.  The tables stacks and
;; stack_members keep the stacks.  The stack node is not a card: it
;; goes to the table stacks only.
;;
;; An archived card stays a member of its stack, hidden, but it does not
;; count: the badge, the list, the shown card and Expand skip it.  A
;; restore brings it back at its place in the chain.

;;; Code:

(require 'cl-lib)
(require 'toko)
(require 'toko-agent)
(require 'toko-capture)
(require 'rary-panel)
(require 'rary-fx)

(defvar toko-stack--busy nil
  "Non-nil while a stack command changes the board.
Then `toko-stack--sync' does nothing.")

;;; The stacks in the database

(defun toko-stack--id (node-id)
  "Return the stack ID of the stack node NODE-ID, or nil."
  (when-let* ((node (and node-id (rary-node node-id))))
    (plist-get (rary-node-data node) :toko-stack)))

(defun toko-stack--row (id)
  "Return (NODE SHOW X Y CREATED) of the stack ID, or nil."
  (car (toko--select "SELECT node, show, x, y, created FROM stacks WHERE id = ?" (list id))))

(defun toko-stack-members (id &optional all)
  "Return the cards of the stack ID in chain order.
An archived card stays a member but it is not in the list: the badge,
the list panel and the shown card skip it.  With ALL non-nil, the list
has the archived members too."
  (mapcar #'car (toko--select "SELECT m.card FROM stack_members m JOIN cards c ON c.id = m.card
                                WHERE m.stack = ? AND (? OR c.archived = 0) ORDER BY m.position"
                              (list id (if all 1 0)))))

(defun toko-stack-of (card)
  "Return the stack that has CARD as a member, or nil."
  (caar (toko--select "SELECT stack FROM stack_members WHERE card = ?" (list card))))

(defun toko-stack--node (card)
  "Return the node ID of CARD on the current board, or nil."
  (when-let* ((n (and card (toko--card-node card)))) (rary-node-id n)))

(defun toko-stack--shown (id)
  "Return the card of the stack ID that stays visible, or nil for Show: None."
  (let ((members (toko-stack-members id)))
    (pcase (nth 1 (toko-stack--row id))
      ("last" (car (last members)))
      ("first" (car members)))))

(defconst toko-stack--hidden-sql
  "FROM placements p JOIN stacks s
     ON s.board = p.board AND s.id = json_extract(p.data, '$.stack')"
  "The join of the placements that a stack hides and their stack.")

(defun toko-stack-hiding (card)
  "Return the stack of the current board that hides CARD, or nil.
An archived card is not on the board: no stack hides it."
  (caar (toko--select (concat "SELECT s.id " toko-stack--hidden-sql
                              " JOIN cards c ON c.id = p.card
                               WHERE p.board = ? AND p.card = ? AND c.archived = 0")
                      (list toko--board card))))

(defun toko-stack-hidden-board (card)
  "Return the board where a stack hides CARD, or nil."
  (caar (toko--select (concat "SELECT p.board " toko-stack--hidden-sql " WHERE p.card = ?")
                      (list card))))

(defun toko-stack-hidden-cards ()
  "Return a hash table from each hidden card to the name of its board."
  (let ((table (make-hash-table :test #'equal)))
    (pcase-dolist (`(,card ,name)
                   (toko--select (concat "SELECT p.card, b.name " toko-stack--hidden-sql
                                         " JOIN boards b ON b.id = p.board")))
      (puthash card name table))
    table))

(defun toko-stack--snapshot (id)
  "Return the stack ID as a plist: :id :node :show :x :y :created :members.
:members has the archived members too: they stay in the stack."
  (pcase-let ((`(,node ,show ,x ,y ,created) (toko-stack--row id)))
    (list :id id :node node :show (intern show) :x x :y y :created created
          :members (toko-stack-members id t))))

;;; The chain

(defun toko-stack--eligible-p (node)
  "Return non-nil when NODE is a card that can join a stack.
Live nodes, images, groups, stack nodes and the cards of a stack cannot."
  (and node (memq (rary-node-kind node) '(card text))
       (toko--persistent-p node)
       (toko--node-card node)
       (not (toko-stack-of (toko--node-card node)))))

(defun toko-stack-chain (node-id)
  "Return the node IDs of the chain of the card node NODE-ID, in chain order.
The chain is the cards that edges of kind `arrow' or `flow' reach from
NODE-ID, in both directions.  Dashed edges do not count.  The order
is topological along the edges and the threads, the oldest card first
when two cards can come next.  Return nil when NODE-ID cannot join."
  (when (toko-stack--eligible-p (rary-node node-id))
    (let ((todo (list node-id)) seen pairs)
      (while todo
        (let ((id (pop todo)))
          (unless (member id seen)
            (push id seen)
            (dolist (edge (rary-node-edges id))
              (let* ((from (rary-edge-from edge)) (to (rary-edge-to edge))
                     (other (if (equal from id) to from)))
                (when (and (memq (rary-edge-kind edge) '(arrow flow))
                           (not (equal from to))
                           (toko-stack--eligible-p (rary-node other)))
                  (push (cons from to) pairs)
                  (push other todo)))))))
      (let ((nodes (mapcar (lambda (id) (cons (toko--node-card (rary-node id)) id)) seen)))
        (pcase-dolist (`(,card . ,id) nodes)
          (when-let* ((parent (cdr (assoc (toko-thread-parent card) nodes))))
            (push (cons parent id) pairs)))
        (toko-stack--order (nreverse seen) pairs
                           (mapcar (lambda (n) (cons (cdr n) (plist-get (toko-card (car n)) :created)))
                                   nodes))))))

(defun toko-stack--order (ids pairs times)
  "Return IDS in topological order of PAIRS, a list of (BEFORE . AFTER).
TIMES is an alist (ID . TIME): of the IDS that can come next, the one
with the smallest time comes first.  A cycle takes the oldest ID."
  ;; ponytail: quadratic in the number of cards; a chain has tens of cards.
  (let ((left (copy-sequence ids)) out)
    (while left
      (let* ((ready (cl-remove-if (lambda (id)
                                    (cl-some (lambda (p) (and (equal (cdr p) id) (member (car p) left)))
                                             pairs))
                                  left))
             (next (car (sort (or ready left) :key (lambda (id) (alist-get id times 0 nil #'equal))))))
        (push next out)
        (setq left (delete next left))))
    (nreverse out)))

;;; The stack node

(defun toko-stack--time (time)
  "Return TIME in short: the hour today, else the day."
  (format-time-string (if (equal (format-time-string "%F" time) (format-time-string "%F"))
                          "%R" "%b %e")
                      time))

(defun toko-stack--subtitle (cards)
  "Return the second line of a stack of CARDS: \"AGENTS · TIME\".
AGENTS are the agents of the answers, or \"You\".  TIME is the time
of the last card."
  (let ((agents (mapcar #'car (toko--select
                               (format "SELECT agent FROM threads WHERE role = 'answer'
                                          AND agent IS NOT NULL AND card IN (%s)
                                        GROUP BY agent ORDER BY min(created)"
                                       (mapconcat (lambda (_) "?") cards ", "))
                               cards))))
    (format "%s · %s" (if agents (string-join agents ", ") "You")
            (toko-stack--time (plist-get (toko-card (car (last cards))) :created)))))

(defun toko-stack--format (node)
  "Return the text of the stack NODE as Pango markup: a dim line."
  (format "<span alpha=\"62%%\">%s</span>" (xml-escape-string (or (rary-node-text node) ""))))

(defun toko-stack--without (plist keys)
  "Return PLIST without the KEYS."
  (cl-loop for (k v) on plist by #'cddr unless (memq k keys) nconc (list k v)))

(defun toko-stack--style (tags count)
  "Return the style of a stack of COUNT cards whose first card has TAGS.
The style of the tags stays; the stack and its badge \"N cards\" win."
  (append (list :stack count :mark 'badge :label (format "%d cards" count))
          (toko-stack--without (toko-tag-style-resolve tags (toko-dark-p)) '(:stack :mark :label :icon))))

(defun toko-stack--add-face (id node x y members)
  "Add the node NODE of the stack ID of MEMBERS (cards) at X, Y."
  (let* ((first (toko-card (car members)))
         (w (or (caar (toko--select "SELECT w FROM placements WHERE board = ? AND card = ?"
                                    (list toko--board (car members))))
                240)))
    (rary-add-node :id node :x x :y y :w w :h 72 :kind 'card :format 'toko-stack
                   :title (plist-get first :title) :text (toko-stack--subtitle members)
                   :color (plist-get first :color)
                   :style (toko-stack--style (toko-tags-list (plist-get first :tags))
                                             (length members))
                   :data (list :toko-stack id :count (length members)))
    (rary-node-fit-height node)))

(defun toko-stack--last-hidden (id)
  "Return the node of the last card in chain order that the stack ID hides.
An archived card does not count."
  (caar (toko--select "SELECT p.node FROM stack_members m
                         JOIN placements p ON p.card = m.card AND p.board = ?
                         JOIN cards c ON c.id = m.card AND c.archived = 0
                       WHERE m.stack = ? AND json_extract(p.data, '$.stack') = ?
                       ORDER BY m.position DESC LIMIT 1"
                      (list toko--board id id))))

(defun toko-stack-edge-ends (edge)
  "Return (SRC . DST): the placement nodes of EDGE in the database, or nil.
An end on a card or a frame is its node.  An end on a stack node is
the hidden card of the edge (:stack-src or :stack-dst in the data of
EDGE, from `toko-stack--draw-edges'), else the last card that the stack
hides: the arrow shows on the stack while it is collapsed, and on that
card after an expand.  Return nil when an end does not go to the
database, for example a live node.  `toko-flush' uses it."
  (cl-flet ((end (node-id saved)
              (let ((node (rary-node node-id)))
                (cond ((toko--persistent-p node) node-id)
                      ((toko-stack--id node-id)
                       (or saved (toko-stack--last-hidden (toko-stack--id node-id))))))))
    (let* ((data (rary-edge-data edge))
           (src (end (rary-edge-from edge) (plist-get data :stack-src)))
           (dst (end (rary-edge-to edge) (plist-get data :stack-dst))))
      (and src dst (cons src dst)))))

(defun toko-stack--draw-edges ()
  "Show the edges of the board in the database again, with the stacks.
An edge with a hidden end goes to the stack node of that end, with its
hidden ends as :stack-src and :stack-dst (`toko-stack-edge-ends')."
  (let ((rary-inhibit-change-hooks t)
        (rary-inhibit-undo t)
        (faces (make-hash-table :test #'equal)))
    (dolist (edge (rary-edges))
      (let ((data (rary-edge-data edge)))
        (when (or (plist-get data :stack-src) (plist-get data :stack-dst))
          (rary-delete-edge (rary-edge-id edge)))))
    (pcase-dolist (`(,node ,face) (toko--select (concat "SELECT p.node, s.node " toko-stack--hidden-sql
                                                        " JOIN cards c ON c.id = p.card
                                                         WHERE p.board = ? AND c.archived = 0")
                                                (list toko--board)))
      (puthash node face faces))
    (pcase-dolist (`(,id ,src ,dst ,label ,kind ,color ,data)
                   (toko--select "SELECT id, src, dst, label, kind, color, data FROM edges
                                    WHERE board = ?" (list toko--board)))
      (let ((from (if (rary-node src) src (gethash src faces)))
            (to (if (rary-node dst) dst (gethash dst faces))))
        ;; Each edge shows, also when two edges get the same ends: then
        ;; a delete or an undo finds the edge of its ID.  A stack node
        ;; gets no edge to itself.
        (when (and (not (rary-edge id)) from to (rary-node from) (rary-node to)
                   (or (not (equal from to)) (equal from src)))
          (rary-add-edge from to :id id :label label :kind (intern kind) :color color
                         :data (append (and (not (equal from src)) (list :stack-src src))
                                       (and (not (equal to dst)) (list :stack-dst dst))
                                       (toko--json-data data))))))))

(defun toko-stack--record (fn &rest args)
  "Record the call of FN with ARGS as the undo entry of the last change."
  (unless rary-inhibit-undo
    (rary-record-undo (cons fn args))))

(defun toko-stack--make (snap)
  "Collapse the cards of SNAP into a stack on the current board.  Return its ID.
SNAP is a plist of `toko-stack--snapshot'.  Without :x, the stack goes
to the place of its first card, or at its right for Show: First."
  (toko-flush)
  (let* ((toko-stack--busy t)
         (id (plist-get snap :id))
         (node (or (plist-get snap :node) id))
         (show (or (plist-get snap :show) 'last))
         (members (plist-get snap :members))
         (live (cl-remove-if (lambda (c) (plist-get (toko-card c) :archived)) members))
         (shown (pcase show ('last (car (last live))) ('first (car live)))))
    (unless (and (cdr live) (cl-every #'toko--card-node live))
      (user-error "A stack needs 2 cards or more on this board"))
    (rary-undo-group
      (let ((rary-inhibit-undo t))
        (let* ((first (toko--card-node (car live)))
               (fx (rary-node-x first)) (fy (rary-node-y first))
               ;; An archived member has a node only when the board shows
               ;; the archived cards.
               (hide (delq nil (mapcar #'toko-stack--node (remove shown members)))))
          (toko--transaction
            (toko--exec "INSERT INTO stacks (id, board, node, show, created) VALUES (?, ?, ?, ?, ?)"
                        (list id toko--board node (symbol-name show)
                              (or (plist-get snap :created) (float-time))))
            (cl-loop for c in members for i from 0
                     do (toko--exec "INSERT INTO stack_members (stack, card, position) VALUES (?, ?, ?)"
                                    (list id c i)))
            (dolist (c (remove shown members))
              (toko--exec "UPDATE placements SET data = json_set(coalesce(data, '{}'), '$.stack', ?)
                             WHERE board = ? AND card = ?"
                          (list id toko--board c))))
          (let ((rary-inhibit-change-hooks t))
            (rary-delete-nodes hide)
            (pcase-let ((`(,x ,y) (cond ((plist-get snap :x) (list (plist-get snap :x) (plist-get snap :y)))
                                        ((eq show 'first)
                                         (toko-free-spot (+ fx (rary-node-w first) 60) fy
                                                         (rary-node-w first) 72))
                                        (t (list fx fy)))))
              (toko-stack--add-face id node x y live)
              (toko--exec "UPDATE stacks SET x = ?, y = ? WHERE id = ?" (list x y id))))
          ;; Show: Last puts the last card at the right of the stack.
          (when (eq show 'last)
            (let* ((sn (toko-stack--node shown))
                   (n (rary-node sn))
                   (face (rary-node node)))
              (apply #'rary-move-node sn
                     (toko-free-spot (+ (rary-node-x face) (rary-node-w face) 60) (rary-node-y face)
                                     (rary-node-w n) (rary-node-h n) sn))))
          (toko-stack--draw-edges)))
      (toko-stack--record #'toko-stack-expand id))
    (toko-flush)
    id))

(defun toko-stack-expand (id &optional reveal)
  "Expand the stack ID: its cards show in a layout.  Return the snapshot.
The layout is the one of `toko-tidy-chain': the first card stays when
the stack shows it (Show: First), else it goes to the place of the
stack node; the other cards go to their places at its right and under
it (`toko-agent--chain-places').  An archived member shows only when the
board shows the archived cards.  The change is one undo step: undo
collapses the stack.  With REVEAL non-nil, the view moves to the cards
when it does not show them.  Interactively, expand the selected stack,
with REVEAL."
  (interactive (list (toko-stack--selected) t))
  (toko-flush)
  (let* ((toko-stack--busy t)
         (snap (toko-stack--snapshot id))
         (node (plist-get snap :node))
         (hidden (mapcar (lambda (plist)
                           (plist-put plist :data (toko-stack--without (plist-get plist :data) '(:stack))))
                         (toko--placement-nodes toko--board (toko-dark-p) id)))
         places)
    (rary-undo-group
      (let ((rary-inhibit-undo t))
        (toko--transaction
          (toko--exec "UPDATE placements SET data = nullif(json_remove(data, '$.stack'), '{}')
                         WHERE board = ? AND json_extract(data, '$.stack') = ?"
                      (list toko--board id))
          (toko--exec "DELETE FROM stacks WHERE id = ?" (list id)))
        (let ((rary-inhibit-change-hooks t))
          (when (and node (rary-node node))
            (rary-delete-node node))
          (rary-add-nodes hidden))
        ;; The layout follows the edges.
        (toko-stack--draw-edges)
        (when-let* ((ids (delq nil (mapcar #'toko-stack--node (plist-get snap :members)))))
          (setq places (apply #'toko-agent--chain-places ids
                              ;; A hidden first card goes to the place of the stack.
                              (and (plist-get snap :x)
                                   (cl-find (car ids) hidden :key (lambda (p) (plist-get p :id)) :test #'equal)
                                   (list (plist-get snap :x) (plist-get snap :y)))))
          (pcase-dolist (`(,id ,x ,y) places)
            (rary-move-node id x y))
          ;; Also while the board loads: then the moves run no change hook.
          (toko--changed 'update 'node ids)))
      (toko-stack--record #'toko-stack--make snap))
    (toko-flush)
    (when (and reveal places)
      (toko-agent--show-places places nil t))
    snap))

(defun toko-stack--show-all ()
  "Show the stacks of the current board, collapsed.  `toko--load' calls it.
A stack whose cards changed while the board was closed shows its new
state (`toko-stack--sync-board'): a stack with less than 2 cards goes."
  (let ((rary-inhibit-change-hooks t)
        (rary-inhibit-undo t)
        (toko-stack--busy t))
    (pcase-dolist (`(,id ,node ,x ,y)
                   (toko--select "SELECT id, node, x, y FROM stacks WHERE board = ? ORDER BY created"
                                 (list toko--board)))
      (when-let* ((members (toko-stack-members id))
                  ((cdr members)))
        (toko-stack--add-face id node x y members)))
    (toko-stack--draw-edges))
  (toko-stack--sync-board))

(defun toko-stack--stale-p (id)
  "Return non-nil when the board does not show the stack ID as it is now.
Of the members, only the shown card has a node."
  (let ((shown (toko-stack--shown id)))
    (cl-some (lambda (c) (xor (equal c shown) (toko--card-node c)))
             (toko-stack-members id t))))

(defun toko-stack--sync-board ()
  "Show the new state of the stacks of the current board.
A stack with less than 2 cards that are not archived goes away; else
it shows its new count and its new shown card."
  (pcase-dolist (`(,id ,node ,count)
                 (toko--select "SELECT s.id, s.node, count(c.id) FROM stacks s
                                  LEFT JOIN stack_members m ON m.stack = s.id
                                  LEFT JOIN cards c ON c.id = m.card AND c.archived = 0
                                WHERE s.board = ? GROUP BY s.id" (list toko--board)))
    (unless (and (rary-node node)
                 (eql count (plist-get (rary-node-data (rary-node node)) :count))
                 (not (toko-stack--stale-p id)))
      (let ((rary-inhibit-undo t))
        (if (< count 2)
            (toko-stack-expand id)
          (toko-stack--make (toko-stack-expand id)))))))

(defun toko-stack--sync ()
  "Show the new state of the stacks whose cards changed in the database.
A card that leaves its board leaves its stack (a trigger of the
database).  This is in `toko-cards-changed-hook'."
  (unless toko-stack--busy
    (dolist (buf (toko--boards))
      (with-current-buffer buf
        (toko-stack--sync-board)))))

(add-hook 'toko-cards-changed-hook #'toko-stack--sync)

;;; Commands

(defun toko-stack--selected ()
  "Return the stack ID of the single selected node, or signal a `user-error'."
  (toko--board-check)
  (or (toko-stack--id (car (rary-selected-nodes)))
      (user-error "Select a stack")))

(defun toko-stack-collapse (node-id)
  "Collapse the chain of the card node NODE-ID into a stack.  Return its ID.
Interactively, use the selected card; on a selected stack, expand it.
The chain is `toko-stack-chain': the cards that arrows reach from the
card, in both directions.  The stack shows the last card (Show: Last)."
  (interactive
   (if-let* ((stack (and toko--board (toko-stack--id (car (rary-selected-nodes))))))
       (progn (toko-stack-expand stack t) (list nil))
     (list (rary-node-id (toko--selected-card)))))
  (when node-id
    (let ((chain (toko-stack-chain node-id)))
      (unless (cdr chain)
        (user-error "No chain: link the card to another card with an arrow (a card of a stack cannot join)"))
      (toko-stack--make (list :id (toko--new-id "s") :show 'last
                              :members (mapcar (lambda (id) (toko--node-card (rary-node id))) chain))))))

(defun toko-stack-set-show (id show)
  "Set the card that the stack ID shows: SHOW is `last', `first' or `none'.
The change is one undo step."
  (let ((snap (toko-stack--snapshot id)))
    (unless (eq show (plist-get snap :show))
      (rary-undo-group
        (toko-stack-expand id)
        (toko-stack--make (plist-put (plist-put (plist-put snap :show show) :x nil) :y nil))))))

(defun toko-stack--archive (cards &optional restore)
  "Archive CARDS, or with RESTORE non-nil bring them back.
Record the opposite change for an undo.  The other open boards show
the change (`toko--archive-sync')."
  (toko--transaction
    (dolist (c cards)
      (toko-card-update c :archived (not restore))))
  (toko-stack--record #'toko-stack--archive cards (not restore))
  (toko--archive-sync cards))

(defun toko-stack--unarchive (cards)
  "Bring CARDS back from the archive: see `toko-stack--archive'."
  (toko-stack--archive cards t))

(defun toko-stack-archive-all (id &optional confirm)
  "Archive the cards of the stack ID and remove the stack.
The cards leave the current board and keep their places, as with
`toko-archive'.  With CONFIRM non-nil (always for an interactive call),
ask first.  The change is one undo step."
  (interactive (list (toko-stack--selected) t))
  (when (or (not confirm)
            (yes-or-no-p (format "Archive the %d cards of this stack? "
                                 (length (toko-stack-members id)))))
    (toko--archive (list (car (toko-stack--row id))) nil)))

(defun toko-stack-delete (id)
  "Remove the stack ID and show its cards again.  No card is deleted."
  (interactive (list (toko-stack--selected)))
  (toko-stack-expand id))

(defun toko-stack-open-thread (id)
  "Show the thread of the last card of the stack ID."
  (interactive (list (toko-stack--selected)))
  (toko-thread (car (last (toko-stack-members id)))))

(defun toko-stack--pulse (buf node steps)
  "Pulse a ring around NODE of the board BUF: STEPS is twice the count of pulses.
An even step shows the ring, an odd step hides it."
  (when (and (> steps 0) (buffer-live-p buf))
    (with-current-buffer buf
      (when (rary-node node)
        (let ((off (cl-oddp steps)))
          (rary-fx-tween (cl-list* 'node node 'ring) (if off 0.0 1.0) 0.35 (if off 'in 'out)
                         (unless off 0.0) nil (lambda () (toko-stack--pulse buf node (1- steps)))))))))

(defun toko-stack-reveal (id card)
  "Center the board on the stack ID, pulse it, and open the editor of CARD.
The stack stays collapsed.  Return the stack node ID."
  (let* ((node (car (toko-stack--row id)))
         (n (rary-node node)))
    (rary-select (list node))
    (toko-agent--show-places (list (list node (rary-node-x n) (rary-node-y n))))
    (toko-stack--pulse (current-buffer) node 6)
    (toko-stack--open-card id card)
    node))

;;; The editor of a hidden card

(defvar-local toko-stack--card nil "The card of this editor buffer.")

(defvar-local toko-stack--board nil "The board buffer that opened this editor.")

(defvar-keymap toko-stack-edit-mode-map
  "C-c C-c" #'toko-stack-edit-save
  "C-c C-k" #'toko-stack-edit-cancel)

(define-minor-mode toko-stack-edit-mode
  "Minor mode of the editor of a card that a stack hides.
The buffer is the body of the card.

\\{toko-stack-edit-mode-map}"
  :lighter " Card")

(defun toko-stack-edit-card (card)
  "Open the editor of CARD without a board node, and return its buffer.
This is for a card that a stack hides: the stack stays collapsed.  The
editor saves after each pause of the keys (`toko-edit-autosave-delay')."
  (let* ((row (or (toko-card card) (error "Unknown card: %s" card)))
         (board (current-buffer))
         (buf (get-buffer-create (format "*toko card: %s*" (plist-get row :title)))))
    (with-current-buffer buf
      (unless (equal toko-stack--card card)
        ;; Another card with the same title: its session ends.
        (toko--edit-session-end)
        (toko-format-mode (plist-get row :format))
        (erase-buffer)
        (insert (plist-get row :body))
        (goto-char (point-min))
        (set-buffer-modified-p nil)
        (toko-stack-edit-mode 1)
        (toko-paper-remap)
        (toko--edit-session-start card (plist-get row :title) (plist-get row :body))
        (add-hook 'after-change-functions #'toko--edit-schedule nil t)
        (add-hook 'kill-buffer-hook #'toko--edit-session-end nil t)
        (setq toko-stack--card card
              toko-stack--board board
              header-line-format
              (concat " " (toko-capture--button "Save C-c C-c" #'toko-stack-edit-save
                                                "Save the card and close")
                      " " (toko-capture--button "Cancel C-c C-k" #'toko-stack-edit-cancel
                                                "Close without a change")
                      "   " (propertize (plist-get row :title) 'face 'bold)
                      (propertize "   In stack" 'face 'shadow)))))
    (pop-to-buffer buf)
    buf))

(defun toko-stack--save ()
  "Save the body of the card of this editor.  The editor stays open."
  (let ((card toko-stack--card))
    (toko-card-update card :body (buffer-substring-no-properties (point-min) (point-max)))
    (set-buffer-modified-p nil)
    (toko--show-card card)
    (run-hooks 'toko-cards-changed-hook)))

(defun toko-stack-edit-save ()
  "Save the body of the card of this editor, then close it."
  (interactive)
  (toko-stack--save)
  (toko-capture--close))

(defun toko-stack-edit-cancel ()
  "Close this editor.  Ask first when the text changed.
The automatic saves put the text on the card before the cancel.  When
the body of the card is not the same as at the open, ask to put it
back.  Yes puts it back and closes the editor."
  (interactive)
  ;; No automatic save during the question.
  (when (timerp toko--edit-timer)
    (cancel-timer toko--edit-timer))
  (let ((card toko-stack--card)
        (origin (nth 2 toko--edit-origin))
        (editor (current-buffer)))
    (if (not (equal (plist-get (toko-card card) :body) origin))
        (when (y-or-n-p "Undo the changes of this edit? ")
          (toko-card-update card :body origin)
          (toko--show-card card)
          (run-hooks 'toko-cards-changed-hook)
          (toko-capture--close))
      (when (or (not (buffer-modified-p))
                (yes-or-no-p "Discard the changes of the card? "))
        (toko-capture--close)))
    ;; An editor that stays open saves its changes later.
    (when (buffer-live-p editor)
      (with-current-buffer editor
        (when (buffer-modified-p)
          (toko--edit-schedule))))))

;;; The list of the cards of a stack

(defun toko-stack--list-spec (id)
  "Return the panel spec of the list of the cards of the stack ID."
  (let* ((members (toko-stack-members id))
         (shown (toko-stack--shown id)))
    (list :title (plist-get (toko-card (car members)) :title)
          :subtitle (format "%d cards in chain order" (length members))
          :icon (toko--icon "layers")
          :anchor (car (toko-stack--row id))
          :width 420
          :sections
          (list (list :items
                      (list (list :type 'choice :key 'card :radio nil :value (car (last members))
                                  :rows (cl-loop for c in members for i from 1
                                                 for row = (toko-thread-row c)
                                                 for card = (toko-card c)
                                                 collect (list :value c :title (plist-get card :title)
                                                               :detail (format "%d · %s · %s" i
                                                                               (if (equal (plist-get row :role) "answer")
                                                                                   (plist-get row :agent) "You")
                                                                               (toko-stack--time (plist-get card :created)))
                                                               :badge (and (equal c shown) "Shown"))))))
                (list :label "Show"
                      :items (list (list :type 'chips :key 'show
                                         :value (intern (nth 1 (toko-stack--row id)))
                                         :options '((:value last :label "Last")
                                                    (:value first :label "First")
                                                    (:value none :label "None"))))))
          :buttons '((:key expand :label "Expand")
                     (:key thread :label "Open thread")
                     (:key open :label "Open" :hint "RET" :primary t)))))

(defun toko-stack--open-card (id card)
  "Open CARD of the stack ID in an editor.  The stack stays collapsed."
  (if (equal card (toko-stack--shown id))
      (rary-text-edit (toko-stack--node card))
    (toko-stack-edit-card card)))

(defun toko-stack--list-callback (id)
  "Return the callback of the list panel of the stack ID."
  (lambda (action values)
    (let ((card (alist-get 'card values)))
      (pcase action
        ('change
         (cond ((not (eq (alist-get 'show values) (intern (nth 1 (toko-stack--row id)))))
                (toko-stack-set-show id (alist-get 'show values))
                (rary-panel-update (toko-stack--list-spec id)))
               ;; A click on a row opens the card; the arrow keys only select.
               ((mouse-event-p last-input-event)
                (rary-hide-panel)
                (toko-stack--open-card id card))))
        ('open (toko-stack--open-card id card))
        ('expand (toko-stack-expand id t))
        ('thread (toko-stack-open-thread id))))))

(defun toko-stack-list (id)
  "Show the list of the cards of the stack ID in a panel next to the stack.
A click on a row, or `RET', opens the card in the editor; the stack
stays collapsed."
  (interactive (list (toko-stack--selected)))
  (rary-show-panel (toko-stack--list-spec id) (toko-stack--list-callback id)))

;;; Growth

(defun toko-stack--grow (from new)
  "Put the card NEW in the stack of FROM: at the end of its chain.
FROM is the shown card of a stack with Show: Last, or a hidden card
\(`toko-stack-send-from'): then NEW also gets the edge from FROM."
  (when-let* ((toko--board)
              ((toko--card-node new))
              ((not (toko-stack-of new)))
              (id (or (toko-stack-hiding from)
                      (when-let* ((id (toko-stack-of from))
                                  ((equal (nth 1 (toko-stack--row id)) "last"))
                                  ((equal (car (last (toko-stack-members id))) from)))
                        id))))
    (let* ((rary-inhibit-undo t)
           (hidden (not (toko--card-node from)))
           (n (toko--card-node new))
           (node (rary-node-id n))
           (place (list (rary-node-x n) (rary-node-y n)))
           snap)
      ;; NEW is at a place of the collapsed board, for example under the
      ;; shown card.  It goes out of the way while the stack expands, then
      ;; back: with Show: Last, the collapse moves it next to the stack.
      (let ((rary-inhibit-change-hooks t))
        (rary-move-node node -1.0e6 -1.0e6))
      (setq snap (toko-stack-expand id))
      (apply #'rary-move-node node place)
      (when-let* ((hidden)
                  (f (toko--card-node from)))
        (rary-add-edge (rary-node-id f) node :label (plist-get (toko-thread-row new) :agent)))
      (toko-stack--make (plist-put snap :members (append (plist-get snap :members) (list new)))))))

(defun toko-stack-follow-up (card parent title &optional body format)
  "Add a follow-up card under CARD on the current board.  Return the new card.
PARENT, TITLE, BODY and FORMAT are the arguments of
`toko-agent-follow-up'.  A card that is not on the board comes first
\(`toko-place-card').  When a stack of the board hides CARD, the stack
stays collapsed: it expands for the call, with no undo step, and with
PARENT non-nil the new card joins it at the end of its chain, as with
`toko-stack--grow'.  The edge from CARD goes to the database and shows
on the stack node."
  (let* ((id (and (not (toko--card-node card)) (toko-stack-hiding card)))
         (rary-inhibit-undo (or id rary-inhibit-undo))
         (snap (and id (toko-stack-expand id)))
         (node (or (toko-stack--node card) (toko-place-card card)))
         (new (toko--node-card (rary-node (toko-agent-follow-up node parent title body format)))))
    (when snap
      (toko-stack--make (if parent
                            (plist-put snap :members (append (plist-get snap :members) (list new)))
                          snap)))
    new))

(defun toko-stack-send-from (cards fn)
  "Call FN with the node ID of CARDS on the current board.  Return its value.
CARDS is a card, or a list of cards: then FN gets the list of their
node IDs, in the same order.  A send that the user started before (a
scheduled or a queued send, Run again) calls FN to start the send.
Each stack of the board that hides one of CARDS expands for the call
and collapses again after it, with no undo step.  The edges from a
hidden card to a live node (the send) then go from its stack node, and
the answer joins the stack (`toko-stack--grow').  Signal a `user-error'
when a card is not on the board."
  (let* ((list (ensure-list cards))
         (rary-inhibit-undo t)
         ;; (CARD . STACK) of each hidden card.
         (hidden (cl-loop for c in list
                          unless (toko--card-node c)
                          collect (cons c (or (toko-stack-hiding c)
                                              (user-error "The card is not on its board")))))
         (snaps (mapcar #'toko-stack-expand (delete-dups (mapcar #'cdr hidden))))
         (nodes (mapcar #'toko-stack--node list))
         runs)
    (unwind-protect
        (prog1 (funcall fn (if (consp cards) nodes (car nodes)))
          ;; The edges from a hidden card to a live node, with its stack node.
          (pcase-dolist (`(,c . ,id) hidden)
            (dolist (edge (rary-node-edges (toko-stack--node c)))
              (when (plist-get (rary-node-data (rary-node (rary-edge-to edge))) :toko-run)
                (push (cons (plist-get (cl-find id snaps :key (lambda (s) (plist-get s :id))) :node)
                            edge)
                      runs)))))
      (dolist (snap (reverse snaps))
        (toko-stack--make snap))
      (pcase-dolist (`(,stack . ,edge) runs)
        (when (rary-node (rary-edge-to edge))
          (rary-add-edge stack (rary-edge-to edge) :kind (rary-edge-kind edge)
                         :label (rary-edge-label edge)))))))

(add-hook 'toko-agent-answer-functions #'toko-stack--grow)
(add-hook 'toko-agent-follow-up-functions #'toko-stack--grow)

;;; Board hooks: mouse, keys, menus and the action bar

(defun toko-stack--members-of (ids)
  "Return the shown cards of the stack nodes in IDS: a drag moves them too.
This is in `rary-members-functions'."
  (when toko--board
    (delq nil (mapcar (lambda (node-id)
                        (when-let* ((id (toko-stack--id node-id)))
                          (toko-stack--node (toko-stack--shown id))))
                      ids))))

(add-hook 'rary-members-functions #'toko-stack--members-of)

(defun toko-stack--changed (op type id)
  "Save the place of the stack node ID after a move.
OP and TYPE are the change.  This is in `rary-change-functions'."
  (when-let* ((toko--board)
              ((eq op 'update))
              ((eq type 'node))
              (stack (toko-stack--id id))
              (n (rary-node id)))
    (toko--exec "UPDATE stacks SET x = ?, y = ? WHERE id = ?"
                (list (rary-node-x n) (rary-node-y n) stack))))

(add-hook 'rary-change-functions #'toko-stack--changed)

(defun toko-stack--activate (node-id)
  "Expand the stack node NODE-ID.  This is in `rary-node-activate-functions'."
  (when-let* ((toko--board)
              (id (toko-stack--id node-id)))
    (toko-stack-expand id t)))

;; After the editor of rary-text: it does nothing on a stack node.
(add-hook 'rary-node-activate-functions #'toko-stack--activate 90)

(defun toko-stack--click (node-id _x _y)
  "Show the list of the cards of the stack node NODE-ID.
This is in `rary-node-click-functions'."
  (when-let* ((toko--board)
              (id (toko-stack--id node-id)))
    (toko-stack-list id)))

(add-hook 'rary-node-click-functions #'toko-stack--click)

(defun toko-stack--no-rename (node-id)
  "Refuse the rename of the stack node NODE-ID.
This is in `rary-rename-functions'."
  (when (and toko--board (toko-stack--id node-id))
    (user-error "A stack has the title of its first card")))

(add-hook 'rary-rename-functions #'toko-stack--no-rename)

(defun toko-stack--delete-selection (_confirm)
  "Expand the selected stacks in place of a delete: their cards stay.
This is in `rary-delete-selection-functions'."
  (when toko--board
    (let* ((nodes (rary-selected-nodes))
           (stacks (delq nil (mapcar #'toko-stack--id nodes))))
      (when stacks
        (let ((edges (rary-selected-edges)))
          (mapc #'toko-stack-expand stacks)
          (rary-select (cl-remove-if-not #'rary-node nodes)
                       (cl-remove-if-not #'rary-edge edges)))))))

(add-hook 'rary-delete-selection-functions #'toko-stack--delete-selection)

(defun toko-stack--pasted (pairs)
  "Remove the copies of stack nodes from a paste: a stack is not a card.
PAIRS is the alist (OLD-ID . NEW-ID).  This is in `rary-paste-functions'."
  (when toko--board
    (pcase-dolist (`(,_ . ,new) pairs)
      (when (toko-stack--id new)
        (rary-delete-node new)))))

(add-hook 'rary-paste-functions #'toko-stack--pasted)

(defun toko-stack--context-menu (menu hit _x _y)
  "Return the context MENU of HIT with the stack items.
On a stack node, the menu is the stack menu.  On a card with a chain,
add Collapse chain and Tidy chain."
  (let* ((node-id (and toko--board (eq (car hit) 'node) (cadr hit)))
         (id (toko-stack--id node-id)))
    (cond
     (id
      (let* ((map (make-sparse-keymap))
             (show (nth 1 (toko-stack--row id)))
             (members (toko-stack-members id))
             (shows (make-sparse-keymap "Show")))
        (dolist (mode '("none" "first" "last"))
          (define-key shows (vector (intern mode))
                      `(menu-item ,(capitalize mode)
                                  ,(lambda () (interactive) (toko-stack-set-show id (intern mode)))
                                  :button (:radio . ,(equal show mode)))))
        (pcase-dolist (`(,key ,label ,fn . ,props)
                       `((toko-stack-expand "Expand" ,(lambda () (interactive) (toko-stack-expand id t))
                                            :keys "RET")
                         (toko-stack-show "Show" ,shows)
                         (toko-stack-list "List cards" ,(lambda () (interactive) (toko-stack-list id)))
                         (toko-stack-thread "Open thread" ,(lambda () (interactive) (toko-stack-open-thread id))
                                            :enable ,(and (toko-thread-row (car (last members))) t))
                         (toko-stack-sep "--" nil)
                         (toko-stack-archive ,(format "Archive all (%d cards)..." (length members))
                                             ,(lambda () (interactive) (toko-stack-archive-all id t)))
                         (toko-stack-delete "Delete" ,(lambda () (interactive) (toko-stack-delete id)))))
          (define-key-after map (vector key)
            `(menu-item ,label ,fn ,@props)))
        map))
     ((and node-id (toko--node-card (rary-node node-id)))
      (let ((n (length (toko-stack-chain node-id))))
        (when (> n 1)
          (define-key-after menu [toko-stack-collapse]
            `(menu-item ,(format "Collapse chain (%d cards)" n)
                        ,(lambda () (interactive) (toko-stack-collapse node-id))
                        :keys "K"))
          (define-key-after menu [toko-tidy-chain]
            `(menu-item "Tidy chain" ,(lambda () (interactive) (toko-tidy-chain node-id))
                        :keys "y"))))
      menu)
     (t menu))))

(add-hook 'rary-context-menu-functions #'toko-stack--context-menu 97)

(defun toko-stack--bar-buttons (node buttons)
  "Return the action bar BUTTONS of NODE: a stack node has Expand, List and Delete.
The Collapse chain button of a card comes from toko.el.  This is in
`rary-node-actions-filter-functions'."
  (if (and toko--board (toko-stack--id (rary-node-id node)))
      (mapcar (pcase-lambda (`(,key ,icon ,tip ,fn))
                (list :key key :icon (toko--icon icon) :tip tip
                      :run (lambda (id) (funcall fn (toko-stack--id id)))))
              `((toko-stack-expand "expand" "Expand (RET)" ,(lambda (id) (toko-stack-expand id t)))
                (toko-stack-list "list" "List the cards" toko-stack-list)
                (toko-stack-delete "delete" "Delete the stack, keep the cards" toko-stack-delete)))
    buttons))

(add-hook 'rary-node-actions-filter-functions #'toko-stack--bar-buttons 99)

(provide 'toko-stack)
;;; toko-stack.el ends here
