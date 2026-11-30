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

;;; Code:

(require 'cl-lib)
(require 'tabulated-list)
(require 'toko)
(require 'toko-agent)
(require 'toko-capture)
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

(defun toko-stack-members (id)
  "Return the cards of the stack ID in chain order."
  (mapcar #'car (toko--select "SELECT card FROM stack_members WHERE stack = ? ORDER BY position"
                              (list id))))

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
  "Return the stack of the current board that hides CARD, or nil."
  (caar (toko--select (concat "SELECT s.id " toko-stack--hidden-sql
                              " WHERE p.board = ? AND p.card = ?")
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
  "Return the stack ID as a plist: :id :node :show :x :y :created :members."
  (pcase-let ((`(,node ,show ,x ,y ,created) (toko-stack--row id)))
    (list :id id :node node :show (intern show) :x x :y y :created created
          :members (toko-stack-members id))))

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
  (let ((style (copy-sequence (toko-tag-style-resolve tags (toko--dark-p)))))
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

(defun toko-stack--go-home (node-id)
  "Move the node NODE-ID back to its place before its stack, if it has one."
  (let* ((data (rary-node-data (rary-node node-id)))
         (home (plist-get data :stack-home)))
    (when home
      (rary-update-node node-id :data (toko-stack--without data :stack-home))
      (rary-move-node node-id (elt home 0) (elt home 1)))))

(defun toko-stack--draw-edges ()
  "Show the edges of the board in the database again, with the stacks.
An edge with a hidden end goes from or to the stack node of that end.
An edge between two hidden cards of one stack does not show.  An edge
of the database that is not on the board and has its two ends there
comes back."
  (let ((rary-inhibit-change-hooks t)
        (rary-inhibit-undo t)
        (faces (make-hash-table :test #'equal))
        seen)
    (dolist (edge (rary-edges))
      (when (plist-get (rary-edge-data edge) :toko-stack-edge)
        (rary-delete-edge (rary-edge-id edge))))
    (pcase-dolist (`(,node ,face) (toko--select (concat "SELECT p.node, s.node " toko-stack--hidden-sql
                                                        " WHERE p.board = ?")
                                                (list toko--board)))
      (puthash node face faces))
    (pcase-dolist (`(,id ,src ,dst ,label ,kind ,color ,data)
                   (toko--select "SELECT id, src, dst, label, kind, color, data FROM edges
                                    WHERE board = ?" (list toko--board)))
      (let ((from (if (rary-node src) src (gethash src faces)))
            (to (if (rary-node dst) dst (gethash dst faces))))
        (cond ((and (equal from src) (equal to dst))
               (unless (rary-edge id)
                 (rary-add-edge src dst :id id :label label :kind (intern kind) :color color
                                :data (toko--json-data data))))
              ((and from to (not (equal from to)) (rary-node from) (rary-node to)
                    (not (member (cons from to) seen)))
               (push (cons from to) seen)
               (rary-add-edge from to :id (format "stack-edge:%s" id) :label label
                              :kind (intern kind) :color color :data (list :toko-stack-edge t))))))))

(defun toko-stack--record (fn &rest args)
  "Record the call of FN with ARGS as the undo entry of the last change."
  ;; ponytail: `rary--record' is private; rary has no public call to add
  ;; an undo entry.  Use it when rary gets one.
  (unless rary-inhibit-undo
    (rary--record (cons fn args))))

(defun toko-stack--make (snap)
  "Collapse the cards of SNAP into a stack on the current board.  Return its ID.
SNAP is a plist of `toko-stack--snapshot'.  Without :x, the stack goes
to the place of its first card, or at its right for Show: First.  The
change is one undo step: undo expands the stack."
  (toko-flush)
  (let* ((toko-stack--busy t)
         (id (plist-get snap :id))
         (node (or (plist-get snap :node) id))
         (show (or (plist-get snap :show) 'last))
         (members (plist-get snap :members))
         (shown (pcase show ('last (car (last members))) ('first (car members)))))
    (unless (and (cdr members)
                 (cl-every (lambda (c) (toko--card-node c)) members))
      (user-error "A stack needs 2 cards or more on this board"))
    (rary-undo-group
      (let ((rary-inhibit-undo t))
        ;; The cards that go: first back to their own place.
        (dolist (c members)
          (unless (equal c shown)
            (toko-stack--go-home (rary-node-id (toko--card-node c)))))
        (toko-flush)
        (let* ((first (toko--card-node (car members)))
               (fx (rary-node-x first)) (fy (rary-node-y first))
               (hide (mapcar (lambda (c) (rary-node-id (toko--card-node c)))
                             (remove shown members))))
          (toko--transaction
            (toko--exec "INSERT INTO stacks (id, board, node, show, created) VALUES (?, ?, ?, ?, ?)"
                        (list id toko--board node (symbol-name show)
                              (or (plist-get snap :created) (float-time))))
            (cl-loop for c in members for i from 0
                     do (toko--exec "INSERT INTO stack_members (stack, card, position) VALUES (?, ?, ?)"
                                    (list id c i)))
            (dolist (n hide)
              (toko--exec "UPDATE placements SET data = json_set(coalesce(data, '{}'), '$.stack', ?)
                             WHERE board = ? AND node = ?"
                          (list id toko--board n))))
          (let ((rary-inhibit-change-hooks t))
            (rary-delete-nodes hide)
            (pcase-let ((`(,x ,y) (cond ((plist-get snap :x) (list (plist-get snap :x) (plist-get snap :y)))
                                        ((eq show 'first)
                                         (toko-free-spot (+ fx (rary-node-w first) 60) fy
                                                         (rary-node-w first) 72))
                                        (t (list fx fy)))))
              (toko-stack--add-face id node x y members)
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

(defun toko-stack-expand (id)
  "Expand the stack ID: each card goes back to its place.  Return the snapshot.
Interactively, expand the selected stack.  The change is one undo step."
  (interactive (list (toko-stack--selected)))
  (toko-flush)
  (let* ((toko-stack--busy t)
         (snap (toko-stack--snapshot id))
         (node (plist-get snap :node))
         (hidden (mapcar (lambda (plist)
                           (plist-put plist :data (toko-stack--without (plist-get plist :data) :stack)))
                         (toko--placement-nodes toko--board (toko--dark-p) id))))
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
        (dolist (c (plist-get snap :members))
          (when-let* ((n (toko--card-node c)))
            (toko-stack--go-home (rary-node-id n))))
        (toko-stack--draw-edges))
      (toko-stack--record #'toko-stack--make snap))
    (toko-flush)
    snap))

(defun toko-stack--show-all ()
  "Show the stacks of the current board, collapsed.
A stack with less than 2 cards goes away.  This runs when a board opens."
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
    (toko-stack--draw-edges)))

(defun toko-stack--sync ()
  "Show the new state of the stacks whose cards changed in the database.
A card that leaves its board leaves its stack (a trigger of the
database).  A stack with less than 2 cards goes away; else it shows its
new count and its new shown card.  This is in `toko-cards-changed-hook'."
  (unless toko-stack--busy
    (dolist (buf (toko--boards))
      (with-current-buffer buf
        (pcase-dolist (`(,id ,node ,count)
                       (toko--select "SELECT s.id, s.node, count(m.card) FROM stacks s
                                        LEFT JOIN stack_members m ON m.stack = s.id
                                      WHERE s.board = ? GROUP BY s.id" (list toko--board)))
          (unless (and (rary-node node)
                       (eql count (plist-get (rary-node-data (rary-node node)) :count)))
            (let ((rary-inhibit-undo t))
              (if (< count 2)
                  (toko-stack-expand id)
                (toko-stack--make (toko-stack-expand id))))))))))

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
       (progn (toko-stack-expand stack) (list nil))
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
  "Bring CARDS back from the archive.  Record the archive for a redo."
  (dolist (c cards)
    (toko-card-update c :archived nil))
  (toko-stack--record #'toko-stack--archive cards))

(defun toko-stack--archive (cards)
  "Archive CARDS.  Record the way back for an undo."
  (dolist (c cards)
    (toko-card-update c :archived t))
  (toko-stack--record #'toko-stack--unarchive cards))

(defun toko-stack-archive-all (id &optional confirm)
  "Archive the cards of the stack ID, then remove them and the stack.
The cards and the stack leave the current board.
With CONFIRM non-nil (always for an interactive call), ask first.
The change is one undo step."
  (interactive (list (toko-stack--selected) t))
  (let ((members (toko-stack-members id)))
    (when (or (not confirm)
              (yes-or-no-p (format "Archive the %d cards of this stack? " (length members))))
      (rary-undo-group
        (toko-stack-expand id)
        (toko-stack--archive members)
        (dolist (c members)
          (when-let* ((n (toko--card-node c)))
            (rary-delete-node (rary-node-id n)))))
      (toko-flush)
      (run-hooks 'toko-cards-changed-hook)
      (message "%d cards archived. %s brings them back." (length members)
               (substitute-command-keys "\\[rary-undo]")))))

(defun toko-stack-delete (id)
  "Remove the stack ID and show its cards again.  No card is deleted."
  (interactive (list (toko-stack--selected)))
  (toko-stack-expand id)
  (message "The stack is gone. Its cards show again."))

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

(defvar-local toko-stack--list nil
  "In the list buffer: (BOARD . STACK), the board buffer and the stack ID.")

(defvar-keymap toko-stack-list-mode-map
  :parent tabulated-list-mode-map
  "RET" #'toko-stack-list-open
  "<mouse-1>" #'toko-stack-list-open-at-mouse
  "x" #'toko-stack-list-expand)

(define-derived-mode toko-stack-list-mode tabulated-list-mode "Stack"
  "Major mode of the list of the cards of a stack, in chain order.

\\{toko-stack-list-mode-map}"
  (setq tabulated-list-format [("#" 3 nil :right-align t) ("Who" 8 nil) ("Title" 40 nil)
                               ("Time" 7 nil) ("" 5 nil)]
        tabulated-list-padding 1)
  (tabulated-list-init-header))

(defun toko-stack--list-header ()
  "Return the header line of the list buffer: title, count and buttons."
  (pcase-let* ((`(,board . ,id) toko-stack--list)
               (members (toko-stack-members id))
               (show (with-current-buffer board (nth 1 (toko-stack--row id)))))
    (concat " " (propertize (plist-get (toko-card (car members)) :title) 'face 'bold)
            (propertize (format "  %d cards   " (length members)) 'face 'shadow)
            (toko-capture--button "Expand x" #'toko-stack-list-expand "Expand the stack")
            " Show:"
            (mapconcat (lambda (mode)
                         (toko-capture--button (concat (if (equal show mode) "* " "") (capitalize mode))
                                               (intern (concat "toko-stack-list-show-" mode))
                                               (format "Show the %s card" mode)))
                       '("last" "first" "none") "")
            " " (toko-capture--button "Quit q" #'quit-window "Close the list"))))

(defun toko-stack-list-refresh ()
  "Read the cards of the stack of this list again."
  (pcase-let* ((`(,board . ,id) toko-stack--list)
               (shown (with-current-buffer board (toko-stack--shown id))))
    (setq tabulated-list-entries
          (cl-loop for c in (toko-stack-members id) for i from 1
                   for row = (toko-thread-row c)
                   for card = (toko-card c)
                   collect (list c (vector (number-to-string i)
                                           (if (equal (plist-get row :role) "answer")
                                               (plist-get row :agent) "You")
                                           (propertize (plist-get card :title) 'mouse-face 'highlight
                                                       'help-echo "mouse-1: open the card")
                                           (toko-stack--time (plist-get card :created))
                                           (if (equal c shown) (propertize "Shown" 'face 'bold) ""))))
          header-line-format (toko-stack--list-header))
    (tabulated-list-print t)))

(defun toko-stack-list (id)
  "Show the list of the cards of the stack ID, in chain order.
Return the list buffer.  RET or a click on a row opens the card in
the editor; the stack stays collapsed."
  (interactive (list (toko-stack--selected)))
  (let ((board (current-buffer))
        (buf (get-buffer-create "*toko stack*")))
    (with-current-buffer buf
      (toko-stack-list-mode)
      (setq toko-stack--list (cons board id))
      (toko-stack-list-refresh))
    (select-window (display-buffer buf '((display-buffer-below-selected)
                                         (window-height . fit-window-to-buffer))))
    buf))

(defun toko-stack-list-open ()
  "Open the card at point in the editor.  The stack stays collapsed."
  (interactive)
  (pcase-let ((`(,board . ,id) toko-stack--list)
              (card (or (tabulated-list-get-id) (user-error "No card on this line"))))
    (with-current-buffer board
      (if (equal card (toko-stack--shown id))
          (with-selected-window (or (get-buffer-window board) (display-buffer board))
            (rary-text-edit (rary-node-id (toko--card-node card))))
        (toko-stack-edit-card card)))))

(defun toko-stack-list-open-at-mouse (event)
  "Open the card of the row at the mouse EVENT."
  (interactive "e")
  (mouse-set-point event)
  (when (tabulated-list-get-id)
    (toko-stack-list-open)))

(defun toko-stack-list-expand ()
  "Expand the stack of this list and close the list."
  (interactive)
  (pcase-let ((`(,board . ,id) toko-stack--list))
    (quit-window t)
    (with-current-buffer board
      (toko-stack-expand id))))

(defun toko-stack--list-show (show)
  "Set the Show mode SHOW of the stack of this list."
  (pcase-let ((`(,board . ,id) toko-stack--list))
    (with-current-buffer board
      (toko-stack-set-show id show))
    (toko-stack-list-refresh)))

(defun toko-stack-list-show-last ()
  "Show the last card of the stack of this list."
  (interactive)
  (toko-stack--list-show 'last))

(defun toko-stack-list-show-first ()
  "Show the first card of the stack of this list."
  (interactive)
  (toko-stack--list-show 'first))

(defun toko-stack-list-show-none ()
  "Show only the stack of this list."
  (interactive)
  (toko-stack--list-show 'none))

;;; Growth

(defun toko-stack--grow (from new)
  "Put the card NEW in the stack of FROM when FROM is its shown card.
This is only for Show: Last.  NEW becomes the shown card, at the same
place.  This is in `toko-agent-answer-functions' and
`toko-agent-follow-up-functions'."
  (when-let* ((toko--board)
              (id (toko-stack-of from))
              ((equal (nth 1 (toko-stack--row id)) "last"))
              ((equal (car (last (toko-stack-members id))) from))
              ((toko--card-node new))
              ((not (toko-stack-of new))))
    (let* ((rary-inhibit-undo t)
           (snap (toko-stack-expand id)))
      (toko-stack--make (plist-put snap :members (append (plist-get snap :members) (list new)))))))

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
    (toko-stack-expand id)))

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
          `(menu-item "Expand" ,(lambda () (interactive) (toko-stack-expand id)) :keys "RET"))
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
                        :keys "K"))))
      menu)
     (t menu))))

(add-hook 'rary-context-menu-functions #'toko-stack--context-menu 97)

(defun toko-stack--bar-buttons (node buttons)
  "Return the action bar BUTTONS of NODE with the stack buttons.
A stack node has Expand, List and Delete.  A card with a chain gets
Collapse chain before Color, else before Delete.  A bar has 6 buttons
at most: Collapse chain takes the place of the image button, else of
the Tags button.  This is in `rary-node-actions-filter-functions'."
  (let ((keys (mapcar (lambda (b) (plist-get b :key)) buttons)))
    (cond
     ((not toko--board) buttons)
     ((toko-stack--id (rary-node-id node))
      (list (list :key 'toko-stack-expand :icon toko-stack--expand-icon :tip "Expand (RET)"
                  :run (lambda (id) (toko-stack-expand (toko-stack--id id))))
            (list :key 'toko-stack-list :icon toko-stack--list-icon :tip "List the cards"
                  :run (lambda (id) (toko-stack-list (toko-stack--id id))))
            (list :key 'toko-stack-delete :icon toko-stack--delete-icon
                  :tip "Delete the stack, keep the cards"
                  :run (lambda (id) (toko-stack-delete (toko-stack--id id))))))
     ((and (toko--node-card node) (cdr (toko-stack-chain (rary-node-id node))))
      (let* ((own (if (< (length buttons) 6) buttons
                    (cl-remove (if (memq 'image keys) 'image 'toko-tags) buttons
                               :key (lambda (b) (plist-get b :key)))))
             (at (or (cl-position 'color own :key (lambda (b) (plist-get b :key)))
                     (cl-position 'delete own :key (lambda (b) (plist-get b :key)))
                     (length own))))
        (append (take at own)
                (list (list :key 'toko-stack-collapse :icon toko-stack--layers-icon
                            :tip "Collapse chain (K)"
                            :run (lambda (id) (toko-stack-collapse id))))
                (nthcdr at own))))
     (t buttons))))

(add-hook 'rary-node-actions-filter-functions #'toko-stack--bar-buttons 99)

(provide 'toko-stack)
;;; toko-stack.el ends here
