;;; toko-stack-test.el --- Tests of the stacks of toko  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The tests use the macros of
;; toko-test.el: each test has a new database in a temporary directory.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-stack)
(require 'toko-library)
(require 'toko-api)

(defmacro toko-stack-test--with-db (&rest body)
  "Run BODY with a new database, then kill the list, editor and library buffers."
  (declare (indent 0) (debug t))
  `(toko-test--with-db
     (unwind-protect
         (progn ,@body)
       (dolist (b (buffer-list))
         (when (or (buffer-local-value 'toko-stack-edit-mode b)
                   (member (buffer-name b) '("*toko library*")))
           (let ((kill-buffer-query-functions nil))
             (kill-buffer b)))))))

(defconst toko-stack-test--titles
  '("Invoice export refactor" "Exporter split" "Add CSV streaming" "Notes perf"
    "Streaming added" "Review the streaming code" "Two issues found")
  "The titles of the cards of the chain, in chain order.")

(defun toko-stack-test--board ()
  "Open a board with a chain of 6 cards, a branch and a dashed edge.
The chain is 1 > 2 > 3 > 4 > 5 > 6, with the branch 3 > \"Notes perf\"
and a dashed edge from 4 to the card \"Billing roadmap Q4\".  The chain
is in the layout of Tidy chain: an expand moves no card.
Return (BUFFER NODES BILLING): NODES are the node IDs in chain order."
  (let ((buf (toko-test--open "Chain")))
    (with-current-buffer buf
      (let* ((places '((0 0) (320 0) (640 0) (640 240) (960 0) (1280 0) (1600 0)))
             (nodes (cl-loop for title in toko-stack-test--titles
                             for (x y) in places for i from 0
                             collect (let* ((card (toko-card-create :title title :body "Text."))
                                            (id (toko-place-card card)))
                                       (toko--exec "UPDATE cards SET created = ? WHERE id = ?"
                                                   (list (+ 1000.0 i) card))
                                       (rary-move-node id x y)
                                       id)))
             (billing (toko-place-card (toko-card-create :title "Billing roadmap Q4"))))
        (rary-move-node billing 960 400)
        (pcase-let ((`(,n1 ,n2 ,n3 ,np ,n4 ,n5 ,n6) nodes))
          (dolist (pair (list (cons n1 n2) (cons n2 n3) (cons n3 n4) (cons n3 np)
                              (cons n4 n5) (cons n5 n6)))
            (rary-add-edge (car pair) (cdr pair)))
          (rary-add-edge n4 billing :kind 'dashed))
        (pcase-dolist (`(,id ,x ,y) (toko-agent--chain-places nodes))
          (rary-move-node id x y))
        (toko-flush)
        (list buf nodes billing)))))

(defun toko-stack-test--card (node)
  "Return the card of NODE, a node ID of the current board."
  (toko--node-card (rary-node node)))

(defun toko-stack-test--face ()
  "Return the stack node of the current board, or nil."
  (cl-find-if (lambda (n) (plist-get (rary-node-data n) :toko-stack)) (rary-nodes)))

(defun toko-stack-test--at (node x y)
  "Return non-nil when the node struct NODE is at X, Y."
  (and (= (rary-node-x node) x) (= (rary-node-y node) y)))

(defun toko-stack-test--item (menu key)
  "Return the menu item (menu-item NAME COMMAND ...) of KEY in MENU."
  (cdr (assq key (cdr menu))))

(defun toko-stack-test--placements ()
  "Return all placements of the database, sorted by node."
  (toko--select "SELECT node, card, x, y, w, h, data FROM placements ORDER BY node"))

(defun toko-stack-test--edges ()
  "Return the sorted (ID FROM TO KIND) of the edges of the current board."
  (sort (mapcar (lambda (e) (list (rary-edge-id e) (rary-edge-from e) (rary-edge-to e)
                                  (rary-edge-kind e)))
                (rary-edges))
        (lambda (a b) (string< (car a) (car b)))))

(ert-deftest toko-stack-test-chain ()
  "The chain is the same from the 1st and the 6th card; a dashed edge does not count."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,billing) (toko-stack-test--board)))
      (with-current-buffer buf
        (should (equal (toko-stack-chain (car nodes)) nodes))
        (should (equal (toko-stack-chain (nth 6 nodes)) nodes))
        (should (equal (toko-stack-chain (nth 3 nodes)) nodes))
        (should-not (member billing (toko-stack-chain (car nodes))))
        (should (equal (toko-stack-chain billing) (list billing)))
        ;; The menu item and the action bar button.
        (let ((item (toko-stack-test--item
                     (lookup-key (rary-context-menu (list 'node (nth 5 nodes)) 0 0) [toko-menu-arrange])
                     'toko-stack-collapse)))
          (should (equal (nth 1 item) "Collapse chain (7 cards)")))
        (should (equal (mapcar (lambda (b) (plist-get b :key)) (rary-actions--buttons (rary-node (car nodes))))
                       '(edit toko-send toko-copy-text toko-stack-collapse toko-format toko-more)))
        (should-not (memq 'toko-stack-collapse
                          (mapcar (lambda (b) (plist-get b :key)) (rary-actions--buttons (rary-node billing)))))
        (should (eq (lookup-key toko-board-mode-map "K") #'toko-stack-collapse))))))

(ert-deftest toko-stack-test-show-modes ()
  "Show: Last, First and None."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,_) (toko-stack-test--board)))
      (with-current-buffer buf
        (rary-select (list (nth 2 nodes)))
        (let* ((cards (mapcar #'toko-stack-test--card nodes))
               (id (call-interactively #'toko-stack-collapse))
               (face (toko-stack-test--face))
               (last (rary-node (nth 6 nodes))))
          ;; Last: the stack at the place of the first card, the last card at its right.
          (should (toko-stack-test--at face 0 0))
          (should (equal (rary-node-title face) "Invoice export refactor"))
          (should (string-match-p "\\`You · " (rary-node-text face)))
          (should (equal (rary-node-style face) '(:stack 7 :mark badge :label "7 cards")))
          (should last)
          (should (> (rary-node-x last) (+ (rary-node-x face) (rary-node-w face))))
          (should (< (abs (- (rary-node-y last) (rary-node-y face))) 1))
          (dolist (n (butlast nodes))
            (should-not (rary-node n)))
          (should (equal (toko-stack-members id) cards))
          ;; The hidden cards keep their placements, with a flag.
          (should (= (caar (toko--select "SELECT count(*) FROM placements")) 8))
          (should (= (caar (toko--select "SELECT count(*) FROM placements
                                            WHERE json_extract(data, '$.stack') = ?" (list id)))
                     6))
          ;; First: the first card at its place, the stack at its right.
          (toko-stack-set-show id 'first)
          (let ((face (toko-stack-test--face))
                (first (rary-node (car nodes))))
            (should (toko-stack-test--at first 0 0))
            (should (> (rary-node-x face) (+ (rary-node-x first) (rary-node-w first))))
            (should-not (rary-node (nth 6 nodes)))
            (should (equal (toko-stack--shown id) (toko--node-card first))))
          ;; None: only the stack, at the place of the first card.
          (toko-stack-set-show id 'none)
          (let ((face (toko-stack-test--face)))
            (should (toko-stack-test--at face 0 0))
            (dolist (n nodes)
              (should-not (rary-node n))))
          (should (equal (nth 1 (toko-stack--row id)) "none")))))))

(ert-deftest toko-stack-test-edges-and-expand ()
  "Edges go from the stack; expand and undo restore all edges and places."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,billing) (toko-stack-test--board)))
      (with-current-buffer buf
        (let* ((placements (toko-stack-test--placements))
               (edges (toko-stack-test--edges))
               (db-edges (toko--select "SELECT * FROM edges ORDER BY id"))
               (cards (mapcar #'toko-stack-test--card nodes))
               (id (toko-stack-collapse (car nodes)))
               (face (rary-node-id (toko-stack-test--face))))
          ;; The edge from the 5th card to the shown card comes from the stack.
          (should (cl-find-if (lambda (e) (and (equal (rary-edge-from e) face)
                                               (equal (rary-edge-to e) (nth 6 nodes))
                                               (eq (rary-edge-kind e) 'arrow)))
                              (rary-edges)))
          ;; The dashed edge from the 4th card comes from the stack too.
          (should (cl-find-if (lambda (e) (and (equal (rary-edge-from e) face)
                                               (equal (rary-edge-to e) billing)
                                               (eq (rary-edge-kind e) 'dashed)))
                              (rary-edges)))
          (should (= (length (rary-edges)) 2))
          (toko-flush)
          (should (equal (toko--select "SELECT * FROM edges ORDER BY id") db-edges))
          ;; Expand: all edges and places as before.
          (toko-stack-expand id)
          (should (equal (toko-stack-test--edges) edges))
          (should (equal (toko-stack-test--placements) placements))
          (should-not (toko-stack-test--face))
          (should-not (toko--select "SELECT * FROM stacks"))
          (should-not (toko--select "SELECT * FROM stack_members"))
          ;; Undo collapses again, undo again expands: each is one step.
          (rary-undo)
          (should (toko-stack-test--face))
          (should-not (rary-node (car nodes)))
          (rary-undo)
          (should-not (toko-stack-test--face))
          (should (equal (toko-stack-test--edges) edges))
          (should (equal (toko-stack-test--placements) placements))
          (rary-redo)
          (should (equal (plist-get (rary-node-data (toko-stack-test--face)) :count) 7))
          (should (equal (toko-stack-members id) cards)))))))

(ert-deftest toko-stack-test-reload ()
  "A board that opens again shows its stack collapsed, with the same cards and Show."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,_) (toko-stack-test--board)))
      (let* ((board (buffer-local-value 'toko--board buf))
             (cards (with-current-buffer buf (mapcar #'toko-stack-test--card nodes)))
             (id (with-current-buffer buf
                   (prog1 (toko-stack-collapse (car nodes))
                     (toko-stack-set-show (toko-stack-of (car cards)) 'first))))
             place)
        (with-current-buffer buf
          (let ((face (toko-stack-test--face)))
            (setq place (list (rary-node-x face) (rary-node-y face)))))
        (kill-buffer buf)
        (with-current-buffer (toko-board-buffer board)
          (let ((face (toko-stack-test--face)))
            (should face)
            (should (equal (plist-get (rary-node-data face) :toko-stack) id))
            (should (apply #'toko-stack-test--at face place))
            (should (equal (rary-node-style face) '(:stack 7 :mark badge :label "7 cards")))
            (should (equal (toko-stack-members id) cards))
            (should (equal (nth 1 (toko-stack--row id)) "first"))
            (should (rary-node (car nodes)))
            (dolist (n (cdr nodes))
              (should-not (rary-node n)))
            ;; The edge from the first card to the 2nd shows from the card to the stack.
            (should (cl-find-if (lambda (e) (and (equal (rary-edge-from e) (car nodes))
                                                 (equal (rary-edge-to e) (rary-node-id face))))
                                (rary-edges)))))))))

(ert-deftest toko-stack-test-growth ()
  "An answer and a Reply to the shown card join the stack and become the shown card."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,_) (toko-stack-test--board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((id (toko-stack-collapse (car nodes)))
                 (six (rary-node (nth 6 nodes)))
                 (place (list (rary-node-x six) (rary-node-y six)))
                 (answer (toko-test--send (nth 6 nodes)))
                 (anode (rary-node-id (toko--card-node answer)))
                 (face (toko-stack-test--face)))
            (should (equal (car (last (toko-stack-members id))) answer))
            (should (= (length (toko-stack-members id)) 8))
            (should (equal (plist-get (rary-node-style face) :label) "8 cards"))
            (should (string-match-p "\\`fake · " (rary-node-text face)))
            (should-not (rary-node (nth 6 nodes)))
            (should (apply #'toko-stack-test--at (rary-node anode) place))
            ;; The threads do not change: Whole chain still follows the thread.
            (should (equal (toko-thread-chain answer)
                           (list (toko-stack-test--card-of-title "Two issues found") answer)))
            ;; A Reply to the shown answer joins too.
            (let* ((reply (cl-letf (((symbol-function 'rary-text-edit) #'ignore))
                            (toko-agent-reply anode)))
                   (rcard (toko--node-card (rary-node reply))))
              (should (equal (car (last (toko-stack-members id))) rcard))
              (should (equal (plist-get (rary-node-style (toko-stack-test--face)) :label) "9 cards"))
              (should-not (rary-node anode))
              (should (equal (toko-thread-chain rcard)
                             (list (toko-stack-test--card-of-title "Two issues found") answer rcard)))
              (should (string-match-p "## Answer (fake)"
                                      (toko-agent-context-prompt rcard 'chain))))
            ;; In Show: First, a new card stays out of the stack.
            (toko-stack-set-show id 'first)
            (let* ((first (car nodes))
                   (a2 (toko-test--send first)))
              (should (toko--card-node a2))
              (should-not (toko-stack-of a2))
              (should (= (length (toko-stack-members id)) 9)))))))))

(defun toko-stack-test--card-of-title (title)
  "Return the card with TITLE."
  (caar (toko--select "SELECT id FROM cards WHERE title = ?" (list title))))

(ert-deftest toko-stack-test-archive-all ()
  "Archive all archives the cards and removes the stack; one undo brings all back."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,billing) (toko-stack-test--board)))
      (with-current-buffer buf
        (let* ((cards (mapcar #'toko-stack-test--card nodes))
               (id (toko-stack-collapse (car nodes))))
          (should (lookup-key (rary-context-menu (list 'node id) 0 0) [toko-stack-archive]))
          (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
            (toko-stack-archive-all id t))
          (dolist (c cards)
            (should (plist-get (toko-card c) :archived))
            (should-not (toko--card-node c)))
          (should-not (toko-stack-test--face))
          (should-not (toko--select "SELECT * FROM stacks"))
          (should (rary-node billing))
          ;; The archived cards keep their placements.
          (should (= (caar (toko--select "SELECT count(*) FROM placements")) 8))
          ;; One undo: the cards, the stack and the placements come back.
          (rary-undo)
          (dolist (c cards)
            (should-not (plist-get (toko-card c) :archived)))
          (should (toko-stack-test--face))
          (should (equal (toko-stack-members id) cards))
          (should (rary-node (nth 6 nodes)))
          (should-not (rary-node (car nodes)))
          (toko-flush)
          (should (= (caar (toko--select "SELECT count(*) FROM placements")) 8))
          (should (= (caar (toko--select "SELECT count(*) FROM edges")) 7)))))))

(ert-deftest toko-stack-test-menu-and-bar ()
  "The context menu and the action bar of a stack node."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,_) (toko-stack-test--board)))
      (with-current-buffer buf
        (let* ((id (toko-stack-collapse (car nodes)))
               (face (car (toko-stack--row id)))
               (menu (rary-context-menu (list 'node face) 0 0))
               (shows (nth 2 (toko-stack-test--item menu 'toko-stack-show)))
               (buttons (rary-actions--buttons (rary-node face))))
          (should (equal (mapcar (lambda (k) (nth 1 (toko-stack-test--item menu k)))
                                 '(toko-stack-expand toko-stack-show toko-stack-list toko-stack-thread
                                   toko-stack-archive toko-stack-delete))
                         '("Expand" "Show" "List cards" "Open thread" "Archive all (7 cards)..." "Delete")))
          (should (equal (plist-get (nthcdr 3 (toko-stack-test--item menu 'toko-stack-expand)) :keys) "RET"))
          (should (equal (plist-get (nthcdr 3 (toko-stack-test--item shows 'last)) :button) '(:radio . t)))
          (should (equal (plist-get (nthcdr 3 (toko-stack-test--item shows 'none)) :button) '(:radio . nil)))
          (funcall (nth 2 (toko-stack-test--item shows 'first)))
          (should (equal (nth 1 (toko-stack--row id)) "first"))
          (should (equal (mapcar (lambda (b) (plist-get b :key)) buttons)
                         '(toko-stack-expand toko-stack-list toko-stack-delete)))
          (should (cl-every (lambda (b) (file-exists-p (plist-get b :icon))) buttons))
          (funcall (plist-get (car buttons) :run) face)
          (should-not (toko-stack-test--face)))))))

(ert-deftest toko-stack-test-delete-stack ()
  "A delete of the stack node shows the cards again and deletes no card."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,_) (toko-stack-test--board)))
      (with-current-buffer buf
        (let ((placements (toko-stack-test--placements))
              (id (toko-stack-collapse (car nodes))))
          (rary-select (list id))
          (rary-delete-selection)
          (should-not (toko-stack-test--face))
          (dolist (n nodes)
            (should (rary-node n)))
          (toko-flush)
          (should (= (caar (toko--select "SELECT count(*) FROM cards")) 8))
          (should (equal (toko-stack-test--placements) placements))
          ;; The menu item Delete does the same.
          (let ((id (toko-stack-collapse (car nodes))))
            (funcall (nth 2 (toko-stack-test--item (rary-context-menu (list 'node id) 0 0)
                                                   'toko-stack-delete)))
            (should-not (toko-stack-test--face))
            (should (= (caar (toko--select "SELECT count(*) FROM cards")) 8)))
          ;; RET (and a double click) on the stack expands it.
          (let ((id (toko-stack-collapse (car nodes))))
            (rary-select (list id))
            (rary-activate)
            (should-not (toko-stack-test--face))
            (should (rary-node (car nodes)))))))))

(ert-deftest toko-stack-test-library ()
  "The library marks a hidden card; RET and toko-find show the stack and open the editor."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,_) (toko-stack-test--board)))
      (let* ((card (with-current-buffer buf (toko-stack-test--card (nth 1 nodes))))
             (id (with-current-buffer buf (toko-stack-collapse (car nodes)))))
        (with-current-buffer (toko-library)
          (should (string-prefix-p "In stack Chain · "
                                   (plist-get (cl-find card (toko-test--library-rows)
                                                       :key (lambda (r) (plist-get r :value)) :test #'equal)
                                              :detail)))
          (rary-panel--set 'card card)
          (should (equal (toko-test--library-button 'place) "Show"))
          (rary-panel--press 'place))
        (with-current-buffer buf
          (should (equal (rary-selected-nodes) (list id)))
          (should-not (rary-node (nth 1 nodes)))
          (should (toko-stack-test--face)))
        (let ((editor (get-buffer "*toko card: Exporter split*")))
          (should editor)
          (with-current-buffer editor
            (should toko-stack-edit-mode)
            (should (equal (buffer-string) "Text."))
            (erase-buffer)
            (insert "New text.")
            (toko-stack-edit-save)))
        (should (equal (plist-get (toko-card card) :body) "New text."))
        (should-not (get-buffer "*toko card: Exporter split*"))
        ;; toko-find does the same, and nothing new goes on the board.
        (with-current-buffer buf
          (rary-select nil))
        (toko-find card)
        (with-current-buffer buf
          (should (equal (rary-selected-nodes) (list id)))
          (toko-flush)
          (should (= (caar (toko--select "SELECT count(*) FROM placements")) 8))
          (should (= (caar (toko--select "SELECT count(*) FROM cards")) 8)))
        (should (get-buffer "*toko card: Exporter split*"))))))

(ert-deftest toko-stack-test-move ()
  "A move of the stack moves the shown card by the same delta, as one undo step."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,_) (toko-stack-test--board)))
      (with-current-buffer buf
        (let* ((id (toko-stack-collapse (car nodes)))
               (face (rary-node id))
               (shown (rary-node (nth 6 nodes)))
               (before (list (rary-node-x face) (rary-node-x shown))))
          (rary-select (list id))
          (rary-nudge 'right)
          (should (= (rary-node-x (rary-node id)) (+ 10 (nth 0 before))))
          (should (= (rary-node-x (rary-node (nth 6 nodes))) (+ 10 (nth 1 before))))
          (should (= (nth 2 (toko-stack--row id)) (+ 10 (car before))))
          (rary-undo)
          (should (= (rary-node-x (rary-node id)) (nth 0 before)))
          (should (= (rary-node-x (rary-node (nth 6 nodes))) (nth 1 before)))
          (should (= (nth 2 (toko-stack--row id)) (car before))))))))

(ert-deftest toko-stack-test-list-and-leave ()
  "The list of a stack; a card that leaves the board leaves its stack."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,_) (toko-stack-test--board)))
      (with-current-buffer buf
        (let* ((id (toko-stack-collapse (car nodes)))
               (rows (progn (toko-stack-list id)
                            (plist-get (car (plist-get (car (plist-get (rary-panel) :sections)) :items))
                                       :rows))))
          (rary-hide-panel)
          (should (= (length rows) 7))
          (should (equal (plist-get (car (last rows)) :badge) "Shown"))
          (should (string-match-p "\\`1 · You · " (plist-get (car rows) :detail)))
          ;; The shown card leaves the board: the 5th card is the new shown card.
          (rary-delete-node (nth 6 nodes))
          (toko-flush)
          (should (= (length (toko-stack-members id)) 6))
          (should (rary-node (nth 5 nodes)))
          (should (equal (plist-get (rary-node-style (rary-node id)) :label) "6 cards"))
          ;; Down to one card: the stack goes, the last card shows.
          (dolist (n (reverse (butlast (cdr nodes))))
            (rary-delete-node n)
            (toko-flush))
          (should-not (toko-stack-test--face))
          (should-not (toko--select "SELECT * FROM stacks"))
          (should (rary-node (car nodes)))
          (should-not (toko--select "SELECT * FROM placements WHERE data LIKE '%stack%'")))))))

(defun toko-stack-test--db-edge (id)
  "Return (SRC DST) of the edge ID in the database, or nil."
  (car (toko--select "SELECT src, dst FROM edges WHERE id = ?" (list id))))

(defun toko-stack-test--ends (id)
  "Return (FROM TO) of the edge ID on the board, or nil."
  (when-let* ((e (rary-edge id)))
    (list (rary-edge-from e) (rary-edge-to e))))

(ert-deftest toko-stack-test-edge-to-stack ()
  "An arrow to or from a stack node goes to the last hidden card.
It shows on the stack, survives an expand and a reload, and undo removes it."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,billing) (toko-stack-test--board)))
      (let ((board (buffer-local-value 'toko--board buf))
            (hidden (nth 5 nodes))
            id to from next)
        (with-current-buffer buf
          ;; Show: Last hides the first 6 cards: the 6th node is the last hidden one.
          (setq id (toko-stack-collapse (car nodes))
                next (toko-place-card (toko-card-create :title "Next step"))
                to (rary-add-edge billing id)
                from (rary-add-edge id next))
          (toko-flush)
          (should (equal (toko-stack-test--db-edge to) (list billing hidden)))
          (should (equal (toko-stack-test--db-edge from) (list hidden next)))
          ;; Expand: the arrows go to the card.
          (toko-stack-expand id)
          (should (equal (toko-stack-test--ends to) (list billing hidden)))
          (should (equal (toko-stack-test--ends from) (list hidden next)))
          ;; Undo collapses again: the arrows show on the stack, with their IDs.
          (rary-undo)
          (should (equal (toko-stack-test--ends to) (list billing id)))
          ;; A label on the arrow keeps its hidden end in the database.
          (rary-update-edge to :label "see")
          (toko-flush)
          (should (equal (toko-stack-test--db-edge to) (list billing hidden)))
          (should (equal (caar (toko--select "SELECT data FROM edges WHERE id = ?" (list to))) nil))
          (rary-undo)
          ;; Undo the second arrow, then the first: they leave the database.
          (rary-undo)
          (should-not (rary-edge from))
          (rary-undo)
          (should-not (rary-edge to))
          (toko-flush)
          (should-not (toko-stack-test--db-edge to))
          (should-not (toko-stack-test--db-edge from))
          (rary-redo)
          (toko-flush)
          (should (equal (toko-stack-test--db-edge to) (list billing hidden))))
        ;; A reload shows the arrow on the stack; an expand puts it on the card.
        (kill-buffer buf)
        (with-current-buffer (toko-board-buffer board)
          (should (equal (toko-stack-test--ends to) (list billing id)))
          (toko-stack-expand id)
          (should (equal (toko-stack-test--ends to) (list billing hidden)))
          (toko-flush)
          (should (equal (toko-stack-test--db-edge to) (list billing hidden))))))))

(ert-deftest toko-stack-test-delete-stack-edge ()
  "A delete of an edge that shows on a stack deletes it from the database."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,billing) (toko-stack-test--board)))
      (with-current-buffer buf
        (let* ((id (toko-stack-collapse (car nodes)))
               (dashed (cl-find-if (lambda (e) (equal (rary-edge-to e) billing)) (rary-edges))))
          (should (equal (rary-edge-from dashed) id))
          (rary-delete-edge (rary-edge-id dashed))
          (toko-flush)
          (should-not (toko-stack-test--db-edge (rary-edge-id dashed)))
          (toko-stack-expand id)
          (should-not (rary-edge (rary-edge-id dashed))))))))

(defun toko-stack-test--overlaps ()
  "Return the pairs of node IDs of the board whose boxes overlap."
  (let ((nodes (rary-nodes)) out)
    (while nodes
      (let ((a (pop nodes)))
        (dolist (b nodes)
          (when (and (< (rary-node-x a) (+ (rary-node-x b) (rary-node-w b)))
                     (< (rary-node-x b) (+ (rary-node-x a) (rary-node-w a)))
                     (< (rary-node-y a) (+ (rary-node-y b) (rary-node-h b)))
                     (< (rary-node-y b) (+ (rary-node-y a) (rary-node-h a))))
            (push (list (rary-node-id a) (rary-node-id b)) out)))))
    out))

(ert-deftest toko-stack-test-expand-node-in-the-way ()
  "Expand puts the chain in its layout; a node in the way stays, the cards go lower.
The board opens again first: a new card does not take the node ID of a
hidden card.  One undo brings the stack back, a redo expands it again."
  (toko-stack-test--with-db
    (pcase-let* ((`(,buf ,nodes ,_) (toko-stack-test--board))
                 (board (buffer-local-value 'toko--board buf))
                 (place (with-current-buffer buf
                          (let ((n (rary-node (nth 2 nodes)))) (list (rary-node-x n) (rary-node-y n)))))
                 (id (with-current-buffer buf (toko-stack-collapse (car nodes)))))
      (kill-buffer buf)
      (with-current-buffer (toko-board-buffer board)
        (let ((new (toko-place-card (toko-card-create :title "New card"))))
          ;; The new card takes the place of the 3rd card.
          (apply #'rary-move-node new place)
          (toko-flush)
          (should-not (member new nodes))
          (toko-stack-expand id)
          (should-not (toko-stack-test--face))
          (should (apply #'toko-stack-test--at (rary-node new) place))
          (should (toko-stack-test--at (rary-node (car nodes)) 0 0))
          (should (toko-stack-test--column-p nodes))
          (should-not (toko-stack-test--overlaps))
          (toko-flush)
          (dolist (n nodes)
            (should (apply #'toko-stack-test--at (rary-node n)
                           (car (toko--select "SELECT x, y FROM placements WHERE node = ?" (list n))))))
          (rary-undo)
          (should (toko-stack-test--face))
          (should-not (rary-node (nth 1 nodes)))
          (should (rary-node new))
          (rary-redo)
          (should-not (toko-stack-test--face))
          (should-not (toko-stack-test--overlaps)))))))

(defun toko-stack-test--nodes ()
  "Return the sorted (ID X Y) of the nodes of the current board."
  (sort (mapcar (lambda (n) (list (rary-node-id n) (float (rary-node-x n)) (float (rary-node-y n))))
                (rary-nodes))
        (lambda (a b) (string< (car a) (car b)))))

(defun toko-stack-test--column-p (nodes)
  "Return non-nil when NODES (node IDs) have the layout of Tidy chain.
The other nodes are in a column at the right of the first node, at its
top, in their order."
  (let* ((root (rary-node (car nodes)))
         (x (toko-agent--snap (+ (rary-node-x root) (rary-node-w root) toko-agent--column-gap)
                              (rary-node-x root)))
         (y (rary-node-y root)))
    (cl-every (lambda (id)
                (let ((n (rary-node id)))
                  (prog1 (and (= (rary-node-x n) x) (>= (rary-node-y n) y))
                    (setq y (+ (rary-node-y n) (rary-node-h n) toko-agent--row-gap)))))
              (cdr nodes))))

(ert-deftest toko-stack-test-expand-overlap ()
  "Expand puts a chain whose cards overlap in the layout of Tidy chain.
The shown card covered the first card: no matter.  One undo collapses
the stack as before, a redo expands it in the same layout."
  (toko-stack-test--with-db
    (with-current-buffer (toko-test--open "Overlap")
      (let ((nodes (cl-loop for title in '("Question" "Answer" "Reply")
                            for (x y) in '((0 0) (40 30) (800 0))
                            collect (let ((id (toko-place-card (toko-card-create :title title :body "Text."))))
                                      (rary-move-node id x y)
                                      id))))
        (rary-add-edge (nth 0 nodes) (nth 1 nodes))
        (rary-add-edge (nth 1 nodes) (nth 2 nodes))
        (toko-flush)
        (let* ((id (toko-stack-collapse (car nodes)))
               (before (toko-stack-test--nodes)))
          (toko-stack-expand id t)
          (should-not (toko-stack-test--face))
          (should-not (toko-stack-test--overlaps))
          (should (toko-stack-test--at (rary-node (car nodes)) 0 0))
          (should (toko-stack-test--column-p nodes))
          (toko-flush)
          (let ((layout (toko-stack-test--placements)))
            (rary-undo)
            (should (toko-stack-test--face))
            (should-not (rary-node (car nodes)))
            (should (equal (toko-stack-test--nodes) before))
            (rary-redo)
            (should-not (toko-stack-test--face))
            (toko-flush)
            (should (equal (toko-stack-test--placements) layout))))))))

(defun toko-stack-test--diagonal ()
  "Add a chain of 3 cards in a diagonal, without overlap, to the current board.
The stack of the chain comes after the cards.  Return the node IDs in
chain order."
  (let ((nodes (cl-loop for title in '("Question" "Answer" "Reply")
                        for (x y) in '((0 0) (600 500) (1200 1000))
                        collect (let ((id (toko-place-card (toko-card-create :title title :body "Text."))))
                                  (rary-move-node id x y)
                                  id))))
    (rary-add-edge (nth 0 nodes) (nth 1 nodes))
    (rary-add-edge (nth 1 nodes) (nth 2 nodes))
    (toko-flush)
    nodes))

(ert-deftest toko-stack-test-expand-one-undo ()
  "Expand puts the first card at the place of the stack, the others in the column.
The chain is not in the layout and the user moved the stack.  Expand is
one undo step: one undo collapses the stack as before, one redo expands
it in the same layout."
  (toko-stack-test--with-db
    (with-current-buffer (toko-test--open "Diagonal")
      (let* ((nodes (toko-stack-test--diagonal))
             (cards (mapcar #'toko-stack-test--card nodes))
             (id (toko-stack-collapse (car nodes))))
        ;; The user moves the stack: its shown card goes with it.
        (rary-select (list id))
        (rary-nudge 'right)
        (toko-flush)
        (let ((collapsed (toko-stack-test--nodes)))
          (toko-stack-expand id t)
          (should (toko-stack-test--at (rary-node (car nodes)) 10 0))
          (should (toko-stack-test--column-p nodes))
          (should-not (toko-stack-test--overlaps))
          (toko-flush)
          (let ((layout (toko-stack-test--placements)))
            (rary-undo)
            (toko-stack-test--collapsed id cards)
            (should (equal (toko-stack-test--nodes) collapsed))
            (rary-redo)
            (should-not (toko-stack-test--face))
            (toko-flush)
            (should (equal (toko-stack-test--placements) layout))))))))

(ert-deftest toko-stack-test-expand-wrong-order ()
  "Expand puts a column whose cards are not in chain order in chain order."
  (toko-stack-test--with-db
    (with-current-buffer (toko-test--open "Order")
      (let ((nodes (toko-stack-test--diagonal)))
        (toko-tidy-chain (car nodes))
        (rary-stop-animation 'toko-tidy t)
        ;; The answer goes under the reply.
        (rary-move-node (nth 1 nodes) (rary-node-x (rary-node (nth 1 nodes))) 2000)
        (toko-flush)
        (toko-stack-expand (toko-stack-collapse (car nodes)) t)
        (should (toko-stack-test--column-p nodes))
        (should (< (rary-node-y (rary-node (nth 1 nodes))) (rary-node-y (rary-node (nth 2 nodes)))))))))

(ert-deftest toko-stack-test-expand-keeps-layout ()
  "After Tidy chain, collapse and Expand move no card.  One undo collapses the stack."
  (toko-stack-test--with-db
    (with-current-buffer (toko-test--open "Tidy")
      (let ((nodes (toko-stack-test--diagonal)))
        (toko-tidy-chain (car nodes))
        (rary-stop-animation 'toko-tidy t)
        (toko-flush)
        (let* ((cards (mapcar #'toko-stack-test--card nodes))
               (placements (toko-stack-test--placements))
               (id (toko-stack-collapse (car nodes))))
          (toko-stack-expand id t)
          (toko-flush)
          (should (equal (toko-stack-test--placements) placements))
          (rary-undo)
          (toko-stack-test--collapsed id cards))))))

;;; One layout: Tidy chain, Tidy board, Expand, Delete and the plan cards

(defun toko-stack-test--cards (specs)
  "Add a card for each (TITLE X Y) of SPECS to the current board.
Return their nodes."
  (cl-loop for (title x y) in specs
           collect (let ((id (toko-place-card (toko-card-create :title title :body "Text."))))
                     (rary-move-node id x y)
                     id)))

(ert-deftest toko-stack-test-tidy-board-expand ()
  "After Tidy board, collapse and Expand move no card, also a branch and a plan card."
  (toko-stack-test--with-db
    (with-current-buffer (toko-test--open "Board")
      (let ((rary-animate nil))
        (pcase-let ((`(,q ,a1 ,a2 ,r ,p ,pa)
                     (toko-stack-test--cards '(("Q" 37 13) ("A1" 900 400) ("A2" 500 900) ("R" 100 700)
                                               ("Plan" 50 1500) ("Plan answer" 700 1800)))))
          (rary-add-edge q a1)
          (rary-add-edge q a2)
          (rary-add-edge a1 r)
          (rary-add-edge q p :label "plan")
          (rary-add-edge p pa)
          (toko-tidy-board)
          (toko-flush)
          (should (= (rary-node-x (rary-node p)) (rary-node-x (rary-node q))))
          (let ((placements (toko-stack-test--placements)))
            (toko-stack-expand (toko-stack-collapse q))
            (toko-flush)
            (should (equal (toko-stack-test--placements) placements))))))))

(ert-deftest toko-stack-test-plan-card-expand ()
  "A plan card of card-add has its place of the layout: collapse and Expand do not move it."
  (toko-stack-test--with-db
    (pcase-let* ((`(,buf ,q) (toko-test--agent-board))
                 (from (with-current-buffer buf (toko--node-card (rary-node q)))))
      (with-current-buffer buf
        (rary-add-edge q (car (toko-stack-test--cards '(("Answer" 500 37))))))
      (let* ((plans (list (toko-api "card-add" from from "Step 1" "Body one." "")
                          (toko-api "card-add" from from "Step 2" "" "")))
             (place (lambda () (mapcar (lambda (c) (let ((n (toko--card-node c)))
                                                     (list (rary-node-x n) (rary-node-y n))))
                                       plans))))
        (with-current-buffer buf
          (let ((before (funcall place)))
            (should (= (caar before) (rary-node-x (rary-node q))))
            (toko-stack-expand (toko-stack-collapse q))
            (should (equal (funcall place) before))))))))

(ert-deftest toko-stack-test-group-layout ()
  "Tidy chain and Expand keep a chain in its group: the frame is not in the way."
  (toko-stack-test--with-db
    (with-current-buffer (toko-test--open "Group")
      (let* ((nodes (toko-stack-test--cards '(("Question" 0 0) ("Answer" 600 300) ("Reply" 600 500))))
             (group (progn (rary-add-edge (nth 0 nodes) (nth 1 nodes))
                           (rary-add-edge (nth 1 nodes) (nth 2 nodes))
                           (rary-group nodes)))
             (inside (lambda ()
                       (pcase-let ((`(,gx ,gy ,gr ,gb) (toko-test--box group)))
                         (cl-every (lambda (id)
                                     (pcase-let ((`(,x ,y ,r ,b) (toko-test--box id)))
                                       (and (<= gx x) (<= gy y) (<= r gr) (<= b gb))))
                                   nodes)))))
        (toko-tidy-chain (car nodes))
        (rary-stop-animation 'toko-tidy t)
        (should (toko-stack-test--column-p nodes))
        (should (funcall inside))
        (toko-flush)
        (let ((placements (toko-stack-test--placements)))
          (toko-stack-expand (toko-stack-collapse (car nodes)))
          (should (funcall inside))
          (toko-flush)
          (should (equal (toko-stack-test--placements) placements)))))))

(ert-deftest toko-stack-test-delete-layout ()
  "Delete on a stack puts its cards in the layout of Tidy chain."
  (toko-stack-test--with-db
    (with-current-buffer (toko-test--open "Delete")
      (let* ((nodes (toko-stack-test--diagonal))
             (id (toko-stack-collapse (car nodes))))
        (rary-select (list id))
        (rary-delete-selection)
        (should-not (toko-stack-test--face))
        (should (toko-stack-test--at (rary-node (car nodes)) 0 0))
        (should (toko-stack-test--column-p nodes))))))

(ert-deftest toko-stack-test-old-stack-home ()
  "A placement of an old version with :stack-home expands without error.
The key goes away when the node is saved."
  (toko-stack-test--with-db
    (pcase-let* ((`(,buf ,nodes ,_) (toko-stack-test--board))
                 (board (buffer-local-value 'toko--board buf))
                 (id (with-current-buffer buf (toko-stack-collapse (car nodes)))))
      (kill-buffer buf)
      (dolist (n nodes)
        (toko--exec "UPDATE placements SET data = json_set(coalesce(data, '{}'), '$.stack-home', json('[5000, 5000]'))
                       WHERE node = ?" (list n)))
      (with-current-buffer (toko-board-buffer board)
        (should (plist-get (rary-node-data (rary-node (nth 6 nodes))) :stack-home))
        (toko-stack-expand id)
        (should (toko-stack-test--at (rary-node (car nodes)) 0 0))
        (should (toko-stack-test--column-p nodes))
        (toko-flush)
        (should-not (toko--select "SELECT 1 FROM placements WHERE data LIKE '%stack-home%'"))))))

;;; Answers while the stack is collapsed

(defun toko-stack-test--reply-and-send (card title)
  "Reply TITLE to the answer CARD, send the reply to \"fake\" and wait.
A stack can hide CARD or show it.  Return (REPLY ANSWER), two cards."
  (let* ((reply (toko-stack-follow-up card card title "More."))
         (live (toko-stack-send-from reply (lambda (node) (toko-send-to-agent (rary-node node) "fake")))))
    (should (toko-test--wait (lambda () (null (rary-node live)))))
    (list reply (car (toko-thread-children reply)))))

(defun toko-stack-test--answered-stack (show)
  "Open a board with a stack with SHOW of a question and its answer.
While the stack is collapsed, the last answer gets a reply and the
agent answers it, two times: the stack has 6 cards.  The board is the
current buffer.  Return (ID QUESTION-NODE)."
  (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
    (set-buffer buf)
    (let* ((a1 (toko-test--send q))
           (id (toko-stack-collapse q)))
      (toko-stack-set-show id show)
      (let ((a2 (cadr (toko-stack-test--reply-and-send a1 "Reply one"))))
        (toko-stack-test--reply-and-send a2 "Reply two"))
      (should (= (length (toko-stack-members id)) 6))
      (list id q))))

(defun toko-stack-test--node-ids (cards)
  "Return the node IDs of CARDS on the current board."
  (mapcar (lambda (c) (rary-node-id (toko--card-node c))) cards))

(ert-deftest toko-stack-test-expand-answers-in-column ()
  "Answers that come while the stack is collapsed show in the column after Expand.
Each reply and answer goes under the card before it, at the right of
the question, without overlap.  One undo collapses the stack again."
  (dolist (show '(last first))
    (toko-stack-test--with-db
      (toko-test--with-fake-claude
        (with-temp-buffer
          (pcase-let ((`(,id ,q) (toko-stack-test--answered-stack show)))
            (let* ((members (toko-stack-members id))
                   (collapsed (toko-stack-test--nodes))
                   (place (car (toko--select "SELECT x, y FROM placements WHERE node = ?" (list q))))
                   (nodes (toko-stack-test--node-ids (plist-get (toko-stack-expand id t) :members))))
              (should (apply #'toko-stack-test--at (rary-node q) place))
              (should (toko-stack-test--column-p nodes))
              (should-not (toko-stack-test--overlaps))
              (rary-undo)
              (toko-stack-test--collapsed id members)
              (should (equal (toko-stack-test--nodes) collapsed))
              (kill-buffer))))))))

(ert-deftest toko-stack-test-expand-user-places ()
  "Expand puts a chain that the user put in a row in the layout of Tidy chain.
One undo collapses the stack: Expand is one undo step."
  (toko-stack-test--with-db
    (toko-test--with-fake-claude
      (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
        (with-current-buffer buf
          (toko-stack-test--reply-and-send (toko-test--send q) "Reply one")
          ;; The user puts the cards in a row under the question.
          (cl-loop for id in (cdr (toko-stack-chain q)) for x from 0 by 400
                   do (rary-move-node id x 1000))
          (toko-flush)
          (let* ((cards (mapcar #'toko-stack-test--card (toko-stack-chain q)))
                 (id (toko-stack-collapse q)))
            (toko-stack-expand id t)
            (should (toko-stack-test--column-p (toko-stack-chain q)))
            (rary-undo)
            (toko-stack-test--collapsed id cards)))))))

(ert-deftest toko-stack-test-send-hidden-card ()
  "A due send of a hidden card runs; the stack stays; the answer joins it."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,_) (toko-stack-test--board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((card (toko-stack-test--card (nth 1 nodes)))
                 (id (toko-stack-collapse (car nodes)))
                 ;; As `toko-queue--due' starts a scheduled send.
                 (live (toko-stack-send-from
                        card (lambda (node) (toko-agent--start node "fake" :context 'card :asked t)))))
            (should (rary-node live))
            (should (toko-stack-test--face))
            (should-not (rary-node (nth 1 nodes)))
            (should (cl-find-if (lambda (e) (and (equal (rary-edge-from e) id)
                                                 (equal (rary-edge-to e) live)
                                                 (eq (rary-edge-kind e) 'flow)))
                                (rary-edges)))
            (should (toko-test--wait (lambda () (null (rary-node live)))))
            (let* ((answer (car (toko-thread-children card)))
                   (anode (rary-node-id (toko--card-node answer))))
              (should (equal (plist-get (toko-thread-row answer) :role) "answer"))
              ;; The answer joins the stack at the end and is the shown card.
              (should (equal (car (last (toko-stack-members id))) answer))
              (should (equal (plist-get (rary-node-style (toko-stack-test--face)) :label) "8 cards"))
              (should-not (rary-node (nth 6 nodes)))
              (toko-flush)
              (should (toko--select "SELECT 1 FROM edges WHERE src = ? AND dst = ?"
                                    (list (nth 1 nodes) anode)))
              ;; Not on the board: an error.
              (should-error (toko-stack-send-from "no-such-card" #'ignore) :type 'user-error))))))))

;;; A collapsed stack stays collapsed

(defun toko-stack-test--collapsed (id members)
  "Check that the stack ID of the current board is collapsed with MEMBERS.
The database has the stack and its members in order; the board has the
stack node with the badge, and of MEMBERS only the shown card."
  (let ((face (rary-node (car (toko-stack--row id))))
        (shown (toko-stack--shown id)))
    (should face)
    (should (equal (plist-get (rary-node-data face) :toko-stack) id))
    (should (equal (toko-stack-members id) members))
    (should (equal (plist-get (rary-node-style face) :label) (format "%d cards" (length members))))
    (dolist (c members)
      (should (eq (and (toko--card-node c) t) (equal c shown))))))

(ert-deftest toko-stack-test-restart ()
  "After a restart the stack is collapsed, with the same cards, Show and place."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,_) (toko-stack-test--board)))
      (let* ((board (buffer-local-value 'toko--board buf))
             (cards (with-current-buffer buf (mapcar #'toko-stack-test--card nodes)))
             (id (with-current-buffer buf
                   (prog1 (toko-stack-collapse (car nodes))
                     (toko-stack-set-show (toko-stack-of (car cards)) 'none)))))
        (with-current-buffer buf
          (rary-move-node (car (toko-stack--row id)) 50 70)
          (toko-flush))
        (kill-buffer buf)
        (toko-close)
        (with-current-buffer (toko-board-buffer board)
          (toko-stack-test--collapsed id cards)
          (should (equal (nth 1 (toko-stack--row id)) "none"))
          (should (toko-stack-test--at (toko-stack-test--face) 50 70)))))))

(ert-deftest toko-stack-test-thread-reply ()
  "A reply in the thread view to a hidden card: the stack stays collapsed and grows."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (let* ((a1 (with-current-buffer buf (toko-test--send q)))
               (thread (toko-thread a1))
               (count (lambda () (length (buffer-local-value 'toko-thread--positions thread))))
               (reply (lambda (text)
                        (with-current-buffer thread (toko-thread-reply))
                        (with-current-buffer "*toko reply*"
                          (insert text)
                          (toko-thread-send)))))
          (unwind-protect
              (progn
                (funcall reply "And the tests?")
                (should (toko-test--wait (lambda () (= (funcall count) 4))))
                (let* ((cards (buffer-local-value 'toko-thread--positions thread))
                       (cards (mapcar #'car cards))
                       (id (with-current-buffer buf
                             (prog1 (toko-stack-collapse q)
                               (toko-stack-set-show (toko-stack-of (car cards)) 'none)))))
                  (with-current-buffer buf
                    (toko-stack-test--collapsed id cards))
                  ;; The reply goes to the last answer, that the stack hides.
                  (funcall reply "And the docs?")
                  (let ((r2 (car (last (toko-stack-members id)))))
                    (with-current-buffer buf
                      (toko-stack-test--collapsed id (append cards (list r2))))
                    (should (equal (toko-thread-parent r2) (nth 3 cards)))
                    (should (toko-test--wait (lambda () (= (funcall count) 6))))
                    (let ((a3 (car (toko-thread-children r2))))
                      (with-current-buffer buf
                        (toko-stack-test--collapsed id (append cards (list r2 a3)))
                        (toko-flush)
                        ;; The edges are in the database, between the placements.
                        (dolist (pair (list (cons (nth 3 cards) r2) (cons r2 a3)))
                          (should (toko--select "SELECT 1 FROM edges e
                                                   JOIN placements s ON s.board = e.board AND s.node = e.src
                                                   JOIN placements d ON d.board = e.board AND d.node = e.dst
                                                 WHERE s.card = ? AND d.card = ?"
                                                (list (car pair) (cdr pair)))))))
                    (should (equal (car (last (toko-test--log log)))
                                   "-p --output-format stream-json --verbose --include-partial-messages --resume fake-session-1"))
                    ;; A fork of the first question starts a new thread: its
                    ;; card stays out of the stack, and the stack stays.
                    (let ((members (toko-stack-members id)))
                      (with-current-buffer thread (toko-thread-fork (car cards)))
                      (with-current-buffer "*toko reply*"
                        (insert "Start again")
                        (toko-thread-send))
                      (with-current-buffer buf
                        (toko-stack-test--collapsed id members)
                        (let ((fork (toko-stack-test--card-of-title "Start again")))
                          (should (toko--card-node fork))
                          (should-not (toko-thread-parent fork))
                          (should (toko-test--wait (lambda () (toko-thread-children fork))))
                          (toko-stack-test--collapsed id members)))))))
            (kill-buffer thread)))))))

(ert-deftest toko-stack-test-archive-toggle ()
  "Show and hide the archived cards (H twice): the stack stays collapsed."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,_) (toko-stack-test--board)))
      (with-current-buffer buf
        (let* ((cards (mapcar #'toko-stack-test--card nodes))
               (id (toko-stack-collapse (car nodes))))
          (toko-toggle-archived)
          (toko-stack-test--collapsed id cards)
          (toko-toggle-archived)
          (toko-stack-test--collapsed id cards))))))

(ert-deftest toko-stack-test-library-edit ()
  "An edit of a hidden card from the library: the stack stays collapsed."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,nodes ,_) (toko-stack-test--board)))
      (let* ((cards (with-current-buffer buf (mapcar #'toko-stack-test--card nodes)))
             (id (with-current-buffer buf (toko-stack-collapse (car nodes)))))
        (save-window-excursion
          (toko-library-edit (nth 2 cards))
          (with-current-buffer "*toko card: Add CSV streaming*"
            (erase-buffer)
            (insert "New text.")
            (toko-stack-edit-save)))
        (should (equal (plist-get (toko-card (nth 2 cards)) :body) "New text."))
        (with-current-buffer buf
          (toko-stack-test--collapsed id cards))))))

;;; An archived member stays in its stack and does not count

(defun toko-stack-test--three (name)
  "Open the board NAME with the stack of the chain One > Two > Three.
Return (BUFFER CARDS ID): CARDS in chain order, ID the stack."
  (let* ((buf (toko-test--open name))
         (cards (cl-loop for title in '("One" "Two" "Three") collect (toko-card-create :title title))))
    (with-current-buffer buf
      (let ((nodes (cl-loop for c in cards for x from 0 by 320
                            collect (let ((n (toko-place-card c))) (rary-move-node n x 0) n))))
        (rary-add-edge (nth 0 nodes) (nth 1 nodes))
        (rary-add-edge (nth 1 nodes) (nth 2 nodes))
        (list buf cards (toko-stack-collapse (car nodes)))))))

(ert-deftest toko-stack-test-load-one-card ()
  "A stack that has one card left when its board opens goes; its card shows."
  (toko-stack-test--with-db
    (pcase-let* ((`(,buf ,cards ,id) (toko-stack-test--three "Three"))
                 (board (buffer-local-value 'toko--board buf)))
      (kill-buffer buf)
      (toko-card-update (nth 0 cards) :archived t)
      (toko-card-update (nth 1 cards) :archived t)
      (with-current-buffer (toko-board-buffer board)
        (should-not (toko-stack-test--face))
        (should-not (toko-stack--row id))
        (should (toko--card-node (nth 2 cards)))
        (should-not (toko--select "SELECT * FROM placements WHERE data LIKE '%stack%'"))))))

(defun toko-stack-test--archived-member (id card)
  "Check that the archived CARD stays a hidden member of the stack ID."
  (should (plist-get (toko-card card) :archived))
  (should (member card (toko-stack-members id t)))
  (should-not (member card (toko-stack-members id)))
  (should-not (toko--card-node card))
  (should-not (toko-stack-hiding card))
  ;; The list panel has no row of the card.
  (let ((rows (plist-get (car (plist-get (car (plist-get (toko-stack--list-spec id) :sections))
                                         :items))
                         :rows)))
    (should (equal (mapcar (lambda (r) (plist-get r :value)) rows) (toko-stack-members id)))
    (should (equal (plist-get (toko-stack--list-spec id) :subtitle)
                   (format "%d cards in chain order" (length rows))))))

(ert-deftest toko-stack-test-library-archive ()
  "An archive of a hidden card from the library: the badge and the list skip it.
The stack stays collapsed, and a restore brings the card back at its
place in the chain."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,cards ,id) (toko-stack-test--three "Three")))
      (with-temp-buffer
        (toko-library-archive (nth 1 cards)))
      (with-current-buffer buf
        (toko-stack-test--collapsed id (list (nth 0 cards) (nth 2 cards)))
        (toko-stack-test--archived-member id (nth 1 cards))
        (should (equal (toko-stack-members id t) cards))
        ;; The context menu counts 2 cards.
        (should (equal (nth 1 (toko-stack-test--item (rary-context-menu (list 'node (car (toko-stack--row id))) 0 0)
                                                     'toko-stack-archive))
                       "Archive all (2 cards)...")))
      (with-temp-buffer
        (toko-library-archive (nth 1 cards)))
      (should-not (plist-get (toko-card (nth 1 cards)) :archived))
      (with-current-buffer buf
        (toko-stack-test--collapsed id cards)))))

(ert-deftest toko-stack-test-archive-shown ()
  "DEL on the shown card: the stack shows the card before it; undo and U bring it back."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,cards ,id) (toko-stack-test--three "Three")))
      (with-current-buffer buf
        (let ((face (car (toko-stack--row id)))
              (three (rary-node-id (toko--card-node (nth 2 cards)))))
          (rary-select (list three))
          (toko-archive)
          (toko-stack-test--collapsed id (list (nth 0 cards) (nth 1 cards)))
          (toko-stack-test--archived-member id (nth 2 cards))
          ;; The stack stays at its place.
          (should (equal (car (toko-stack--row id)) face))
          ;; Undo: the card is the shown card again, after the save.
          (rary-undo)
          (toko-flush)
          (toko-stack-test--collapsed id cards)
          (should (equal (toko-stack--shown id) (nth 2 cards)))
          ;; Archive again, then restore from the library (U needs a node).
          (rary-select (list (rary-node-id (toko--card-node (nth 2 cards)))))
          (toko-archive)
          (toko-stack-test--collapsed id (list (nth 0 cards) (nth 1 cards))))
        (with-temp-buffer
          (toko-library-archive (nth 2 cards)))
        (toko-stack-test--collapsed id cards)
        (should (equal (toko-stack--shown id) (nth 2 cards)))
        ;; A place from the library of an archived member restores it in its stack.
        (with-temp-buffer
          (toko-library-archive (nth 1 cards)))
        (should (equal (save-window-excursion (save-current-buffer (toko-place-card (nth 1 cards))))
                       (car (toko-stack--row id))))
        (should-not (plist-get (toko-card (nth 1 cards)) :archived))
        (toko-stack-test--collapsed id cards)))))

(ert-deftest toko-stack-test-archive-ends-stack ()
  "A stack with one card left that is not archived ends; a restore shows the card at its place."
  (toko-stack-test--with-db
    (let* ((buf (toko-test--open "Two"))
           (cards (list (toko-card-create :title "One") (toko-card-create :title "Two"))))
      (with-current-buffer buf
        (let* ((nodes (cl-loop for c in cards for x from 0 by 320
                               collect (let ((n (toko-place-card c))) (rary-move-node n x 0) n)))
               (id (progn (rary-add-edge (car nodes) (cadr nodes))
                          (toko-stack-collapse (car nodes)))))
          (with-temp-buffer
            (toko-library-archive (car cards)))
          (should-not (toko-stack--row id))
          (should-not (toko-stack-test--face))
          (should (rary-node (cadr nodes)))
          (should-not (rary-node (car nodes)))
          (with-temp-buffer
            (toko-library-archive (car cards)))
          (should (rary-node (car nodes)))
          (should (toko-stack-test--at (rary-node (car nodes)) 0 0))
          (should-not (toko-stack-of (car cards))))))))

(ert-deftest toko-stack-test-archive-done ()
  "Archive done cards on the shown card of a stack: the stack shows the card before it."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,cards ,id) (toko-stack-test--three "Three")))
      (with-current-buffer buf
        (toko-card-update (nth 2 cards) :tags (list "done"))
        (toko--show-card (nth 2 cards))
        (toko-archive-done)
        (toko-stack-test--collapsed id (list (nth 0 cards) (nth 1 cards)))
        (toko-stack-test--archived-member id (nth 2 cards))))))

(ert-deftest toko-stack-test-archive-show-archived ()
  "With H, an archived member stays hidden in the collapsed stack.
An Expand shows it faded only when the board shows the archived cards."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,cards ,id) (toko-stack-test--three "Three")))
      (with-current-buffer buf
        (toko-toggle-archived)
        ;; The archive of the shown card with H: it hides in the stack.
        (rary-select (list (rary-node-id (toko--card-node (nth 2 cards)))))
        (toko-archive)
        (toko-stack-test--collapsed id (list (nth 0 cards) (nth 1 cards)))
        (toko-stack-test--archived-member id (nth 2 cards))
        ;; H twice: the stack does not change.
        (toko-toggle-archived)
        (toko-toggle-archived)
        (toko-stack-test--collapsed id (list (nth 0 cards) (nth 1 cards)))
        (should-not (toko--card-node (nth 2 cards)))
        ;; Expand with H: the archived card shows, faded.
        (toko-stack-expand id)
        (should (toko--archived-node-p (toko--card-node (nth 2 cards))))
        (rary-undo)
        (toko-stack-test--collapsed id (list (nth 0 cards) (nth 1 cards)))
        ;; Expand without H: the archived card does not show.
        (toko-toggle-archived)
        (toko-stack-expand id)
        (should-not (toko--card-node (nth 2 cards)))
        (should (toko--card-node (nth 0 cards)))
        (should (toko--card-node (nth 1 cards)))))))

(ert-deftest toko-stack-test-archive-closed-board ()
  "An archive and a restore while the board is closed show at the next open."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,cards ,id) (toko-stack-test--three "Three")))
      (let ((board (buffer-local-value 'toko--board buf)))
        (with-temp-buffer
          (toko-library-archive (nth 1 cards)))
        (kill-buffer buf)
        (with-current-buffer (toko-board-buffer board)
          (toko-stack-test--collapsed id (list (nth 0 cards) (nth 2 cards))))
        (kill-buffer (toko-board-buffer board))
        ;; The shown card goes to the archive while the board is closed.
        (with-temp-buffer
          (toko-library-archive (nth 2 cards)))
        (with-current-buffer (toko-board-buffer board)
          (should-not (toko-stack--row id))
          (should (toko--card-node (nth 0 cards))))
        (kill-buffer (toko-board-buffer board))
        (with-temp-buffer
          (toko-library-archive (nth 1 cards))
          (toko-library-archive (nth 2 cards)))
        (with-current-buffer (toko-board-buffer board)
          (should (toko--card-node (nth 1 cards)))
          (should (toko--card-node (nth 2 cards))))))))

(ert-deftest toko-stack-test-archive-reload ()
  "A board that loads again keeps the archived member in its stack, hidden."
  (toko-stack-test--with-db
    (pcase-let ((`(,buf ,cards ,id) (toko-stack-test--three "Three")))
      (let ((board (buffer-local-value 'toko--board buf)))
        (with-current-buffer buf
          (rary-select (list (rary-node-id (toko--card-node (nth 2 cards)))))
          (toko-archive))
        (kill-buffer buf)
        (with-current-buffer (toko-board-buffer board)
          (toko-stack-test--collapsed id (list (nth 0 cards) (nth 1 cards)))
          (toko-stack-test--archived-member id (nth 2 cards)))
        (with-temp-buffer
          (toko-library-archive (nth 2 cards)))
        (with-current-buffer (toko-board-buffer board)
          (toko-stack-test--collapsed id cards))))))

(ert-deftest toko-stack-test-archive-two-boards ()
  "A member that is also on a second board: an archive from the library shows on both."
  (toko-stack-test--with-db
    (pcase-let ((`(,a ,cards ,id) (toko-stack-test--three "Three")))
      (let ((b (toko-test--open "B")))
        (with-current-buffer b
          (toko-place-card (nth 1 cards))
          (toko-flush)
          (with-temp-buffer
            (toko-library-archive (nth 1 cards)))
          (should-not (toko--card-node (nth 1 cards)))
          (should-not (toko-stack-test--face)))
        (with-current-buffer a
          (toko-stack-test--collapsed id (list (nth 0 cards) (nth 2 cards))))
        (with-current-buffer b
          (with-temp-buffer
            (toko-library-archive (nth 1 cards)))
          (should (toko--card-node (nth 1 cards))))
        (with-current-buffer a
          (toko-stack-test--collapsed id cards))))))

(provide 'toko-stack-test)
;;; toko-stack-test.el ends here
