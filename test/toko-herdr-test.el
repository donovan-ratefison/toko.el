;;; toko-herdr-test.el --- Tests of the hc transport  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The commands run test/fake-hc in
;; place of hc: the files of a temporary folder ($FAKE_HC_STATE) give
;; its output, and its log has the arguments of each command that
;; changes something.  The screens of the question tests are the
;; fixtures of src/domain/agent-question.test.ts of the Toko app.

;;; Code:

(require 'ert)
(require 'toko-herdr)

(defconst toko-herdr-test--fake
  (expand-file-name "fake-hc" (file-name-directory (macroexp-file-name)))
  "The fake hc.")

(defvar toko-herdr-test--state nil
  "The state folder of the fake hc in the current test.")

(defmacro toko-herdr-test--with-fake (&rest body)
  "Run BODY with the fake hc and a new empty state folder."
  (declare (indent 0) (debug t))
  `(let* ((toko-herdr-test--state (make-temp-file "toko-herdr-" t))
          (process-environment (cons (concat "FAKE_HC_STATE=" toko-herdr-test--state)
                                     process-environment))
          (toko-herdr-program toko-herdr-test--fake)
          (toko-herdr-settle 0))
     (unwind-protect
         (progn ,@body)
       (delete-directory toko-herdr-test--state t))))

(defun toko-herdr-test--file (name text)
  "Write TEXT in the file NAME of the state folder."
  (let ((file (expand-file-name name toko-herdr-test--state)))
    (make-directory (file-name-directory file) t)
    (with-temp-file file (insert text))))

(defun toko-herdr-test--log ()
  "Return the lines of the log of the fake hc."
  (let ((file (expand-file-name "log" toko-herdr-test--state)))
    (and (file-exists-p file)
         (with-temp-buffer
           (insert-file-contents file)
           (split-string (buffer-string) "\n" t)))))

(defun toko-herdr-test--until (test &optional seconds)
  "Wait for the processes until TEST returns non-nil, SECONDS at most.
TEST runs in the current buffer.  The wait runs in another buffer, as
in a real session: a callback of hc must not need the board buffer."
  (let ((deadline (+ (float-time) (or seconds 10)))
        (buf (current-buffer)))
    (while (and (not (with-current-buffer buf (funcall test))) (< (float-time) deadline))
      (with-temp-buffer
        (accept-process-output nil 0.05)))))

(defun toko-herdr-test--sync (call)
  "Call CALL with a callback, wait for it and return its result."
  (let ((result 'none))
    (funcall call (lambda (value) (setq result value)))
    (toko-herdr-test--until (lambda () (not (eq result 'none))))
    (should-not (eq result 'none))
    result))

;;;; Transport

(defconst toko-herdr-test--ls
  "{\"hidden_finished\":0,\"machines\":[{\"name\":\"tower\",\"state\":\"connected\"},{\"name\":\"192.168.43.78\",\"since_ms\":1796239170573,\"state\":\"unreachable\",\"why\":\"cannot reach donovan@192.168.43.78\"}],\"terminals\":[{\"address\":\"t2g\",\"agent\":\"claude-code\",\"cwd\":\"/home/u/app\",\"state\":\"live\",\"status\":\"idle\",\"turn\":42,\"where\":\"rary / Emacs-Toko\"},{\"address\":\"t13\",\"agent\":\"pi\",\"cwd\":\"/home/u/mx\",\"name\":\"agent-pi\",\"state\":\"live\",\"status\":\"blocked\",\"turn\":2},{\"address\":\"t1y\",\"agent\":\"bash\",\"cwd\":\"/home/u\",\"state\":\"live\",\"turn\":111,\"where\":\"safe / main\"},{\"address\":\"tower/t12\",\"agent\":\"fish\",\"cwd\":\"/home/u/web\",\"state\":\"live\",\"turn\":12,\"where\":\"web / 1\"},{\"address\":\"tower/t14\",\"agent\":\"claude-code\",\"cwd\":\"/home/u/web\",\"state\":\"live\",\"status\":\"working\",\"turn\":3}]}"
  "The output of \"hc ls --json\", as hc 0.1.22 writes it.")

(ert-deftest toko-herdr-test-list ()
  "A list: local and remote terminals, agents and shells, machines.
The folder of an agent terminal is the folder of its program (\"hc get\"),
else the start folder of \"hc ls\"."
  (toko-herdr-test--with-fake
    (toko-herdr-test--file "ls.json" toko-herdr-test--ls)
    (toko-herdr-test--file "get-t2g.json"
                           "{\"address\":\"t2g\",\"cwd\":\"/home/u/app\",\"foreground\":{\"cwd\":\"/home/u/mx\",\"name\":\"claude\"},\"state\":\"live\",\"status\":{\"app\":\"claude-code\",\"state\":\"idle\"}}")
    (let* ((result (toko-herdr-test--sync #'toko-herdr-list))
           (terminals (plist-get result :terminals)))
      (should (equal (car terminals)
                     '(:address "t2g" :machine nil :agent "claude-code" :name nil :status idle
                       :where "rary / Emacs-Toko" :cwd "/home/u/mx" :state "live" :agent-p t)))
      (should (equal (plist-get (nth 4 terminals) :cwd) "/home/u/web"))
      (should (equal (mapcar (lambda (term) (list (plist-get term :address) (plist-get term :machine)
                                                  (plist-get term :status) (plist-get term :agent-p)))
                             terminals)
                     '(("t2g" nil idle t) ("t13" nil blocked t) ("t1y" nil nil nil)
                       ("tower/t12" "tower" nil nil) ("tower/t14" "tower" working t))))
      (should (equal (plist-get (nth 1 terminals) :name) "agent-pi"))
      (should (equal (plist-get result :machines)
                     '((:name "tower" :state "connected" :why nil)
                       (:name "192.168.43.78" :state "unreachable" :why "cannot reach donovan@192.168.43.78")))))))

(ert-deftest toko-herdr-test-get ()
  "A get: the status object and the where label of \"hc get --json\"."
  (toko-herdr-test--with-fake
    (toko-herdr-test--file "get-tower_t3.json"
                           "{\"address\":\"tower/t3\",\"cwd\":\"/srv\",\"foreground\":{\"name\":\"claude\"},\"labels\":{\"herdr.seen\":\"4\",\"where\":\"srv / 1\"},\"name\":\"fix\",\"state\":\"live\",\"status\":{\"app\":\"claude-code\",\"state\":\"blocked\"},\"turn\":4}")
    (should (equal (toko-herdr-test--sync (lambda (cb) (toko-herdr-get "tower/t3" cb)))
                   '(:address "tower/t3" :machine "tower" :agent "claude-code" :name "fix" :status blocked
                     :where "srv / 1" :cwd "/srv" :state "live" :agent-p t)))))

(ert-deftest toko-herdr-test-commands ()
  "Each command gives its arguments to hc, a \"--\" before the address."
  (toko-herdr-test--with-fake
    (should (eq t (toko-herdr-test--sync (lambda (cb) (toko-herdr-send "t1" "-v please" cb)))))
    (should (eq t (toko-herdr-test--sync (lambda (cb) (toko-herdr-send "tower/t2" "yes" cb t)))))
    (should (eq t (toko-herdr-test--sync (lambda (cb) (toko-herdr-keys "t1" '("esc" "enter") cb)))))
    (should (equal (toko-herdr-test--sync (lambda (cb) (toko-herdr-put "tower/t2" "/tmp/shot.png" cb)))
                   "/home/u/.hc/put/shot.png"))
    (should (equal (toko-herdr-test--sync (lambda (cb) (toko-herdr-start "fix-login" "/tmp" '("claude" "--model" "opus") nil cb)))
                   "t9"))
    (should (equal (toko-herdr-test--sync (lambda (cb) (toko-herdr-start "web" "~/web" '("pi") "tower" cb)))
                   "tower/t9"))
    (should (equal (toko-herdr-test--log)
                   '("send -- t1 -v please"
                     "send --force -- tower/t2 yes"
                     "keys -- t1 esc enter"
                     "put --json -- tower/t2 /tmp/shot.png"
                     "run --bg --no-parent --json --name fix-login --cwd /tmp -- claude --model opus"
                     "run --bg --no-parent --json --name web --cwd web --on tower -- pi")))
    (toko-herdr-test--file "screen-tower_t2" "line 1\nline 2\n")
    (should (equal (toko-herdr-test--sync (lambda (cb) (toko-herdr-read "tower/t2" 0 cb)))
                   "line 1\nline 2\n"))))

(ert-deftest toko-herdr-test-file-read ()
  "A file read: the text, nil for a missing file, an error for another failure."
  (toko-herdr-test--with-fake
    (toko-herdr-test--file "files/tower/home/u/notes.md" "# Notes\n")
    (toko-herdr-test--file "files/local/etc/x" "here\n")
    (should (equal (toko-herdr-test--sync (lambda (cb) (toko-herdr-file-read "tower" "/home/u/notes.md" cb)))
                   "# Notes\n"))
    (should (equal (toko-herdr-test--sync (lambda (cb) (toko-herdr-file-read nil "/etc/x" cb)))
                   "here\n"))
    (should-not (toko-herdr-test--sync (lambda (cb) (toko-herdr-file-read nil "/home/u/notes.md" cb))))
    ;; No ls.json: cat fails, the fake exits with an error.
    (should (toko-herdr-error-p (toko-herdr-test--sync #'toko-herdr-list)))))

(ert-deftest toko-herdr-test-errors ()
  "An error of hc gives its message; a missing hc and a slow hc give an error."
  (toko-herdr-test--with-fake
    (should (equal (toko-herdr-test--sync (lambda (cb) (toko-herdr-get "t404" cb)))
                   '(:error "no terminal \"t404\"" :kind "not_found")))
    (let ((toko-herdr-program "/nonexistent/hc"))
      (should (equal (plist-get (toko-herdr-test--sync #'toko-herdr-list) :kind) "missing")))
    (toko-herdr-test--file "slow" "")
    (let ((toko-herdr-timeout 0.3))
      (should (equal (plist-get (toko-herdr-test--sync #'toko-herdr-list) :kind) "timeout")))))

(ert-deftest toko-herdr-test-machine-add ()
  "A machine add: --install, the name, a \"--\" before the target; the error of hc."
  (toko-herdr-test--with-fake
    (should (equal (toko-herdr-test--sync (lambda (cb) (toko-herdr-machine-add "u@box" nil cb))) "box"))
    (should (equal (toko-herdr-test--sync (lambda (cb) (toko-herdr-machine-add "tower" "lab" cb))) "lab"))
    (should (equal (toko-herdr-test--log)
                   '("machine add --install --json -- u@box"
                     "machine add --install --json --name lab -- tower")))
    (toko-herdr-test--file "machine-error"
                           "{\"error\":{\"kind\":\"unreachable\",\"message\":\"cannot reach u@box\"}}")
    (should (equal (toko-herdr-test--sync (lambda (cb) (toko-herdr-machine-add "u@box" nil cb)))
                   '(:error "cannot reach u@box" :kind "unreachable")))))

;;;; Watcher

(ert-deftest toko-herdr-test-watch-stop ()
  "A stop does not lose a watcher that a sentinel starts during the stop."
  (toko-herdr-test--with-fake
    (toko-herdr-test--file "events" "")
    (toko-herdr-watch-start)
    ;; A process that ended: `delete-process' runs its sentinel, which
    ;; starts the watcher again.
    (let ((done (make-process :name "toko-test-done" :command '("true") :noquery t
                              :sentinel (lambda (&rest _) (toko-herdr-watch-start))))
          (end (+ (float-time) 5)))
      (while (and (process-live-p done) (< (float-time) end)))
      (toko-herdr-watch-stop)
      (should (process-live-p toko-herdr--watch))
      (toko-herdr-watch-stop)
      (should-not (cl-find-if (lambda (p) (string-prefix-p "toko-herdr-events" (process-name p)))
                              (process-list))))))

(ert-deftest toko-herdr-test-watch ()
  "The watcher: the snapshot, then the status changes only; a restart after a stop."
  (toko-herdr-test--with-fake
    (toko-herdr-test--file
     "events"
     (concat
      "{\"channel\":null,\"seq\":1,\"terminals\":[{\"address\":\"t1\",\"status\":{\"app\":\"claude-code\",\"state\":\"idle\"}},{\"address\":\"t2\",\"status\":null},{\"address\":\"tower/t3\",\"status\":{\"app\":\"pi\",\"state\":\"working\"}}]}\n"
      "{\"jsonrpc\":\"2.0\",\"method\":\"heartbeat\",\"params\":{\"seq\":1}}\n"
      "{\"jsonrpc\":\"2.0\",\"method\":\"event\",\"params\":{\"data\":{\"records\":{},\"reported\":true,\"status\":{\"app\":\"claude-code\",\"msg\":\"Running ls\",\"state\":\"working\"}},\"seq\":2,\"terminal\":\"t1\",\"type\":\"status\"}}\n"
      "{\"jsonrpc\":\"2.0\",\"method\":\"event\",\"params\":{\"data\":{\"records\":{},\"reported\":true,\"status\":{\"app\":\"claude-code\",\"msg\":\"Running make\",\"state\":\"working\"}},\"seq\":3,\"terminal\":\"t1\",\"type\":\"status\"}}\n"
      "{\"jsonrpc\":\"2.0\",\"method\":\"event\",\"params\":{\"data\":{},\"seq\":4,\"terminal\":\"tower/t3\",\"type\":\"title\"}}\n"
      "{\"jsonrpc\":\"2.0\",\"method\":\"event\",\"params\":{\"data\":{\"status\":{\"app\":\"claude-code\",\"state\":\"blocked\"}},\"seq\":5,\"terminal\":\"t1\",\"type\":\"status\"}}\n"
      "{\"jsonrpc\":\"2.0\",\"method\":\"event\",\"params\":{\"data\":{},\"seq\":6,\"terminal\":\"tower/t3\",\"type\":\"finished\"}}\n"))
    (toko-herdr-test--file "events-exit" "")
    (let* ((calls nil)
           (hook (lambda (address status) (push (list address status) calls)))
           (toko-herdr-watch-delay 0.2))
      (add-hook 'toko-herdr-status-functions hook)
      (unwind-protect
          (progn
            (toko-herdr-watch-start)
            ;; The fake exits after its lines: the watcher runs it again.
            (toko-herdr-test--until (lambda () (>= (length calls) 10)))
            (should (equal (seq-take (reverse calls) 10)
                           '(("t1" idle) ("tower/t3" working) ("t1" working)
                             ("t1" blocked) ("tower/t3" nil) ("t1" idle) ("tower/t3" working)
                             ("t1" working) ("t1" blocked) ("tower/t3" nil))))
            (should (equal (seq-take (toko-herdr-test--log) 2) '("events" "events"))))
        (toko-herdr-watch-stop)
        (remove-hook 'toko-herdr-status-functions hook)))))

;;;; The question of a blocked agent

(defconst toko-herdr-test--permission "╭──────────────────────────────────────────╮
│ Bash command                              │
│                                           │
│   npm test                                │
│   Run the tests                           │
│                                           │
│ Do you want to proceed?                   │
│ ❯ 1. Yes                                  │
│   2. Yes, and don't ask again for npm test commands in /home/u/app │
│   3. No, and tell Claude what to do differently (esc) │
╰──────────────────────────────────────────╯
")

(defconst toko-herdr-test--ask "←  ☐ Feed a card  ☐ Keep tank  ☐ Open diff  ✔ Submit  →

Feeding a card to a fish: the aquarium fills the whole page, so the board is not visible and you cannot drag a card onto a fish. How should you pick the card?
Example: you click the fish, then choose the card \"Fix the login bug\" and it goes to that agent.

❯ 1. Picker in the panel (Recommended)
     A \"Feed a card\" button in the chat panel opens a search list of cards. A click sends the card to the agent with the usual send.
  2. Drag from a side drawer
     A drawer of recent cards opens at the bottom of the tank, and you drag a card onto a fish. Nicer to see, but more code and harder to use with many cards.
  3. Skip this idea
     Do the other three ideas only.
  4. Type something.
──────────────────────────────────────────
  5. Chat about this

Enter to select · Tab/Arrow keys to navigate · Esc to cancel
")

(defconst toko-herdr-test--submit "←  ☒ Feed a card  ☒ Keep tank  ☒ Open diff  ✔ Submit  →

Review your answers

 ● Feeding a card ...?
   → Picker in the panel (Recommended)

Ready to submit your answers?

❯ 1. Submit answers
  2. Cancel
")

(defconst toko-herdr-test--claude-permission "⏺ Bash(git log --oneline -5)
  ⎿  Running…

────────────────────────────────────────────────────────────────────────
 Bash command

   git log --oneline -5
   Show the last commits

 Do you want to proceed?
 ❯ 1. Yes
   2. Yes, and don't ask again for git log commands in /home/u/app
   3. No

 Esc to cancel · Tab to amend · ctrl+e to explain
"
  "A permission screen of claude without a box, under its tool line.")

(defconst toko-herdr-test--ask-second "←  ✔ Scope  ☐ Tests  ✔ Submit  →

Which tests should run before the commit?

  1. Unit tests only
     Fast: make test.
❯ 2. All the tests
     Also the slow tests of the GUI.
  3. Type something.

Enter to select · Tab/Arrow keys to navigate · Esc to cancel
"
  "An AskUserQuestion screen on its second tab, the cursor on option 2.")

(defun toko-herdr-test--column (key list)
  "Return the values of KEY in the plists of LIST."
  (mapcar (lambda (plist) (plist-get plist key)) list))

(ert-deftest toko-herdr-test-question-permission ()
  "A claude permission prompt in a box: 3 options, the first selected, the text of the box."
  (let ((question (toko-herdr-question toko-herdr-test--permission)))
    (should (equal (plist-get question :options)
                   '((:key "1" :label "Yes" :description "" :selected t)
                     (:key "2" :label "Yes, and don't ask again for npm test commands in /home/u/app" :description "" :selected nil)
                     (:key "3" :label "No, and tell Claude what to do differently (esc)" :description "" :selected nil))))
    (should (equal (plist-get question :text) "Bash command\nnpm test\nRun the tests\nDo you want to proceed?"))
    (should-not (plist-get question :type-key))
    (should-not (plist-get question :tabs))
    (should (equal (plist-get question :screen) (string-trim-right toko-herdr-test--permission)))))

(ert-deftest toko-herdr-test-question-real-permission ()
  "A permission screen of claude 2.1, read from a real session: the command shows."
  (let ((q (toko-herdr-question (with-temp-buffer
                                  (insert-file-contents (expand-file-name "screens/claude-permission.txt"
                                                                          (file-name-directory toko-herdr-test--fake)))
                                  (buffer-string)))))
    (should (equal (mapcar (lambda (o) (plist-get o :key)) (plist-get q :options)) '("1" "2" "3" "4")))
    (should (equal (plist-get (car (plist-get q :options)) :label) "Yes"))
    (should (string-search "git commit --allow-empty -m \"probe2\"" (plist-get q :text)))
    (should (string-suffix-p "Do you want to proceed?" (plist-get q :text)))
    (should-not (string-search "╌" (plist-get q :text)))))

(ert-deftest toko-herdr-test-question-ask ()
  "An AskUserQuestion with tabs: the tabs, 5 options with descriptions, the type key, the question."
  (let* ((question (toko-herdr-question toko-herdr-test--ask))
         (options (plist-get question :options)))
    (should (equal (plist-get question :tabs)
                   '((:label "Feed a card" :done nil :active t)
                     (:label "Keep tank" :done nil :active nil)
                     (:label "Open diff" :done nil :active nil)
                     (:label "Submit" :done t :active nil))))
    (should (equal (mapcar (lambda (o) (list (plist-get o :key) (plist-get o :label) (plist-get o :selected))) options)
                   '(("1" "Picker in the panel (Recommended)" t) ("2" "Drag from a side drawer" nil)
                     ("3" "Skip this idea" nil) ("4" "Type something." nil) ("5" "Chat about this" nil))))
    (should (equal (plist-get (nth 0 options) :description)
                   "A \"Feed a card\" button in the chat panel opens a search list of cards. A click sends the card to the agent with the usual send."))
    (should (string-match-p "\\`A drawer of recent cards .* with many cards\\.\\'" (plist-get (nth 1 options) :description)))
    (should (equal (plist-get (nth 2 options) :description) "Do the other three ideas only."))
    (should (equal (toko-herdr-test--column :description (last options 2)) '("" "")))
    (should (equal (plist-get question :type-key) "4"))
    (should (equal (plist-get question :text)
                   (concat "Feeding a card to a fish: the aquarium fills the whole page, so the board is not visible and you cannot drag a card onto a fish. How should you pick the card?\n"
                           "Example: you click the fish, then choose the card \"Fix the login bug\" and it goes to that agent.")))))

(ert-deftest toko-herdr-test-question-submit ()
  "The Submit tab: all tabs done, the last one is active; 2 options."
  (let ((question (toko-herdr-question toko-herdr-test--submit)))
    (should (equal (toko-herdr-test--column :label (plist-get question :options)) '("Submit answers" "Cancel")))
    (should (equal (toko-herdr-test--column :active (plist-get question :tabs)) '(nil nil nil t)))
    (should (equal (toko-herdr-test--column :done (plist-get question :tabs)) '(t t t t)))
    (should (string-suffix-p "Ready to submit your answers?" (plist-get question :text)))
    (should-not (string-search "Feeding a card" (plist-get question :text)))))

(ert-deftest toko-herdr-test-question-other-screens ()
  "No menu gives no options; only the last block counts; the last 60 lines only."
  (should (equal (toko-herdr-question "Some output\n> ")
                 '(:tabs nil :text "" :options nil :type-key nil :screen "Some output\n> ")))
  (let ((question (toko-herdr-question
                   (string-join '("⏺ The plan:" "1. First step" "2. Second step" "3. Third step" ""
                                  "⏺ Edit file?" "Do you want to make this edit?" "❯ 1. Yes" "  2. No" "")
                                "\n"))))
    (should (equal (toko-herdr-test--column :label (plist-get question :options)) '("Yes" "No")))
    (should (equal (plist-get question :text) "Do you want to make this edit?")))
  (let ((question (toko-herdr-question
                   (string-join (append (mapcar (lambda (n) (format "line %d" n)) (number-sequence 0 69))
                                        '("Continue?" "❯ 1. Yes" "  2. No"))
                                "\n"))))
    (should (= (length (split-string (plist-get question :screen) "\n")) 60))
    (should (= (length (split-string (plist-get question :text) "\n")) 12))
    (should (string-suffix-p "Continue?" (plist-get question :text)))))

(ert-deftest toko-herdr-test-question-claude ()
  "A claude permission without a box, and an AskUserQuestion on its second tab."
  (let ((question (toko-herdr-question toko-herdr-test--claude-permission)))
    (should (equal (toko-herdr-test--column :label (plist-get question :options))
                   '("Yes" "Yes, and don't ask again for git log commands in /home/u/app" "No")))
    (should (equal (plist-get question :text)
                   "Bash command\ngit log --oneline -5\nShow the last commits\nDo you want to proceed?"))
    (should-not (plist-get question :type-key)))
  (let ((question (toko-herdr-question toko-herdr-test--ask-second)))
    (should (equal (plist-get question :tabs)
                   '((:label "Scope" :done t :active nil) (:label "Tests" :done nil :active t)
                     (:label "Submit" :done t :active nil))))
    (should (equal (toko-herdr-test--column :selected (plist-get question :options)) '(nil t nil)))
    (should (equal (toko-herdr-test--column :description (plist-get question :options))
                   '("Fast: make test." "Also the slow tests of the GUI." "")))
    (should (equal (plist-get question :text) "Which tests should run before the commit?"))
    (should (equal (plist-get question :type-key) "3"))))

;;;; Answer

(ert-deftest toko-herdr-test-answer ()
  "The keys and text of an answer, as Toko sends them."
  (toko-herdr-test--with-fake
    (toko-herdr-test--file "screen-t5" "Edit the file?\nDo you want to make this edit?\n❯ 1. Yes\n  2. No\n  3. Type something.\n\nEnter to select · Esc to cancel\n")
    (toko-herdr-test--file "screen-t6" "Continue?\n❯ 1. Yes\n  2. No\n")
    (toko-herdr-test--file "get-t6.json" "{\"address\":\"t6\",\"state\":\"live\",\"status\":{\"app\":\"claude-code\",\"state\":\"idle\"}}")
    (toko-herdr-test--file "screen-t7" "Continue?\n❯ 1. Yes\n  2. No\n")
    (toko-herdr-test--file "get-t7.json" "{\"address\":\"t7\",\"state\":\"live\",\"status\":{\"app\":\"claude-code\",\"state\":\"blocked\"}}")
    (should (eq t (toko-herdr-test--sync (lambda (cb) (toko-herdr-answer "t5" '(:key "2") cb)))))
    (dolist (key '("4" "esc"))
      (should (equal (toko-herdr-test--sync (lambda (cb) (toko-herdr-answer "t5" (list :key key) cb)))
                     '(:error "The question changed. Read it again." :kind nil))))
    (should (equal (toko-herdr-test--sync (lambda (cb) (toko-herdr-answer "t5" '(:text " ") cb)))
                   '(:error "The answer is empty." :kind nil)))
    (should (eq t (toko-herdr-test--sync (lambda (cb) (toko-herdr-answer "t5" '(:text "  Use the picker  ") cb)))))
    (should (eq t (toko-herdr-test--sync (lambda (cb) (toko-herdr-answer "t6" '(:text "Stop and explain the plan") cb)))))
    (should (eq t (toko-herdr-test--sync (lambda (cb) (toko-herdr-answer "t7" '(:text "Stop") cb)))))
    (should (equal (toko-herdr-test--log)
                   '("keys -- t5 2"
                     "keys -- t5 3" "send --force -- t5 Use the picker"
                     "keys -- t6 esc" "send -- t6 Stop and explain the plan"
                     "keys -- t7 esc" "send --force -- t7 Stop")))))

(provide 'toko-herdr-test)
;;; toko-herdr-test.el ends here
