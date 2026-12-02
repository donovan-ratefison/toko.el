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
;; placement data, so an expand puts each card back at its place.  The
;; tables stacks and stack_members keep the stacks.  The stack node is
;; not a card: it goes to the table stacks only.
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

(defconst toko-stack--layers-icon (expand-file-name "layers.svg" toko--icons)
  "Icon of the Collapse chain button.")
(defconst toko-stack--expand-icon (expand-file-name "expand.svg" toko--icons)
  "Icon of the Expand button.")
(defconst toko-stack--list-icon (expand-file-name "list.svg" toko--icons)
  "Icon of the List button.")
(defconst toko-stack--delete-icon (expand-file-name "icons/delete.svg" (toko-rary-directory))
  "Icon of the Delete button of a stack.")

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
             (next (car (sort (copy-sequence (or ready left))
                              (lambda (a b) (< (alist-get a times 0 nil #'equal)
                                               (alist-get b times 0 nil #'equal)))))))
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

(defun toko-stack--style (tags count)
  "Return the style of a stack of COUNT cards whose first card has TAGS.
The style of the tags stays; the stack and its badge \"N cards\" win."
  (let ((style (copy-sequence (toko-tag-style-resolve tags (toko-dark-p)))))
    (cl-remf style :icon)
    (append (list :stack count :mark 'badge :label (format "%d cards" count))
            (cl-loop for (k v) on style by #'cddr
                     unless (memq k '(:stack :mark :label)) nconc (list k v)))))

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

(defun toko-stack--without (plist key)
  "Return PLIST without KEY."
  (cl-loop for (k v) on plist by #'cddr unless (eq k key) nconc (list k v)))

(defun toko-stack--free-place (x y w h &optional ignore)
  "Return (X Y) for a card of W x H that comes back to X, Y.
That is X, Y when no node but IGNORE and the groups covers the box,
else the nearest free place of `toko-free-spot'."
  (if (cl-some (lambda (n)
                 (and (not (equal (rary-node-id n) ignore))
                      (not (eq (rary-node-kind n) 'frame))
                      (< (rary-node-x n) (+ x w)) (< x (+ (rary-node-x n) (rary-node-w n)))
                      (< (rary-node-y n) (+ y h)) (< y (+ (rary-node-y n) (rary-node-h n)))))
               (rary-nodes))
      (toko-free-spot x y w h ignore)
    (list x y)))

(defun toko-stack--go-home (node-id)
  "Move the node NODE-ID back to its place before its stack, if it has one.
When another node took that place, go to the nearest free place: then
return non-nil."
  (let* ((n (rary-node node-id))
         (data (rary-node-data n))
         (home (plist-get data :stack-home)))
    (when home
      (rary-update-node node-id :data (toko-stack--without data :stack-home))
      (let ((place (toko-stack--free-place (elt home 0) (elt home 1) (rary-node-w n) (rary-node-h n)
                                           node-id)))
        (apply #'rary-move-node node-id place)
        (not (equal place (list (elt home 0) (elt home 1))))))))

(defun toko-stack--spot (from node)
  "Return (X Y), the place of the card node NODE that follows the node FROM.
This is the place of a new card in an expanded chain: an answer goes in
the column of the answers (`toko-agent--answer-spot'), and a reply
under FROM (`toko-agent-follow-up')."
  (let ((f (rary-node from))
        (n (rary-node node)))
    (if (equal (plist-get (toko-thread-row (toko--node-card n)) :role) "answer")
        (toko-agent--answer-spot from (rary-node-w n) (rary-node-h n) (list node))
      (list (rary-node-x f)
            (toko-agent--free-below (rary-node-x f) (+ (rary-node-y f) (rary-node-h f) toko-agent--row-gap)
                                    (rary-node-w n) (rary-node-h n) (list node))))))

(defun toko-stack--joined-p (card snap)
  "Return non-nil when CARD joined the stack of SNAP while it was collapsed.
Such a card is newer than the stack (`toko-stack--grow')."
  (> (plist-get (toko-card card) :created) (plist-get snap :created)))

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
An edge with a hidden end goes from or to the stack node of that end,
with the ID of the edge and its hidden ends as :stack-src and
:stack-dst in its data: a change or a delete of that edge goes to the
database (`toko-stack-edge-ends').  An edge between two hidden cards of
one stack does not show, nor an edge of an archived card.  An edge of
the database that is not on the board and has its two ends there comes
back."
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
        (cond ((rary-edge id))
              ((and (equal from src) (equal to dst))
               (rary-add-edge src dst :id id :label label :kind (intern kind) :color color
                              :data (toko--json-data data)))
              ;; Each edge shows, also when two edges get the same ends:
              ;; then a delete or an undo finds the edge of its ID.
              ((and from to (not (equal from to)) (rary-node from) (rary-node to))
               (rary-add-edge from to :id id :label label :kind (intern kind) :color color
                              :data (append (and (not (equal from src)) (list :stack-src src))
                                            (and (not (equal to dst)) (list :stack-dst dst))
                                            (toko--json-data data)))))))))

(defun toko-stack--record (fn &rest args)
  "Record the call of FN with ARGS as the undo entry of the last change."
  (unless rary-inhibit-undo
    (rary-record-undo (cons fn args))))

(defun toko-stack--make (snap)
  "Collapse the cards of SNAP into a stack on the current board.  Return its ID.
SNAP is a plist of `toko-stack--snapshot'.  Without :x, the stack goes
to the place of its first card, or at its right for Show: First.  The
archived members stay in the stack, hidden, and do not count.  The
change is one undo step: undo expands the stack."
  (toko-flush)
  (let* ((toko-stack--busy t)
         (id (plist-get snap :id))
         (node (or (plist-get snap :node) id))
         (show (or (plist-get snap :show) 'last))
         (members (plist-get snap :members))
         (live (cl-remove-if (lambda (c) (plist-get (toko-card c) :archived)) members))
         (shown (pcase show ('last (car (last live))) ('first (car live)))))
    (unless (and (cdr live)
                 (cl-every (lambda (c) (toko--card-node c)) live))
      (user-error "A stack needs 2 cards or more on this board"))
    (rary-undo-group
      (let ((rary-inhibit-undo t))
        ;; The cards that go: first back to their own place.
        (dolist (c members)
          (when-let* (((not (equal c shown)))
                      (n (toko--card-node c)))
            (toko-stack--go-home (rary-node-id n))))
        (toko-flush)
        (let* ((first (toko--card-node (car live)))
               (fx (rary-node-x first)) (fy (rary-node-y first))
               ;; An archived member has a node only when the board shows
               ;; the archived cards.
               (hide (delq nil (mapcar (lambda (c) (when-let* ((n (toko--card-node c))) (rary-node-id n)))
                                       (remove shown members)))))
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
            (let* ((sn (rary-node-id (toko--card-node shown)))
                   (n (rary-node sn))
                   (face (rary-node node)))
              (unless (plist-get (rary-node-data n) :stack-home)
                (rary-update-node sn :data (append (rary-node-data n)
                                                   (list :stack-home (vector (rary-node-x n)
                                                                             (rary-node-y n))))))
              (apply #'rary-move-node sn
                     (toko-free-spot (+ (rary-node-x face) (rary-node-w face) 60) (rary-node-y face)
                                     (rary-node-w n) (rary-node-h n) sn))))
          (toko-stack--draw-edges)))
      (toko-stack--record #'toko-stack-expand id))
    (toko-flush)
    id))

(defun toko-stack-expand (id &optional tidy)
  "Expand the stack ID: each card goes back to its place.  Return the snapshot.
An archived member shows only when the board shows the archived cards.
When a node took the place of a card, the card goes to the nearest
free place.  With TIDY non-nil, such a card means that the cards are
not in order: they glide to the layout of `toko-tidy-chain', the first
card in place and the other cards in a column at its right.  A card
that joined the stack while it was collapsed and is not at its place in
the column of the answers (`toko-stack--spot') means that too.  With
TIDY non-nil, the view also moves to the cards when it does not show
them.  Interactively, expand the selected stack, with TIDY.  The change
is one undo step."
  (interactive (list (toko-stack--selected) t))
  (toko-flush)
  (let* ((toko-stack--busy t)
         (snap (toko-stack--snapshot id))
         (node (plist-get snap :node))
         (hidden (mapcar (lambda (plist)
                           (plist-put plist :data (toko-stack--without (plist-get plist :data) :stack)))
                         (toko--placement-nodes toko--board (toko-dark-p) id)))
         moved homes)
    (rary-undo-group
      (let ((rary-inhibit-undo t))
        (toko--transaction
          (toko--exec "UPDATE placements SET data = nullif(json_remove(data, '$.stack'), '{}')
                         WHERE board = ? AND json_extract(data, '$.stack') = ?"
                      (list toko--board id))
          (toko--exec "DELETE FROM stacks WHERE id = ?" (list id)))
        (let ((rary-inhibit-change-hooks t))
          (when (and node (rary-node node))
            (rary-delete-node node)))
        ;; The shown card goes home first.  Then each hidden card goes to
        ;; its place, or to the nearest free place when a node took it.
        (dolist (c (plist-get snap :members))
          (when-let* ((n (toko--card-node c)))
            (when-let* ((home (plist-get (rary-node-data n) :stack-home)))
              (push (list (rary-node-id n) (elt home 0) (elt home 1)) homes))
            (when (toko-stack--go-home (rary-node-id n))
              (setq moved t))))
        (dolist (plist hidden)
          (push (list (plist-get plist :id) (plist-get plist :x) (plist-get plist :y)) homes)
          (pcase-let* ((x0 (plist-get plist :x))
                       (y0 (plist-get plist :y))
                       (`(,x ,y) (toko-stack--free-place x0 y0 (plist-get plist :w)
                                                         (plist-get plist :h))))
            (let ((rary-inhibit-change-hooks t))
              (rary-add-nodes (list (plist-put (plist-put plist :x x) :y y))))
            (unless (and (= x x0) (= y y0))
              (setq moved t)
              (toko--changed 'update 'node (plist-get plist :id)))))
        ;; A card that joined the stack while it was collapsed is not in
        ;; order when it is not at the place of the column of the answers:
        ;; an older version put it near the stack node.
        (when tidy
          (dolist (c (plist-get snap :members))
            (when-let* (((toko-stack--joined-p c snap))
                        (n (toko--card-node c))
                        (parent (toko-thread-parent c))
                        (from (toko--card-node parent)))
              (pcase-let ((`(,x ,y) (toko-stack--spot (rary-node-id from) (rary-node-id n))))
                (unless (and (= x (rary-node-x n)) (= y (rary-node-y n)))
                  (setq moved t))))))
        (toko-stack--draw-edges))
      (unless (and tidy moved)
        (toko-stack--record #'toko-stack--make snap)))
    (toko-flush)
    ;; A card that did not get its place back is the sign of disorder.
    ;; The glide records the undo step of the expand: an undo puts the
    ;; cards back, then collapses the stack.
    (when tidy
      (let* ((ids (delq nil (mapcar (lambda (c) (when-let* ((n (toko--card-node c))) (rary-node-id n)))
                                    (plist-get snap :members))))
             (places (mapcar (lambda (id) (let ((n (rary-node id))) (list id (rary-node-x n) (rary-node-y n))))
                             ids)))
        (when moved
          (let ((root (rary-node (car ids)))
                (home (cdr (assoc (car ids) homes))))
            ;; The first card goes back to its place when only cards of the
            ;; chain cover it: they leave it for the column.
            (unless (and home (= (cadr home) (toko-agent--free-below (car home) (cadr home) (rary-node-w root)
                                                                     (rary-node-h root) ids)))
              (setq home nil))
            (let ((column (toko-agent--chain-places ids home)))
              ;; `assoc' finds the new place of a card first.
              (setq places (append column places))
              (toko-agent--glide column (lambda () (toko-stack--record #'toko-stack--make snap))))))
        (when (get-buffer-window (current-buffer))
          (toko-stack--reveal (mapcar (lambda (id) (assoc id places)) ids)))))
    snap))

(defun toko-stack--reveal (places)
  "Show the nodes at PLACES, a list of (ID X Y), when the view does not.
The view moves to them.  It keeps its zoom when the nodes fit in the
window, else it zooms out."
  (pcase-let* ((`(,vx ,vy ,zoom) (rary-view))
               (s (* zoom rary--scale))
               (`(,x0 ,y0 ,x1 ,y1)
                (cl-loop for (id x y) in places
                         for n = (rary-node id)
                         minimize x into x0 minimize y into y0
                         maximize (+ x (rary-node-w n)) into x1 maximize (+ y (rary-node-h n)) into y1
                         finally return (list x0 y0 x1 y1))))
    (unless (and (>= x0 vx) (>= y0 vy)
                 (<= x1 (+ vx (/ (rary--width) s))) (<= y1 (+ vy (/ (rary--height) s))))
      ;; Floats: rary divides the sizes of the box.
      (apply #'rary-animate-view (rary-fit-target 48 zoom (vector (float x0) (float y0)
                                                                  (float (- x1 x0)) (float (- y1 y0))))))))

(defun toko-stack--show-all ()
  "Show the stacks of the current board, collapsed.
A stack with less than 2 cards goes away.  `toko--load' calls it: a
board that opens or loads again (an import) shows its stacks.  A stack
whose cards changed while the board was closed shows its new state."
  (let ((rary-inhibit-change-hooks t)
        (rary-inhibit-undo t)
        (toko-stack--busy t))
    (pcase-dolist (`(,id ,node ,x ,y)
                   (toko--select "SELECT id, node, x, y FROM stacks WHERE board = ? ORDER BY created"
                                 (list toko--board)))
      (let ((members (toko-stack-members id)))
        (if (cdr members)
            (toko-stack--add-face id node x y members)
          (toko-stack-expand id))))
    (toko-stack--draw-edges))
  (toko-stack--sync-board))

(defun toko-stack--stale-p (id)
  "Return non-nil when the board does not show the stack ID as it is now.
Of the members, only the shown card has a node.  An archive or a
restore of a member changes the shown card, also when the board is
closed."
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
database).  An archived card stays in its stack but does not count.
See `toko-stack--sync-board'.  This is in `toko-cards-changed-hook'."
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

(defun toko-stack--unarchive (cards)
  "Bring CARDS back from the archive.  Record the archive for a redo.
The other open boards show the change (`toko--archive-sync')."
  (toko--transaction
    (dolist (c cards)
      (toko-card-update c :archived nil)))
  (toko-stack--record #'toko-stack--archive cards)
  (toko--archive-sync cards))

(defun toko-stack--archive (cards)
  "Archive CARDS.  Record the way back for an undo.
The other open boards show the change (`toko--archive-sync')."
  (toko--transaction
    (dolist (c cards)
      (toko-card-update c :archived t)))
  (toko-stack--record #'toko-stack--unarchive cards)
  (toko--archive-sync cards))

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

(defun toko-stack--pulse (buf node count)
  "Pulse a ring around NODE of the board BUF COUNT times."
  (when (and (> count 0) (buffer-live-p buf))
    (with-current-buffer buf
      (when (rary-node node)
        (rary-fx-tween (cl-list* 'node node 'ring) 1.0 0.35 'out 0.0 nil
                       (lambda ()
                         (with-current-buffer buf
                           (when (rary-node node)
                             (rary-fx-tween (cl-list* 'node node 'ring) 0.0 0.35 'in nil nil
                                            (lambda () (toko-stack--pulse buf node (1- count))))))))))))

(defun toko-stack-reveal (id card)
  "Center the board on the stack ID, pulse it, and open the editor of CARD.
The stack stays collapsed.  Return the stack node ID."
  (let* ((node (car (toko-stack--row id)))
         (n (rary-node node)))
    (rary-select (list node))
    (when (get-buffer-window (current-buffer))
      (apply #'rary-animate-view
             (rary-fit-target 48 (nth 2 (rary-view))
                              (vector (rary-node-x n) (rary-node-y n) (rary-node-w n) (rary-node-h n)))))
    (toko-stack--pulse (current-buffer) node 3)
    (if (equal card (toko-stack--shown id))
        (rary-text-edit (rary-node-id (toko--card-node card)))
      (toko-stack-edit-card card))
    node))

;;; The editor of a hidden card

(defvar-local toko-stack--card nil "The card of this editor buffer.")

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
This is for a card that a stack hides: the stack stays collapsed."
  (let* ((row (or (toko-card card) (error "Unknown card: %s" card)))
         (buf (get-buffer-create (format "*toko card: %s*" (plist-get row :title)))))
    (with-current-buffer buf
      (unless (equal toko-stack--card card)
        (if (eq (plist-get row :format) 'org)
            (org-mode)
          (if (fboundp 'markdown-mode) (markdown-mode) (text-mode)))
        (erase-buffer)
        (insert (plist-get row :body))
        (goto-char (point-min))
        (set-buffer-modified-p nil)
        (toko-stack-edit-mode 1)
        (toko-paper-remap)
        (setq toko-stack--card card
              header-line-format
              (concat " " (toko-capture--button "Save C-c C-c" #'toko-stack-edit-save
                                                "Save the card and close")
                      " " (toko-capture--button "Cancel C-c C-k" #'toko-stack-edit-cancel
                                                "Close without a change")
                      "   " (propertize (plist-get row :title) 'face 'bold)
                      (propertize "   In stack" 'face 'shadow)))))
    (pop-to-buffer buf)
    buf))

(defun toko-stack-edit-save ()
  "Save the body of the card of this editor, then close it."
  (interactive)
  (let ((card toko-stack--card))
    (toko-card-update card :body (buffer-substring-no-properties (point-min) (point-max)))
    (toko-capture--close)
    (toko--show-card card)
    (run-hooks 'toko-cards-changed-hook)))

(defun toko-stack-edit-cancel ()
  "Close this editor.  Ask first when the text changed."
  (interactive)
  (when (or (not (buffer-modified-p))
            (yes-or-no-p "Discard the changes of the card? "))
    (toko-capture--close)))

;;; The list of the cards of a stack

(defun toko-stack--list-spec (id)
  "Return the panel spec of the list of the cards of the stack ID."
  (let* ((members (toko-stack-members id))
         (shown (toko-stack--shown id)))
    (list :title (plist-get (toko-card (car members)) :title)
          :subtitle (format "%d cards in chain order" (length members))
          :icon toko-stack--layers-icon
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
      (rary-text-edit (rary-node-id (toko--card-node card)))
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
This is for an answer or a reply to the shown card of a stack with
Show: Last (NEW becomes the shown card), and for an answer to a card
that a stack of the board hides (a scheduled or a queued send, see
`toko-stack-send-from'): then NEW also gets the edge from FROM.  NEW
gets its place in the expanded chain (`toko-stack--spot'), not its
place near the stack node: an expand shows it in the column of the
answers.  This is in `toko-agent-answer-functions' and
`toko-agent-follow-up-functions'."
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
      ;; shown card.  It goes out of the way while the cards go home,
      ;; then to its place in the expanded chain: an expand shows it there.
      (let ((rary-inhibit-change-hooks t))
        (rary-move-node node -1.0e6 -1.0e6))
      (setq snap (toko-stack-expand id))
      (let ((f (toko--card-node from)))
        (when (and hidden f)
          (rary-add-edge (rary-node-id f) node :label (plist-get (toko-thread-row new) :agent)))
        (apply #'rary-move-node node (if f (toko-stack--spot (rary-node-id f) node) place)))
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
         (node (if-let* ((n (toko--card-node card))) (rary-node-id n) (toko-place-card card)))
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
         (nodes (mapcar (lambda (c) (rary-node-id (toko--card-node c))) list))
         runs)
    (unwind-protect
        (prog1 (funcall fn (if (consp cards) nodes (car nodes)))
          ;; The edges from a hidden card to a live node, with its stack node.
          (pcase-dolist (`(,c . ,id) hidden)
            (dolist (edge (rary-node-edges (rary-node-id (toko--card-node c))))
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
                        (when-let* ((id (toko-stack--id node-id))
                                    (card (toko-stack--shown id))
                                    (n (toko--card-node card)))
                          (rary-node-id n)))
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
On a stack node, the menu is Expand, Show, Open thread, Archive all
and Delete.  On a card with a chain, add Collapse chain.  This is in
`rary-context-menu-functions'."
  (let* ((node-id (and toko--board (eq (car hit) 'node) (cadr hit)))
         (id (toko-stack--id node-id)))
    (cond
     (id
      (let* ((map (make-sparse-keymap))
             (show (nth 1 (toko-stack--row id)))
             (members (toko-stack-members id))
             (last (car (last members)))
             (shows (make-sparse-keymap "Show")))
        (dolist (mode '("none" "first" "last"))
          (define-key shows (vector (intern mode))
                      `(menu-item ,(capitalize mode)
                                  ,(lambda () (interactive) (toko-stack-set-show id (intern mode)))
                                  :button (:radio . ,(equal show mode)))))
        (define-key-after map [toko-stack-expand]
          `(menu-item "Expand" ,(lambda () (interactive) (toko-stack-expand id t)) :keys "RET"))
        (define-key-after map [toko-stack-show] `(menu-item "Show" ,shows))
        (define-key-after map [toko-stack-list]
          `(menu-item "List cards" ,(lambda () (interactive) (toko-stack-list id))))
        (define-key-after map [toko-stack-thread]
          `(menu-item "Open thread" ,(lambda () (interactive) (toko-stack-open-thread id))
                      :enable ,(and (toko-thread-row last) t)))
        (define-key-after map [toko-stack-sep] '(menu-item "--"))
        (define-key-after map [toko-stack-archive]
          `(menu-item ,(format "Archive all (%d cards)..." (length members))
                      ,(lambda () (interactive) (toko-stack-archive-all id t))))
        (define-key-after map [toko-stack-delete]
          `(menu-item "Delete" ,(lambda () (interactive) (toko-stack-delete id))))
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
      (list (list :key 'toko-stack-expand :icon toko-stack--expand-icon :tip "Expand (RET)"
                  :run (lambda (id) (toko-stack-expand (toko-stack--id id) t)))
            (list :key 'toko-stack-list :icon toko-stack--list-icon :tip "List the cards"
                  :run (lambda (id) (toko-stack-list (toko-stack--id id))))
            (list :key 'toko-stack-delete :icon toko-stack--delete-icon
                  :tip "Delete the stack, keep the cards"
                  :run (lambda (id) (toko-stack-delete (toko-stack--id id)))))
    buttons))

(add-hook 'rary-node-actions-filter-functions #'toko-stack--bar-buttons 99)

(provide 'toko-stack)
;;; toko-stack.el ends here
