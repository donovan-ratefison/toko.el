;;; toko-delete-test.el --- Tests of the delete for good of toko  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  `toko-delete-cards' (D on a board)
;; deletes a card from the database, all boards and the library.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-stack)
(require 'toko-queue)
(require 'toko-ui)

(defun toko-delete-test--rows (table column value)
  "Return the number of rows of TABLE where COLUMN is VALUE."
  (caar (toko--select (format "SELECT count(*) FROM %s WHERE %s = ?" table column) (list value))))

(ert-deftest toko-delete-test-key ()
  "D deletes for good; the action is in More, after Remove from board."
  (should (eq (keymap-lookup toko-board-mode-map "D") #'toko-delete-card))
  (should (eq (car (cadr (memq (assq 'delete toko--actions) toko--actions))) 'toko-delete)))

(ert-deftest toko-delete-test-everywhere ()
  "The card leaves the database and the two boards; the other card stays.
The timer of a scheduled send of the card finds no row and does nothing."
  (toko-test--with-db
    (let* ((card (toko-card-create :title "Gone" :body "v1"))
           (other (toko-card-create :title "Stays"))
           (a (toko-test--open "A"))
           (b (toko-test--open "B"))
           node-a node-b other-node scheduled)
      (toko-card-update card :body "v2")
      (toko--exec "INSERT INTO threads (card, role, agent, created) VALUES (?, 'answer', 'pi', 1)"
                  (list card))
      (with-current-buffer a
        (setq node-a (toko-place-card card)
              other-node (toko-place-card other))
        (rary-add-edge node-a other-node)
        (toko-flush)
        (toko--exec "INSERT INTO scheduled (card, board, agent, context, clear, at)
                       VALUES (?, ?, 'pi', 'card', 0, ?)"
                    (list card toko--board (+ (float-time) 3600)))
        (setq scheduled (caar (toko--select "SELECT id FROM scheduled"))))
      (with-current-buffer b
        (setq node-b (toko-place-card card))
        (toko-flush))
      (puthash card '("later 18:00") toko--card-labels)
      (should (= (toko-delete-test--rows "history" "card" card) 1))
      (should (= (toko-delete-test--rows "edges" "src" node-a) 1))
      (should (equal (toko-delete-cards (list card)) (list card)))
      (should-not (toko-card card))
      (dolist (table '("placements" "history" "threads" "scheduled"))
        (should (= (toko-delete-test--rows table "card" card) 0)))
      (should (= (toko-delete-test--rows "edges" "src" node-a) 0))
      (should-not (gethash card toko--card-labels))
      (with-current-buffer a
        (should-not (rary-node node-a))
        (should-not (rary-edges))
        (should (equal (toko--node-card (rary-node other-node)) other)))
      (with-current-buffer b
        (should-not (rary-node node-b)))
      (should (toko-card other))
      (cl-letf (((symbol-function 'toko-queue--start)
                 (lambda (&rest _) (error "No send must start"))))
        (toko-queue--due (toko-queue--file) scheduled)))))

;;; Move to board

(ert-deftest toko-delete-test-move ()
  "M moves the cards to an open board and to a closed board.
The cards go at the right of the cards there; a card that the board
has keeps its place.  The nodes and their edges leave this board."
  (should (eq (keymap-lookup toko-board-mode-map "M") #'toko-move-to-board))
  (toko-test--with-db
    (let* ((one (toko-card-create :title "One"))
           (two (toko-card-create :title "Two"))
           (a (toko-test--open "A"))
           (b (toko-test--open "B"))
           (c (toko-board-create "C"))
           (b-board (buffer-local-value 'toko--board b))
           kept)
      (with-current-buffer b
        (setq kept (toko-place-card two))
        (rary-move-node kept 100 50)
        (toko-flush))
      (with-current-buffer a
        (let ((n1 (toko-place-card one))
              (n2 (toko-place-card two)))
          (rary-add-edge n1 n2)
          (toko-flush)
          (toko-move-to-board (list (rary-node n1) (rary-node n2)) b-board)
          (should-not (rary-nodes))
          (should-not (rary-edges))
          (should (= (toko-delete-test--rows "placements" "board" toko--board) 0))
          (should (= (toko-delete-test--rows "edges" "board" toko--board) 0))))
      (with-current-buffer b
        (let ((n1 (rary-node-id (toko--card-node one))))
          (should (= (rary-node-x (rary-node n1)) (+ 100 (rary-node-w (rary-node kept)) 80)))
          (should (= (rary-node-y (rary-node n1)) 50))
          (should (= (rary-node-x (rary-node kept)) 100))
          (should (equal (toko-card-boards one) (list b-board)))
          ;; A closed board gets a placement with a new node ID.
          (toko-move-to-board (list (rary-node n1)) c)
          (should (equal (toko-card-boards one) (list c)))
          (should (equal (toko--select "SELECT node, x, y FROM placements WHERE board = ?" (list c))
                         '(("n1" 0.0 0.0))))))
      (should (equal (toko-card-boards two) (list b-board)))
      (with-current-buffer (toko-open-board c)
        (should (equal (rary-node-title (toko--card-node one)) "One"))))))

(ert-deftest toko-delete-test-flush ()
  "A flush after the delete does not make the card again."
  (toko-test--with-db
    (with-current-buffer (toko-test--open "A")
      (let* ((card (toko-card-create :title "Gone"))
             (node (toko-place-card card))
             (other (toko-place-card (toko-card-create :title "Stays"))))
        (toko-flush)
        (rary-select (list node))
        (cl-letf (((symbol-function 'yes-or-no-p) #'always))
          (toko-delete-card))
        (rary-move-node other 300 300)
        (toko-flush)
        (toko--flush-all)
        (should-not (toko-card card))
        (should (= (toko-delete-test--rows "placements" "node" node) 0))))))

(ert-deftest toko-delete-test-undo ()
  "An undo after the delete does not make the card again."
  (toko-test--with-db
    (with-current-buffer (toko-test--open "A")
      (let* ((card (toko-card-create :title "Gone"))
             (node (toko-place-card card)))
        (toko-flush)
        (rary-select (list node))
        (toko-archive)
        (should (plist-get (toko-card card) :archived))
        (toko-delete-cards (list card))
        (ignore-errors (rary-undo))
        (toko--flush-all)
        (should-not (toko-card card))
        (should-not (rary-node node))))))

(ert-deftest toko-delete-test-busy ()
  "A card with a running or a queued send does not go."
  (toko-test--with-db
    (let ((card (toko-card-create :title "Busy")))
      (cl-letf (((symbol-function 'toko-agent-runs) (lambda () (list (list :card card)))))
        (should-error (toko-delete-cards (list card)) :type 'user-error))
      (should (toko-card card)))))

(ert-deftest toko-delete-test-no ()
  "With CONFIRM, the answer no deletes nothing."
  (toko-test--with-db
    (with-current-buffer (toko-test--open "A")
      (let* ((card (toko-card-create :title "Kept"))
             (node (toko-place-card card))
             prompt)
        (toko-flush)
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (p) (setq prompt p) nil)))
          (should-not (toko-delete-cards (list card) t)))
        (should (string-prefix-p "Delete 1 card for good?" prompt))
        (should (toko-card card))
        (should (rary-node node))
        (should (= (toko-delete-test--rows "placements" "card" card) 1))))))

(ert-deftest toko-delete-test-stack ()
  "A stack that loses a member shows its new count; at 1 card it goes."
  (toko-test--with-db
    (with-current-buffer (toko-test--open "A")
      (let* ((cards (mapcar (lambda (title) (toko-card-create :title title)) '("One" "Two" "Three")))
             (nodes (mapcar #'toko-place-card cards))
             stack)
        (cl-loop for node in nodes for x from 0 by 320
                 do (rary-move-node node x 0))
        (rary-add-edge (nth 0 nodes) (nth 1 nodes))
        (rary-add-edge (nth 1 nodes) (nth 2 nodes))
        (toko-flush)
        (setq stack (toko-stack-collapse (car nodes)))
        ;; A hidden member goes: 2 cards stay in the stack.
        (toko-delete-cards (list (nth 0 cards)))
        (should (equal (toko-stack-members stack) (cdr cards)))
        (should (= (plist-get (rary-node-data (rary-node (car (toko-stack--row stack)))) :count) 2))
        ;; The shown card goes: the stack of 1 card goes, its card shows.
        (toko-delete-cards (list (nth 2 cards)))
        (should-not (toko-stack--row stack))
        (should-not (toko--select "SELECT 1 FROM stack_members"))
        (should-not (cl-find-if (lambda (n) (plist-get (rary-node-data n) :toko-stack)) (rary-nodes)))
        (should (toko--card-node (nth 1 cards)))
        (should (equal (mapcar #'toko--node-card (rary-nodes)) (list (nth 1 cards))))))))

(provide 'toko-delete-test)
;;; toko-delete-test.el ends here
