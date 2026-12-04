;;; toko-palette-test.el --- Tests of the command palette of toko  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.

;;; Code:

(require 'ert)
(require 'toko-test)
(require 'toko-palette)
(require 'toko-agent)

(defun toko-palette-test--rows ()
  "Return the rows of the palette that shows."
  (plist-get (rary-panel--item 'pick) :rows))

(defun toko-palette-test--values ()
  "Return the values of the rows of the palette that shows."
  (mapcar (lambda (r) (plist-get r :value)) (toko-palette-test--rows)))

(defun toko-palette-test--row (value)
  "Return the row of the palette with VALUE."
  (cl-find value (toko-palette-test--rows) :key (lambda (r) (plist-get r :value)) :test #'equal))

(defmacro toko-palette-test--with-board (&rest body)
  "Run BODY on a new board \"Main\" with the palette open, and the agent fake.
The board has the card `placed'; the card `away' is on no board.  No
agent program runs: `toko-agents' has one agent and the table none."
  (declare (indent 0))
  `(toko-test--with-db
     (let* ((rary-animate nil)
            (toko-agents '(("fake" :kind plain :program "true")))
            (placed (toko-card-create :title "Refactor the parser" :body "Split parse-line in three."
                                      :tags '("code")))
            (away (toko-card-create :title "Parser notes" :body "Read the parser of Org."))
            (buf (toko-test--open "Main")))
       (ignore away)
       (with-current-buffer buf
         (toko-place-card placed)
         (rary-select nil)
         (cl-letf (((symbol-function 'rary-panel-edit) #'ignore))
           (toko-palette))
         ,@body))))

(ert-deftest toko-palette-test-filter ()
  "The field filters the rows; the groups come in a fixed order."
  (toko-palette-test--with-board
    (should (equal (plist-get (rary-panel) :title) "Command palette"))
    (should (eq (plist-get (rary-panel) :focus) 'query))
    ;; No text: the actions, the agents and the boards, no card.
    (let ((kinds (delete-dups (mapcar #'car (toko-palette-test--values)))))
      (should (equal kinds '(action agent board))))
    (should (equal (car (toko-palette-test--values)) '(action . rary-new-node)))
    ;; The first enabled row is selected.
    (should (equal (alist-get 'pick (rary-panel-values)) '(action . rary-new-node)))
    ;; Words match without case, in any order.
    (rary-panel--set 'query "TAG li")
    (should (equal (toko-palette-test--values) '((action . toko-tags))))
    ;; A text that matches an action and cards: actions first.
    (rary-panel--set 'query "pars")
    (should (equal (mapcar #'car (toko-palette-test--values)) '(card card)))
    ;; A word of the text matches the start of a word only.
    (rary-panel--set 'query "thr")
    (should (equal (cl-loop for (kind . x) in (toko-palette-test--values) when (eq kind 'action) collect x)
                   '(toko-thread toko-threads)))
    (rary-panel--set 'query "hread")
    (should-not (rary-panel--item 'pick))
    (rary-panel--set 'query "copy")
    (should (equal (mapcar #'cdr (toko-palette-test--values)) '(toko-copy-text toko-copy-image toko-copy-link)))
    ;; Nothing matches: a text in place of the list.
    (rary-panel--set 'query "zzzz")
    (should-not (rary-panel--item 'pick))
    (should (equal (plist-get (cadr (plist-get (car (plist-get (rary-panel) :sections)) :items)) :text)
                   "Nothing matches."))
    (rary-hide-panel)))

(ert-deftest toko-palette-test-rows ()
  "Each kind of row has its badge; only a card has a detail."
  (toko-palette-test--with-board
    ;; An action: its key as the badge.
    (let ((row (toko-palette-test--row '(action . toko-tags))))
      (should (equal (plist-get row :title) "Tag list..."))
      (should-not (plist-get row :detail))
      (should (equal (plist-get row :badge) "#")))
    (should (equal (plist-get (toko-palette-test--row '(action . toko-remove-from-board)) :badge)
                   "S-<delete>"))
    (should-not (plist-get (toko-palette-test--row '(action . toko-import)) :badge))
    ;; An agent: disabled without a selected card.
    (let ((row (toko-palette-test--row '(agent . "fake"))))
      (should (equal (plist-get row :title) "Send to fake"))
      (should (plist-get row :disabled))
      (should-not (plist-get row :detail))
      (should (equal (plist-get row :badge) "Select a card first")))
    ;; A board: its card count, and Open for this board.
    (let ((row (toko-palette-test--row (cons 'board toko--board))))
      (should-not (plist-get row :detail))
      (should (equal (plist-get row :badge) "1 card · Open")))
    ;; A card: the excerpt of the match, and a badge when it is on this board.
    (rary-panel--set 'query "parser")
    (pcase-let ((`(,a ,b) (toko-palette-test--rows)))
      (should (equal (mapcar (lambda (r) (plist-get r :title)) (list a b))
                     '("Parser notes" "Refactor the parser")))
      (should (string-match-p "parser of Org" (plist-get a :detail)))
      (should-not (plist-get a :badge))
      (should (equal (plist-get b :badge) "On this board")))
    ;; With a selected card, the agent row sends it.
    (rary-select (list (rary-node-id (car (rary-nodes)))))
    (rary-panel--set 'query "fake")
    (let ((row (toko-palette-test--row '(agent . "fake"))))
      (should-not (plist-get row :disabled))
      (should (equal (plist-get row :badge) "1 card")))
    ;; An archived card does not count, as in the title of the board.
    (toko-card-update placed :archived t)
    (rary-panel--set 'query "main")
    (should (equal (plist-get (toko-palette-test--row (cons 'board toko--board)) :badge) "0 cards · Open"))
    (rary-hide-panel)))

(ert-deftest toko-palette-test-run ()
  "RET runs the selected row of each kind; a click runs a row at once."
  (toko-palette-test--with-board
    (let ((other (toko-board-create "Other")))
      ;; A card on this board: it is selected.
      (rary-panel--set 'query "refactor")
      (rary-panel--press 'run)
      (should-not (rary-panel))
      (should (equal (mapcar (lambda (id) (toko--node-card (rary-node id))) (rary-selected-nodes))
                     (list placed)))
      ;; A card on no board: it is placed on this board.
      (cl-letf (((symbol-function 'rary-panel-edit) #'ignore)) (toko-palette))
      (rary-panel--set 'query "notes")
      (rary-panel--press 'run)
      (should (toko--card-node away))
      ;; An agent: the selected cards go to it.
      (let (sent)
        (cl-letf (((symbol-function 'rary-panel-edit) #'ignore)
                  ((symbol-function 'toko-send-to-agent) (lambda (node agent) (setq sent (list node agent)))))
          (rary-select (list (rary-node-id (toko--card-node placed))))
          (toko-palette)
          (rary-panel--set 'query "send fake")
          (rary-panel--press 'run))
        (should (equal (rary-node-id (car sent)) (rary-node-id (toko--card-node placed))))
        (should (equal (cadr sent) "fake")))
      ;; An action: its command runs, here the tag panel.
      (cl-letf (((symbol-function 'rary-panel-edit) #'ignore)) (toko-palette))
      (rary-panel--set 'query "tag list")
      (cl-letf (((symbol-function 'rary-panel-edit) #'ignore)) (rary-panel--press 'run))
      (should (equal (plist-get (rary-panel) :title) "Tags"))
      (rary-hide-panel)
      ;; A click on a row runs it at once: a board opens.
      (cl-letf (((symbol-function 'rary-panel-edit) #'ignore)) (toko-palette))
      (let ((last-input-event '(mouse-1 (nil))))
        (rary-panel--set 'pick (cons 'board other)))
      (should (toko--board-buffer other))
      (should (eq (window-buffer (selected-window)) (toko--board-buffer other))))))

(ert-deftest toko-palette-test-card-actions ()
  "A card action has the same label and key in the menu, the More panel and the palette."
  (toko-palette-test--with-board
    (let* ((palette (toko-palette-test--rows))
           (id (rary-node-id (car (rary-nodes))))
           (menu (toko--context-menu (make-sparse-keymap) (list 'node id) 0 0))
           (more (progn (rary-hide-panel) (toko-card-more id) (toko-palette-test--rows)))
           (find (lambda (value rows) (cl-find value rows :key (lambda (r) (plist-get r :value))
                                               :test #'equal)))
           (checked 0))
      (rary-hide-panel)
      (pcase-dolist (`(,key ,label ,command ,_ ,keys) (toko--card-actions (rary-node id) t))
        (let ((item (assq key (cdr menu)))
              (row (funcall find (cons 'action command) palette)))
          (should (equal (nth 2 item) label))
          (should (equal (plist-get (nthcdr 4 item) :keys) keys))
          (should (equal (plist-get row :title) label))
          (should (equal (plist-get row :badge) keys))
          (when-let* ((row (funcall find key more)))
            (setq checked (1+ checked))
            (should (equal (plist-get row :title) label))
            (should (equal (plist-get row :badge) keys)))))
      (should (>= checked 7))
      ;; The keys come from the keymap.
      (should (equal (plist-get (funcall find 'delete more) :badge) "S-<delete>"))
      (should (equal (plist-get (nthcdr 4 (assq 'toko-send-now (cdr menu))) :keys) "C-u a"))
      ;; The tip of a button of the action bar too.
      (should (equal (plist-get (toko--button 'toko-copy-text) :tip) "Copy text (w)"))
      (pcase-dolist (`(,command . ,key) '((toko-tidy-chain . "y") (toko-set-format . "F") (toko-yank . "C-y")))
        (should (equal (plist-get (funcall find (cons 'action command) palette) :badge) key))))))

(ert-deftest toko-palette-test-key-and-menu ()
  "C-k on a board and the context menu of the background open the palette."
  (toko-test--with-db
    (let ((buf (toko-test--open "Main")))
      (with-current-buffer buf
        (should (eq (keymap-lookup toko-board-mode-map "C-k") 'toko-palette))
        (let ((menu (toko--context-menu (make-sparse-keymap) nil 0 0)))
          (should (eq (lookup-key menu [toko-palette]) 'toko-palette)))))))

(ert-deftest toko-palette-test-plain-text ()
  "The excerpts are plain text, without markup."
  (should (equal (toko-excerpt (list :snippet "...the =parse-line= function and **two boar"))
                 "...the parse-line function and two boar"))
  (should (equal (toko-excerpt (list :snippet "## Findings\n- [X] done\n- [ ] open\n1. one"))
                 "Findings done open one"))
  (should (equal (toko-excerpt (list :body "Run `make`, *bold* ~x~ [[https://a.b][link]] [md](http://x)"))
                 "Run make, bold x link md"))
  (should (equal (toko-excerpt (list :body "a = b, foo_bar, /home/x, 3*4")) "a = b, foo_bar, /home/x, 3*4")))

(provide 'toko-palette-test)
;;; toko-palette-test.el ends here
