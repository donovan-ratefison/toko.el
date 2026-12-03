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
                 '("-p" "--output-format" "stream-json" "--verbose" "--include-partial-messages" "--resume" "s1" "--model" "opus" "--verbose")))
  (should (equal (toko-agent-command '(:kind claude) "s1" t "sonnet")
                 '("-p" "--output-format" "stream-json" "--verbose" "--include-partial-messages" "--resume" "s1" "--fork-session"
                   "--model" "sonnet")))
  (should (equal (toko-agent-command '(:kind pi :args ("--thinking" "low")) nil nil
                                     "openai/gpt-5.1:high@x")
                 '("-p" "--mode" "json" "--model" "openai/gpt-5.1:high@x" "--thinking" "low")))
  (should (equal (toko-agent-command '(:kind pi) "s1" t "m") '("-p" "--mode" "json" "--fork" "s1"
                                                                "--model" "m")))
  (should (equal (toko-agent-command '(:kind plain :args ("x")) "s1" nil "opus") '("x")))
  (should (equal (toko-agent-command '(:kind claude) nil nil nil) '("-p" "--output-format" "stream-json" "--verbose" "--include-partial-messages")))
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
                    (should (equal (last (plist-get run :command) 2) '("--model" "sonnet"))))
                  (should (toko-send-test--wait-answers q 1))
                  (should (equal (car (last (toko-test--log log)))
                                 "-p --output-format stream-json --verbose --include-partial-messages --model sonnet"))
                  ;; The command a.
                  (toko-send-to-agent (rary-node q) "fake")
                  (should (toko-send-test--wait-answers q 2))
                  (should (equal (car (last (toko-test--log log)))
                                 "-p --output-format stream-json --verbose --include-partial-messages --resume fake-session-1"))
                  ;; C-u a with "This card" and CLEAR.
                  (toko-send-to-agent (rary-node q) "fake" 'card t)
                  (should (toko-send-test--wait-answers q 3))
                  (should (equal (car (last (toko-test--log log))) "-p --output-format stream-json --verbose --include-partial-messages"))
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
                                 "-p --output-format stream-json --verbose --include-partial-messages --resume fake-session-2 --model opus"))
                  ;; A queued send keeps its model.
                  (let ((q2 (toko-place-card (toko-card-create :title "Second" :body "More."))))
                    (toko-agent-send (rary-node q) "fake" :model "haiku")
                    (toko-agent-send (rary-node q2) "fake" :model "opus" :clear t)
                    (should (toko-send-test--wait-answers q2 1))
                    (should (equal (last (toko-test--log log) 2)
                                   '("-p --output-format stream-json --verbose --include-partial-messages --resume fake-session-2 --model haiku"
                                     "-p --output-format stream-json --verbose --include-partial-messages --model opus"))))
                  (should (= calls 6))
                  ;; Run again keeps the model.
                  (let* ((live (let ((process-environment (cons "FAKE_AGENT_ERROR=No model"
                                                                process-environment)))
                                 (toko-agent-send (rary-node q) "fake" :model "haiku" :clear t)))
                         (run (gethash live toko-agent--runs)))
                    (should (toko-test--wait
                             (lambda () (not (process-live-p (plist-get run :process))))))
                    (should (toko-test--wait
                             (lambda () (string-prefix-p "fake could not answer"
                                                         (rary-node-title (rary-node live))))))
                    (let ((again (toko-agent-run-again live)))
                      (should (= calls 8))
                      (should (equal (plist-get (gethash again toko-agent--runs) :model) "haiku"))
                      (should (toko-test--wait (lambda () (null (rary-node again)))))
                      (should (equal (last (toko-test--log log) 2)
                                     '("-p --output-format stream-json --verbose --include-partial-messages --model haiku"
                                       "-p --output-format stream-json --verbose --include-partial-messages --model haiku")))))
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
              ;; The last agent is slow, but a reply goes to the agent of its answer.
              (should (equal (plist-get options :defaults)
                             '(:agent "fake" :model nil :context card :clear nil :when nil))))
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
                     "claude -p --output-format stream-json --verbose --include-partial-messages --model opus"))
      (toko-agent-set-session "claude" "c3039ab9")
      (should (equal (toko-agent-describe-command "claude" "opus" 'chain nil)
                     "claude -p --output-format stream-json --verbose --include-partial-messages --resume c3039ab9 --model opus"))
      (should (equal (toko-agent-describe-command "claude" nil 'card t)
                     "claude -p --output-format stream-json --verbose --include-partial-messages"))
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

;;; The stream, the failure, the arrival and the statistics of an answer

(ert-deftest toko-send-test-stats-label ()
  "The short text of the statistics of an answer."
  (should (equal (toko-agent-stats-label '(:model "opus" :duration-ms 38400 :input-tokens 9800
                                           :output-tokens 2300 :cost-usd 0.0412))
                 "opus · 38 s · 12k tokens · $0.04"))
  (should (equal (toko-agent-stats-label '(:duration-ms 125000 :input-tokens 1000 :output-tokens 200
                                           :cost-usd 0.004))
                 "2 min 5 s · 1.2k tokens · <$0.01"))
  (should (equal (toko-agent-stats-label '(:model "m" :output-tokens 850 :cost-usd 0)) "m · 850 tokens · $0.00"))
  (should (equal (toko-agent-stats-label '(:input-tokens 1000)) "1k tokens"))
  (should (equal (toko-agent-stats-label '(:input-tokens 9960)) "10k tokens"))
  (should (equal (toko-agent-stats-label nil) "")))

(ert-deftest toko-send-test-stats-parse ()
  "The statistics of the outputs of claude and pi."
  (should (equal (toko-agent--stats 'claude (concat "{\"type\":\"system\",\"subtype\":\"init\",\"model\":\"claude-opus-5-5\"}\n"
                                                    toko-test--claude-output))
                 '(:model "claude-opus-5-5" :duration-ms 2599 :input-tokens 4 :output-tokens 4
                          :cache-tokens nil :cost-usd 0.3954572)))
  (let ((usage (lambda (i o c) (json-serialize
                                `(:type "message_end"
                                  :message (:role "assistant" :model "glm" :content []
                                            :usage (:input ,i :output ,o :cacheRead ,c :cacheWrite 1
                                                    :cost (:total 0.5))))))))
    (should (equal (toko-agent--stats 'pi (concat (funcall usage 10 2 3) "\n" (funcall usage 20 4 5)))
                   '(:model "glm" :duration-ms nil :input-tokens 30 :output-tokens 6 :cache-tokens 10
                            :cost-usd 1.0))))
  (should (equal (toko-agent--stats 'pi toko-test--pi-output)
                 '(:model nil :duration-ms nil :input-tokens nil :output-tokens nil :cache-tokens nil
                          :cost-usd nil)))
  (should-not (toko-agent--stats 'plain "text")))

(ert-deftest toko-send-test-tool-lines ()
  "A short line for each tool use of claude and pi."
  (should (equal (toko-agent-tool-line "Read" '((file_path . "/a/b/toko-agent.el"))) "› Read toko-agent.el"))
  (should (equal (toko-agent-tool-line "edit" '((path . "src/README.md"))) "› Edited README.md"))
  (should (equal (toko-agent-tool-line "Bash" '((command . "make test\nmake check"))) "› Ran make test"))
  (should (equal (toko-agent-tool-line "Grep" '((pattern . "defun"))) "› Searched defun"))
  (should (equal (toko-agent-tool-line "mcp__x__y" '((a . "b"))) "› mcp__x__y"))
  (should (equal (toko-agent-tool-line "Write" nil) "› Wrote"))
  (should (equal (length (toko-agent-tool-line "Bash" `((command . ,(make-string 100 ?x))))) 66)))

(ert-deftest toko-send-test-migrate-stats ()
  "A database at version 9 gets the column threads.stats and keeps its threads."
  (toko-test--with-db
    (let ((db (sqlite-open (expand-file-name "toko.db" toko-directory))))
      (dolist (steps (take 9 toko--migrations))
        (dolist (sql steps)
          (sqlite-execute db sql)))
      (sqlite-execute db "PRAGMA user_version = 9")
      (sqlite-execute db "INSERT INTO cards (id, title, created, updated) VALUES ('c1', 'Old', 1, 1)")
      (sqlite-execute db "INSERT INTO threads (card, role, agent, created) VALUES ('c1', 'answer', 'pi', 1)")
      (sqlite-close db))
    (should (= (caar (toko--select "PRAGMA user_version")) (length toko--migrations)))
    (should (equal (toko-thread-row "c1")
                   '(:card "c1" :parent nil :role "answer" :agent "pi" :session nil :created 1.0)))
    (should-not (toko-agent-answer-stats "c1"))))

(defun toko-send-test--view (live)
  "Return the text of the buffer of the live node LIVE, or nil."
  (let ((view (plist-get (gethash live toko-agent--runs) :view)))
    (and (buffer-live-p view) (with-current-buffer view (buffer-string)))))

(ert-deftest toko-send-test-stream ()
  "The live node shows the text and the tool uses as they come; the answer pops in.
The output is parsed one time: each call reads one line at most."
  (dolist (kind '(claude pi))
    (toko-test--with-db
      (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
        (toko-test--with-fake-claude
          (let* ((toko-agents `(("fake" :kind ,kind :program ,toko-test--fake-agent)))
                 (process-environment (cons "FAKE_AGENT_DELAY=2" process-environment))
                 (toko-agent-notify 'never)
                 (entered nil)
                 (toasts nil)
                 (lines 0)
                 (json-lines (symbol-function 'toko-agent--json-lines))
                 (rary-node-enter-functions (list (lambda (ids) (push ids entered) nil))))
            (cl-letf (((symbol-function 'rary-show-toast)
                       (lambda (text &rest props) (push (cons text props) toasts) t))
                      ;; A frame with the focus shows the board: the toast of the run.
                      ((symbol-function 'frame-focus-state) (lambda (&rest _) t))
                      ((symbol-function 'toko-agent--json-lines)
                       (lambda (text)
                         (setq lines (max lines (cl-count ?\n (string-trim-right text))))
                         (funcall json-lines text))))
              (with-current-buffer buf
                (let* ((live (toko-send-to-agent (rary-node q) "fake"))
                       (proc (plist-get (gethash live toko-agent--runs) :process)))
                  ;; The tool lines, then the text, before the end of the run.
                  (should (toko-test--wait
                           (lambda () (string-match-p "› Read parser\\.el\n› Ran make test\n## Plan for"
                                                      (or (toko-send-test--view live) "")))))
                  (should (process-live-p proc))
                  (should-not (string-match-p "--output-format\\|Waiting\\|Reading the card\\|\"type\""
                                              (toko-send-test--view live)))
                  (should (string-prefix-p "[running 0:0" (rary-node-title (rary-node live))))
                  (should (toko-test--wait (lambda () (null (rary-node live)))))
                  (let* ((card (toko-send-test--answer q))
                         (id (rary-node-id (toko--card-node card)))
                         (stats (toko-agent-answer-stats card)))
                    (should (string-match-p "Turn 1 of the conversation" (plist-get (toko-card card) :body)))
                    ;; The answer card pops in, and a toast says that it came.
                    (should (member (list id) entered))
                    (should (equal (car toasts)
                                   (list "fake answered" :action "Show" :callback
                                         (plist-get (cdar toasts) :callback))))
                    (rary-select nil)
                    (funcall (plist-get (cdar toasts) :callback))
                    (should (equal (rary-selected-nodes) (list id)))
                    (if (eq kind 'claude)
                        (should (equal stats '(:model "claude-fake-1" :duration-ms 38400 :input-tokens 9800
                                                      :output-tokens 2300 :cache-tokens 41200
                                                      :cost-usd 0.0412)))
                      (should (equal (plist-get stats :model) "fake-pi-1"))
                      (should (equal (plist-get stats :input-tokens) 2500))
                      (should (> (plist-get stats :duration-ms) 0))
                      (should (equal (toko-agent-stats-label (plist-put stats :duration-ms 2000))
                                     "fake-pi-1 · 2 s · 3k tokens · <$0.01")))))))
            (should (= lines 0))))))))

(ert-deftest toko-send-test-answer-error ()
  "An error in the answer step: the run leaves its table, and no card stays without its node."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (with-current-buffer buf
        (let* ((card (toko--node-card (rary-node q)))
               (count (lambda () (caar (toko--select "SELECT count(*) FROM cards"))))
               (cards (funcall count))
               (run (lambda ()
                      (let* ((view (toko-agent--view-buffer "fake" nil))
                             (live (toko-agent--live-node q view "fake" nil nil)))
                        (puthash live (list :agent "fake" :kind 'claude :question q :card card
                                            :view view :time (float-time))
                                 (toko-agent--runs))
                        live)))
               (parsed '(:text "Done." :session nil :error nil)))
          ;; Before the node of the answer: no card.
          (let ((live (funcall run)))
            (cl-letf (((symbol-function 'toko-agent--answer-node) (lambda (&rest _) (error "Boom"))))
              (should-error (toko-agent--answer live (gethash live toko-agent--runs) parsed)))
            (should (= (hash-table-count toko-agent--runs) 0))
            (should-not (rary-node live))
            (should-not (toko-thread-children card))
            (should (= (funcall count) cards)))
          ;; After the node of the answer: the card stays with its node.
          (let ((live (funcall run)))
            (cl-letf (((symbol-function 'toko-agent--enter) (lambda (&rest _) (error "Boom"))))
              (should-error (toko-agent--answer live (gethash live toko-agent--runs) parsed)))
            (should (= (hash-table-count toko-agent--runs) 0))
            (should-not (rary-node live))
            (should (toko--card-node (car (toko-thread-children card))))))))))

(ert-deftest toko-send-test-failure-view ()
  "A failure: the title, one sentence, a red tint, Run again, Show details and a toast."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (let ((process-environment (append '("FAKE_AGENT_FAIL=1" "FAKE_AGENT_DELAY=1") process-environment))
              (toko-agent-notify 'never)
              (toasts nil))
          (cl-letf (((symbol-function 'rary-show-toast)
                     (lambda (text &rest props) (push (cons text props) toasts) t))
                    ;; A frame with the focus shows the board: the toast of the run.
                    ((symbol-function 'frame-focus-state) (lambda (&rest _) t)))
            (with-current-buffer buf
              (let* ((live (toko-agent-send (rary-node q) "fake" :model "opus"))
                     (run (gethash live toko-agent--runs)))
                (should (toko-test--wait (lambda () (equal (rary-node-title (rary-node live))
                                                           "fake could not answer"))))
                (should (equal (toko-send-test--view live)
                               "The agent stopped with exit 3: fake-agent: the model is not available\n"))
                (should (rary-node-color (rary-node live)))
                (should (equal (mapcar (lambda (b) (plist-get b :key)) (toko-agent--buttons (rary-node live)))
                               '(toko-again toko-details)))
                (let ((menu (rary-context-menu (list 'node live) 0 0)))
                  (should (lookup-key menu [toko-agent-details]))
                  (should (lookup-key menu [toko-agent-again])))
                (should (equal (caar toasts) "fake could not answer"))
                (should (equal (plist-get (cdar toasts) :action) "Details"))
                (save-window-excursion
                  (funcall (plist-get (cdar toasts) :callback))
                  (with-current-buffer "*toko run details*"
                    (should (string-match-p "^Command: .*fake-agent\\.sh -p --output-format stream-json .*--model opus$"
                                            (buffer-string)))
                    (should (string-match-p "^Conversation: new$" (buffer-string)))
                    (should (string-match-p "^Status: exit 3$" (buffer-string)))
                    (should (string-match-p "Reading the card" (buffer-string)))
                    (kill-buffer)))
                (should (eq (plist-get run :process) (plist-get (gethash live toko-agent--runs) :process)))
                (toko-agent-stop live)))))))))

(ert-deftest toko-send-test-footer ()
  "An answer card shows its statistics as footer, after the answer and after a reload."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (let ((toko-agent-notify 'never)
              (label "claude-fake-1 · 38 s · 12k tokens · $0.04")
              board card)
          (with-current-buffer buf
            (setq board toko--board
                  card (toko-test--send q))
            (should (equal (rary-node-footer (toko--card-node card)) label))
            ;; The question card has no footer.
            (should-not (rary-node-footer (rary-node q)))
            (toko-flush)
            (kill-buffer))
          (with-current-buffer (toko-open-board board)
            (should (equal (rary-node-footer (toko--card-node card)) label))
            ;; A change of the card keeps the footer.
            (toko-card-update card :title "Answer: new title")
            (should (equal (rary-node-footer (toko--card-node card)) label))))))))

(ert-deftest toko-send-test-toko-db ()
  "The agent process gets TOKO_DB, the file of the database."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (let ((toko-agents '(("env" :kind plain :program "sh" :args ("-c" "cat >/dev/null; printf %s \"$TOKO_DB\""))))
              (toko-agent-notify 'never))
          (with-current-buffer buf
            (toko-send-to-agent (rary-node q) "env")
            (should (toko-send-test--wait-answers q 1))
            (should (equal (plist-get (toko-card (toko-send-test--answer q)) :body)
                           (expand-file-name "toko.db" toko-directory)))))))))

;;; Choices

(ert-deftest toko-send-test-choices-parse ()
  "Only a toko-choices block at the end of an answer gives choices."
  (should (equal (toko-agent-choices "Text.\n\n```toko-choices\n- Fast fix, small\n-  Clean fix, 1 day \n\n- Stop\n```")
                 '(("Fast fix, small" "Clean fix, 1 day" "Stop") . "Text.")))
  ;; Blank lines after the block.
  (should (equal (toko-agent-choices "Text.\n```toko-choices\n- A\n```\n\n  \n")
                 '(("A") . "Text.")))
  ;; A block in the middle is normal text; the block at the end counts.
  (let ((mid "Before\n```toko-choices\n- A\n```\nAfter"))
    (should (equal (toko-agent-choices mid) (cons nil mid)))
    (should (equal (toko-agent-choices (concat mid "\n```toko-choices\n- E\n```"))
                   (cons '("E") mid))))
  (should (equal (car (toko-agent-choices "T\n```toko-choices\n- 1\n- 2\n- 3\n- 4\n- 5\n- 6\n```"))
                 '("1" "2" "3" "4" "5")))
  (should (equal (toko-agent-choices "No block") '(nil . "No block")))
  ;; Empty lines, empty choices and lines without "- " do not count.
  (should (equal (car (toko-agent-choices "T\n```toko-choices\n\n- \nnot a choice\n- B\n```")) '("B")))
  (should (equal (toko-agent-choices "T\n```toko-choices\nnone\n```")
                 '(nil . "T\n```toko-choices\nnone\n```"))))

(ert-deftest toko-send-test-choices-hint ()
  "The hint ends the prompt of claude and pi, not of a plain agent; nil turns it off."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (let ((toko-agent-notify 'never)
              (hint (concat "\n\n" toko-agent-reply-hint)))
          (with-current-buffer buf
            (dolist (kind '(claude pi plain))
              (let* ((toko-agents `(("fake" :kind ,kind :program ,toko-test--fake-agent)))
                     (n (length (toko-thread-children (toko--node-card (rary-node q)))))
                     (prompt (toko-test--with-prompts
                               (toko-send-to-agent (rary-node q) "fake" nil t)
                               ;; The prompt goes after the snapshot of the folder.
                               (should (toko-test--wait (lambda () prompts)))
                               (car prompts))))
                (should (string-prefix-p "Refactor the parser\n\nSplit it." prompt))
                (should (eq (string-suffix-p hint prompt) (not (eq kind 'plain))))
                (should (toko-send-test--wait-answers q (1+ n)))))
            (let ((toko-agent-reply-hint nil))
              (toko-test--with-prompts
                (toko-send-to-agent (rary-node q) "fake" nil t)
                (should (toko-test--wait (lambda () prompts)))
                (should (equal prompts '("Refactor the parser\n\nSplit it."))))
              (should (toko-send-test--wait-answers q 4)))))))))

(ert-deftest toko-send-test-image-paths ()
  "A local agent gets the absolute names of the images of the cards; the card text stays."
  (let ((toko-directory "/data/toko/"))
    (should (equal (toko-agent--image-paths
                    "[[file:assets/a b.png]] [[file:assets/x.png][Shot]] ![cap](assets/y%20z.png)")
                   "[[file:/data/toko/assets/a b.png]] [[file:/data/toko/assets/x.png][Shot]] ![cap](/data/toko/assets/y%20z.png)"))
    ;; Absolute names, web links, other links and other files stay.
    (let ((other "[[file:/abs/q.png]] [[https://e.com/i.png]] [[*Head]] ![w](https://e.com/w.png) [[file:assets/doc.pdf]]"))
      (should (equal (toko-agent--image-paths other) other))))
  (toko-test--with-db
    (pcase-let ((`(,buf ,_) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (let ((toko-agent-notify 'never)
              (toko-agent-reply-hint nil))
          (with-current-buffer buf
            (let ((q (toko-place-card (toko-card-create :title "Look" :body "[[file:assets/shot.png]]"))))
              (toko-test--with-prompts
                (toko-send-to-agent (rary-node q) "fake" nil t)
                (should (toko-test--wait (lambda () prompts)))
                (should (equal prompts (list (format "Look\n\n[[file:%sassets/shot.png]]" toko-directory)))))
              (should (toko-send-test--wait-answers q 1))
              (should (equal (plist-get (toko-card (toko--node-card (rary-node q))) :body)
                             "[[file:assets/shot.png]]")))))))))

(defun toko-send-test--choice-agent ()
  "Write a fake claude that answers with a block of two choices.  Return its file."
  (let ((file (expand-file-name "choice-agent" toko-directory)))
    (with-temp-file file
      (insert "#!/bin/sh\ncat >/dev/null\nprintf '%s\\n' '"
              "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,"
              "\"result\":\"Pick one.\\n\\n```toko-choices\\n- Fast fix, small\\n- Clean fix, 1 day\\n```\\n\","
              "\"session_id\":\"s-choice\"}'\n"))
    (set-file-modes file #o755)
    file))

(defmacro toko-send-test--with-choice-answer (&rest body)
  "Run BODY on a board with an answer that has choices.
BODY runs in the board buffer with `q' the question node and `answer'
the answer node.  The agent \"choice\" is the agent of the answer."
  (declare (indent 0) (debug t))
  `(toko-test--with-db
     (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
       (toko-test--with-fake-claude
         (let ((toko-agents `(("choice" :kind claude :program ,(toko-send-test--choice-agent))))
               (toko-agent-notify 'never))
           (with-current-buffer buf
             (toko-send-to-agent (rary-node q) "choice")
             (should (toko-send-test--wait-answers q 1))
             (let ((answer (rary-node-id (toko--card-node (toko-send-test--answer q)))))
               ,@body)))))))

(ert-deftest toko-send-test-choices-answer ()
  "An answer with a block: the card shows a Choose list, the choices are in the database."
  (toko-send-test--with-choice-answer
    (let ((card (toko--node-card (rary-node answer))))
      (should (equal (plist-get (toko-card card) :body)
                     "Pick one.\n\n**Choose:**\n\n- Fast fix, small\n- Clean fix, 1 day"))
      (should (equal (toko-agent-card-choices card) '("Fast fix, small" "Clean fix, 1 day")))
      (should-not (toko-agent-card-choices (toko--node-card (rary-node q))))
      (should (equal (toko-agent--choices-list '("A" "B") 'org) "*Choose:*\n\n- A\n- B")))))

(ert-deftest toko-send-test-migrate-choices ()
  "A database at version 10 gets the column threads.choices and keeps its threads."
  (toko-test--with-db
    (let ((db (sqlite-open (expand-file-name "toko.db" toko-directory))))
      (dolist (steps (take 10 toko--migrations))
        (dolist (sql steps)
          (sqlite-execute db sql)))
      (sqlite-execute db "PRAGMA user_version = 10")
      (sqlite-execute db "INSERT INTO cards (id, title, created, updated) VALUES ('c1', 'Old', 1, 1)")
      (sqlite-execute db "INSERT INTO threads (card, role, agent, created) VALUES ('c1', 'answer', 'pi', 1)")
      (sqlite-close db))
    (should (= (caar (toko--select "PRAGMA user_version")) (length toko--migrations)))
    (should (equal (plist-get (toko-thread-row "c1") :agent) "pi"))
    (should-not (toko-agent-card-choices "c1"))
    (toko--exec "UPDATE threads SET choices = '[\"A\"]' WHERE card = 'c1'")
    (should (equal (toko-agent-card-choices "c1") '("A")))))

(ert-deftest toko-send-test-choose ()
  "Choose: the button, the menu, then a reply card that goes to the agent of the answer."
  (toko-send-test--with-choice-answer
    (let* ((card (toko--node-card (rary-node answer)))
           (menu (toko--context-menu (make-sparse-keymap) (list 'node answer) 0 0))
           (sub (lookup-key menu [toko-choose])))
      (should (eq (plist-get (toko--context-button (rary-node answer)) :key) 'toko-choose))
      (should (equal (nth 2 (assq 'toko-choice-2 sub)) "2. Clean fix, 1 day"))
      (should (commandp (lookup-key menu [toko-choose toko-choice-1])))
      (let* ((id (toko-agent-choose answer 1))
             (new (toko--node-card (rary-node id))))
        (should (equal (plist-get (toko-card new) :title) "Fast fix, small"))
        (should (equal (plist-get (toko-card new) :body) ""))
        (should (equal (plist-get (toko-card new) :tags) ":reply:"))
        (should (equal (toko-thread-parent new) card))
        (should (cl-find-if (lambda (e) (equal (rary-edge-from e) answer)) (rary-node-edges id)))
        ;; The send of the reply runs, to the agent of the answer.
        (should (cl-find-if (lambda (run) (and (equal (plist-get run :card) new)
                                               (equal (plist-get run :agent) "choice")))
                            (hash-table-values toko-agent--runs)))
        (should (toko-send-test--wait-answers id 1))
        ;; After a follow-up, the button is Reply again.
        (should (eq (plist-get (toko--context-button (rary-node answer)) :key) 'toko-reply))))))

(ert-deftest toko-send-test-choices-panel ()
  "The Choose panel: one row per choice; the digit 2 sends the second choice."
  (toko-send-test--with-choice-answer
    (toko-agent-choices-panel answer)
    (let ((spec (rary-panel)))
      (should (equal (plist-get spec :title) "Choose"))
      (should (equal (plist-get spec :subtitle) "choice"))
      (should (equal (mapcar (lambda (r) (plist-get r :title))
                             (plist-get (car (plist-get (car (plist-get spec :sections)) :items)) :rows))
                     '("Fast fix, small" "Clean fix, 1 day")))
      (should (equal (mapcar (lambda (b) (plist-get b :key)) (plist-get spec :buttons))
                     '(cancel-button reply choose))))
    (let ((last-command-event ?2))
      (rary-panel--set 'choice 2))
    (should-not (rary-panel))
    (let ((reply (car (toko-thread-children (toko--node-card (rary-node answer))))))
      (should (equal (plist-get (toko-card reply) :title) "Clean fix, 1 day"))
      (should (toko-test--wait (lambda () (toko-thread-children reply)))))))

;;; Reply contract

(ert-deftest toko-send-test-read-reply ()
  "The reader: a front matter, the old title and block, JSON, and plain text."
  (should (equal (toko-agent-read-reply
                  "\n---\ntitle: \"Toast fixed, tests green\"\nstatus: needs-input\nother: x\nchoices:\n  - Push now\n  -\n  - ' Add a test first '\n---\nBody *here*.\n")
                 '(:title "Toast fixed, tests green" :status needs-input
                   :choices ("Push now" "Add a test first") :body "Body *here*.")))
  ;; A bad status or no status is done.  A front matter can have no body.
  (should (equal (toko-agent-read-reply "---\ntitle: T\nstatus: maybe\n---\n")
                 '(:title "T" :status done :choices nil :body "")))
  (should (eq (plist-get (toko-agent-read-reply "---\nstatus: failed\n---\nNo.") :status) 'failed))
  ;; More than 5 choices: the first 5.
  (should (equal (plist-get (toko-agent-read-reply "---\nchoices:\n- 1\n- 2\n- 3\n- 4\n- 5\n- 6\n---\nB")
                            :choices)
                 '("1" "2" "3" "4" "5")))
  ;; The choices of the front matter win; the block leaves the body anyway.
  (should (equal (toko-agent-read-reply "---\nchoices:\n  - A\n---\nText.\n\n```toko-choices\n- B\n```")
                 '(:title nil :status done :choices ("A") :body "Text.")))
  ;; No front matter: the title of a first line "# TITLE", the block.
  (should (equal (toko-agent-read-reply "\n# Plan of the fix \nText.\n\n```toko-choices\n- Go\n- Stop\n```")
                 '(:title "Plan of the fix" :status done :choices ("Go" "Stop") :body "Text.")))
  (should (equal (toko-agent-read-reply "Text.\n# Not a title")
                 '(:title nil :status done :choices nil :body "Text.\n# Not a title")))
  ;; Without its closing line, or with it after line 30, it is plain text.
  (dolist (text (list "---\ntitle: T\nBody." (concat "---\n" (make-string 30 ?\n) "---\nBody.")))
    (should (equal (toko-agent-read-reply text)
                   (list :title nil :status 'done :choices nil :body (string-trim text)))))
  ;; JSON: an object with a string body.
  (should (equal (toko-agent-read-reply
                  "{\"title\":\" Done \",\"status\":\"failed\",\"choices\":[\"A\",\" \",7,\"B\"],\"body\":\"No tests.\\n\"}")
                 '(:title "Done" :status failed :choices ("A" "B") :body "No tests.")))
  (should (equal (toko-agent-read-reply "{\"title\":3,\"status\":null,\"choices\":\"x\",\"body\":\"B\"}")
                 '(:title nil :status done :choices nil :body "B")))
  (dolist (text '("{\"title\":\"T\"}" "{not json"))
    (should (equal (plist-get (toko-agent-read-reply text) :body) text))))

(ert-deftest toko-send-test-answer-text-front-matter ()
  "A last text with only a front matter goes back to the answer before it, first."
  (should (equal (toko-agent--answer-text '("---\ntitle: T\n---\n" "It is a board." "Let me look."))
                 "---\ntitle: T\n---\n\n\nIt is a board."))
  (should (equal (plist-get (toko-agent-read-reply
                             (toko-agent--answer-text '("---\ntitle: T\n---\n" "It is a board.")))
                            :body)
                 "It is a board.")))

(ert-deftest toko-send-test-reply-instructions ()
  "The hint of a direct agent, the text of a reply file in Markdown and in JSON."
  (should (equal (toko-agent-reply-instructions) toko-agent-reply-hint))
  (should (string-match-p "^title: " toko-agent-reply-hint))
  (should (eq (indirect-variable 'toko-agent-choices-hint) 'toko-agent-reply-hint))
  (let ((text (toko-agent-reply-instructions "/tmp/x/reply.md")))
    (should (string-match-p "/tmp/x/reply\\.md" text))
    (should (string-match-p "background" text))
    (should (string-suffix-p toko-agent-reply-hint text)))
  (let ((toko-reply-format 'json))
    (should (equal (toko-agent-reply-file "/tmp/x/reply.md") "/tmp/x/reply.json"))
    (let ((text (toko-agent-reply-instructions "/tmp/x/reply.md")))
      (should (string-match-p "/tmp/x/reply\\.json" text))
      (should-not (string-match-p "reply\\.md" text))
      (dolist (key '("title" "status" "choices" "body"))
        (should (string-match-p (regexp-quote key) text)))))
  (let ((toko-agent-reply-hint nil))
    (should-not (toko-agent-reply-instructions))))

(defmacro toko-send-test--with-reply (reply &rest body)
  "Run BODY on a board with the answer of a plain agent that writes REPLY.
BODY runs in the board buffer with `q' the question node and `answer'
the answer node."
  (declare (indent 1) (debug t))
  `(toko-test--with-db
     (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
       (toko-test--with-fake-claude
         (let ((toko-agents '(("reply" :kind plain :program "sh"
                                :args ("-c" "cat >/dev/null; printf %s \"$TOKO_TEST_REPLY\""))))
               (process-environment (cons (concat "TOKO_TEST_REPLY=" ,reply) process-environment))
               (toko-agent-notify 'never))
           (with-current-buffer buf
             (toko-send-to-agent (rary-node q) "reply")
             (should (toko-send-test--wait-answers q 1))
             (let ((answer (rary-node-id (toko--card-node (toko-send-test--answer q)))))
               ,@body)))))))

(ert-deftest toko-send-test-reply-title ()
  "The title of the reply is the title of the answer card; the front matter leaves the body."
  (toko-send-test--with-reply "---\ntitle: Toast fixed\nchoices:\n  - Push now\n---\nAll green."
    (let ((card (toko--node-card (rary-node answer))))
      (should (equal (plist-get (toko-card card) :title) "Toast fixed"))
      (should (equal (plist-get (toko-card card) :body) "All green.\n\n**Choose:**\n\n- Push now"))
      (should (equal (plist-get (toko-card card) :tags) ":answer:"))
      (should (equal (toko-agent-card-choices card) '("Push now")))
      (should (eq (toko-agent-card-status card) 'done))
      (should (toko-agent-answer-p (rary-node answer))))))

(provide 'toko-send-test)
;;; toko-send-test.el ends here
