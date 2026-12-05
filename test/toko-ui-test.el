;;; toko-ui-test.el --- Tests of the panels of toko  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The Send dialog, the panel Add an
;; agent, the welcome panel, the board title and the boards
;; panel, the empty hint, the legend and the list of a stack.  The tests
;; drive the panels as the rary tests do: `rary-panel--set' changes a
;; value and calls the callback with `change', and the commands of the
;; panel keys press the buttons.

;;; Code:

(require 'ert)
(require 'ert-x)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-ui)
(require 'toko-queue)
(require 'toko-tags)
(require 'toko-stack)
(require 'toko-palette)
(require 'toko-send-test (expand-file-name "toko-send-test" (file-name-directory (macroexp-file-name))))
(require 'toko-stack-test (expand-file-name "toko-stack-test" (file-name-directory (macroexp-file-name))))

(defun toko-ui-test--item (key)
  "Return the item KEY of the panel that shows."
  (cl-loop for sec in (plist-get (rary-panel) :sections)
           thereis (cl-find key (plist-get sec :items) :key (lambda (i) (plist-get i :key)))))

(defun toko-ui-test--labels (key)
  "Return the labels of the chips KEY, or the titles of the choice KEY."
  (let ((item (toko-ui-test--item key)))
    (mapcar (lambda (o) (or (plist-get o :label) (plist-get o :title)))
            (or (plist-get item :options) (plist-get item :rows)))))

(defun toko-ui-test--value (key)
  "Return the value of the item KEY of the panel that shows."
  (alist-get key (rary-panel-values)))

(defun toko-ui-test--button (key)
  "Return the label of the button KEY of the panel that shows."
  (plist-get (cl-find key (plist-get (rary-panel) :buttons) :key (lambda (b) (plist-get b :key)))
             :label))

(defun toko-ui-test--command ()
  "Return the command line text of the Send dialog: its last item."
  (plist-get (car (last (plist-get (car (last (plist-get (rary-panel) :sections))) :items))) :text))

(defmacro toko-ui-test--with-agents (&rest body)
  "Run BODY with the fake claude agent \"fake\", a pi agent and a missing agent.
The Send dialog shows all options (More options).
`log' is the file of the arguments of the runs of \"fake\"."
  (declare (indent 0) (debug t))
  `(toko-test--with-fake-claude
     (let ((toko-agents (append toko-agents
                                `(("fake-pi" :kind pi :program ,toko-test--fake-agent)
                                  ("gone" :kind claude :program "toko-no-such-program"))))
           (rary-animate nil)
           ;; The tests of the options use the long dialog.
           (toko-ui--send-more t)
           (toko-agent-notify 'never))
       ,@body)))

(ert-deftest toko-ui-test-send-dialog ()
  "a shows the Send dialog with the options; RET sends; Esc sends nothing."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-ui-test--with-agents
        (with-current-buffer buf
          (rary-select (list q))
          (call-interactively #'toko-send-to-agent)
          (should (equal (plist-get (rary-panel) :title) "Send \"Refactor the parser\""))
          (should (equal (toko-ui-test--labels 'agent) '("fake" "fake-pi" "gone" "Add an agent...")))
          (let ((rows (plist-get (toko-ui-test--item 'agent) :rows)))
            (should (string-match-p "\\`claude · .* · New conversation\\'" (plist-get (car rows) :detail)))
            (should (plist-get (nth 2 rows) :disabled))
            (should (equal (plist-get (nth 2 rows) :detail)
                           "Not installed: toko-no-such-program is not on the PATH")))
          ;; The defaults: the first agent, Default, This card, Now.
          (should (equal (rary-panel-values)
                         '((tab . direct) (agent . "fake") (model . default) (group:Permissions . "Ask")
                           (flag:High\ effort) (clear) (extra . "") (when . now) (context . card))))
          (should (equal (toko-ui-test--labels 'model) '("Default model" "opus" "sonnet" "haiku" "Custom...")))
          (should (equal (toko-ui-test--labels 'context) '("This card" "Last exchange" "Whole chain")))
          (should (plist-get (nth 1 (plist-get (toko-ui-test--item 'context) :options)) :disabled))
          ;; Two columns: the agent at the left, the options and the context at the right.
          (should (equal (plist-get (rary-panel) :columns) '(460 440)))
          (should (equal (mapcar (lambda (s) (plist-get s :column)) (plist-get (rary-panel) :sections))
                         '(nil nil 2 2)))
          ;; Icons: each context, and the presets of `toko-ui--preset-icons'; a
          ;; dangerous preset has its red dot.
          (should (equal (mapcar (lambda (o) (file-name-base (plist-get o :icon)))
                                 (plist-get (toko-ui-test--item 'context) :options))
                         '("context-card" "context-exchange" "context-chain")))
          (should (cl-every (lambda (o) (file-exists-p (plist-get o :icon)))
                            (plist-get (toko-ui-test--item 'context) :options)))
          (should (equal (mapcar (lambda (o) (list (and (plist-get o :icon) (file-name-base (plist-get o :icon)))
                                                   (plist-get o :color)))
                                 (plist-get (toko-ui-test--item 'group:Permissions) :options))
                         '(("question" nil) ("list" nil) ("edit" nil) (nil "#dc2626"))))
          (should (equal (toko-ui-test--command) (concat toko-test--fake-agent " -p --output-format stream-json --verbose --include-partial-messages")))
          (should (equal (toko-ui-test--button 'send) "Send"))
          ;; A change of agent changes the model chips.
          (rary-panel--set 'agent "fake-pi")
          (should (equal (toko-ui-test--labels 'model) '("Default model" "Custom...")))
          (rary-panel--set 'agent "fake")
          ;; Custom... shows the field Custom model and starts its edit.
          (ert-simulate-keys (kbd "m y - m o d e l RET")
            (rary-panel--set 'model 'custom))
          (should (eq (toko-ui-test--value 'model) 'custom))
          (should (equal (toko-ui-test--value 'custom-model) "my-model"))
          (should (string-suffix-p "--model my-model" (toko-ui-test--command)))
          ;; Esc sends nothing.
          (rary-panel-cancel)
          (should-not (rary-panel))
          (should-not (toko-agent-runs))
          ;; a then RET sends with the last choices of the dialog.
          (rary-select (list q))
          (call-interactively #'toko-send-to-agent)
          (should (equal (toko-ui-test--value 'model) 'default))
          (rary-panel--set 'model "sonnet")
          (rary-panel-accept)
          (should-not (rary-panel))
          (should (toko-send-test--wait-answers q 1))
          (should (equal (car (last (toko-test--log log))) "-p --output-format stream-json --verbose --include-partial-messages --model sonnet"))
          ;; The next dialog starts with sonnet.
          (rary-select (list q))
          (call-interactively #'toko-send-to-agent)
          (should (equal (toko-ui-test--value 'model) "sonnet"))
          ;; In 1 hour: the button is Schedule, and the send waits in the table.
          (rary-panel--set 'when 'hour)
          (should (equal (toko-ui-test--button 'send) "Schedule"))
          (rary-panel-accept)
          (pcase-let ((`((,agent ,model ,at)) (toko--select "SELECT agent, model, at FROM scheduled")))
            (should (equal agent "fake"))
            (should (equal model "sonnet"))
            (should (< (abs (- at (+ (float-time) 3600))) 60)))
          ;; Date and time... shows the time picker; RET in its field chooses.
          (rary-select (list q))
          (call-interactively #'toko-send-to-agent)
          (should (equal (toko-ui-test--labels 'when)
                         '("Send now" "In 1 hour" "Tomorrow 9:00" "Date and time...")))
          (rary-panel--set 'when 'pick)
          (should (equal (plist-get (rary-panel) :title) "Send at"))
          (ert-simulate-keys (kbd "+ 2 h RET")
            (rary-panel-accept))
          (should (eq (toko-ui-test--value 'when) 'pick))
          (should (< (abs (- (toko-ui--parse-time (alist-get 'at (plist-get toko-ui--send :values)))
                             (+ (float-time) 7200)))
                     60))
          (rary-panel-cancel)
          ;; C-u a sends at once with the last choices, without the dialog.
          (rary-select (list q))
          (let ((current-prefix-arg '(4)))
            (call-interactively #'toko-send-to-agent))
          (should-not (rary-panel))
          (should (toko-send-test--wait-answers q 2))
          (should (string-suffix-p "--model sonnet" (car (last (toko-test--log log))))))))))

(ert-deftest toko-ui-test-send-short ()
  "The Send dialog is short; More options shows all options, and the session keeps it."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-ui-test--with-agents
        (let ((toko-ui--send-more nil))
          (with-current-buffer buf
            (rary-select (list q))
            (call-interactively #'toko-send-to-agent)
            ;; Short: the agent, the model, and the context in the footer.
            (should (equal (rary-panel-values) '((tab . direct) (agent . "fake") (model . default))))
            (should (string-match-p "\\`This card · ~[0-9]+ tokens\\'" (plist-get (rary-panel) :footer)))
            ;; One column, as wide as before.
            (should-not (plist-get (rary-panel) :columns))
            (should (equal (mapcar (lambda (b) (plist-get b :key)) (plist-get (rary-panel) :buttons))
                           '(more cancel-button send)))
            (should (equal (toko-ui-test--button 'more) "More options"))
            ;; More options: the same dialog with all items and the same values.
            (rary-panel--set 'model "sonnet")
            (rary-panel--press 'more)
            (should (equal (toko-ui-test--value 'model) "sonnet"))
            (should (toko-ui-test--item 'context))
            (should (equal (toko-ui-test--button 'more) "Fewer options"))
            (rary-panel--set 'when 'hour)
            ;; Fewer options: the hidden items keep their values.
            (rary-panel--press 'more)
            (should-not (toko-ui-test--item 'when))
            (should (string-prefix-p "Sends " (plist-get (rary-panel) :footer)))
            (should (equal (toko-ui-test--button 'send) "Schedule"))
            (rary-panel-accept)
            (should (equal (toko--select "SELECT agent, model FROM scheduled") '(("fake" "sonnet"))))
            ;; The last choice of the session: short, then long after More options.
            (rary-select (list q))
            (call-interactively #'toko-send-to-agent)
            (should-not (toko-ui-test--item 'when))
            (rary-panel--press 'more)
            (rary-panel-cancel)
            (rary-select (list q))
            (call-interactively #'toko-send-to-agent)
            (should (toko-ui-test--item 'when))
            (rary-panel-cancel)
            ;; Send later shows the long dialog, and keeps the choice of the session.
            (setq toko-ui--send-more nil)
            (rary-select (list q))
            (call-interactively #'toko-send-later)
            (should (equal (plist-get (rary-panel) :title) "Send at"))
            ;; Esc in the picker shows the long dialog, without a time.
            (rary-panel-cancel)
            (should (toko-ui-test--item 'when))
            (should (eq (toko-ui-test--value 'when) 'now))
            (rary-panel-cancel)
            (should-not toko-ui--send-more)))))))

(ert-deftest toko-ui-test-add-agent ()
  "Add an agent... shows a panel; Add adds the agent to the table and selects it."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-ui-test--with-agents
        (with-current-buffer buf
          (rary-select (list q))
          (call-interactively #'toko-send-to-agent)
          (cl-letf (((symbol-function 'executable-find)
                     (lambda (p &rest _) (and (member p '("claude")) "/usr/bin/claude"))))
            (rary-panel--set 'agent 'custom)
            (should (equal (plist-get (rary-panel) :title) "Add an agent"))
            (should (equal (mapcar #'car (rary-panel-values)) '(kind name models directory)))
            ;; The kind and the name at the left, the models and the directory at the right.
            (should (equal (plist-get (rary-panel) :columns) '(340 340)))
            (should (equal (plist-get (toko-ui-test--item 'name) :placeholder) "claude"))
            (should (equal (toko-ui-test--value 'directory) (abbreviate-file-name (toko-board-directory))))
            (should (equal (plist-get (toko-ui-test--item 'directory) :detail)
                           "The board directory: the agent follows the board"))
            ;; plain: a field Program and no field Models; the name follows the program.
            (rary-panel--set 'kind 'plain)
            (should (equal (mapcar #'car (rary-panel-values)) '(kind program name directory)))
            ;; Browse...: the file dialog gives an absolute file name.
            (let ((asked nil))
              (cl-letf (((symbol-function 'toko-browse-path)
                         (lambda (&rest args) (setq asked args) "/opt/bin/my-agent")))
                (rary-panel--action 'browse-program))
              (should (equal asked (list "Program: " (file-name-as-directory
                                                    (expand-file-name (toko-board-directory)))
                                         nil)))
              (should (equal (toko-ui-test--value 'program) "/opt/bin/my-agent")))
            (rary-panel--set 'program "toko-no-such-program")
            (should (equal (plist-get (toko-ui-test--item 'program) :error)
                           "toko-no-such-program is not on the PATH"))
            (should (equal (plist-get (toko-ui-test--item 'name) :placeholder) "toko-no-such-program"))
            (rary-panel--set 'kind 'claude)
            (rary-panel--set 'models "opus-4 my-model")
            (should (string-prefix-p "opus sonnet" (plist-get (toko-ui-test--item 'models) :placeholder)))
            (rary-panel--set 'models "opus-4 -x")
            (should (equal (plist-get (toko-ui-test--item 'models) :error) "Not a valid model name: \"-x\""))
            (should (string-prefix-p "opus sonnet" (plist-get (toko-ui-test--item 'models) :placeholder)))
            (rary-panel--set 'models "opus-4 my-model")
            ;; A missing directory shows its error, and Add refuses it.
            (rary-panel--set 'directory "/toko-no-such-directory")
            (should (equal (plist-get (toko-ui-test--item 'directory) :error)
                           "This directory does not exist"))
            (should-not (plist-get (toko-ui-test--item 'directory) :detail))
            (should-error (rary-panel--press 'add) :type 'user-error)
            (should (equal (plist-get (rary-panel) :title) "Add an agent"))
            (should (equal (toko-ui-test--value 'models) "opus-4 my-model"))
            ;; Browse... opens at the board directory when the field is
            ;; not a folder; a cancel keeps the field.
            (cl-letf (((symbol-function 'toko-browse-path) #'ignore))
              (rary-panel--action 'browse-directory))
            (should (equal (toko-ui-test--value 'directory) "/toko-no-such-directory"))
            (cl-letf (((symbol-function 'toko-browse-path)
                       (lambda (_prompt dir directory-p)
                         (should (equal dir "/"))
                         (should directory-p)
                         temporary-file-directory)))
              (rary-panel--action 'browse-directory))
            (should (equal (toko-ui-test--value 'directory) (abbreviate-file-name temporary-file-directory)))
            (rary-panel--press 'add)
            ;; Back in the Send dialog, with the new agent.
            (should (equal (toko-ui-test--value 'agent) "claude"))
            (should (equal (toko-ui-test--labels 'model) '("Default model" "opus-4" "my-model" "Custom...")))
            (should (member "claude" (toko-ui-test--labels 'agent))))
          (should (equal (toko--select "SELECT name, kind, models FROM agents")
                         '(("claude" "claude" "[\"opus-4\",\"my-model\"]"))))
          (should (equal (car (toko--select "SELECT directory FROM agents"))
                         (list (abbreviate-file-name (file-name-as-directory temporary-file-directory)))))
          ;; A name that exists shows its error; Cancel goes back with the old agent.
          (rary-panel--set 'agent 'custom)
          (rary-panel--set 'name "fake")
          (should (equal (plist-get (toko-ui-test--item 'name) :error) "The agent fake exists"))
          (should-error (rary-panel--press 'add) :type 'user-error)
          (rary-panel--press 'cancel-button)
          (should (equal (plist-get (rary-panel) :title) "Send \"Refactor the parser\""))
          (should (equal (toko-ui-test--value 'agent) "claude"))
          (rary-panel-cancel))))))

(ert-deftest toko-ui-test-help ()
  "? shows the welcome panel; a new database shows it once."
  (toko-test--with-db
    (let ((rary-animate nil))
      (with-current-buffer (toko)
        (should (equal (plist-get (rary-panel) :title) "Welcome to toko.el"))
        ;; Two columns of keys.
        (should (equal (plist-get (rary-panel) :columns) '(360 420)))
        ;; The logo at rest is the banner, in the title color of the board.
        (should-not (plist-get (rary-panel) :icon))
        (should (equal (plist-get (rary-panel) :banner)
                       (list :svg (toko-logo-svg 0 0 0 0 nil (toko-logo-ink)) :height 88)))
        ;; The pointer on the banner starts the animation of the logo.
        (let ((rest (plist-get (plist-get (rary-panel) :banner) :svg)))
          (toko-logo--hover-fn '(panel banner) nil nil)
          (should (eq toko-logo--fire 'lit))
          (should toko-logo--timer)
          (toko-logo--tick)
          (should-not (equal (plist-get (plist-get (rary-panel) :banner) :svg) rest)))
        (should (assoc "RET" (plist-get (toko-ui-test--item-of-type 'keys) :rows)))
        (let ((second (cl-find 2 (plist-get (rary-panel) :sections) :key (lambda (s) (plist-get s :column)))))
          (should (assoc "/" (plist-get (car (plist-get second :items)) :rows))))
        ;; The keys come from the keymap.
        (let ((toko-board-mode-map (define-keymap "x" #'toko-thread)))
          (should (equal (assoc "x" (plist-get (car (plist-get (car (plist-get (toko-ui--help-spec) :sections))
                                                               :items))
                                               :rows))
                         '("x" . "View thread"))))
        (rary-panel-accept)
        (should-not (rary-panel))
        ;; Without the panel, the animation stops.
        (toko-logo--tick)
        (should-not toko-logo--timer)
        (should (eq toko-logo--fire 'out))
        (should (eq (toko-setting "welcome-seen") t)))
      ;; Not a second time.
      (with-current-buffer (toko)
        (should-not (rary-panel))
        (execute-kbd-macro "?")
        (should (equal (plist-get (rary-panel) :title) "Welcome to toko.el"))
        (rary-panel-cancel)
        ;; The help button of the toolbar.
        (run-hook-with-args 'rary-toolbar-functions 'toko-help)
        (should (rary-panel))
        (rary-panel-cancel))))
  ;; A database with cards shows no welcome.
  (toko-test--with-db
    (toko-card-create :title "Old")
    (with-current-buffer (toko)
      (should-not (rary-panel)))))

(ert-deftest toko-ui-test-agent-guide ()
  "Agent guide (welcome panel and palette) shows docs/agents-guide.md read only."
  (should (assq 'toko-agent-guide toko-palette-commands))
  (toko-test--with-db
    (let ((rary-animate nil)
          (file (expand-file-name "docs/agents-guide.md" toko-ui--root)))
      (should (file-exists-p file))
      (with-current-buffer (toko)
        (should (equal (toko-ui-test--button 'agent-guide) "Agent guide"))
        (rary-panel--press 'agent-guide))
      (let ((buf (find-buffer-visiting file)))
        (unwind-protect
            (with-current-buffer buf
              (should buffer-read-only)
              (should view-mode)
              (should (= (point) (point-min))))
          (kill-buffer buf))))))

(defun toko-ui-test--item-of-type (type)
  "Return the first item of TYPE of the panel that shows."
  (cl-loop for sec in (plist-get (rary-panel) :sections)
           thereis (cl-find type (plist-get sec :items) :key (lambda (i) (plist-get i :type)))))

(ert-deftest toko-ui-test-title-and-boards ()
  "The title pill shows the name and the count; its click shows the boards panel."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (other (toko-board-create "Other"))
           (buf (toko-test--open "Main")))
      (with-current-buffer buf
        (should (equal (butlast rary-panel--title) '("Main" "0 cards")))
        (toko-place-card (toko-card-create :title "One"))
        (should (equal (butlast rary-panel--title) '("Main" "1 card")))
        (rary-new-node)
        (should (equal (butlast rary-panel--title) '("Main" "2 cards")))
        (toko-rename-board toko--board "Renamed")
        (should (equal (car rary-panel--title) "Renamed"))
        (run-hook-with-args 'rary-board-title-functions nil)
        (should (equal (plist-get (rary-panel) :title) "Boards"))
        (should (equal (toko-ui-test--labels 'board) '("Renamed" "Other" "New board...")))
        (should (equal (toko-ui-test--value 'board) toko--board))
        (should (equal (plist-get (car (plist-get (toko-ui-test--item 'board) :rows)) :detail) "2 cards"))
        (rary-panel--set 'board other)
        (rary-panel--press 'open))
      (should (eq (window-buffer) (toko--board-buffer other)))
      ;; b, then New board...
      (with-current-buffer (toko--board-buffer other)
        (execute-kbd-macro "b")
        (should (equal (plist-get (rary-panel) :title) "Boards"))
        ;; The edit of the name starts at once; RET in it creates the board.
        (ert-simulate-keys (kbd "F r e s h RET") (rary-panel--set 'board 'custom)))
      (should (equal (toko-board-name (buffer-local-value 'toko--board (window-buffer))) "Fresh")))))

(ert-deftest toko-ui-test-empty-hint ()
  "A new board has the empty hint; it goes after n."
  (toko-test--with-db
    (with-current-buffer (toko-test--open "Empty")
      (should (equal (car rary-panel--hint) "This board is empty"))
      (rary-panel--hint-sync)
      (should rary-panel--hint-on)
      (let ((board (current-buffer)))
        (execute-kbd-macro "n")
        ;; `n' opens the editor of the new card, and the editor is the
        ;; current buffer now.
        (set-buffer board)
        (with-current-buffer (rary-text--editor board (car (rary-selected-nodes)))
          (rary-text-edit-abort)))
      (should (= (length (rary-nodes)) 1))
      (rary-panel--hint-sync)
      (should-not rary-panel--hint-on))))

(ert-deftest toko-ui-test-legend-and-stack ()
  "The legend and the list of a stack are panels."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (c1 (toko-card-create :title "1" :tags '("todo")))
           (c2 (toko-card-create :title "2" :tags '("hot")))
           (c3 (toko-card-create :title "3" :tags '("todo")))
           (buf (toko-test--open "B")))
      (toko-tag-set "todo" :color "teal" :style (nth 2 (assoc "todo" toko-tag-presets)))
      (toko-tag-set "hot" :color "rose")
      (with-current-buffer buf
        (mapc #'toko-place-card (list c1 c2 c3))
        (run-hook-with-args 'rary-toolbar-functions 'toko-legend)
        (should (equal (plist-get (rary-panel) :title) "Legend"))
        (should (equal (toko-ui-test--labels 'tag) '("#todo" "#hot")))
        (pcase-let ((`(,row ,hot) (plist-get (toko-ui-test--item 'tag) :rows)))
          ;; The dot has the color of the tag for the look of the board,
          ;; and the detail does not repeat the color name.
          (should (equal (plist-get row :color) (nth (if (toko-dark-p) 2 1) (assoc "teal" toko-tag-palette))))
          (should (equal (plist-get row :detail) "Ticket"))
          (should (equal (plist-get row :badge) "2 cards"))
          (should (equal (plist-get hot :color) (toko-tag-hex "hot" (toko-dark-p))))
          (should (equal (plist-get hot :detail) "No style")))
        (rary-panel--set 'tag "todo")
        (should (equal (sort (mapcar (lambda (n) (toko--node-card (rary-node n))) (rary-selected-nodes))
                             #'string<)
                       (sort (list c1 c3) #'string<)))
        (rary-panel-accept)
        (should-not (rary-panel)))))
  (toko-test--with-db
    (let ((rary-animate nil))
      (pcase-let ((`(,buf ,nodes ,_) (toko-stack-test--board)))
        (with-current-buffer buf
          (let ((id (toko-stack-collapse (car nodes))))
            ;; A click on the stack node shows its list next to it.
            (run-hook-with-args 'rary-node-click-functions (car (toko-stack--row id)) 0 0)
            (should (equal (plist-get (rary-panel) :anchor) (car (toko-stack--row id))))
            (let ((rows (plist-get (toko-ui-test--item 'card) :rows)))
              (should (= (length rows) 7))
              (should (string-match-p "\\`1 · You · " (plist-get (car rows) :detail)))
              (should (equal (plist-get (car (last rows)) :badge) "Shown")))
            ;; Show: First.
            (rary-panel--set 'show 'first)
            (should (equal (nth 1 (toko-stack--row id)) "first"))
            (should (equal (plist-get (car (plist-get (toko-ui-test--item 'card) :rows)) :badge) "Shown"))
            ;; A click on a row opens the card editor and closes the panel.
            (let ((last-input-event '(mouse-1 (nil))))
              (save-current-buffer (rary-panel--set 'card (nth 3 (toko-stack-members id)))))
            (should-not (rary-panel))
            (should (cl-find-if (lambda (b) (buffer-local-value 'toko-stack-edit-mode b)) (buffer-list)))
            (dolist (b (buffer-list))
              (when (buffer-local-value 'toko-stack-edit-mode b)
                (kill-buffer b)))
            ;; Expand.
            (toko-stack-list id)
            (execute-kbd-macro (kbd "<escape>"))
            (should-not (rary-panel))
            (toko-stack-list id)
            (rary-panel--press 'expand)
            (should-not (toko--select "SELECT * FROM stacks"))))))))

(provide 'toko-ui-test)
;;; toko-ui-test.el ends here
