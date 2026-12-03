;;; toko-term-test.el --- Tests of Open in terminal  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  `toko-agent-open-terminal' opens the
;; session of an answer in the interactive mode of its agent, in a
;; terminal buffer.  The real runs use the terminal of Emacs (term) and
;; the fake agent: it waits for its input, so its process stays live.
;; The choice of the terminal replaces `require' and the functions of
;; package.el: nothing is installed or downloaded.  The session files
;; are fixtures in a temporary folder (CLAUDE_CONFIG_DIR and
;; PI_CODING_AGENT_DIR).

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-thread)
(require 'toko-term)
(require 'toko-palette)
;; Loaded before the tests: a load in a test would replace their stubs.
(require 'package)
(require 'server)

(ert-deftest toko-term-test-command ()
  "claude resumes the session, pi uses its ID; the model; no option of the print mode; plain is refused."
  (let ((args '("-p" "--output-format" "stream-json" "--verbose" "--include-partial-messages"
                "--mode" "json" "--output-format=json" "--print" "--thinking" "low")))
    (should (equal (toko-agent-terminal-command (list :kind 'claude :program "claude" :args args) "s1")
                   '("claude" "--resume" "s1" "--thinking" "low")))
    (should (equal (toko-agent-terminal-command (list :kind 'claude :program "claude") "s1" "sonnet")
                   '("claude" "--resume" "s1" "--model" "sonnet")))
    (should (equal (toko-agent-terminal-command (list :kind 'pi :program "/opt/pi" :args args) "s2"
                                                "openai/gpt-5")
                   '("/opt/pi" "--session-id" "s2" "--model" "openai/gpt-5" "--thinking" "low")))
    (should-error (toko-agent-terminal-command (list :kind 'pi :program "pi") "s2" "--bad")
                  :type 'user-error)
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
  "The terminal resumes the session; a send of that session stops while it runs.
Without a session file, the close gives a message and adds no card."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((toko-agent-terminal 'term)
                 (process-environment (cons (concat "CLAUDE_CONFIG_DIR=" toko-directory "claude")
                                            process-environment))
                 (a1 (toko-test--send q))
                 (q2 (toko-place-card (toko-card-create :title "Second card" :body "More.")))
                 (closed nil)
                 (term (save-current-buffer (toko-agent-open-terminal a1)))
                 (proc (get-buffer-process term)))
            (should (equal (buffer-name term) "*toko term: fake Answer: Refactor the parser*"))
            (should (eq (buffer-local-value 'major-mode term) 'term-mode))
            ;; The model of the answer: the fake agent says claude-fake-1.
            (should (equal (last (process-command proc) 5)
                           (list toko-test--fake-agent "--resume" "fake-session-1"
                                 "--model" "claude-fake-1")))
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
              ;; The sentinel runs after the end of the process.
              (should (toko-test--wait
                       (lambda () (member "toko cannot read the session file: the exchanges of the terminal stay in the terminal"
                                          closed)))))
            (should-not (toko-thread-children a1))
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
                            (and (assq 'toko-open-terminal (toko--card-actions node)) t)))))
          (should (equal (funcall has) '(nil nil)))
          (toko-thread-add card nil "answer" "fake" "s1")
          (should (equal (funcall has) '(t t)))
          (should (assq 'toko-agent-open-terminal toko-palette-commands))
          (let ((thread (toko-thread card)))
            (unwind-protect
                (with-current-buffer thread
                  (should (string-search "[Open in terminal]" (buffer-string)))
                  ;; The header line action and the key t open the last message.
                  (should (assoc "Open in terminal" toko-thread--actions))
                  (should (eq (keymap-lookup toko-thread-mode-map "t") #'toko-thread-terminal))
                  (let (got)
                    (cl-letf (((symbol-function 'toko-agent-open-terminal) (lambda (c) (setq got c))))
                      (goto-char (point-max))
                      (toko-thread-terminal))
                    (should (equal got card))))
              (kill-buffer thread))))))))

;;; The exchanges of the terminal

(defun toko-term-test--write (file &rest entries)
  "Add ENTRIES (plists) to the session FILE, one JSON line each."
  (make-directory (file-name-directory file) t)
  (with-temp-buffer
    (dolist (e entries)
      (insert (json-serialize e) "\n"))
    (write-region nil nil file t 'silent)))

(defun toko-term-test--user (text &rest more)
  "Return a claude entry of the user with the content TEXT and MORE keys."
  (append (list :type "user" :message (list :role "user" :content text)) more))

(defun toko-term-test--assistant (&rest parts)
  "Return a claude entry of the assistant with the content PARTS."
  (list :type "assistant" :message (list :role "assistant" :content (vconcat parts))))

(defun toko-term-test--chain (card)
  "Return the cards of the thread after CARD: each one is the first child."
  (let (out)
    (while (setq card (car (toko-thread-children card)))
      (push card out))
    (nreverse out)))

(ert-deftest toko-term-test-import-claude ()
  "The close adds the new exchanges of claude: a reply and an answer each.
A tool use, its result, a meta message, /clear and a summary are no
cards.  The cards make a column under the answer; the next send
continues the session."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((toko-agent-terminal 'term)
                 (process-environment (cons (concat "CLAUDE_CONFIG_DIR=" toko-directory "claude")
                                            process-environment))
                 (file (expand-file-name "claude/projects/-tmp-project/fake-session-1.jsonl" toko-directory))
                 (a1 (toko-test--send q))
                 (messages nil))
            ;; The exchange of the send, before the open: not a new card.
            (toko-term-test--write file (toko-term-test--user "Refactor the parser")
                                   (toko-term-test--assistant '(:type "text" :text "Old answer.")))
            (let* ((term (save-current-buffer (toko-agent-open-terminal a1)))
                   (proc (get-buffer-process term)))
              (toko-term-test--write
               file
               (toko-term-test--user "Add a test for the parser")
               (toko-term-test--assistant '(:type "text" :text "I read the parser first."))
               (toko-term-test--assistant '(:type "tool_use" :id "t1" :name "Read" :input (:file_path "p.el")))
               (toko-term-test--user [(:type "tool_result" :tool_use_id "t1" :content "(defun parse ())")]
                                     :toolUseResult '(:type "text"))
               (toko-term-test--assistant '(:type "thinking" :thinking "The test goes in test/."))
               (toko-term-test--assistant '(:type "text" :text "The test is in test/parser-test.el."))
               '(:type "system" :subtype "turn_duration" :durationMs 1200)
               (toko-term-test--user "Now run it\nwith make test")
               (toko-term-test--assistant '(:type "text" :text "All 12 tests pass."))
               (toko-term-test--user "<local-command-caveat>Caveat.</local-command-caveat>" :isMeta t)
               (toko-term-test--user "<command-name>/clear</command-name>\n<command-message>clear</command-message>")
               (toko-term-test--user "<local-command-stdout></local-command-stdout>")
               (toko-term-test--assistant '(:type "text" :text "No response requested."))
               (toko-term-test--user "The summary of the session." :isCompactSummary t))
              (cl-letf (((symbol-function 'message)
                         (lambda (fmt &rest args) (push (apply #'format fmt args) messages))))
                (let ((kill-buffer-query-functions nil))
                  (kill-buffer term))
                (should (toko-test--wait (lambda () (not (process-live-p proc)))))
                (should (toko-test--wait
                         (lambda () (member "2 exchanges of the terminal added to the board" messages))))))
            (pcase-let* ((cards (toko-term-test--chain a1))
                         (`(,r1 ,b1 ,r2 ,b2) cards)
                         (row (lambda (c) (let ((r (toko-thread-row c)))
                                            (list (plist-get r :parent) (plist-get r :role)
                                                  (plist-get r :agent) (plist-get r :session))))))
              (should (= (length cards) 4))
              (should (equal (mapcar (lambda (c) (plist-get (toko-card c) :title)) cards)
                             '("Add a test for the parser" "Answer: Add a test for the parser"
                               "Now run it" "Answer: Now run it")))
              (should (equal (mapcar (lambda (c) (plist-get (toko-card c) :body)) (list b1 r2 b2))
                             '("The test is in test/parser-test.el." "with make test" "All 12 tests pass.")))
              (should (equal (toko-tags-list (plist-get (toko-card r1) :tags)) '("reply" "terminal")))
              (should (equal (toko-tags-list (plist-get (toko-card b1) :tags)) '("answer")))
              (should (equal (funcall row r1) (list a1 "question" nil nil)))
              (should (equal (funcall row b1) (list r1 "answer" "fake" "fake-session-1")))
              (should (equal (funcall row r2) (list b1 "question" nil nil)))
              (should (equal (funcall row b2) (list r2 "answer" "fake" "fake-session-1")))
              ;; Edges like a send, and one column under the answer.
              (let ((ids (mapcar (lambda (c) (rary-node-id (toko--card-node c))) (cons a1 cards))))
                (cl-loop for (from to) on ids
                         while to
                         do (should (cl-find-if (lambda (e) (equal (rary-edge-from e) from))
                                                (rary-node-edges to))))
                (should (equal (rary-edge-label (cl-find-if (lambda (e) (equal (rary-edge-to e) (nth 2 ids)))
                                                            (rary-node-edges (nth 2 ids))))
                               "fake"))
                (should (equal (delete-dups (mapcar (lambda (id) (rary-node-x (rary-node id))) ids))
                               (list (rary-node-x (rary-node (car ids))))))
                (should (equal (mapcar (lambda (id) (rary-node-y (rary-node id))) ids)
                               (sort (mapcar (lambda (id) (rary-node-y (rary-node id))) ids) #'<))))
              ;; The next send continues the session of the terminal.
              (let ((q3 (toko-agent-follow-up (rary-node-id (toko--card-node b2)) b2 "Go on")))
                (should (toko-test--send q3))
                (should (string-suffix-p "--resume fake-session-1" (car (last (toko-test--log log)))))))))))))

(ert-deftest toko-term-test-import-pi ()
  "The exchanges of a session file of pi; /clear and a system message are no cards."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (with-current-buffer buf
        (let* ((process-environment (cons (concat "PI_CODING_AGENT_DIR=" toko-directory "pi")
                                          process-environment))
               (dir (expand-file-name "pi/sessions/--tmp-project--/" toko-directory))
               (file (concat dir "2026-12-02T08-00-00-000Z_s-pi.jsonl"))
               (msg (lambda (role &rest content)
                      (list :type "message" :id "e1" :parentId :null
                            :message (list :role role :content (vconcat content)))))
               (answer (toko-place-card (toko-card-create :title "Answer: plan" :tags '("answer"))))
               (card (toko--node-card (rary-node answer))))
          (toko-thread-add (toko--node-card (rary-node q)) nil "question")
          (toko-thread-add card (toko--node-card (rary-node q)) "answer" "pi-a" "s-pi")
          (toko-flush)
          (toko-term-test--write file '(:type "session" :version 3 :id "s-pi" :cwd "/tmp/project")
                                 (funcall msg "user" '(:type "text" :text "Make a plan")))
          (let ((state (list :agent "pi-a" :kind 'pi :session "s-pi" :file (toko-agent--session-file 'pi "s-pi")
                             :size (file-attribute-size (file-attributes file)))))
            (should (equal (plist-get state :file) file))
            (toko-term-test--write
             file
             '(:type "model_change" :provider "fake" :modelId "fake-pi-1")
             (funcall msg "user" '(:type "text" :text "Check the tests"))
             (funcall msg "assistant" '(:type "thinking" :thinking "First the files.")
                      '(:type "text" :text "I look at the files.") '(:type "toolCall" :id "c1" :name "read"))
             (funcall msg "toolResult" '(:type "text" :text "(ert-deftest a ())"))
             (funcall msg "assistant" '(:type "text" :text "---\ntitle: Tests pass\nchoices:\n  - Push\n---\nOne test, and it passes."))
             (funcall msg "user" '(:type "text" :text "/clear"))
             (list :type "message" :message '(:role "system" :content "The context is new.")))
            (should (equal (toko-agent--terminal-import state) "1 exchange of the terminal added to the board"))
            (pcase-let ((`(,r ,b) (toko-term-test--chain card)))
              (should (equal (plist-get (toko-card r) :title) "Check the tests"))
              (should (equal (plist-get (toko-card b) :title) "Tests pass"))
              (should (equal (plist-get (toko-card b) :body) "One test, and it passes.\n\n**Choose:**\n\n- Push"))
              (should (equal (toko-agent-card-choices b) '("Push")))
              (should (equal (plist-get (toko-thread-row b) :session) "s-pi"))
              (should (equal (plist-get (toko-thread-row b) :agent) "pi-a"))
              (should-not (toko-thread-children b)))
            (should (equal (toko-agent-session "pi-a") "s-pi"))))))))

(ert-deftest toko-term-test-exchanges-choices-alone ()
  "A toko-choices block alone after a tool use keeps the answer before the tool."
  (let ((msg (lambda (role &rest content)
               `((type . "message") (message (role . ,role) (content . ,content))))))
    (should (equal (toko-agent--exchanges
                    'pi (list (funcall msg "user" '((type . "text") (text . "Describe it")))
                              (funcall msg "assistant" '((type . "toolCall") (name . "read")))
                              (funcall msg "assistant" '((type . "text") (text . "It is a board."))
                                       '((type . "toolCall") (name . "bash")))
                              (funcall msg "toolResult" '((type . "text") (text . "(no output)")))
                              (funcall msg "assistant" '((type . "text") (text . "```toko-choices\n- More\n```")))))
                   '(("Describe it" . "It is a board.\n\n```toko-choices\n- More\n```"))))
    ;; A front matter alone after a tool use goes before the answer.
    (should (equal (toko-agent--exchanges
                    'pi (list (funcall msg "user" '((type . "text") (text . "Describe it")))
                              (funcall msg "assistant" '((type . "text") (text . "It is a board."))
                                       '((type . "toolCall") (name . "bash")))
                              (funcall msg "assistant" '((type . "text") (text . "---\ntitle: A board\n---")))))
                   '(("Describe it" . "---\ntitle: A board\n---\n\nIt is a board."))))))

(ert-deftest toko-term-test-import-no-file ()
  "No session file, a file that is not there, a remote terminal: a message, no card."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (with-current-buffer buf
        (let ((card (toko--node-card (rary-node q)))
              (state (list :agent "fake" :kind 'claude :session "s1")))
          (toko-thread-add card nil "answer" "fake" "s1")
          (should (equal (toko-agent--terminal-import state)
                         "toko cannot read the session file: the exchanges of the terminal stay in the terminal"))
          (should (equal (toko-agent--terminal-import
                          (append (list :file (expand-file-name "gone.jsonl" toko-directory) :size 10) state))
                         "toko cannot read the session file: the exchanges of the terminal stay in the terminal"))
          (should (equal (toko-agent--terminal-import (append '(:remote "/ssh:tower:") state))
                         "The exchanges of a remote terminal stay in the terminal"))
          (should-not (toko-thread-children card))
          (should (= (length (rary-nodes)) 1)))))))

(ert-deftest toko-term-test-environment ()
  "The terminal of a local agent gets the variables of a send."
  (skip-unless (file-readable-p "/proc/self/environ"))
  (toko-test--with-db
    (let ((server-socket-dir (make-temp-file "toko-server-" t)))
      (unwind-protect
          (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
            (toko-test--with-fake-claude
              (with-current-buffer buf
                (let* ((toko-agent-terminal 'term)
                       (toko-agent-board-access t)
                       (process-environment (cons (concat "CLAUDE_CONFIG_DIR=" toko-directory "claude")
                                                  process-environment))
                       (a1 (toko-test--send q))
                       (term (save-current-buffer (toko-agent-open-terminal a1)))
                       (proc (get-buffer-process term))
                       (env (with-temp-buffer
                              (insert-file-contents-literally (format "/proc/%d/environ" (process-id proc)))
                              (split-string (buffer-string) "\0" t))))
                  (unwind-protect
                      (progn
                        (should (member (concat "TOKO_DB=" (expand-file-name "toko.db" toko-directory)) env))
                        (should (member (concat "TOKO_CARD=" a1) env))
                        (should (member "TOKO_AGENT=fake" env))
                        (should (member "TOKO_AGENTS=fake" env))
                        (should (member (concat "EMACS_SOCKET_NAME=" (process-get server-process :server-file))
                                        env)))
                    (let ((kill-buffer-query-functions nil))
                      (kill-buffer term))
                    (toko-test--wait (lambda () (process-get proc 'toko-closed))))))))
        (when (process-live-p server-process)
          (server-start t t))
        (delete-directory server-socket-dir t)))))

(provide 'toko-term-test)
;;; toko-term-test.el ends here
