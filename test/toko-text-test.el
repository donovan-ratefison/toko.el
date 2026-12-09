;;; toko-text-test.el --- Tests of toko-text  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The tests use the macros of
;; toko-test.el: each test has a new database in a temporary directory.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-text)
(require 'toko-palette)

(declare-function toko-ui--help-spec "toko-ui" ())
(defvar toko-tasks--items)
(defvar toko-herdr-program)
(defvar toko-herdr-agent--list)

(defun toko-text-test--card (x y &rest plist)
  "Make a card from PLIST, put it at X, Y on this board and return its node ID."
  (let ((id (toko-place-card (apply #'toko-card-create plist))))
    (rary-move-node id x y)
    id))

(defun toko-text-test--card-of (node)
  "Return the card of the node ID NODE of this board."
  (toko--node-card (rary-node node)))

(defun toko-text-test--heading-id ()
  "Return the node ID of the heading at point.
Check that point is on a heading."
  (should (looking-at-p "\\*+ "))
  (get-text-property (point) 'toko-text-id))

(ert-deftest toko-text-test-outline ()
  "The outline: reading order, Org tags, indented body, links with labels."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (board (toko-test--open "Read"))
           a b c d)
      (with-current-buffer board
        (setq a (toko-text-test--card 300 10 :title "Second")
              b (toko-text-test--card 0 0 :title "First" :tags '("a-b" "done"))
              c (toko-text-test--card 0 200 :title "Third")
              d (toko-text-test--card 500 30 :body "Line one\n* not a heading"))
        (rary-add-edge b a :label "next")
        (rary-add-edge b c)
        (toko-flush)
        (rary-select nil)
        (toko-board-text))
      (set-buffer (window-buffer))
      (should (derived-mode-p 'toko-text-mode))
      (should (equal (buffer-name) "*toko text: Read*"))
      (should buffer-read-only)
      (should (string-match-p "RET select  o edit  g refresh  x board  q close" header-line-format))
      (should (equal (buffer-substring-no-properties (point-min) (point-max))
                     (concat "#+title: Read (4 cards)\n"
                             "* First :a_b:done:\n"
                             (format "  Links: [[toko:%s][Second (next)]], [[toko:%s][Third]]\n"
                                     (with-current-buffer board (toko-text-test--card-of a))
                                     (with-current-buffer board (toko-text-test--card-of c)))
                             "* Second\n"
                             "* Line one\n"
                             "  Line one\n"
                             "  * not a heading\n"
                             "* Third\n")))
      (should (equal (save-excursion (search-forward "* Line one") (get-text-property (point) 'toko-text-id))
                     d))
      ;; No selection: point is on the first heading.
      (should (equal (toko-text-test--heading-id) b))
      ;; Each line of an entry has the node ID.
      (forward-line 1)
      (should (equal (get-text-property (point) 'toko-text-id) b))
      (goto-char (point-min))
      (search-forward "* First")
      (should (equal (org-get-tags nil t) '("a_b" "done")))
      ;; Not the same window as the board.
      (should-not (eq (selected-window) (get-buffer-window board))))))

(ert-deftest toko-text-test-stack ()
  "A stack is a heading with its hidden cards as level 2 headings."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (board (toko-test--open "Stack"))
           first stack)
      (with-current-buffer board
        (let ((n1 (toko-text-test--card 0 0 :title "Ask" :body "The question"))
              (n2 (toko-text-test--card 320 0 :title "Answer" :tags '("agent")))
              (n3 (toko-text-test--card 640 0 :title "Reply")))
          (rary-add-edge n1 n2)
          (rary-add-edge n2 n3)
          (setq first (toko-text-test--card-of n1))
          (toko-stack-collapse n1)
          (toko-flush)
          (setq stack (rary-node-id (cl-find-if (lambda (n) (plist-get (rary-node-data n) :toko-stack))
                                                 (rary-nodes))))
          (rary-select nil)
          (toko-board-text)))
      (set-buffer (window-buffer))
      (let ((text (buffer-substring-no-properties (point-min) (point-max))))
        (should (string-prefix-p "#+title: Stack (3 cards)\n" text))
        (should (string-search (concat "* Stack: Ask\n"
                                       "** Ask\n"
                                       "    The question\n"
                                       "** Answer :agent:\n")
                               text))
        ;; Show: Last: the last card is on the board, with its own heading.
        (should (string-search "\n* Reply\n" text)))
      (search-forward "** Ask")
      (beginning-of-line)
      (should (equal (get-text-property (point) 'toko-text-id) stack))
      (should (equal (get-text-property (point) 'toko-text-card) first)))))

(ert-deftest toko-text-test-select ()
  "RET selects the card of the heading on the board and shows the board."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (board (toko-test--open "Select"))
           a b)
      (with-current-buffer board
        (setq a (toko-text-test--card 0 0 :title "One" :body "[[https://example.com][a link]]")
              b (toko-text-test--card 0 300 :title "Two"))
        (toko-flush)
        (rary-select (list b))
        (toko-board-text))
      (set-buffer (window-buffer))
      ;; The selected card gives the start point.
      (should (equal (toko-text-test--heading-id) b))
      (goto-char (point-min))
      (search-forward "a link")
      (call-interactively (keymap-lookup toko-text-mode-map "RET"))
      (should (eq (current-buffer) board))
      (should (eq (window-buffer) board))
      (should (equal (rary-selected-nodes) (list a))))))

(ert-deftest toko-text-test-refresh ()
  "A change of the board refreshes the text; point stays on the same card."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (board (toko-test--open "Refresh"))
           a text)
      (with-current-buffer board
        (toko-text-test--card 0 0 :title "Top")
        (setq a (toko-text-test--card 0 300 :title "Moved"))
        (toko-flush)
        (rary-select (list a))
        (toko-board-text)
        (setq text (current-buffer)))
      (set-buffer text)
      (should (equal (toko-text-test--heading-id) a))
      (with-current-buffer board
        (when toko-text--timer
          (cancel-timer toko-text--timer)
          (setq toko-text--timer nil))
        (rary-move-node a 0 -500)
        (should (timerp toko-text--timer))
        (cancel-timer toko-text--timer))
      (toko-text--refresh-all)
      (should (eq (current-buffer) text))
      (should (string-prefix-p "#+title: Refresh (2 cards)\n* Moved\n* Top\n"
                               (buffer-substring-no-properties (point-min) (point-max))))
      (should (equal (toko-text-test--heading-id) a))
      ;; A card that leaves: point stays on the same line.
      (forward-line 1)
      (with-current-buffer board
        (rary-select (list a))
        (toko-archive))
      (toko-text-refresh)
      (should (= (line-number-at-pos) 2))
      (should (looking-at-p "\\* Top")))))

(ert-deftest toko-text-test-follow ()
  "A selection on the board moves the point of the text window."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (board (toko-test--open "Follow"))
           a b text)
      (with-current-buffer board
        (setq a (toko-text-test--card 0 0 :title "One")
              b (toko-text-test--card 0 300 :title "Two" :body "Body"))
        (toko-flush)
        (rary-select nil)
        (toko-board-text)
        (setq text (current-buffer)))
      (set-buffer text)
      (should (equal (toko-text-test--heading-id) a))
      (let ((win (get-buffer-window text)))
        ;; A click gives a new string, not the ID of the node.
        (with-current-buffer board
          (rary-select (list (copy-sequence b))))
        (with-current-buffer text
          (goto-char (window-point win))
          (should (equal (toko-text-test--heading-id) b)))
        ;; Point in the entry of the selected node does not move.
        (with-current-buffer text
          (forward-line 1)
          (set-window-point win (point)))
        (with-current-buffer board
          (rary-select nil)
          (rary-select (list b)))
        (with-current-buffer text
          (should (= (window-point win) (save-excursion (goto-char (point-min))
                                                        (search-forward "  Body")
                                                        (line-beginning-position)))))))))

(ert-deftest toko-text-test-kill ()
  "The text buffer dies with its board; x and the menus give the command."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (board (toko-test--open "Kill"))
           text)
      (with-current-buffer board
        (should (eq (keymap-lookup toko-board-mode-map "x") #'toko-board-text))
        (should (assq 'toko-board-text toko-palette-commands))
        (should (equal (plist-get (nthcdr 3 (alist-get 'toko-board-text (cdr (rary-context-menu nil 0 0)))) :keys)
                       "x"))
        (should (member '("x" . "Board as text (Org outline)")
                        (plist-get (car (plist-get (cadr (plist-get (toko-ui--help-spec) :sections)) :items))
                                   :rows)))
        (toko-board-text)
        (setq text (current-buffer)))
      (should (buffer-live-p text))
      ;; A second call shows the same buffer.
      (with-current-buffer board
        (toko-board-text)
        (should (eq (current-buffer) text)))
      (kill-buffer board)
      (should-not (buffer-live-p text)))))

(provide 'toko-text-test)
;;; toko-text-test.el ends here
