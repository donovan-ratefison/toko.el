;;; toko-term-test.el --- Tests of Open in terminal  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  `toko-agent-open-terminal' opens the
;; session of an answer in the interactive mode of its agent, in a
;; terminal buffer.  The real runs use the terminal of Emacs (term) and
;; the fake agent: it waits for its input, so its process stays live.
;; The choice of the terminal replaces `require' and the functions of
;; package.el: nothing is installed or downloaded.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-thread)
(require 'toko-palette)
;; Loaded before the tests: a load in a test would replace their stubs.
(require 'package)

(ert-deftest toko-term-test-command ()
  "claude resumes the session, pi uses its ID; no option of the print mode; plain is refused."
  (let ((args '("-p" "--output-format" "stream-json" "--verbose" "--include-partial-messages"
                "--mode" "json" "--output-format=json" "--print" "--thinking" "low")))
    (should (equal (toko-agent-terminal-command (list :kind 'claude :program "claude" :args args) "s1")
                   '("claude" "--resume" "s1" "--thinking" "low")))
    (should (equal (toko-agent-terminal-command (list :kind 'pi :program "/opt/pi" :args args) "s2")
                   '("/opt/pi" "--session-id" "s2" "--thinking" "low")))
    (should (equal (cadr (should-error (toko-agent-terminal-command
                                        (list :kind 'plain :program "cat") "s3")
                                       :type 'user-error))
                   "A plain agent has no conversation to open in a terminal"))))

(defmacro toko-term-test--with-packages (available &rest body)
  "Run BODY when the terminal packages AVAILABLE (a list) load.
`package-activate-all' adds the list `activated' to them, and a yes to
the install question adds eat.  The variables `asked' and `installed'
count the questions and the installs."
  (declare (indent 1) (debug t))
  `(let* ((loads ,available)
          (activated nil)
          (answer nil)
          (asked 0)
          (installed nil)
          (toko-agent--eat-asked nil)
          ;; When a stub misses, package.el finds nothing to install.
          (package-archives nil)
          (package-user-dir (make-temp-file "toko-term-elpa-" t))
          (real (symbol-function 'require)))
     (unwind-protect
         (cl-letf (((symbol-function 'require)
                    (lambda (feature &rest args)
                      (if (memq feature '(eat vterm))
                          (car (memq feature loads))
                        (apply real feature args))))
                   ((symbol-function 'package-activate-all)
                    (lambda () (setq loads (append loads activated))))
                   ((symbol-function 'y-or-n-p) (lambda (_) (cl-incf asked) answer))
                   ((symbol-function 'package-read-all-archive-contents) #'ignore)
                   ((symbol-function 'package-refresh-contents) #'ignore)
                   ((symbol-function 'package-install)
                    (lambda (pkg &rest _) (push pkg installed) (push pkg loads))))
           ,@body)
       (delete-directory package-user-dir t))))

(ert-deftest toko-term-test-kind ()
  "auto: eat, else vterm, else term; the packages of Emacs -Q activate first."
  (let ((toko-agent-terminal 'auto))
    (toko-term-test--with-packages '(vterm eat)
      (should (eq (toko-agent--terminal-kind) 'eat)))
    (toko-term-test--with-packages '(vterm)
      (should (eq (toko-agent--terminal-kind) 'vterm)))
    ;; Installed but not active (emacs -Q).
    (toko-term-test--with-packages nil
      (setq activated '(vterm))
      (should (eq (toko-agent--terminal-kind) 'vterm))
      (should (= asked 0))))
  (let ((toko-agent-terminal 'term))
    (toko-term-test--with-packages '(eat)
      (should (eq (toko-agent--terminal-kind) 'term))))
  (let ((toko-agent-terminal 'vterm))
    (toko-term-test--with-packages '(eat)
      (should (equal (cadr (should-error (toko-agent--terminal-kind) :type 'user-error))
                     "The package vterm is not installed")))))

(ert-deftest toko-term-test-install ()
  "Without eat and vterm, toko asks one time to install eat; no gives term."
  (let ((toko-agent-terminal 'auto))
    (toko-term-test--with-packages nil
      (should (eq (toko-agent--terminal-kind) 'term))
      (should (eq (toko-agent--terminal-kind) 'term))
      (should (= asked 1))
      (should-not installed))
    (toko-term-test--with-packages nil
      (setq answer t)
      (should (eq (toko-agent--terminal-kind) 'eat))
      (should (equal installed '(eat)))
      (should (= asked 1)))))

(ert-deftest toko-term-test-open-and-guard ()
  "The terminal resumes the session; a send of that session stops while it runs."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((toko-agent-terminal 'term)
                 (a1 (toko-test--send q))
                 (q2 (toko-place-card (toko-card-create :title "Second card" :body "More.")))
                 (closed nil)
                 (term (save-current-buffer (toko-agent-open-terminal a1)))
                 (proc (get-buffer-process term)))
            (should (equal (buffer-name term) "*toko term: fake Answer: Refactor the parser*"))
            (should (eq (buffer-local-value 'major-mode term) 'term-mode))
            (should (equal (last (process-command proc) 3)
                           (list toko-test--fake-agent "--resume" "fake-session-1")))
            (should (process-live-p proc))
            ;; The question card finds the session of its answer: the same buffer.
            (should (eq (save-current-buffer (toko-agent-open-terminal (toko--node-card (rary-node q)))) term))
            (should (equal (cadr (should-error (toko-send-to-agent (rary-node q2) "fake")
                                               :type 'user-error))
                           (format "The conversation is open in a terminal (%s). Close it first"
                                   (buffer-name term))))
            (should-not (toko-thread-children (toko--node-card (rary-node q2))))
            (cl-letf (((symbol-function 'message)
                       (lambda (fmt &rest args) (push (apply #'format fmt args) closed))))
              (let ((kill-buffer-query-functions nil))
                (kill-buffer term))
              (should (toko-test--wait (lambda () (not (process-live-p proc))))))
            (should (member "The conversation continues from the board: the next send resumes it"
                            closed))
            (should (toko-test--send q2))
            (should (equal (car (last (toko-test--log log)))
                           "-p --output-format stream-json --verbose --include-partial-messages --resume fake-session-1"))))))))

(ert-deftest toko-term-test-refused ()
  "A card without a session and a remote agent with term are refused; nothing opens."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (with-current-buffer buf
        (let ((card (toko--node-card (rary-node q)))
              (toko-agents '(("pi-tower" :kind pi :directory "/ssh:tower:/srv/app")))
              (toko-agent-terminal 'term)
              (buffers (buffer-list)))
          (should (equal (cadr (should-error (toko-agent-open-terminal card) :type 'user-error))
                         "This card has no conversation of claude or pi"))
          (toko-thread-add card nil "answer" "pi-tower" "s-remote")
          (cl-letf (((symbol-function 'toko-agent--check) (lambda (&rest _) "/ssh:tower:/srv/app/")))
            (should (equal (cadr (should-error (toko-agent-open-terminal card) :type 'user-error))
                           "Open in terminal works only for a local agent")))
          (should (equal (buffer-list) buffers)))))))

(ert-deftest toko-term-test-entry-points ()
  "Menu item, More row and thread chip on an answer with a session; a palette row."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (with-current-buffer buf
        (let* ((node (rary-node q))
               (card (toko--node-card node))
               (has (lambda ()
                      (list (and (lookup-key (toko--context-menu (make-sparse-keymap) (list 'node q) 0 0)
                                             [toko-open-terminal])
                                 t)
                            (and (assq 'terminal (toko--card-actions node)) t)))))
          (should (equal (funcall has) '(nil nil)))
          (toko-thread-add card nil "answer" "fake" "s1")
          (should (equal (funcall has) '(t t)))
          (should (assq 'toko-agent-open-terminal toko-palette-commands))
          (let ((thread (toko-thread card)))
            (unwind-protect
                (with-current-buffer thread
                  (should (string-search "[Open in terminal]" (buffer-string))))
              (kill-buffer thread))))))))

(provide 'toko-term-test)
;;; toko-term-test.el ends here
