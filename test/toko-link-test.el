;;; toko-link-test.el --- Tests of toko-link  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The tests use the macros of
;; toko-test.el: each test has a new database in a temporary directory.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-link)
(require 'toko-thread)
(require 'bookmark)
(require 'project)
(require 'ol)

(defvar org-store-link-plist)
(defvar toko-tasks--items)
(defvar toko-herdr-program)
(defvar toko-herdr-agent--list)

(defun toko-link-test--card (title &rest bufs)
  "Make the card TITLE, put it on the boards of BUFS and return its ID."
  (let ((card (toko-card-create :title title)))
    (dolist (buf bufs)
      (with-current-buffer buf
        (toko-place-card card)
        (toko-flush)))
    card))

(ert-deftest toko-link-test-open-card ()
  "toko-open-card keeps the current board when it has the card, else goes to its board."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (a (toko-test--open "A"))
           (b (toko-test--open "B"))
           (both (toko-link-test--card "Both" a b))
           (only-b (toko-link-test--card "Only B" b)))
      (set-buffer (toko-open-board (buffer-local-value 'toko--board a)))
      (toko-open-card both)
      (should (eq (window-buffer) a))
      (with-current-buffer a
        (should (equal (mapcar (lambda (id) (toko--node-card (rary-node id))) (rary-selected-nodes))
                       (list both))))
      (set-buffer a)
      (toko-open-card only-b)
      (should (eq (window-buffer) b))
      (with-current-buffer b
        (should (equal (mapcar (lambda (id) (toko--node-card (rary-node id))) (rary-selected-nodes))
                       (list only-b))))
      ;; A card on no board goes to the current board.
      (set-buffer a)
      (let ((free (toko-card-create :title "Free")))
        (toko-open-card free)
        (with-current-buffer a
          (should (toko--card-node free))))
      (should-error (toko-open-card "c-none") :type 'user-error))))

(ert-deftest toko-link-test-rary-link ()
  "rary finds toko: links in Org and Markdown and follows them with toko-open-card."
  (should (equal (mapcar #'caddr (rary-text-links "See [[toko:c123][The plan]]." 'org))
                 '("toko:c123")))
  (should (equal (mapcar #'caddr (rary-text-links "See [The plan](toko:c123)." 'markdown))
                 '("toko:c123")))
  (let (opened)
    (cl-letf (((symbol-function 'toko-open-card) (lambda (card) (push card opened))))
      (rary-text-follow "toko:c123")
      (should (equal opened '("c123")))
      (should-not (toko-link--follow "https://example.com" nil))
      (should (equal opened '("c123"))))))

(ert-deftest toko-link-test-org-store ()
  "On a board, Org stores the link of the selected card; else nothing."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (a (toko-test--open "A"))
           (card (toko-link-test--card "The plan" a)))
      (with-current-buffer a
        (let ((org-store-link-plist nil))
          (rary-select nil)
          (should-not (toko-link-org-store))
          (rary-select (list (rary-node-id (toko--card-node card))))
          (should (toko-link-org-store))
          (should (equal (plist-get org-store-link-plist :link) (concat "toko:" card)))
          (should (equal (plist-get org-store-link-plist :description) "The plan"))
          (should (equal (plist-get org-store-link-plist :type) "toko"))))
      (should (assoc "toko" org-link-parameters)))))

(ert-deftest toko-link-test-copy-link ()
  "Copy link gives Org or Markdown links, one per line, with escaped titles."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (a (toko-test--open "A"))
           (one (toko-link-test--card "Plan [v2]" a))
           (two (toko-link-test--card "Tests" a)))
      (with-current-buffer a
        (let ((nodes (list (toko--card-node one) (toko--card-node two)))
              (kill-ring nil))
          (let ((toko-default-format 'org))
            (toko-copy-link nodes)
            (should (equal (car kill-ring)
                           (format "[[toko:%s][Plan (v2)]]\n[[toko:%s][Tests]]" one two))))
          (let ((toko-default-format 'markdown))
            (toko-copy-link (list (car nodes)))
            (should (equal (car kill-ring) (format "[Plan \\[v2\\]](toko:%s)" one)))))))))

(ert-deftest toko-link-test-board-bookmark ()
  "A board bookmark has the board ID and name; its handler finds the board again."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (a (toko-test--open "Work"))
           (id (buffer-local-value 'toko--board a))
           (record (with-current-buffer a (bookmark-make-record))))
      (should (equal (car record) "Work"))
      (should (equal (bookmark-prop-get record 'board) id))
      (should (eq (bookmark-prop-get record 'handler) 'toko-bookmark-board-jump))
      (let ((kill-buffer-query-functions nil))
        (kill-buffer a))
      (with-temp-buffer
        (bookmark-handle-bookmark record)
        (should (equal toko--board id)))
      ;; An old ID: the name finds the board.
      (with-temp-buffer
        (bookmark-handle-bookmark (list "Work" '(board . 999) '(board-name . "Work")
                                        '(handler . toko-bookmark-board-jump)))
        (should (equal toko--board id)))
      (should-error (bookmark-handle-bookmark (list "Gone" '(board . 999) '(board-name . "Gone")
                                                    '(handler . toko-bookmark-board-jump)))
                    :type 'user-error))))

(ert-deftest toko-link-test-thread-bookmark ()
  "A thread bookmark has the title of the thread and its card; its handler opens it."
  (toko-test--with-db
    (let* ((q (toko-card-create :title "Refactor the parser"))
           (a (toko-card-create :title "Answer: Refactor the parser")))
      (toko-thread-add q nil "question")
      (toko-thread-add a q "answer" "claude" "c3039ab9-3e40")
      (let* ((buf (toko-thread a))
             (record (with-current-buffer buf (bookmark-make-record))))
        (should (equal (car record) "Thread: Refactor the parser"))
        (should (equal (bookmark-prop-get record 'card) a))
        (kill-buffer buf)
        (with-temp-buffer
          (bookmark-handle-bookmark record)
          (should (derived-mode-p 'toko-thread-mode))
          (kill-buffer))))))

(ert-deftest toko-link-test-project-board ()
  "toko-project-board opens the board of the project folder, or makes it."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (dir (file-name-as-directory (make-temp-file "toko-project-" t)))
           (project-find-functions (list (lambda (_) (cons 'transient dir))))
           ;; `project-current' remembers the project: not in the real list.
           (project-list-file (make-temp-name (expand-file-name "toko-projects-" temporary-file-directory)))
           (project--list 'unset)
           (name (file-name-nondirectory (directory-file-name dir))))
      (unwind-protect
          (progn
            ;; A board with another name has the folder: it opens.
            (let ((a (toko-test--open "Code")))
              (with-current-buffer a
                (toko-set-board-directory dir))
              (with-temp-buffer
                (should (eq (toko-project-board) a))))
            ;; No board for the folder: a new board with the name of the
            ;; project, else NAME 2.
            (with-current-buffer (toko-board-buffer (caar (toko-boards)))
              (toko-set-board-directory "~/"))
            (toko-board-create name)
            (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t))
                      ((symbol-function 'read-string) (lambda (_p _i _h default) default)))
              (with-temp-buffer
                (toko-project-board)))
            (with-current-buffer (window-buffer)
              (should (equal (toko-board-name toko--board) (concat name " 2")))
              (should (equal (expand-file-name (toko-board-directory)) dir))))
        (delete-directory dir t)
        (delete-file project-list-file)))))

(ert-deftest toko-link-test-read-metadata ()
  "The card and board readers give a category and an annotation."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (a (toko-test--open "Inbox"))
           (card (toko-link-test--card "The plan" a))
           table)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt coll &rest _)
                   (setq table coll)
                   (car (all-completions "" coll)))))
        (should (equal (toko-read-card "Card: ") card))
        (let ((meta (cdr (funcall table "" nil 'metadata))))
          (should (eq (alist-get 'category meta) 'toko-card))
          (should (string-match-p "Inbox" (funcall (alist-get 'annotation-function meta)
                                                   (car (all-completions "" table))))))
        (should (equal (toko--read-board "Board: ") (buffer-local-value 'toko--board a)))
        (let ((meta (cdr (funcall table "" nil 'metadata))))
          (should (eq (alist-get 'category meta) 'toko-board))
          (should (equal (substring-no-properties (funcall (alist-get 'annotation-function meta) "Inbox"))
                         "  1 card")))))))

(provide 'toko-link-test)
;;; toko-link-test.el ends here
