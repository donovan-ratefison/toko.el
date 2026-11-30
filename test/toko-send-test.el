;;; toko-send-test.el --- Tests of the data of the Send dialog  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The models, the one entry point
;; `toko-agent-send', the remembered choices, the agents of the table
;; agents and `toko-agent-send-options'.  Each test has a new database
;; in a temporary directory (the macros of toko-test.el).

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-queue)

(defun toko-send-test--answer (node)
  "Return the last answer card of the card of NODE, or nil."
  (car (last (cl-remove-if-not (lambda (c) (equal (plist-get (toko-thread-row c) :role) "answer"))
                               (toko-thread-children (toko--node-card (rary-node node)))))))

(defun toko-send-test--wait-answers (node n)
  "Wait until the card of NODE has N answers.  Return non-nil on success."
  (toko-test--wait
   (lambda ()
     (= n (cl-count-if (lambda (c) (equal (plist-get (toko-thread-row c) :role) "answer"))
                       (toko-thread-children (toko--node-card (rary-node node))))))
   20))

(ert-deftest toko-send-test-command-model ()
  "MODEL comes after the arguments of toko and before :args; a bad model is refused."
  (should (equal (toko-agent-command '(:kind claude :args ("--verbose")) "s1" nil "opus")
                 '("-p" "--output-format" "json" "--resume" "s1" "--model" "opus" "--verbose")))
  (should (equal (toko-agent-command '(:kind claude) "s1" t "sonnet")
                 '("-p" "--output-format" "json" "--resume" "s1" "--fork-session"
                   "--model" "sonnet")))
  (should (equal (toko-agent-command '(:kind pi :args ("--thinking" "low")) nil nil
                                     "openai/gpt-5.1:high@x")
                 '("-p" "--mode" "json" "--model" "openai/gpt-5.1:high@x" "--thinking" "low")))
  (should (equal (toko-agent-command '(:kind pi) "s1" t "m") '("-p" "--mode" "json" "--fork" "s1"
                                                                "--model" "m")))
  (should (equal (toko-agent-command '(:kind plain :args ("x")) "s1" nil "opus") '("x")))
  (should (equal (toko-agent-command '(:kind claude) nil nil nil) '("-p" "--output-format" "json")))
  (should (toko-agent-command '(:kind claude) nil nil (make-string 128 ?a)))
  (dolist (bad (list "" "-p" "--model" "a b" "a;b" "opus\n" (make-string 129 ?a) 42 'opus))
    (should-error (toko-agent-command '(:kind claude) nil nil bad) :type 'user-error)))

(ert-deftest toko-send-test-entry-point ()
  "Each key of `toko-agent-send'; the commands, Send later and Run again call it."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((calls 0)
                 (counter (lambda (f &rest args) (cl-incf calls) (apply f args)))
                 (toko-agent-notify 'never))
            (advice-add 'toko-agent-send :around counter)
            (unwind-protect
                (progn
                  ;; MODEL and CONTEXT.
                  (let* ((live (toko-agent-send (rary-node q) "fake" :model "sonnet" :context 'chain))
                         (run (gethash live toko-agent--runs)))
                    (should (equal (plist-get run :model) "sonnet"))
                    (should (eq (plist-get run :context) 'chain))
                    (should (string-match-p "--model sonnet"
                                            (with-current-buffer (plist-get run :view)
                                              (buffer-string)))))
                  (should (toko-send-test--wait-answers q 1))
                  (should (equal (car (last (toko-test--log log)))
                                 "-p --output-format json --model sonnet"))
                  ;; The command a.
                  (toko-send-to-agent (rary-node q) "fake")
                  (should (toko-send-test--wait-answers q 2))
                  (should (equal (car (last (toko-test--log log)))
                                 "-p --output-format json --resume fake-session-1"))
                  ;; C-u a with "This card" and CLEAR.
                  (toko-send-to-agent (rary-node q) "fake" 'card t)
                  (should (toko-send-test--wait-answers q 3))
                  (should (equal (car (last (toko-test--log log))) "-p --output-format json"))
                  (should (= calls 3))
                  ;; WHEN: Send later keeps the model until the send starts.
                  (let ((id (toko-send-later (rary-node q) "fake" (+ (float-time) 1) 'exchange nil
                                             "opus")))
                    (should (equal (toko--select "SELECT model, context FROM scheduled WHERE id = ?"
                                                 (list id))
                                   '(("opus" "exchange")))))
                  (should (= calls 4))
                  (should (toko-send-test--wait-answers q 4))
                  (should (equal (car (last (toko-test--log log)))
                                 "-p --output-format json --resume fake-session-2 --model opus"))
                  ;; A queued send keeps its model.
                  (let ((q2 (toko-place-card (toko-card-create :title "Second" :body "More."))))
                    (toko-agent-send (rary-node q) "fake" :model "haiku")
                    (toko-agent-send (rary-node q2) "fake" :model "opus" :clear t)
                    (should (toko-send-test--wait-answers q2 1))
                    (should (equal (last (toko-test--log log) 2)
                                   '("-p --output-format json --resume fake-session-2 --model haiku"
                                     "-p --output-format json --model opus"))))
                  (should (= calls 6))
                  ;; Run again keeps the model.
                  (let* ((live (let ((process-environment (cons "FAKE_AGENT_ERROR=No model"
                                                                process-environment)))
                                 (toko-agent-send (rary-node q) "fake" :model "haiku" :clear t)))
                         (run (gethash live toko-agent--runs)))
                    (should (toko-test--wait
                             (lambda () (not (process-live-p (plist-get run :process))))))
                    (should (toko-test--wait
                             (lambda () (string-prefix-p "[failed]"
                                                         (rary-node-title (rary-node live))))))
                    (let ((again (toko-agent-run-again live)))
                      (should (= calls 8))
                      (should (equal (plist-get (gethash again toko-agent--runs) :model) "haiku"))
                      (should (toko-test--wait (lambda () (null (rary-node again)))))
                      (should (equal (last (toko-test--log log) 2)
                                     '("-p --output-format json --model haiku"
                                       "-p --output-format json --model haiku")))))
                  ;; A bad model never runs and is not remembered.
                  (should-error (toko-agent-send (rary-node q) "fake" :model "-rf") :type 'user-error)
                  (should (equal (plist-get (toko-setting "send:fake") :model) "haiku")))
              (advice-remove 'toko-agent-send counter))))))))

(ert-deftest toko-send-test-defaults ()
  "The last choices come back as the defaults; custom models keep the last 10."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let ((card (toko--node-card (rary-node q))))
            ;; No send yet: the first agent, its default model.
            (should (equal (toko-agent-send-defaults card)
                           '(:agent "fake" :model nil :context card :clear nil :when nil)))
            (toko-agent-send (rary-node q) "fake" :model "sonnet" :context 'chain :clear t)
            (should (toko-send-test--wait-answers q 1))
            (let ((answer (toko-send-test--answer q)))
              ;; The answer has a thread parent: the last context comes back.
              (should (equal (toko-agent-send-defaults answer)
                             '(:agent "fake" :model "sonnet" :context chain :clear nil :when nil)))
              ;; The question has no thread parent: the context is card.
              (should (equal (toko-agent-send-defaults card)
                             '(:agent "fake" :model "sonnet" :context card :clear nil :when nil))))
            (should (equal (toko-setting "send:fake") '(:model "sonnet" :context "chain" :clear t)))
            (should (equal (toko-setting "last-agent") "fake"))
            ;; sonnet is a model of claude: it is not a custom model.
            (should-not (toko-setting "models:fake"))
            (dotimes (i 11)
              (toko-agent--remember "fake" (format "m%d" i) 'card nil))
            (toko-agent--remember "fake" "m5" 'card nil)
            (should (equal (toko-setting "models:fake")
                           '("m5" "m10" "m9" "m8" "m7" "m6" "m4" "m3" "m2" "m1")))
            ;; An agent that went: the first agent comes.
            (toko-set-setting "last-agent" "gone")
            (should (equal (plist-get (toko-agent-send-defaults card) :agent) "fake"))
            (let ((toko-agents nil))
              (should (equal (toko-agent-send-defaults card)
                             '(:agent nil :model nil :context card :clear nil :when nil))))))))))

(ert-deftest toko-send-test-agents-table ()
  "Add and remove agents of the table; validation; the order; the option wins."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (should-error (toko-agent-add "" 'plain :program toko-test--fake-agent) :type 'user-error)
          (should-error (toko-agent-add "  " 'plain :program toko-test--fake-agent) :type 'user-error)
          (should-error (toko-agent-add "fake" 'plain :program toko-test--fake-agent)
                        :type 'user-error)
          (should-error (toko-agent-add "x" 'shell :program toko-test--fake-agent) :type 'user-error)
          (should-error (toko-agent-add "x" 'plain) :type 'user-error)
          (should (string-match-p "not on the PATH"
                                  (cadr (should-error (toko-agent-add "x" 'plain
                                                                      :program "toko-no-such-program")
                                                      :type 'user-error))))
          (should-error (toko-agent-add "x" 'plain :program toko-test--fake-agent
                                        :directory "/toko/no/such/dir")
                        :type 'user-error)
          (should-error (toko-agent-add "x" 'plain :program toko-test--fake-agent :models '("a b"))
                        :type 'user-error)
          (should-error (toko-agent-add "x" 'plain :program toko-test--fake-agent :args '(1))
                        :type 'user-error)
          (should-not (toko--select "SELECT 1 FROM agents"))
          (should (equal (toko-agent-add "table" 'plain :program toko-test--fake-agent
                                         :directory toko-directory :args '("--yes") :models '("m1"))
                         "table"))
          (toko-agent-add "dup" 'claude :program toko-test--fake-agent)
          (should-error (toko-agent-add "table" 'plain :program toko-test--fake-agent)
                        :type 'user-error)
          (should (equal (mapcar #'car (toko-agent-list)) '("fake" "table" "dup")))
          (should (equal (toko-agent--def "table")
                         (list :kind 'plain :program toko-test--fake-agent :directory toko-directory
                               :args '("--yes") :models '("m1"))))
          ;; The option wins over the table.
          (let ((toko-agents (append toko-agents `(("dup" :kind pi :program "cat")))))
            (should (equal (mapcar #'car (toko-agent-list)) '("fake" "dup" "table")))
            (should (eq (plist-get (toko-agent--def "dup") :kind) 'pi)))
          ;; The plain agent of the table sends.
          (toko-send-to-agent (rary-node q) "table")
          (should (toko-send-test--wait-answers q 1))
          (should (string-match-p "Plan for \"Refactor the parser\""
                                  (plist-get (toko-card (toko-send-test--answer q)) :body)))
          (should (equal (car (last (toko-test--log log))) "--yes"))
          ;; Remove: an agent of the option is not in the table.
          (should-error (toko-agent-remove "fake") :type 'user-error)
          (toko-agent-remove "table")
          (should (equal (mapcar #'car (toko-agent-list)) '("fake" "dup")))
          ;; Interactively, it asks first.
          (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
            (funcall-interactively #'toko-agent-remove "dup"))
          (should (assoc "dup" (toko-agent-list)))
          (funcall-interactively #'toko-agent-remove "dup")
          (should (equal (mapcar #'car (toko-agent-list)) '("fake"))))))))

(ert-deftest toko-send-test-options ()
  "The data of the dialog: agents with state and session, contexts with counts."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((toko-agents (append toko-agents
                                      `(("slow" :kind claude :program ,toko-test--fake-agent))))
                 (toko-agent-notify 'never)
                 (_ (toko-agent-add "table" 'plain :program toko-test--fake-agent))
                 (_ (toko-agent-send (rary-node q) "fake" :model "my-model"))
                 (_ (should (toko-send-test--wait-answers q 1)))
                 (answer (toko-send-test--answer q))
                 (reply (toko-agent-follow-up (rary-node-id (toko--card-node answer)) answer
                                              "And the tests?" "Line 1\nLine 2\nLine 3")))
            ;; One running send for fake, one running and 2 queued for slow.
            (let ((process-environment (cons "FAKE_AGENT_DELAY=30" process-environment)))
              (dolist (pair '(("fake" . "A") ("slow" . "B") ("slow" . "C") ("slow" . "D")))
                (toko-agent-send (rary-node (toko-place-card (toko-card-create :title (cdr pair))))
                                 (car pair))))
            (let* ((options (toko-agent-send-options (rary-node reply)))
                   (agents (plist-get options :agents))
                   (contexts (plist-get options :contexts))
                   (chain (toko-agent-context-prompt (toko--node-card (rary-node reply)) 'chain)))
              (should (equal (plist-get options :card)
                             (list :id (toko--node-card (rary-node reply)) :title "And the tests?")))
              (should (equal (plist-get options :board-directory) "~/"))
              (should (equal (mapcar (lambda (a) (plist-get a :name)) agents)
                             '("fake" "slow" "table")))
              (should (equal (car agents)
                             (list :name "fake" :kind 'claude :program-found toko-test--fake-agent
                                   :directory "~/" :models '("opus" "sonnet" "haiku" "my-model")
                                   :session "fake-session-1" :state 'running :source 'custom)))
              (should (equal (plist-get (nth 1 agents) :state) '(queued 2)))
              (should (equal (plist-get (nth 1 agents) :session) nil))
              (should (equal (plist-get (nth 1 agents) :models) '("opus" "sonnet" "haiku")))
              (should (equal (nth 2 agents)
                             (list :name "table" :kind 'plain :program-found toko-test--fake-agent
                                   :directory "~/" :models nil :session nil :state 'idle
                                   :source 'table)))
              (should (equal (alist-get 'card contexts)
                             (list :available t :cards 1 :chars 36 :tokens 9
                                   :preview "And the tests?\n\nLine 1\nLine 2\nLine 3")))
              (should (equal (plist-get (alist-get 'exchange contexts) :cards) 3))
              (should (plist-get (alist-get 'exchange contexts) :available))
              (should (equal (alist-get 'chain contexts)
                             (list :available t :cards 3 :chars (length chain)
                                   :tokens (round (length chain) 4.0)
                                   :preview "## Question\n\nRefactor the parser\n\nSplit it.\n")))
              (should (equal (plist-get options :defaults)
                             '(:agent "slow" :model nil :context card :clear nil :when nil))))
            ;; A card without a thread: no exchange and no chain.
            (let* ((plain (toko-place-card (toko-card-create :title "Alone" :body "Text.")))
                   (contexts (plist-get (toko-agent-send-options (rary-node plain)) :contexts)))
              (should (equal (mapcar (lambda (c) (plist-get (cdr c) :available)) contexts)
                             '(t nil nil)))
              (should (equal (mapcar (lambda (c) (plist-get (cdr c) :cards)) contexts) '(1 1 1)))
              (should (equal (plist-get (alist-get 'card contexts) :preview) "Alone\n\nText."))
              (should (equal (plist-get (alist-get 'card contexts) :tokens) 3)))))))))

(ert-deftest toko-send-test-describe-command ()
  "The command line of the dialog footer, as a string."
  (toko-test--with-db
    (let ((toko-agents '(("claude" :kind claude)
                         ("pi" :kind pi :args ("--thinking" "low"))
                         ("cat" :kind plain :program "cat" :args ("-n")))))
      (should (equal (toko-agent-describe-command "claude" "opus" 'card nil)
                     "claude -p --output-format json --model opus"))
      (toko-agent-set-session "claude" "c3039ab9")
      (should (equal (toko-agent-describe-command "claude" "opus" 'chain nil)
                     "claude -p --output-format json --resume c3039ab9 --model opus"))
      (should (equal (toko-agent-describe-command "claude" nil 'card t)
                     "claude -p --output-format json"))
      (toko-agent-set-session "pi" "6b1f0a52")
      (should (equal (toko-agent-describe-command "pi" "gpt-5" 'card nil)
                     "pi -p --mode json --session-id 6b1f0a52 --model gpt-5 --thinking low"))
      (should (equal (toko-agent-describe-command "cat" "opus" 'card nil) "cat -n"))
      ;; A second follow-up of an answer of pi forks its session.
      (let ((q (toko-card-create :title "Q"))
            (a (toko-card-create :title "A"))
            (f1 (toko-card-create :title "F1"))
            (f2 (toko-card-create :title "F2")))
        (toko-thread-add q nil "question")
        (toko-thread-add a q "answer" "pi" "s9")
        (toko-thread-add f1 a "question")
        (toko-thread-add f2 a "question")
        (should (equal (toko-agent-describe-command "pi" nil 'card nil f1)
                       "pi -p --mode json --session-id s9 --thinking low"))
        (should (equal (toko-agent-describe-command "pi" nil 'card nil f2)
                       "pi -p --mode json --fork s9 --thinking low")))
      (should-error (toko-agent-describe-command "claude" "a b" 'card nil) :type 'user-error))))

(ert-deftest toko-send-test-migrate ()
  "A database at version 6 gets the tables settings and agents, and keeps its sends."
  (toko-test--with-db
    (let ((db (sqlite-open (expand-file-name "toko.db" toko-directory))))
      (dolist (steps (take 6 toko--migrations))
        (dolist (sql steps)
          (sqlite-execute db sql)))
      (sqlite-execute db "PRAGMA user_version = 6")
      (sqlite-execute db "INSERT INTO cards (id, title, created, updated) VALUES ('c1', 'Old', 1, 1)")
      (sqlite-execute db "INSERT INTO boards (id, name) VALUES (1, 'B')")
      (sqlite-execute db "INSERT INTO scheduled (card, board, agent, context, clear, at)
                          VALUES ('c1', 1, 'claude', 'last', 0, 1e12)")
      (sqlite-close db))
    (should (= (caar (toko--select "PRAGMA user_version")) (length toko--migrations)))
    (should (equal (toko--select "SELECT agent, model, context FROM scheduled")
                   '(("claude" nil "last"))))
    (should-not (toko--select "SELECT 1 FROM settings"))
    (should-not (toko--select "SELECT 1 FROM agents"))
    (toko-set-setting "k" '(:a [1 2] :b :false))
    (should (equal (toko-setting "k") '(:a (1 2) :b nil)))
    (toko-set-setting "k" "v")
    (should (equal (toko-setting "k") "v"))
    (should-not (toko-setting "none"))
    (toko-queue-cancel (caar (toko--select "SELECT id FROM scheduled")))))

(ert-deftest toko-send-test-migrate-queued ()
  "A database at version 8 gets the table queued and the column scheduled.cards."
  (toko-test--with-db
    (let ((db (sqlite-open (expand-file-name "toko.db" toko-directory))))
      (dolist (steps (take 8 toko--migrations))
        (dolist (sql steps)
          (sqlite-execute db sql)))
      (sqlite-execute db "PRAGMA user_version = 8")
      (sqlite-execute db "INSERT INTO cards (id, title, created, updated) VALUES ('c1', 'Old', 1, 1)")
      (sqlite-execute db "INSERT INTO boards (id, name) VALUES (1, 'B')")
      (sqlite-execute db "INSERT INTO scheduled (card, board, agent, context, clear, at, extra)
                          VALUES ('c1', 1, 'claude', 'card', 0, 1e12, '[\"-x\"]')")
      (sqlite-close db))
    (should (= (caar (toko--select "PRAGMA user_version")) (length toko--migrations)))
    (should (equal (toko--select "SELECT agent, extra, cards FROM scheduled")
                   '(("claude" "[\"-x\"]" nil))))
    (should-not (toko--select "SELECT 1 FROM queued"))
    (toko--exec "INSERT INTO queued (card, board, agent, context, clear, created)
                 VALUES ('c1', 1, 'claude', 'card', 0, 1)")
    ;; The rows go with their card.
    (toko--exec "DELETE FROM cards WHERE id = 'c1'")
    (should-not (toko--select "SELECT 1 FROM queued"))
    (should-not (toko--select "SELECT 1 FROM scheduled"))))

(provide 'toko-send-test)
;;; toko-send-test.el ends here
