;;; toko-capture-test.el --- Tests of toko-capture  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The tests use the macros of
;; toko-test.el: each test has a new database in a temporary directory.

;;; Code:

(require 'ert)
(require 'org)
(require 'org-capture)
(require 'dired)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-capture)

(defmacro toko-capture-test--with-file (name text mode &rest body)
  "Run BODY in a buffer of the new file NAME with TEXT in MODE.
The file is in `toko-directory'.  The buffer is in the selected window.
Kill the buffer at the end."
  (declare (indent 3) (debug t))
  `(let ((buf (find-file-noselect (expand-file-name ,name toko-directory)))
         (transient-mark-mode t))
     (unwind-protect
         (with-current-buffer buf
           (insert ,text)
           (funcall ,mode)
           (goto-char (point-min))
           (set-window-buffer (selected-window) buf)
           ,@body)
       (with-current-buffer buf (set-buffer-modified-p nil))
       (kill-buffer buf))))

(defun toko-capture-test--region (beg end)
  "Make the active region from BEG to END."
  (goto-char beg)
  (push-mark end t t))

(defun toko-capture-test--card ()
  "Return the plist of the last card."
  (toko-card (caar (toko--select "SELECT id FROM cards ORDER BY rowid DESC LIMIT 1"))))

(defun toko-capture-test--board-of (card)
  "Return the name of the board of the CARD plist."
  (toko-board-name (car (toko-card-boards (plist-get card :id)))))

(ert-deftest toko-capture-test-org-region ()
  "An Org region: title without the heading mark and TODO, body, link, board Inbox."
  (toko-test--with-db
    (toko-capture-test--with-file "notes.org" "Intro\n* TODO Buy milk\nsome text\n" #'org-mode
      (toko-capture-test--region (line-beginning-position 2) (point-max))
      (toko-capture)
      (should-not (region-active-p))
      (let ((card (toko-capture-test--card))
            (file (expand-file-name "notes.org" toko-directory)))
        (should (equal (plist-get card :title) "Buy milk"))
        (should (equal (plist-get card :body)
                       (format "some text\n\nSource: [[file:%s::2][notes.org:2]]" file)))
        (should (eq (plist-get card :format) 'org))
        (should (equal (toko-capture-test--board-of card) "Inbox"))
        ;; The card is in the library at once.
        (should (equal (plist-get (car (toko-search "milk")) :id) (plist-get card :id)))))))

(ert-deftest toko-capture-test-markdown-region ()
  "A Markdown region: format markdown, no # in the title, a Markdown link."
  (toko-test--with-db
    (toko-capture-test--with-file "notes.md" "\n## Release plan\n" #'text-mode
      ;; markdown-mode is not installed: a text buffer with its name.
      (setq major-mode 'markdown-mode)
      (toko-capture-test--region (point-min) (point-max))
      (toko-capture)
      (let ((card (toko-capture-test--card)))
        (should (equal (plist-get card :title) "Release plan"))
        (should (eq (plist-get card :format) 'markdown))
        (should (equal (plist-get card :body)
                       (format "Source: [notes.md:1](file://%s)"
                               (expand-file-name "notes.md" toko-directory))))))))

(ert-deftest toko-capture-test-title ()
  "The title is the first non-empty line, without marks, at most 80 characters."
  (should (equal (toko-capture--split "\n\n  # Title  \n\nbody\n  more\n\n")
                 '("Title" . "body\n  more")))
  (should (equal (toko-capture--split "*** DONE Ship it") '("Ship it" . "")))
  (should (equal (toko-capture--split "#+TITLE: Notes") '("#+TITLE: Notes" . "")))
  (should (equal (toko-capture--split "TODO later") '("TODO later" . "")))
  (should (= (length (car (toko-capture--split (make-string 100 ?a)))) 80))
  ;; A long first line is cut in the title and stays whole in the body.
  (let ((line (concat "c'est bon. " (make-string 90 ?x) " fin")))
    (should (equal (toko-capture--split (concat line "\nmore"))
                   (cons (substring line 0 80) (concat line "\nmore")))))
  (should-not (toko-capture--split " \n\t\n")))

(ert-deftest toko-capture-test-code-region ()
  "A region of code: title NAME:LINE, an Org code block and an Org link."
  (toko-test--with-db
    (let ((toko-default-format 'org))
      (toko-capture-test--with-file "code.el" ";; Code\n(defun f ()\n  1)\n" #'emacs-lisp-mode
        (toko-capture-test--region (line-beginning-position 2) (point-max))
        (toko-capture)
        (let ((card (toko-capture-test--card)))
          (should (equal (plist-get card :title) "code.el:2"))
          (should (equal (plist-get card :body)
                         (format "#+begin_src emacs-lisp\n(defun f ()\n  1)\n#+end_src\n\n\
Source: [[file:%s::2][code.el:2]]"
                                 (expand-file-name "code.el" toko-directory))))
          (should (eq (plist-get card :format) 'org)))))
    ;; Markdown: a fenced block.  No file: no link.
    (let ((toko-default-format 'markdown))
      (with-temp-buffer
        (insert "x = 1\n")
        (python-mode)
        (should (equal (cdr (toko-capture--region (point-min) (point-max)))
                       '("```python\nx = 1\n```" markdown)))))))

(ert-deftest toko-capture-test-boards ()
  "The capture makes the board Inbox; `toko-capture-board' names another board."
  (toko-test--with-db
    (should-not (toko-boards))
    (with-temp-buffer
      (let ((transient-mark-mode t))
        (insert "First")
        (toko-capture-test--region (point-min) (point-max))
        (toko-capture)
        (should (equal (mapcar #'cadr (toko-boards)) '("Inbox")))
        (let ((toko-capture-board "Ideas"))
          (insert "\nSecond")
          (toko-capture-test--region (point-min) (point-max))
          (toko-capture))
        (should (equal (toko-capture-test--board-of (toko-capture-test--card)) "Ideas"))
        ;; A second card on a board goes to a free place.
        (insert "\nThird")
        (toko-capture-test--region (point-min) (point-max))
        (toko-capture)
        (should (= (caar (toko--select "SELECT count(*) FROM placements p JOIN boards b
                                          ON b.id = p.board WHERE b.name = 'Inbox'"))
                   2))
        (should (= (caar (toko--select "SELECT count(DISTINCT x || ',' || y) FROM placements p
                                          JOIN boards b ON b.id = p.board WHERE b.name = 'Inbox'"))
                   2))))))

(ert-deftest toko-capture-test-buffer ()
  "The capture buffer: Save makes a card, an empty buffer makes none."
  (toko-test--with-db
    (let ((win (selected-window)))
      (toko-capture)
      (should (equal (buffer-name) "*toko capture*"))
      (should toko-capture-mode)
      (should (derived-mode-p 'org-mode))
      (should (string-match-p "Save.*Cancel" (format "%s" header-line-format)))
      (should-not (eq (selected-window) win))
      (insert "Call Bob\nAbout the plan")
      (toko-capture-finish)
      (should-not (get-buffer "*toko capture*"))
      (should (eq (selected-window) win))
      (let ((card (toko-capture-test--card)))
        (should (equal (plist-get card :title) "Call Bob"))
        (should (equal (plist-get card :body) "About the plan")))
      ;; An empty buffer saves nothing.
      (toko-capture)
      (insert "  \n")
      (toko-capture-finish)
      (should-not (get-buffer "*toko capture*"))
      (should (= (caar (toko--select "SELECT count(*) FROM cards")) 1))
      ;; Cancel on an empty buffer asks nothing.
      (toko-capture)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) (error "Asked"))))
        (toko-capture-cancel))
      (should-not (get-buffer "*toko capture*"))
      ;; Cancel with text asks first.
      (toko-capture)
      (insert "Draft")
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
        (toko-capture-cancel))
      (should (get-buffer "*toko capture*"))
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
        (toko-capture-cancel))
      (should-not (get-buffer "*toko capture*"))
      (should (= (caar (toko--select "SELECT count(*) FROM cards")) 1)))))

(ert-deftest toko-capture-test-tags ()
  "`toko-capture-tags' go to the new card."
  (toko-test--with-db
    (let ((toko-capture-tags '("inbox")))
      (toko-capture)
      (insert "Tagged")
      (toko-capture-finish)
      (should (equal (plist-get (toko-capture-test--card) :tags) ":inbox:")))))

(ert-deftest toko-capture-test-keeps-point ()
  "The source buffer keeps its point and stays current; the window does not change."
  (toko-test--with-db
    (toko-capture-test--with-file "notes.org" "* One\n* Two\n" #'org-mode
      (let ((win (selected-window))
            (windows (window-list)))
        (toko-capture-test--region (point-min) (line-end-position))
        (toko-capture)
        (should (= (point) (point-min)))
        (should (eq (current-buffer) buf))
        (should (eq (selected-window) win))
        (should (eq (window-buffer win) buf))
        (should (equal (window-list) windows))
        ;; The board buffer exists, but no window shows it.
        (should (toko--boards))
        (should-not (get-buffer-window (car (toko--boards)) t))))))

(ert-deftest toko-capture-test-send-region ()
  "`toko-send-region' makes the card and sends it: an answer card comes on the board."
  (toko-test--with-db
    (let ((toko-agents `(("fake" :kind plain :program ,toko-test--fake-agent)))
          (toko-agent--confirmed nil)
          (process-environment (cons "FAKE_AGENT_DELAY=0" process-environment))
          (transient-mark-mode t))
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
        (with-temp-buffer
          (insert "Refactor the parser\nSplit it.")
          (toko-capture-test--region (point-min) (point-max))
          (toko-send-region)))
      (should (toko-test--wait
               (lambda () (toko--select "SELECT 1 FROM cards c JOIN placements p ON p.card = c.id
                                           WHERE c.title = 'Answer: Refactor the parser'"))))
      (let ((answer (car (toko-search "Answer"))))
        (should (string-match-p "Plan for \"Refactor the parser\"" (plist-get answer :body)))
        (should (equal (toko-capture-test--board-of answer) "Inbox")))
      ;; The edge from the question to the answer is in the database.
      (should (= (caar (toko--select "SELECT count(*) FROM edges")) 1)))))

(ert-deftest toko-capture-test-org-capture ()
  "An org-capture template with the target `toko-capture-org-target' makes a card."
  (toko-test--with-db
    (let ((org-capture-templates
           '(("k" "Toko card" plain (function toko-capture-org-target) "* Call Bob\n%i")))
          (org-capture-initial "About the plan"))
      (org-capture nil "k")
      (should org-capture-mode)
      (let ((base (buffer-base-buffer)))
        (org-capture-finalize)
        (should-not (buffer-live-p base)))
      (let ((card (toko-capture-test--card)))
        (should (equal (plist-get card :title) "Call Bob"))
        (should (equal (plist-get card :body) "About the plan"))
        (should (eq (plist-get card :format) 'org))
        (should (equal (toko-capture-test--board-of card) "Inbox")))
      ;; An abort makes no card.
      (org-capture nil "k")
      (let ((base (buffer-base-buffer)))
        (org-capture-kill)
        (should-not (buffer-live-p base)))
      (should (= (caar (toko--select "SELECT count(*) FROM cards")) 1)))))

(ert-deftest toko-capture-test-section-org ()
  "An Org section is the subtree: no tags in the title, no sibling heading."
  (toko-test--with-db
    (toko-capture-test--with-file "plan.org"
        "* TODO Plan :work:urgent:\nSome text\n** Step\nDo it\n* Other\nNo\n" #'org-mode
      (forward-line 1)
      (toko-capture-section)
      (let ((card (toko-capture-test--card)))
        (should (equal (plist-get card :title) "Plan"))
        (should (string-match-p "Step" (plist-get card :body)))
        (should-not (string-match-p "Other" (plist-get card :body)))
        (should (eq (plist-get card :format) 'org))
        (should (equal (toko-capture-test--board-of card) "Inbox"))))
    ;; Tags go out of an Org title only.
    (should (equal (toko-capture--title "* Plan :a:b:") "Plan"))
    (should (equal (toko-capture--title "Plan :a:b:") "Plan :a:b:"))))

(ert-deftest toko-capture-test-section-outline ()
  "An outline section stops at the next heading of the same level."
  (toko-test--with-db
    (toko-capture-test--with-file "notes.md" "# A\nintro\n## A1\ntext\n# B\nother\n" #'outline-mode
      (setq-local outline-regexp "#+")
      (forward-line 1)
      (toko-capture-section)
      (let ((card (toko-capture-test--card)))
        (should (equal (plist-get card :title) "A"))
        (should (string-match-p "\\`intro\n## A1\ntext\n\nSource: " (plist-get card :body)))
        (should-not (string-match-p "other" (plist-get card :body)))))))

(ert-deftest toko-capture-test-section-defun ()
  "In code, the section is the function at point, in a code block."
  (toko-test--with-db
    (let ((toko-default-format 'org))
      (toko-capture-test--with-file "code.el" "(defvar x 1)\n\n(defun f ()\n  1)\n" #'emacs-lisp-mode
        (forward-line 3)
        (toko-capture-section)
        (let ((card (toko-capture-test--card)))
          (should (equal (plist-get card :title) "code.el:3"))
          (should (string-prefix-p "#+begin_src emacs-lisp\n(defun f ()\n  1)\n#+end_src\n\nSource: "
                                   (plist-get card :body))))))))

(ert-deftest toko-capture-test-section-paragraph ()
  "In text, the section is the paragraph.  An empty line has nothing to capture."
  (toko-test--with-db
    (toko-capture-test--with-file "notes.txt" "First\nline\n\nSecond\nmore\n\n\n" #'text-mode
      (forward-line 4)
      (toko-capture-section)
      (let ((card (toko-capture-test--card)))
        (should (equal (plist-get card :title) "Second"))
        (should (string-prefix-p "more\n\nSource: " (plist-get card :body))))
      (goto-char (point-max))
      (should-error (toko-capture-section) :type 'user-error))))

(ert-deftest toko-capture-test-buffer-org-title ()
  "An Org buffer: the title is #+title, and this line is not in the body."
  (toko-test--with-db
    (toko-capture-test--with-file "notes.org" "#+title: Notes\n\n* One\ntext\n" #'org-mode
      (toko-capture-buffer (current-buffer))
      (let ((card (toko-capture-test--card)))
        (should (equal (plist-get card :title) "Notes"))
        (should (equal (plist-get card :body)
                       (format "* One\ntext\n\nSource: [[file:%s::1][notes.org:1]]"
                               (expand-file-name "notes.org" toko-directory))))))
    ;; Code: the title is the buffer name.
    (with-temp-buffer
      (insert "x = 1\n")
      (python-mode)
      (rename-buffer "calc.py")
      (should (equal (car (toko-capture--whole)) "calc.py")))))

(defun toko-capture-test--markdown-mode ()
  "Act as `markdown-mode', which is not installed in batch."
  (text-mode)
  (setq major-mode 'markdown-mode))

(ert-deftest toko-capture-test-file ()
  "A file that no buffer visits: a card, and no buffer stays on the file."
  (toko-test--with-db
    (let ((file (expand-file-name "readme.md" toko-directory))
          (auto-mode-alist (cons '("\\.md\\'" . toko-capture-test--markdown-mode) auto-mode-alist))
          (toko-default-format 'org))
      (write-region "# Readme\nHello\n" nil file)
      (toko-capture-file (list file))
      (let ((card (toko-capture-test--card)))
        (should (equal (plist-get card :title) "Readme"))
        (should (string-prefix-p "Hello\n\nSource: [readme.md:1]" (plist-get card :body)))
        (should (eq (plist-get card :format) 'markdown)))
      (should-not (find-buffer-visiting file))
      ;; A file that a buffer visits: the buffer stays.
      (let ((buf (find-file-noselect file)))
        (unwind-protect
            (progn (toko-capture-file (list file))
                   (should (buffer-live-p buf)))
          (kill-buffer buf)))
      ;; An image: no card.  A large file: ask first.
      (let ((png (expand-file-name "a.png" toko-directory))
            (big (expand-file-name "big.txt" toko-directory)))
        (write-region "x" nil png)
        (should-error (toko-capture-file (list png)) :type 'user-error)
        ;; Another binary file: no card, and no buffer stays.
        (let ((bin (expand-file-name "data.bin" toko-directory)))
          (let ((coding-system-for-write 'binary))
            (write-region "PK\3\4\0\0" nil bin))
          (should-error (toko-capture-file (list bin)) :type 'user-error)
          (should-not (find-buffer-visiting bin)))
        (write-region (make-string 200001 ?a) nil big)
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
          (toko-capture-file (list big))))
      (should (= (caar (toko--select "SELECT count(*) FROM cards")) 2)))))

(ert-deftest toko-capture-test-dired ()
  "In Dired, each marked file becomes a card."
  (toko-test--with-db
    (let ((buf (dired-noselect toko-directory)))
      (unwind-protect
          (with-current-buffer buf
            (dolist (name '("a.txt" "b.txt"))
              (write-region (concat name "\n") nil (expand-file-name name toko-directory)))
            (revert-buffer)
            (dolist (name '("a.txt" "b.txt"))
              (dired-goto-file (expand-file-name name toko-directory))
              (dired-mark 1))
            (call-interactively #'toko-capture-file))
        (kill-buffer buf)))
    (should (equal (mapcar #'car (toko--select "SELECT title FROM cards ORDER BY title"))
                   '("a.txt" "b.txt")))))

(ert-deftest toko-capture-test-from-board ()
  "From a board, the card goes to this board, and the default buffer is another one."
  (toko-test--with-db
    (let ((source (generate-new-buffer "source"))
          default)
      (unwind-protect
          (progn
            (with-current-buffer source (insert "From source\nbody"))
            (with-current-buffer (toko-board-buffer (toko-board-create "Work"))
              (cl-letf (((symbol-function 'read-buffer)
                         (lambda (_prompt def &rest _) (setq default def) (buffer-name source))))
                (call-interactively #'toko-capture-buffer)
                (should (bufferp default))
                (should-not (eq default (current-buffer)))))
            (let ((card (toko-capture-test--card)))
              (should (equal (plist-get card :title) "From source"))
              (should (equal (toko-capture-test--board-of card) "Work"))))
        (kill-buffer source)))))

(provide 'toko-capture-test)
;;; toko-capture-test.el ends here
