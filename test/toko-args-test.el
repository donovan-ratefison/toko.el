;;; toko-args-test.el --- Tests of the agent options and extra arguments  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The presets of
;; `toko-agent-flag-presets' and the extra arguments of a send: the
;; command line, the Options of the Send dialog, the remembered
;; choices, Run again, the queue, Send later and the confirmation.
;; Each test has a new database in a temporary directory, and the
;; agents are the fake agent script.

;;; Code:

(require 'ert)
(require 'ert-x)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-ui-test (expand-file-name "toko-ui-test" (file-name-directory (macroexp-file-name))))
(require 'toko-queue-test (expand-file-name "toko-queue-test" (file-name-directory (macroexp-file-name))))

(defconst toko-args-test--skip '("--dangerously-skip-permissions")
  "The arguments of the dangerous preset of claude.")

(defmacro toko-args-test--counting-asks (&rest body)
  "Run BODY with `yes-or-no-p' that says yes and counts in `asks'.
`prompts' is the list of the questions, the newest first."
  (declare (indent 0) (debug t))
  `(let ((asks 0) (prompts nil))
     (cl-letf (((symbol-function 'yes-or-no-p)
                (lambda (prompt) (cl-incf asks) (push prompt prompts) t)))
       ,@body)))

(ert-deftest toko-args-test-command ()
  "EXTRA comes after --model and before the :args of the agent; bad arguments are refused."
  (should (equal (toko-agent-command '(:kind claude :args ("--verbose")) "s1" nil "opus"
                                     '("--dangerously-skip-permissions" "--add-dir" "/tmp/a b"))
                 '("-p" "--output-format" "stream-json" "--verbose" "--include-partial-messages" "--resume" "s1" "--model" "opus"
                   "--dangerously-skip-permissions" "--add-dir" "/tmp/a b" "--verbose")))
  (should (equal (toko-agent-command '(:kind claude) "s1" t nil '("--effort" "high"))
                 '("-p" "--output-format" "stream-json" "--verbose" "--include-partial-messages" "--resume" "s1" "--fork-session"
                   "--effort" "high")))
  (should (equal (toko-agent-command '(:kind pi :args ("--thinking" "low")) "s2" nil "gpt-5"
                                     '("--tools" "read,grep,find,ls" "--approve"))
                 '("-p" "--mode" "json" "--session-id" "s2" "--model" "gpt-5"
                   "--tools" "read,grep,find,ls" "--approve" "--thinking" "low")))
  (should (equal (toko-agent-command '(:kind pi) "s2" t nil '("--no-context-files"))
                 '("-p" "--mode" "json" "--fork" "s2" "--no-context-files")))
  (should (equal (toko-agent-command '(:kind plain :args ("-n")) nil nil nil '("-b"))
                 '("-b" "-n")))
  ;; No extra: the command of before.
  (should (equal (toko-agent-command '(:kind claude) nil nil nil nil) '("-p" "--output-format" "stream-json" "--verbose" "--include-partial-messages")))
  ;; The options of toko, also as OPTION=VALUE, an empty argument and a newline.
  (dolist (case '((("--model" "opus") . "toko sets --model itself: use the Model choice")
                  (("--model=opus") . "toko sets --model itself: use the Model choice")
                  (("-p") . "toko sets -p itself")
                  (("--print") . "toko sets --print itself")
                  (("--output-format" "text") . "toko sets --output-format itself")
                  (("--resume" "x") . "toko sets --resume itself")
                  (("-r") . "toko sets -r itself")
                  (("--session-id" "x") . "toko sets --session-id itself")
                  (("--mode" "rpc") . "toko sets --mode itself")
                  (("--fork" "x") . "toko sets --fork itself")
                  (("--fork-session") . "toko sets --fork-session itself")
                  (("") . "An extra argument is empty")
                  (("a\nb") . "An extra argument contains a newline")))
    (should (equal (cadr (should-error (toko-agent-command '(:kind claude) nil nil nil (car case))
                                       :type 'user-error))
                   (cdr case)))
    (should-error (toko-agent-command '(:kind pi) nil nil nil (car case)) :type 'user-error))
  (should-error (toko-agent-command '(:kind claude) nil nil nil '(1)) :type 'user-error)
  ;; A plain agent has no options of toko: only empty and newline are refused.
  (should (equal (toko-agent-command '(:kind plain) nil nil nil '("-p")) '("-p")))
  (should-error (toko-agent-command '(:kind plain) nil nil nil '("a\nb")) :type 'user-error)
  ;; Presets: join and split.
  (should (equal (toko-agent-join-extra 'claude '("High effort" "Skip all" "Ask" "Gone") '("-x"))
                 '("--dangerously-skip-permissions" "--effort" "high" "-x")))
  (should (equal (toko-agent-split-extra 'claude '("--dangerously-skip-permissions" "--effort" "high" "-x"))
                 '(("Skip all" "High effort") "-x")))
  (should (equal (toko-agent-split-extra 'pi '("--effort" "high")) '(nil "--effort" "high")))
  (should-not (toko-agent-join-extra 'plain '("Skip all") nil))
  (should (equal (toko-agent--danger 'claude '("-x" "--dangerously-skip-permissions"))
                 toko-args-test--skip))
  (should-not (toko-agent--danger 'claude '("--effort" "high")))
  (should-not (toko-agent--danger 'pi toko-args-test--skip)))

(defun toko-args-test--caution ()
  "Return the caution text of the Permissions row (in Options), or nil."
  (plist-get (cl-find-if (lambda (i) (and (eq (plist-get i :face) 'dim)
                                          (string-prefix-p "Caution:" (plist-get i :text))))
                         (plist-get (cl-find "Options" (plist-get (rary-panel) :sections)
                                             :key (lambda (s) (plist-get s :label)) :test #'equal)
                                    :items))
             :text))

(ert-deftest toko-args-test-dialog ()
  "The Options of the Send dialog: presets per kind, Extra arguments, preview, last choices."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-ui-test--with-agents
        (let ((toko-agents (append toko-agents
                                   `(("cat" :kind plain :program ,toko-test--fake-agent))))
              (toko-ui--extra-histories nil)
              (toko-ui--extra-history nil))
          (with-current-buffer buf
            (rary-select (list q))
            (call-interactively #'toko-send-to-agent)
            ;; claude: the row Permissions (Ask by default, no caution), then
            ;; the switches without a detail.
            (should (equal (toko-ui-test--labels 'group:Permissions)
                           '("Ask" "Plan" "Accept edits" "Skip all")))
            (should (equal (toko-ui-test--value 'group:Permissions) "Ask"))
            (let ((toggles (cl-remove-if-not (lambda (i) (eq (plist-get i :type) 'toggle))
                                             (plist-get (cl-find "Options" (plist-get (rary-panel) :sections)
                                                                 :key (lambda (s) (plist-get s :label))
                                                                 :test #'equal)
                                                        :items))))
              (should (equal (mapcar (lambda (i) (plist-get i :label)) toggles)
                             '("High effort" "Clear context first")))
              (should-not (cl-some (lambda (i) (plist-get i :detail)) toggles)))
            (should-not (toko-args-test--caution))
            ;; Plan: no caution, one --permission-mode.
            (rary-panel--set 'group:Permissions "Plan")
            (should-not (toko-args-test--caution))
            (should (string-suffix-p "--include-partial-messages --permission-mode plan" (toko-ui-test--command)))
            (rary-panel--set 'group:Permissions "Accept edits")
            (should (string-suffix-p "--include-partial-messages --permission-mode acceptEdits" (toko-ui-test--command)))
            (rary-panel--set 'group:Permissions "Ask")
            (should (string-suffix-p "--include-partial-messages" (toko-ui-test--command)))
            (should (equal (toko-ui-test--value 'extra) ""))
            (should (equal (plist-get (toko-ui-test--item 'extra) :placeholder) "Extra arguments: --flag value"))
            ;; pi: its presets; plain: no preset, but Extra arguments.
            (rary-panel--set 'agent "fake-pi")
            (should (toko-ui-test--item 'flag:Read-only\ tools))
            (should-not (toko-ui-test--item 'group:Permissions))
            (rary-panel--set 'agent "cat")
            (should-not (cl-find-if (lambda (kv) (string-match-p "\\`\\(flag\\|group\\):"
                                                                 (symbol-name (car kv))))
                                    (rary-panel-values)))
            (should (toko-ui-test--item 'extra))
            (rary-panel--set 'agent "fake")
            ;; Skip all shows its caution.  The field Extra arguments, with
            ;; quotes: the minibuffer edits it, and the command line
            ;; changes at each key.
            (rary-panel--set 'group:Permissions "Skip all")
            (should (equal (toko-args-test--caution)
                           (concat "Caution: The agent runs every tool without asking."
                                   " Use it only in a folder you trust.")))
            (let ((real (symbol-function 'toko-ui--send-change))
                  (commands nil))
              (cl-letf (((symbol-function 'toko-ui--send-change)
                         (lambda (values) (funcall real values) (push (toko-ui-test--command) commands))))
                (ert-simulate-keys (kbd "- x SPC \" / t m p / m y SPC d i r \" RET")
                  (rary-panel-edit 'extra)))
              (should (equal (car commands)
                             (concat toko-test--fake-agent " -p --output-format stream-json --verbose --include-partial-messages"
                                     " --dangerously-skip-permissions -x "
                                     (shell-quote-argument "/tmp/my dir"))))
              ;; One command per key; an open quote leaves the arguments out.
              (should (= (length commands) 16))
              (should (member (concat toko-test--fake-agent " -p --output-format stream-json --verbose --include-partial-messages"
                                      " --dangerously-skip-permissions")
                              commands)))
            (should (equal (car toko-ui--extra-history) "-x \"/tmp/my dir\""))
            (rary-panel--set 'extra "--add-dir \"/tmp/my dir\" --effort high")
            (should-not (plist-get (toko-ui-test--item 'extra) :error))
            ;; The preview has 3 lines with text.
            (should (equal (plist-get (cl-find 'code (cl-loop for sec in (plist-get (rary-panel) :sections)
                                                              append (plist-get sec :items))
                                               :key (lambda (i) (plist-get i :face)))
                                      :text)
                           "Refactor the parser\nSplit it."))
            ;; The preview: the presets, then the extra arguments, at their place.
            (should (equal (toko-ui-test--command)
                           (concat toko-test--fake-agent " -p --output-format stream-json --verbose --include-partial-messages"
                                   " --dangerously-skip-permissions --add-dir "
                                   (shell-quote-argument "/tmp/my dir") " --effort high")))
            ;; Refused arguments show why under the field, and Send refuses them.
            (dolist (case '(("--model opus" . "toko sets --model itself: use the Model choice")
                            ("-p" . "toko sets -p itself")
                            ("--session-id=x" . "toko sets --session-id itself")
                            ("\"a\nb\"" . "An extra argument contains a newline")
                            ("\"\"" . "An extra argument is empty")
                            ("--add-dir \"/tmp" . "A quote is not closed")))
              (rary-panel--set 'extra (car case))
              (should (equal (plist-get (toko-ui-test--item 'extra) :error) (cdr case)))
              (should (string-suffix-p "--include-partial-messages --dangerously-skip-permissions" (toko-ui-test--command))))
            (should (equal (cadr (should-error (rary-panel--press 'send) :type 'user-error))
                           "A quote is not closed"))
            (should (eq rary-panel--focus 'extra))
            (should (equal (toko-ui-test--value 'extra) "--add-dir \"/tmp"))
            (should-not (toko-agent-runs))
            ;; Empty: no extra arguments.
            (rary-panel--set 'extra "")
            (should (string-suffix-p "--include-partial-messages --dangerously-skip-permissions" (toko-ui-test--command)))
            (rary-panel--set 'extra "--add-dir /tmp")
            ;; A change of an other value keeps the arguments.
            (rary-panel--set 'model "opus")
            (should (equal (toko-ui-test--value 'extra) "--add-dir /tmp"))
            (rary-panel--set 'model 'default)
            ;; Send sends with them, and the dangerous preset asks.
            (toko-args-test--counting-asks
              (rary-panel--press 'send)
              (should (= asks 1)))
            (should (toko-send-test--wait-answers q 1))
            (should (equal (car (last (toko-test--log log)))
                           "-p --output-format stream-json --verbose --include-partial-messages --dangerously-skip-permissions --add-dir /tmp"))
            (should (equal (toko-setting "send:fake")
                           '(:model nil :context "card" :clear nil :flags ("Skip all")
                                    :extra ("--add-dir" "/tmp"))))
            ;; The next dialog starts with them.
            (rary-select (list q))
            (call-interactively #'toko-send-to-agent)
            (should (equal (toko-ui-test--value 'group:Permissions) "Skip all"))
            (should-not (toko-ui-test--value 'flag:High\ effort))
            (should (equal (toko-ui-test--value 'extra) "--add-dir /tmp"))
            ;; An other agent has its own last choices and history.
            (rary-panel--set 'agent "fake-pi")
            (should (equal (toko-ui-test--value 'extra) ""))
            (should-not toko-ui--extra-history)
            (should (string-suffix-p "-p --mode json" (toko-ui-test--command)))
            (rary-panel--set 'agent "fake")
            (should (equal (car toko-ui--extra-history) "-x \"/tmp/my dir\""))
            (rary-panel-cancel)
            ;; C-u a uses them too.
            (rary-select (list q))
            (toko-args-test--counting-asks
              (let ((current-prefix-arg '(4)))
                (call-interactively #'toko-send-to-agent))
              (should (= asks 1)))
            (should-not (rary-panel))
            (should (toko-send-test--wait-answers q 2))
            (should (equal (car (last (toko-test--log log)))
                           (concat "-p --output-format stream-json --verbose --include-partial-messages --resume fake-session-1"
                                   " --dangerously-skip-permissions --add-dir /tmp")))))))))

(ert-deftest toko-args-test-runs ()
  "The extra arguments go through the run, Run again, the queue and Send later."
  (toko-queue-test--with-agent
    ;; A run: the log, the live node and the runs list.
    (let* ((live (toko-agent-send (rary-node q) "fake" :extra '("--effort" "high")))
           (run (gethash live toko-agent--runs)))
      (should (equal (plist-get run :extra) '("--effort" "high")))
      (should (equal (last (plist-get run :command) 2) '("--effort" "high")))
      (with-current-buffer (save-window-excursion (toko-runs) (get-buffer "*toko runs*"))
        (should (equal (aref (cadr (car tabulated-list-entries)) 4) "--effort high")))
      (should (toko-test--wait (lambda () (toko-queue-test--answers q)) 20))
      (should (equal (car (last (toko-test--log log))) "-p --output-format stream-json --verbose --include-partial-messages --effort high")))
    ;; Run again keeps them.
    (let* ((live (let ((process-environment (cons "FAKE_AGENT_ERROR=No" process-environment)))
                   (toko-agent-send (rary-node q) "fake" :clear t :extra '("--add-dir" "/tmp/a b"))))
           (run (gethash live toko-agent--runs)))
      (should (toko-test--wait (lambda () (not (process-live-p (plist-get run :process))))))
      (should (toko-test--wait (lambda () (string-prefix-p "fake could not answer" (toko-queue-test--title live)))))
      (let ((again (toko-agent-run-again live)))
        (should (equal (plist-get (gethash again toko-agent--runs) :extra) '("--add-dir" "/tmp/a b")))
        (should (toko-test--wait (lambda () (null (rary-node again))) 20))
        (should (equal (last (toko-test--log log) 2)
                       '("-p --output-format stream-json --verbose --include-partial-messages --add-dir /tmp/a b"
                         "-p --output-format stream-json --verbose --include-partial-messages --add-dir /tmp/a b")))))
    ;; A queued send keeps them.
    (let* ((q2 (toko-queue-test--card "Second card"))
           (_ (toko-agent-send (rary-node q) "fake" :clear t))
           (l2 (toko-agent-send (rary-node q2) "fake" :clear t :extra '("--effort" "max"))))
      (should (plist-get (gethash l2 toko-agent--runs) :queued))
      (should (equal (plist-get (gethash l2 toko-agent--runs) :extra) '("--effort" "max")))
      (should (equal (plist-get (cadr (toko-agent-runs)) :extra) '("--effort" "max")))
      (should (toko-test--wait (lambda () (toko-queue-test--answers q2)) 20))
      (should (equal (car (last (toko-test--log log))) "-p --output-format stream-json --verbose --include-partial-messages --effort max")))
    ;; Send later saves them as JSON and the due send uses them.
    (let* ((n (length (toko-test--log log)))
           (id (toko-send-later (rary-node q) "fake" (+ (float-time) 1) 'card t nil
                                '("--add-dir" "/tmp/x y"))))
      (should (equal (toko--select "SELECT extra FROM scheduled WHERE id = ?" (list id))
                     '(("[\"--add-dir\",\"/tmp/x y\"]"))))
      (should (toko-test--wait (lambda () (not (toko--select "SELECT 1 FROM scheduled"))) 20))
      (should (toko-test--wait (lambda () (> (length (toko-test--log log)) n)) 20))
      (should (equal (car (last (toko-test--log log))) "-p --output-format stream-json --verbose --include-partial-messages --add-dir /tmp/x y")))
    ;; Without extra arguments, the column stays empty.
    (toko-send-later (rary-node q) "fake" (+ (float-time) 3600))
    (should (equal (toko--select "SELECT extra FROM scheduled") '((nil))))))

(ert-deftest toko-args-test-migrate ()
  "A database at version 7 gets the column extra and keeps its scheduled sends."
  (toko-test--with-db
    (let ((db (sqlite-open (expand-file-name "toko.db" toko-directory))))
      (dolist (steps (take 7 toko--migrations))
        (dolist (sql steps)
          (sqlite-execute db sql)))
      (sqlite-execute db "PRAGMA user_version = 7")
      (sqlite-execute db "INSERT INTO cards (id, title, created, updated) VALUES ('c1', 'Old', 1, 1)")
      (sqlite-execute db "INSERT INTO boards (id, name) VALUES (1, 'B')")
      (sqlite-execute db "INSERT INTO scheduled (card, board, agent, model, context, clear, at)
                          VALUES ('c1', 1, 'claude', 'opus', 'card', 0, 1e12)")
      (sqlite-close db))
    (should (= (caar (toko--select "PRAGMA user_version")) (length toko--migrations)))
    (should (equal (toko--select "SELECT agent, model, extra FROM scheduled")
                   '(("claude" "opus" nil))))
    (toko-queue-cancel (caar (toko--select "SELECT id FROM scheduled")))))

(ert-deftest toko-args-test-confirm ()
  "The question key has the extra arguments; a dangerous preset asks at each send."
  (toko-queue-test--with-agent
    (let ((dir (abbreviate-file-name (file-name-as-directory (expand-file-name "~/"))))
          (process-environment (cons "FAKE_AGENT_DELAY=0" process-environment)))
      (toko-args-test--counting-asks
        (cl-flet ((send (&rest extra)
                    (let ((live (toko-agent-send (rary-node q) "fake" :extra extra)))
                      (should (toko-test--wait (lambda () (null (rary-node live))) 20)))))
          ;; Once per command and directory.
          (send)
          (send)
          (should (= asks 1))
          ;; A new flag is a new command.
          (send "--effort" "high")
          (should (= asks 2))
          (should (string-match-p "--include-partial-messages --effort high' in " (car prompts)))
          (send "--effort" "high")
          (should (= asks 2))
          ;; The dangerous preset asks each time, with its own text.
          (send "--dangerously-skip-permissions")
          (send "--dangerously-skip-permissions")
          (should (= asks 4))
          (should (equal (car prompts)
                         (format "Run %s with --dangerously-skip-permissions in %s? The agent can run any command without asking. "
                                 toko-test--fake-agent dir)))))
      ;; Two sends with it: the second waits in the queue and asks once, at the send.
      (setq process-environment (cons "FAKE_AGENT_DELAY=1" process-environment))
      (toko-args-test--counting-asks
        (let ((q2 (toko-queue-test--card "Second card")))
          (toko-agent-send (rary-node q) "fake" :extra toko-args-test--skip)
          (toko-agent-send (rary-node q2) "fake" :extra toko-args-test--skip)
          (should (= asks 2))
          (should (toko-test--wait (lambda () (toko-queue-test--answers q2)) 20))
          (should (= asks 2))))
      ;; Send later asks when it is scheduled, not when it starts.
      (toko-args-test--counting-asks
        (let ((n (length (toko-test--log log))))
          (toko-send-later (rary-node q) "fake" (+ (float-time) 1) nil nil nil toko-args-test--skip)
          (should (= asks 1))
          (should (toko-test--wait (lambda () (and (> (length (toko-test--log log)) n)
                                                   (null (toko-agent-runs))))
                                   20))
          (should (= asks 1))))
      ;; A no runs nothing and saves nothing.
      (let ((n (length (toko-test--log log))))
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
          (should-error (toko-agent-send (rary-node q) "fake" :extra toko-args-test--skip)
                        :type 'user-error)
          (should-error (toko-send-later (rary-node q) "fake" (+ (float-time) 1) nil nil nil
                                         toko-args-test--skip)
                        :type 'user-error))
        (should-not (toko--select "SELECT 1 FROM scheduled"))
        (should-not (toko-agent-runs))
        (should (= (length (toko-test--log log)) n))))))

(provide 'toko-args-test)
;;; toko-args-test.el ends here
