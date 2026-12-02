;;; toko-tidy.el --- The layout of the conversations: tidy a chain, tidy the board  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; The one layout of a conversation: the answers in a column at the
;; right of their question, the plan cards under their card.  The live
;; node and the answer of a send, Tidy chain, Tidy board, the expand of
;; a stack and the plan cards of the API use it.

;;; Code:

(require 'cl-lib)
(require 'toko)

(declare-function toko-thread-parent "toko-agent" (card))
(declare-function toko-stack-chain "toko-stack" (node-id))

(defconst toko-agent--column-gap 120
  "Logical pixels between a question card and the column of its answers.")

(defconst toko-agent--row-gap 60
  "Logical pixels between two cards of the column of the answers.")

(defun toko-agent--free-below (x y w h &optional ignore)
  "Return the first Y2 from Y down where the box X, Y2, W, H is free.
Free means 24 units or more from all nodes but the frames and the
nodes of the list IGNORE (IDs): a card in a group stays in it.  The box
goes down only: it stays in its column."
  (let ((boxes (cl-loop for n in (rary-nodes)
                        unless (or (member (rary-node-id n) ignore) (eq (rary-node-kind n) 'frame))
                        collect (list (- (rary-node-x n) 24) (- (rary-node-y n) 24)
                                      (+ (rary-node-x n) (rary-node-w n) 24)
                                      (+ (rary-node-y n) (rary-node-h n) 24))))
        hit)
    (while (setq hit (cl-find-if (lambda (b) (and (< x (nth 2 b)) (< (nth 0 b) (+ x w))
                                                  (< y (nth 3 b)) (< (nth 1 b) (+ y h))))
                                 boxes))
      (setq y (nth 3 hit)))
    y))

(defun toko-agent--answer-spot (question w h &optional ignore)
  "Return (X Y), the place of a new answer box W x H of the node QUESTION.
The answers of a chain make a column.  The first answer goes at the
right of its question, at the same top, `toko-agent--column-gap'
away.  When the question follows a card of the board in its thread
\(a reply follows an answer), the answer goes in the column of that
card, `toko-agent--row-gap' under it and under the question when the
question is in the column too.  Then the box goes down until it
overlaps no node but the nodes of the list IGNORE."
  (let* ((q (rary-node question))
         (bottom (lambda (n) (+ (rary-node-y n) (rary-node-h n))))
         (prev (when-let* ((card (toko--node-card q))
                           (parent (toko-thread-parent card)))
                 (toko--card-node parent)))
         (x (if prev (rary-node-x prev) (+ (rary-node-x q) (rary-node-w q) toko-agent--column-gap)))
         (y (if (not prev)
                (rary-node-y q)
              (+ toko-agent--row-gap
                 (if (and (< (rary-node-x q) (+ x w)) (< x (+ (rary-node-x q) (rary-node-w q))))
                     (max (funcall bottom prev) (funcall bottom q))
                   (funcall bottom prev))))))
    (list x (toko-agent--free-below x y w h ignore))))

(defconst toko-agent--tidy-time 0.35
  "Seconds of the motion of `toko-tidy-chain' and `toko-tidy-board'.")

(defconst toko-agent--grid 20 "Logical pixels of the grid of the layout of a conversation.")

(defun toko-agent--snap (v &optional origin)
  "Return V up to the next point of the grid of `toko-agent--grid' from ORIGIN.
ORIGIN is 0 by default."
  (let ((o (or origin 0)))
    (+ o (* toko-agent--grid (ceiling (- v o) toko-agent--grid)))))

(defun toko-agent--free-row (x origin y w h &optional ignore)
  "Return the first Y2 from Y down where the box X, Y2, W, H is free.
Y2 is on the grid from ORIGIN (`toko-agent--snap').  Free is as with
`toko-agent--free-below', with the nodes of the list IGNORE.  With
IGNORE t, no node is in the way."
  (let ((top (toko-agent--snap y origin)) next)
    (while (and (not (eq ignore t))
                (/= top (setq next (toko-agent--snap (toko-agent--free-below x top w h ignore) origin))))
      (setq top next))
    top))

(defun toko-agent--box (places)
  "Return (X0 Y0 X1 Y1), the box of the nodes at PLACES, a list of (ID X Y)."
  (cl-loop for (id x y) in places
           for n = (rary-node id)
           minimize x into x0 minimize y into y0
           maximize (+ x (rary-node-w n)) into x1 maximize (+ y (rary-node-h n)) into y1
           finally return (list x0 y0 x1 y1)))

(defun toko-agent--show-places (places &optional zoom hidden)
  "Move the view to the nodes at PLACES, a list of (ID X Y).
ZOOM is the largest zoom, by default the zoom of the view.  With HIDDEN
non-nil, the view moves only when it does not show all the nodes.  The
view of a board without a window does not move."
  (when (get-buffer-window (current-buffer))
    (pcase-let* ((`(,x0 ,y0 ,x1 ,y1) (toko-agent--box places))
                 (`(,vx ,vy ,z) (rary-view))
                 (s (* z rary--scale)))
      (unless (and hidden (>= x0 vx) (>= y0 vy)
                   (<= x1 (+ vx (/ (rary--width) s))) (<= y1 (+ vy (/ (rary--height) s))))
        ;; Floats: rary divides the sizes of the box.
        (apply #'rary-animate-view (rary-fit-target 48 (or zoom z)
                                                    (vector (float x0) (float y0)
                                                            (float (- x1 x0)) (float (- y1 y0)))))))))

(defun toko-agent--glide (places &optional then)
  "Move the nodes to PLACES, a list of (ID X Y): they glide there.
THEN is nil or a function that runs at the end, before the last moves.
The moves and the changes of THEN are one undo step: an undo reverts
the moves first, then the changes of THEN."
  (let ((moves (cl-loop for (id x y) in places
                        for n = (rary-node id)
                        unless (and (= x (rary-node-x n)) (= y (rary-node-y n)))
                        collect (list id (rary-node-x n) (rary-node-y n) x y)))
        (start (float-time)))
    (rary-run-animation
     'toko-tidy
     (lambda (now)
       (let ((u (if (and now (< now 1.0e+INF)) (min 1.0 (/ (- now start) toko-agent--tidy-time)) 1.0)))
         (if (< u 1.0)
             ;; The steps of the motion are no undo steps.
             (let ((rary-inhibit-undo t)
                   (e (- 1.0 (expt (- 1.0 u) 3))))
               (pcase-dolist (`(,id ,x0 ,y0 ,x1 ,y1) moves)
                 (rary-move-node id (+ x0 (* e (- x1 x0))) (+ y0 (* e (- y1 y0)))))
               t)
           ;; The end: one undo step from the start places.
           (let ((rary-inhibit-undo t))
             (pcase-dolist (`(,id ,x0 ,y0) moves)
               (rary-move-node id x0 y0)))
           (rary-undo-group
             (when then
               (funcall then))
             (pcase-dolist (`(,id ,_ ,_ ,x1 ,y1) moves)
               (rary-move-node id x1 y1)))
           nil))))))

(defun toko-agent--finish-glide ()
  "Put a running glide of `toko-agent--glide' at its end.
Then an undo reverts the whole glide, and no command sees the nodes
half way.  This is in `pre-command-hook' of the boards.  A mouse
movement does not finish the glide."
  (unless (mouse-movement-p last-input-event)
    (rary-stop-animation 'toko-tidy t)))

(defun toko-agent--chain-places (ids &optional x y)
  "Return the places (ID X Y) of the chain IDS (node IDs) in the layout.
The layout is the one of `toko-agent--tidy-block' with the nodes of IDS
only.  The first node goes to X, Y, by default its place.  A node of
IDS that no edge from the first node reaches starts a block under the
others.  A node that is not in IDS pushes a node of IDS down."
  (let* ((root (rary-node (car ids)))
         (x (or x (rary-node-x root)))
         (y0 (or y (rary-node-y root)))
         (free (make-hash-table :test #'equal))
         places)
    (dolist (id ids)
      (puthash id t free))
    (dolist (id ids)
      (when (gethash id free)
        (let* ((n (rary-node id))
               (y (if places
                      (toko-agent--free-row x y0 (+ (nth 3 (toko-agent--box places)) toko-agent--row-gap)
                                            (rary-node-w n) (rary-node-h n) ids)
                    y0)))
          (setq places (append places (car (toko-agent--tidy-block id free ids x y)))))))
    places))

(defun toko-tidy-chain (node-id)
  "Put the chain of the card NODE-ID in the layout of a conversation.
The chain is the cards that arrows reach from NODE-ID (see
`toko-stack-chain'): the question, the answers, the replies and the
plan cards.  Its first card stays in place.  The other cards go to
their places of `toko-agent--tidy-block': a column at the right of a
card, and the plan cards under it; a card goes lower when another node
is in the way.  The cards glide to their places.  The change is one
undo step.  A stack stays collapsed: its cards are not in the chain.
Interactively, use the selected card."
  (interactive (list (rary-node-id (toko--selected-card))))
  (let ((ids (toko-stack-chain node-id)))
    (unless (cdr ids)
      (user-error "This card has no chain"))
    (toko-agent--glide (toko-agent--chain-places ids))
    (length ids)))

(defun toko-agent--read-before-p (a b)
  "Return non-nil when the place A, a list (X Y), comes before B in reading order.
The top place comes first, then the left one."
  (if (= (nth 1 a) (nth 1 b)) (< (car a) (car b)) (< (nth 1 a) (nth 1 b))))

(defun toko-agent--reading-order (ids)
  "Return the node IDS in reading order of their places."
  (cl-sort (copy-sequence ids) #'toko-agent--read-before-p
           :key (lambda (id) (let ((n (rary-node id))) (list (rary-node-x n) (rary-node-y n))))))

(defun toko-agent--tidy-block (root free &optional ignore x y)
  "Return (PLACES . SIDES): the layout of the conversation of the node ROOT.
This is the one layout of a conversation: Tidy chain, Tidy board, the
expand of a stack and the place of a new plan card use it.  FREE is a
hash table of the IDs of the nodes that can join the block; a node that
joins leaves it.  PLACES is a list of (ID X Y), ROOT first, at X, Y
\(default 0, 0).  The nodes that arrows and flow edges reach from a card
make a column at its right, at its top, `toko-agent--column-gap' away
and `toko-agent--row-gap' apart, the oldest card first.  The plan cards
\(the edges with the label plan) make a column under their card, the
oldest first, each one with its own column at its right.  Each offset
from ROOT is on the grid of `toko-agent--grid'.  A node goes lower when
a node that is not in the list IGNORE is in its way; with IGNORE t, no
node is in the way.  SIDES is a list of (EDGE . SIDE), the new
:from-side of the edges of the block: \"right\" from a card to its
column, \"bottom\" to a plan card, and nil in a column."
  (let (places sides)
    (cl-labels
        ((older (edges)
           ;; The oldest card first: the layout does not depend on the
           ;; places of the nodes.  A node without a card comes last.
           (sort edges :key (lambda (e) (let ((n (rary-node (rary-edge-to e))))
                                          (list (or (plist-get (toko-card (toko--node-card n)) :created) 1.0e+INF)
                                                (rary-node-y n) (rary-node-x n))))))
         (place (id x y)
           ;; Place ID and its column at X, Y, its plans under them.
           ;; Return (RIGHT . BOTTOM) of these nodes.
           (remhash id free)
           (let ((n (rary-node id)) column plans)
             (cl-labels ((walk (from side)
                           (dolist (e (older (cl-remove-if-not
                                              (lambda (e) (and (equal (rary-edge-from e) from)
                                                               (memq (rary-edge-kind e) '(arrow flow))
                                                               (gethash (rary-edge-to e) free)))
                                              (rary-node-edges from))))
                             (cond ((equal (rary-edge-label e) "plan") (push e plans))
                                   ((gethash (rary-edge-to e) free)
                                    (remhash (rary-edge-to e) free)
                                    (push (cons e side) sides)
                                    (push (rary-edge-to e) column)
                                    (walk (rary-edge-to e) nil))))))
               (walk id "right"))
             (let* ((right (+ x (rary-node-w n)))
                    (bottom (+ y (rary-node-h n)))
                    (cx (toko-agent--snap (+ right toko-agent--column-gap) x))
                    (cy y))
               (push (list id x y) places)
               (dolist (c (nreverse column))
                 (let* ((cn (rary-node c))
                        (top (toko-agent--free-row cx y cy (rary-node-w cn) (rary-node-h cn) ignore)))
                   (push (list c cx top) places)
                   (setq cy (+ top (rary-node-h cn) toko-agent--row-gap)
                         right (max right (+ cx (rary-node-w cn)))
                         bottom (max bottom (+ top (rary-node-h cn))))))
               (dolist (e (older plans))
                 (let* ((p (rary-edge-to e))
                        (pn (rary-node p)))
                   (when (gethash p free)
                     (push (cons e "bottom") sides)
                     (pcase-let ((`(,r . ,b) (place p x (toko-agent--free-row x y (+ bottom toko-agent--row-gap)
                                                                              (rary-node-w pn) (rary-node-h pn)
                                                                              ignore))))
                       (setq right (max right r)
                             bottom b)))))
               (cons right bottom)))))
      (place root (or x 0) (or y 0)))
    (cons (nreverse places) sides)))

(defun toko-tidy-board (&optional ids)
  "Tidy the board: put its conversations, groups and cards in rows.
IDS are the nodes to tidy, nil for all.  Interactively, they are the
selected nodes when two or more are selected, else all.
Each conversation is a block: its first card (no edge from another
card of IDS reaches it) at the left, and the layout of
`toko-agent--tidy-block' (the one of `toko-tidy-chain'): the cards that
arrows reach from a card in a column at its right, the plan cards in a
column under their card.  A group with its members, a stack and a card
alone are blocks too; a group keeps the places of its members.  A
member of a group that is not in IDS stays.  The blocks go in rows in
their reading order (top, then left), `toko-agent--column-gap' apart.
A row is at most as wide as the window at zoom 1, or as the nodes now
when they are wider.  The top left corner of the nodes stays, on the
grid of `toko-agent--grid'.  In a block, an edge to the column starts
at the right side of its card, and an edge to a plan card at the
bottom.  The nodes glide to their places, as one undo step, and the
view shows them.  Return the number of blocks."
  (interactive (list (and (cdr (rary-selected-nodes)) (rary-selected-nodes))))
  (let* ((tops (cl-remove-if (lambda (id) (or (rary-group-parent id)
                                              (eq (rary-node-kind (rary-node id)) 'caption)))
                             (or ids (mapcar #'rary-node-id (rary-nodes)))))
         (free (make-hash-table :test #'equal))
         (now (lambda (block) (mapcar (lambda (p) (let ((n (rary-node (car p))))
                                                    (list (car p) (rary-node-x n) (rary-node-y n))))
                                      block)))
         blocks sides places)
    (unless tops
      (user-error "No node to tidy"))
    (dolist (id tops)
      (if (or (rary-group-p id) (plist-get (rary-node-data (rary-node id)) :toko-stack))
          (let ((n (rary-node id)))
            (push (mapcar (lambda (m) (let ((mn (rary-node m)))
                                        (list m (- (rary-node-x mn) (rary-node-x n)) (- (rary-node-y mn) (rary-node-y n)))))
                          (cons id (and (rary-group-p id) (rary-group-members id t))))
                  blocks))
        (puthash id t free)))
    ;; The first cards of the conversations first, then the cards of a loop.
    (dolist (id (append (toko-agent--reading-order
                         (cl-remove-if (lambda (id)
                                         (cl-find-if (lambda (e) (and (equal (rary-edge-to e) id)
                                                                      (not (equal (rary-edge-from e) id))
                                                                      (gethash (rary-edge-from e) free)))
                                                     (rary-node-edges id)))
                                       tops))
                        (toko-agent--reading-order tops)))
      (when (gethash id free)
        (pcase-let ((`(,block . ,s) (toko-agent--tidy-block id free t)))
          (setq sides (append s sides))
          (push block blocks))))
    (pcase-let* ((`(,x0 ,y0 ,x1 ,_) (toko-agent--box (funcall now (apply #'append blocks))))
                 (ox (toko-agent--snap x0))
                 (x ox)
                 (y (toko-agent--snap y0))
                 (width (max (- x1 x0) (/ (or (rary--width) 0) rary--scale)))
                 (row 0))
      (dolist (block (cl-sort blocks #'toko-agent--read-before-p
                              :key (lambda (b) (take 2 (toko-agent--box (funcall now b))))))
        (pcase-let ((`(,bx ,by ,bx1 ,by1) (toko-agent--box block)))
          (when (and (> x ox) (> (+ x (- bx1 bx)) (+ ox width)))
            (setq x ox
                  y (toko-agent--snap (+ y row toko-agent--column-gap))
                  row 0))
          (pcase-dolist (`(,id ,px ,py) block)
            (push (list id (+ x (- px bx)) (+ y (- py by))) places))
          (setq x (toko-agent--snap (+ x (- bx1 bx) toko-agent--column-gap))
                row (max row (- by1 by))))))
    (toko-agent--glide places
                       (lambda ()
                         (pcase-dolist (`(,edge . ,side) sides)
                           (let ((data (rary-edge-data edge)))
                             (unless (equal side (plist-get data :from-side))
                               (rary-update-edge (rary-edge-id edge)
                                                 :data (plist-put (copy-sequence data) :from-side side)))))))
    (toko-agent--show-places places 1.25)
    (length blocks)))

(provide 'toko-tidy)
;;; toko-tidy.el ends here
