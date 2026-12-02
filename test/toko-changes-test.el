;;; toko-changes-test.el --- Tests of the changes of an agent run  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The snapshot of a git folder, the
;; changes of a run, the diff buffer and its entry points.  Each test
;; has a new database in a temporary directory (the macros of
;; toko-test.el) and makes its git repository there.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-history)
(require 'toko-palette)

(defun toko-changes-test--git (dir &rest args)
  "Run git with ARGS in DIR and return its output.  Fail the test when git fails."
  (let ((default-directory (file-name-as-directory dir)))
    (with-temp-buffer
      (should (zerop (apply #'call-process "git" nil t nil args)))
      (buffer-string))))

(defun toko-changes-test--write (dir file text)
  "Write TEXT in FILE of DIR."
  (write-region text nil (expand-file-name file dir) nil 'silent))

(defun toko-changes-test--repo ()
  "Make a git repository in `toko-directory' and return its folder.
a.txt is committed, then changed; b.txt is new; ignored.txt is ignored."
  (let ((dir (expand-file-name "repo/" toko-directory)))
    (make-directory dir t)
    (toko-changes-test--git dir "init" "-q")
    (toko-changes-test--git dir "config" "user.email" "test@example.com")
    (toko-changes-test--git dir "config" "user.name" "Test")
    (toko-changes-test--write dir "a.txt" "one\n")
    (toko-changes-test--write dir ".gitignore" "ignored.txt\n")
    (toko-changes-test--git dir "add" "-A")
    (toko-changes-test--git dir "commit" "-q" "-m" "First")
    (toko-changes-test--write dir "a.txt" "one\nmod\n")
    (toko-changes-test--write dir "b.txt" "new\n")
    (toko-changes-test--write dir "ignored.txt" "x\n")
    dir))

(defun toko-changes-test--snapshot (dir &optional before)
  "Return the snapshot of DIR, from BEFORE (`toko-agent--snapshot'): wait for git."
  (let ((done nil))
    (toko-agent--snapshot dir (lambda (v) (setq done (list v))) before)
    (should (toko-test--wait (lambda () done)))
    (car done)))

(ert-deftest toko-changes-test-snapshot ()
  "A snapshot is a tree of the work tree; the index and the status do not change.
Git runs in a process, without `call-process': the call returns before git ends."
  (toko-test--with-db
    (let* ((dir (toko-changes-test--repo))
           (status (toko-changes-test--git dir "status" "--porcelain"))
           (done nil)
           (snap (cl-letf (((symbol-function 'call-process) (lambda (&rest _) (error "No call-process"))))
                   (toko-agent--snapshot dir (lambda (v) (setq done (list v))))
                   (should-not done)
                   (should (toko-test--wait (lambda () done)))
                   (car done))))
      (should (equal (car snap) (directory-file-name (file-truename dir))))
      (should (equal (toko-changes-test--git dir "ls-tree" "-r" "--name-only" (cadr snap))
                     ".gitignore\na.txt\nb.txt\n"))
      (should (equal (toko-changes-test--git dir "show" (concat (cadr snap) ":a.txt")) "one\nmod\n"))
      (should (equal (toko-changes-test--git dir "status" "--porcelain") status))
      (should (equal (toko-changes-test--git dir "diff" "--cached") ""))
      ;; The same files give the same tree, and no changed file.
      (should (equal (toko-changes-test--snapshot dir (cadr snap)) (list (car snap) (cadr snap) 0)))
      (toko-changes-test--write dir "c.txt" "c\n")
      (should (= (nth 2 (toko-changes-test--snapshot dir (cadr snap))) 1))
      (should-not (toko-changes-test--snapshot toko-directory))
      (should-not (toko-changes-test--snapshot nil))
      (should-not (toko-changes-test--snapshot "/ssh:host:/srv/app/")))))

(defmacro toko-changes-test--with-agents (&rest body)
  "Run BODY on a board with the plain agents \"edit\" and \"same\" in a new repo.
\"edit\" adds new.txt and a line to a.txt, \"same\" changes nothing,
\"slow\" waits 1 second, then adds a line to a.txt.
BODY runs in the board buffer with `q' the question node and `dir' the repo."
  (declare (indent 0) (debug t))
  `(toko-test--with-db
     (pcase-let* ((dir (toko-changes-test--repo))
                  (`(,buf ,q) (toko-test--agent-board)))
       (toko-test--with-fake-claude
         (let ((toko-agents
                `(("edit" :kind plain :program "sh" :directory ,dir
                   :args ("-c" "cat >/dev/null; echo added > new.txt; echo two >> a.txt; echo Done"))
                  ("same" :kind plain :program "sh" :directory ,dir
                   :args ("-c" "cat >/dev/null; echo Same"))
                  ("slow" :kind plain :program "sh" :directory ,dir
                   :args ("-c" "cat >/dev/null; sleep 1; echo two >> a.txt; echo Slow"))))
               (toko-agent-notify 'never))
           (with-current-buffer buf
             ,@body))))))

(ert-deftest toko-changes-test-run ()
  "A run that changes 2 files: the row, the footer, the diff buffer and the undo of a hunk."
  (toko-changes-test--with-agents
    (toko-send-to-agent (rary-node q) "edit")
    (should (toko-test--wait (lambda () (toko-thread-children (toko--node-card (rary-node q))))))
    (should (toko-test--wait (lambda () (cl-some #'toko-agent-card-changes
                                                 (toko-thread-children (toko--node-card (rary-node q)))))))
    (let* ((card (car (toko-thread-children (toko--node-card (rary-node q)))))
           (changes (toko-agent-card-changes card))
           (buf (toko-review-changes card)))
      (should (= (plist-get changes :files) 2))
      (should (string-suffix-p " · 2 files changed" (toko-agent-card-footer card)))
      (should (equal (rary-node-footer (toko--card-node card)) (toko-agent-card-footer card)))
      (with-current-buffer buf
        (should (equal (buffer-name) "*toko changes: Answer: Refactor the parser*"))
        (should (eq major-mode 'toko-changes-mode))
        ;; The stat and the context lines have the fixed font too.
        (should (memq 'fixed-pitch (alist-get 'diff-context face-remapping-alist)))
        (should (equal default-directory (file-name-as-directory (plist-get changes :dir))))
        (should (string-match-p "^ a\\.txt +| 1 \\+\n new\\.txt +| 1 \\+" (buffer-string)))
        (should (string-match-p "^\\+two$" (buffer-string)))
        (should (string-match-p "^\\+added$" (buffer-string)))
        (should-not (string-match-p "Another send" (buffer-string)))
        ;; Undo the hunk of a.txt: its buffer gets the text of before the run.
        (goto-char (point-min))
        (re-search-forward "^\\+two$")
        (toko-changes-undo-hunk)
        (with-current-buffer (find-buffer-visiting (expand-file-name "a.txt" dir))
          (should (equal (buffer-string) "one\nmod\n"))
          (set-buffer-modified-p nil)
          (kill-buffer))
        (kill-buffer))
      ;; The thread shows a chip.
      (let ((thread (toko-thread card)))
        (should (string-match-p "\\[Review changes\\]   2 files changed"
                                (with-current-buffer thread (buffer-string))))
        (kill-buffer thread)))
    ;; A run that changes nothing: no row, no count in the footer.
    (toko-send-to-agent (rary-node q) "same" nil t)
    (should (toko-test--wait (lambda () (= 2 (length (toko-thread-children (toko--node-card (rary-node q))))))))
    (let ((card (cadr (toko-thread-children (toko--node-card (rary-node q))))))
      (should-not (toko-agent-card-changes card))
      (should-not (string-match-p "changed" (or (toko-agent-card-footer card) ""))))))

(ert-deftest toko-changes-test-shared ()
  "Two sends in one work tree at the same time: Review changes says it."
  (toko-changes-test--with-agents
    (let ((card (toko--node-card (rary-node q))))
      (toko-send-to-agent (rary-node q) "slow")
      (toko-send-to-agent (rary-node q) "same")
      (should (toko-test--wait (lambda () (cl-some #'toko-agent-card-changes (toko-thread-children card)))
                               20))
      (let ((answer (cl-find-if #'toko-agent-card-changes (toko-thread-children card))))
        (should (plist-get (toko-agent-answer-stats answer) :shared))
        (with-current-buffer (toko-review-changes answer)
          (should (string-prefix-p "Another send ran in this project at the same time: the diff can include its changes.\n\n a.txt"
                                   (buffer-string)))
          (kill-buffer))))))

(ert-deftest toko-changes-test-migrate ()
  "A database at version 11 gets the table changes and keeps its threads."
  (toko-test--with-db
    (let ((db (sqlite-open (expand-file-name "toko.db" toko-directory))))
      (dolist (steps (take 11 toko--migrations))
        (dolist (sql steps)
          (sqlite-execute db sql)))
      (sqlite-execute db "PRAGMA user_version = 11")
      (sqlite-execute db "INSERT INTO cards (id, title, created, updated) VALUES ('c1', 'Old', 1, 1)")
      (sqlite-execute db "INSERT INTO threads (card, role, agent, created) VALUES ('c1', 'answer', 'pi', 1)")
      (sqlite-close db))
    (should (= (caar (toko--select "PRAGMA user_version")) (length toko--migrations)))
    (should (equal (plist-get (toko-thread-row "c1") :agent) "pi"))
    (should-not (toko-agent-card-changes "c1"))
    (toko--exec "INSERT INTO changes (card, dir, before, after, files) VALUES ('c1', '/d', 'b', 'a', 1)")
    (should (equal (toko-agent-card-changes "c1") '(:dir "/d" :before "b" :after "a" :files 1)))
    (should (equal (toko-agent-card-footer "c1") "1 file changed"))))

(ert-deftest toko-changes-test-entry-points ()
  "The menu item and the More row show only on a card with changes; the palette has a row."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (with-current-buffer buf
        (let* ((node (rary-node q))
               (card (toko--node-card node))
               (has (lambda (key)
                      (list (and (lookup-key (toko--context-menu (make-sparse-keymap) (list 'node q) 0 0)
                                             [toko-review-changes])
                                 t)
                            (and (assq key (toko--card-actions node)) t)))))
          (should (equal (funcall has 'toko-review-changes) '(nil nil)))
          (should-error (toko-review-changes card) :type 'user-error)
          (toko--exec "INSERT INTO changes (card, dir, before, after, files) VALUES (?, ?, 'b', 'a', 1)"
                      (list card toko-directory))
          (should (equal (funcall has 'toko-review-changes) '(t t)))
          ;; The snapshots are not in git: a user error.
          (should-error (toko-review-changes card) :type 'user-error)
          (should (assq 'toko-review-changes toko-palette-commands)))))))

(provide 'toko-changes-test)
;;; toko-changes-test.el ends here
