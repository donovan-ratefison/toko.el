;;; toko-herdr-agent-test.el --- Tests of the herdr-core agents  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  A send to a terminal of hc, with
;; test/fake-hc in place of hc (see toko-herdr-test.el): the Send
;; dialog, the text of a send, the queue of a terminal, the reply file,
;; the other texts, an agent that needs you, a restart and a reply.
;; The tests give the statuses with `toko-herdr--set-status', as the
;; watcher does.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-herdr-test (expand-file-name "toko-herdr-test" (file-name-directory (macroexp-file-name))))
(require 'toko-herdr-agent)
(require 'toko-ui)
(require 'toko-palette)
(require 'toko-ui-test (expand-file-name "toko-ui-test" (file-name-directory (macroexp-file-name))))

(defconst toko-herdr-agent-test--get
  "{\"address\":\"t2g\",\"cwd\":\"/home/u/app\",\"labels\":{\"where\":\"rary / Emacs-Toko\"},\"state\":\"live\",\"status\":{\"app\":\"claude-code\",\"state\":\"idle\"},\"foreground\":{\"name\":\"claude\"}}"
  "The output of \"hc get --json t2g\".")

(defconst toko-herdr-agent-test--get-remote
  "{\"address\":\"tower/t14\",\"cwd\":\"/home/u/web\",\"state\":\"live\",\"status\":{\"app\":\"claude-code\",\"state\":\"idle\"}}"
  "The output of \"hc get --json tower/t14\".")

(defmacro toko-herdr-agent-test--with (&rest body)
  "Run BODY on a new database and a board with one card, with the fake hc.
`buf' is the board buffer and `q' the node of the card.  The times of
the waits are short."
  (declare (indent 0) (debug t))
  `(toko-test--with-db
     (toko-herdr-test--with-fake
       (toko-herdr-test--file "ls.json" toko-herdr-test--ls)
       (toko-herdr-test--file "get-t2g.json" toko-herdr-agent-test--get)
       (toko-herdr-test--file "get-tower_t14.json" toko-herdr-agent-test--get-remote)
       (toko-herdr-test--file "screen-t2g" "> Done.\n")
       (let ((toko-herdr-agent-tick 0.1)
             (toko-herdr-agent-stable 0.1)
             (toko-herdr-agent-poll 100)
             (toko-herdr-agent-fallback 100)
             (toko-herdr-agent--list nil)
             (toko-agent-notify 'never)
             (rary-animate nil))
         (unwind-protect
             (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
               (ignore q)
               (with-current-buffer buf
                 (toko-herdr-agent-refresh)
                 (toko-test--wait (lambda () (and toko-herdr-agent--list (not toko-herdr-agent--listing))))
                 ,@body))
           (toko-herdr-watch-stop))))))

(defun toko-herdr-agent-test--run (live)
  "Return the run of the LIVE node of the current board."
  (gethash live toko-agent--runs))

(defun toko-herdr-agent-test--log ()
  "Return the log of the fake hc as one string, without the lines of the watcher."
  (let ((file (expand-file-name "log" toko-herdr-test--state)))
    (with-temp-buffer
      (when (file-exists-p file)
        (insert-file-contents file))
      (string-trim-right (replace-regexp-in-string "^events\n" "" (buffer-string))))))

(defun toko-herdr-agent-test--sent (live)
  "Wait until the prompt of the send of LIVE went.  Return its run."
  (let ((run (toko-herdr-agent-test--run live)))
    (should (toko-test--wait (lambda () (plist-get run :sent))))
    run))

(defun toko-herdr-agent-test--reply (run text)
  "Write TEXT in the reply file of RUN, as its agent does."
  (toko-herdr-test--file (concat "files/" (or (plist-get run :machine) "local") "/" (plist-get run :reply))
                         text))

(defun toko-herdr-agent-test--answer (node)
  "Wait for the answer card of the card of NODE and return it."
  (let ((card (toko--node-card (rary-node node))))
    (should (toko-test--wait (lambda () (toko-thread-children card))))
    (car (last (toko-thread-children card)))))

(ert-deftest toko-herdr-agent-test-dialog ()
  "The tab herdr-core: the rows by machine, the search, the last tab, a send."
  (toko-herdr-agent-test--with
    (rary-select (list q))
    (toko-send-dialog (rary-node q))
    (should (eq (alist-get 'tab (rary-panel-values)) 'direct))
    (rary-panel--set 'tab 'herdr)
    (should (equal (toko-setting "send-tab") "herdr"))
    (let ((rows (plist-get (toko-ui-test--item 'terminal) :rows)))
      ;; This computer, then tower, then the machine that cannot be reached.
      (should (equal (mapcar (lambda (r) (plist-get r :title)) rows)
                     '("This computer · 2" "rary / Emacs-Toko" "agent-pi" "tower · 1" "tower/t14"
                       "192.168.43.78 · unreachable")))
      ;; The title is the place: the detail does not repeat it.
      (should (equal (plist-get (nth 1 rows) :detail) "claude · /home/u/app"))
      (should (equal (mapcar (lambda (r) (plist-get r :badge)) rows)
                     '(nil "idle" "needs you" nil "working" nil)))
      (should (equal (mapcar (lambda (r) (plist-get r :color)) rows)
                     '(nil "#16a34a" "#d97706" nil "#2563eb" nil)))
      (should (plist-get (car rows) :disabled))
      (should (equal (plist-get (car (last rows)) :detail) "cannot reach donovan@192.168.43.78")))
    (should (equal (toko-ui-test--value 'terminal) "t2g"))
    (should (equal (plist-get (rary-panel) :footer) "To claude · rary / Emacs-Toko"))
    ;; Two columns; the buttons of the list; Send and Cancel in the footer.
    (should (equal (plist-get (rary-panel) :columns) '(400 392)))
    (should (equal (mapcar (lambda (b) (plist-get b :key)) (plist-get (rary-panel) :buttons))
                   '(cancel-button send)))
    (should (equal (mapcar (lambda (s) (plist-get s :label)) (plist-get (rary-panel) :sections))
                   '(nil "Terminal" "When" "Context")))
    ;; The search: a word of the folder, then of the machine.
    (rary-panel--set 'search "mx")
    (should (equal (toko-ui-test--labels 'terminal) '("This computer · 1" "agent-pi")))
    (should (equal (toko-ui-test--value 'terminal) "t13"))
    (rary-panel--set 'search "tower")
    (should (equal (toko-ui-test--labels 'terminal) '("tower · 1" "tower/t14")))
    (rary-panel--set 'search "zzz")
    (should-not (toko-ui-test--item 'terminal))
    (rary-panel--set 'search "")
    (rary-panel--set 'terminal "t2g")
    (rary-panel-accept)
    (should-not (rary-panel))
    (should (equal (toko-setting "herdr-terminal") "t2g"))
    (should (cl-find "herdr-core:t2g" (toko-agent-runs) :key (lambda (r) (plist-get r :agent)) :test #'equal))
    ;; The next dialog opens on the tab herdr-core.
    (toko-send-dialog (rary-node q))
    (should (eq (alist-get 'tab (rary-panel-values)) 'herdr))
    (should (equal (toko-ui-test--labels 'hc-when) '("Now" "When idle" "Date and time...")))
    ;; The badge counts the queued sends of the terminal.
    (rary-panel-cancel)
    (toko-agent-send (rary-node q) "herdr-core:t2g")
    (toko-send-dialog (rary-node q))
    (let ((rows (plist-get (toko-ui-test--item 'terminal) :rows)))
      ;; The last terminal of a send is in the group Recent, not in its machine.
      (should (equal (mapcar (lambda (r) (plist-get r :title)) (take 4 rows))
                     '("Recent" "rary / Emacs-Toko" "This computer · 1" "agent-pi")))
      (should (equal (plist-get (nth 1 rows) :badge) "idle · 1 queued")))
    (rary-panel-cancel)
    ;; New session...: hc runs claude in a new terminal, and the send
    ;; waits there until the new agent is idle.
    (toko-send-dialog (rary-node q))
    (rary-panel--action 'new-session)
    (should (equal (plist-get (rary-panel) :title) "New session"))
    (rary-panel--press 'start)
    (should (toko-test--wait (lambda () (cl-find "herdr-core:t9" (toko-agent-runs)
                                                 :key (lambda (r) (plist-get r :agent)) :test #'equal))))
    (should (string-search (format "run --bg --no-parent --json --name toko --cwd %s -- claude"
                                   (expand-file-name (toko-board-directory)))
                           (toko-herdr-agent-test--log)))
    ;; The palette has a row per agent terminal.
    (should (member "Send to herdr-core · rary / Emacs-Toko"
                    (mapcar (lambda (r) (plist-get r :title)) (toko-palette--rows "herdr"))))))

(ert-deftest toko-herdr-agent-test-dialog-order ()
  "The tab herdr-core: Recent, ready terminals first, the same width as Direct."
  (toko-herdr-agent-test--with
    (rary-select (list q))
    (toko-set-setting "send-tab" "herdr")
    ;; Ready (idle, done), then working, then blocked.  The statuses of
    ;; the watcher, without its hook: no queued send of another test starts.
    (puthash "t13" 'done toko-herdr--statuses)
    (puthash "t2g" 'working toko-herdr--statuses)
    (toko-send-dialog (rary-node q))
    (should (equal (toko-ui-test--labels 'terminal)
                   '("This computer · 2" "agent-pi" "rary / Emacs-Toko" "tower · 1" "tower/t14"
                     "192.168.43.78 · unreachable")))
    (should (equal (plist-get (cadr (plist-get (toko-ui-test--item 'terminal) :rows)) :badge) "done"))
    ;; Recent: 3 terminals at most, the ones that are listed; the
    ;; machine of a terminal of another machine is in its detail.
    (rary-panel-cancel)
    (toko-set-setting "herdr-recent" ["gone" "tower/t14" "t13" "t2g"])
    (toko-send-dialog (rary-node q))
    (let ((rows (plist-get (toko-ui-test--item 'terminal) :rows)))
      (should (equal (mapcar (lambda (r) (plist-get r :title)) rows)
                     '("Recent" "tower/t14" "agent-pi" "rary / Emacs-Toko" "192.168.43.78 · unreachable")))
      (should (equal (plist-get (nth 1 rows) :detail) "claude · tower · /home/u/web")))
    (rary-panel--set 'search "pi")
    (should (equal (toko-ui-test--labels 'terminal) '("Recent" "agent-pi")))
    ;; The two tabs have the same outer width: the columns, their gap
    ;; (28) and the padding (2 x 20) of rary.
    (let ((columns (plist-get (rary-panel) :columns)))
      (rary-panel--set 'tab 'direct)
      (should (= (plist-get (rary-panel) :width) (+ (apply #'+ columns) 28 40)))
      (should-not (plist-get (rary-panel) :columns)))))

(ert-deftest toko-herdr-agent-test-machine-add ()
  "Add a machine...: an empty target, a failure of hc, then a machine added."
  (toko-herdr-agent-test--with
    (rary-select (list q))
    (toko-set-setting "send-tab" "herdr")
    (toko-send-dialog (rary-node q))
    (rary-panel--action 'add-machine)
    (should (equal (plist-get (rary-panel) :title) "Add a machine"))
    (rary-panel--press 'add)
    (should (equal (plist-get (toko-ui-test--item 'target) :error) "Type the ssh target of the machine"))
    ;; hc fails: the panel shows again with its error and the values.
    (toko-herdr-test--file "machine-error"
                           "{\"error\":{\"kind\":\"unreachable\",\"message\":\"cannot reach u@box\"}}")
    (rary-panel--set 'target "u@box")
    (rary-panel--press 'add)
    (should-not (rary-panel))
    (should (toko-test--wait (lambda () (rary-panel))))
    (should (equal (plist-get (toko-ui-test--item 'target) :error) "cannot reach u@box"))
    (should (equal (toko-ui-test--value 'target) "u@box"))
    ;; Cancel goes back to the Send dialog.
    (rary-panel--press 'cancel-button)
    (should (eq (toko-ui-test--value 'tab) 'herdr))
    ;; hc adds the machine: the Send dialog shows again on the tab herdr-core.
    (delete-file (expand-file-name "machine-error" toko-herdr-test--state))
    (rary-panel--action 'add-machine)
    (rary-panel--set 'target "u@box")
    (rary-panel--set 'name "lab")
    (rary-panel--press 'add)
    (should (toko-test--wait (lambda () (rary-panel))))
    (should (eq (toko-ui-test--value 'tab) 'herdr))
    (should (string-search "machine add --install --json --name lab -- u@box" (toko-herdr-agent-test--log)))))

(ert-deftest toko-herdr-agent-test-session-browse ()
  "New session: Browse... puts the folder of the file dialog in the field Folder."
  (toko-herdr-agent-test--with
    (rary-select (list q))
    (toko-set-setting "send-tab" "herdr")
    (toko-send-dialog (rary-node q))
    (rary-panel--action 'new-session)
    (let ((asked nil)
          (browse (lambda () (cl-loop for sec in (plist-get (rary-panel) :sections)
                                      thereis (cl-find 'buttons (plist-get sec :items)
                                                       :key (lambda (i) (plist-get i :type)))))))
      (cl-letf (((symbol-function 'toko-browse-path) (lambda (&rest args) (setq asked args) "/tmp/work/")))
        (rary-panel--action 'browse))
      (should (equal asked (list "Folder: " (file-name-as-directory (expand-file-name (toko-board-directory))) t)))
      (should (equal (toko-ui-test--value 'folder) "/tmp/work/"))
      ;; A cancel keeps the folder.
      (cl-letf (((symbol-function 'toko-browse-path) #'ignore))
        (rary-panel--action 'browse))
      (should (equal (toko-ui-test--value 'folder) "/tmp/work/"))
      ;; The dialog shows the folders of this computer only.
      (should-not (plist-get (car (plist-get (funcall browse) :buttons)) :disabled))
      (rary-panel--set 'machine "tower")
      (should (plist-get (car (plist-get (funcall browse) :buttons)) :disabled)))))

(ert-deftest toko-herdr-agent-test-ssh-hosts ()
  "The completions of the field SSH target: the Host names, not the patterns."
  (let* ((home (make-temp-file "toko-home-" t))
         (process-environment (cons (concat "HOME=" home) process-environment)))
    (unwind-protect
        (progn
          (make-directory (expand-file-name ".ssh" home))
          (with-temp-file (expand-file-name ".ssh/config" home)
            (insert "Host tower lab\n  HostName 10.0.0.7\nHost *.corp !x\nhost gitlab.com\nMatch all\n"))
          (should (equal (toko-ui--ssh-hosts) '("tower" "lab" "gitlab.com"))))
      (delete-directory home t))))

(ert-deftest toko-herdr-agent-test-send-text ()
  "The text of a send: the prompt, the reply file; /clear first; images on a machine."
  (toko-herdr-agent-test--with
    (let* ((live (toko-agent-send (rary-node q) "herdr-core:t2g" :clear t))
           (run (toko-herdr-agent-test--sent live))
           (file (expand-file-name (concat "~/.cache/toko/herdr/" (plist-get run :id) "/reply.md"))))
      (should (equal (plist-get run :reply) (concat ".cache/toko/herdr/" (plist-get run :id) "/reply.md")))
      (should (equal (toko-herdr-agent-test--log)
                     (concat "send -- t2g /clear\nsend -- t2g Refactor the parser\n\nSplit it.\n\n"
                             (toko-agent-reply-instructions file))))
      (should (equal (rary-node-title (rary-node live)) "[working 0:00] claude · rary / Emacs-Toko"))
      (should (equal (toko--select "SELECT address, machine, reply, state FROM herdr_sends")
                     `(("t2g" nil ,(plist-get run :reply) "waiting")))))
    ;; A terminal of another machine: the image goes there first.
    (make-directory (expand-file-name "assets" toko-directory) t)
    (with-temp-file (expand-file-name "assets/shot.png" toko-directory) (insert "png"))
    (delete-file (expand-file-name "log" toko-herdr-test--state))
    (let* ((q2 (toko-place-card (toko-card-create :title "See" :body "![shot](assets/shot.png)"
                                                  :format 'markdown)))
           (run (toko-herdr-agent-test--sent (toko-agent-send (rary-node q2) "herdr-core:tower/t14")))
           (log (toko-herdr-agent-test--log)))
      (should (equal (plist-get run :machine) "tower"))
      (should (string-prefix-p (format "put --json -- tower/t14 %s\nsend -- tower/t14 See\n\n![shot](/home/u/.hc/put/shot.png)"
                                       (expand-file-name "assets/shot.png" toko-directory))
                               log))
      (should (string-search (concat "~/.cache/toko/herdr/" (plist-get run :id) "/reply.md") log)))))

(ert-deftest toko-herdr-agent-test-reply ()
  "The reply file after idle: read when its size is stable, then the answer card."
  (toko-herdr-agent-test--with
    (let* ((toko-herdr-agent-stable 0.5)
           (live (toko-agent-send (rary-node q) "herdr-core:t2g"))
           (run (toko-herdr-agent-test--sent live)))
      ;; Idle before the file: nothing.
      (toko-herdr--set-status "t2g" 'working)
      (toko-herdr--set-status "t2g" 'idle)
      (should (toko-test--wait (lambda () (not (plist-get run :reading)))))
      (should (rary-node live))
      ;; A file that the agent still writes is not read.
      (toko-herdr-agent-test--reply run "---\ntitle: Parser split\n")
      (toko-herdr--set-status "t2g" 'working)
      (toko-herdr--set-status "t2g" 'done)
      (should (toko-test--wait (lambda () (plist-get run :size))))
      (toko-herdr-agent-test--reply run "---\ntitle: Parser split\nstatus: done\n---\nThe parser has 3 files now.")
      (let* ((answer (toko-herdr-agent-test--answer q))
             (row (toko-thread-row answer)))
        (should-not (rary-node live))
        (should (equal (plist-get (toko-card answer) :title) "Parser split"))
        (should (equal (plist-get (toko-card answer) :body) "The parser has 3 files now."))
        (should (equal (list (plist-get row :agent) (plist-get row :session)) '("herdr-core:t2g" "t2g")))
        (should (string-prefix-p "claude · rary / Emacs-Toko · " (toko-agent-card-footer answer)))
        (should (equal (caar (toko--select "SELECT state FROM herdr_sends")) "answered"))
        (should-not toko-herdr-agent--runs)))))

(ert-deftest toko-herdr-agent-test-poll ()
  "A file that comes while the terminal works: the poll reads it."
  (toko-herdr-agent-test--with
    (let* ((toko-herdr-agent-poll 0.2)
           (live (toko-agent-send (rary-node q) "herdr-core:t2g"))
           (run (toko-herdr-agent-test--sent live)))
      (toko-herdr--set-status "t2g" 'working)
      (toko-herdr-agent-test--reply run "Background task done.")
      (should (equal (plist-get (toko-card (toko-herdr-agent-test--answer q)) :body) "Background task done."))
      ;; No send: no watcher and no timer.
      (should-not toko-herdr--watching)
      (should-not toko-herdr-agent--timer))
    ;; Stop waiting: the send stops, the agent goes on.
    (let* ((q2 (toko-place-card (toko-card-create :title "Two")))
           (live (toko-agent-send (rary-node q2) "herdr-core:t2g"))
           (run (toko-herdr-agent-test--sent live)))
      (toko-herdr-agent-stop-waiting live)
      (should-not (rary-node live))
      (should-not toko-herdr-agent--runs)
      (should-not toko-herdr--watching)
      (should (equal (caar (toko--select "SELECT state FROM herdr_sends WHERE id = ?" (list (plist-get run :id))))
                     "stopped")))))

(ert-deftest toko-herdr-agent-test-fallback ()
  "No reply file: the screen text after the idle time, and Use screen reply."
  (toko-herdr-agent-test--with
    (let* ((toko-herdr-agent-fallback 0.3)
           (live (toko-agent-send (rary-node q) "herdr-core:t2g"))
           (run (toko-herdr-agent-test--sent live)))
      (toko-herdr--set-status "t2g" 'idle)
      (should (equal (plist-get (toko-card (toko-herdr-agent-test--answer q)) :body) "> Done."))
      (should (eq (plist-get run :source) 'screen)))
    ;; Use screen reply at any time.
    (let* ((q2 (toko-place-card (toko-card-create :title "Two")))
           (live (toko-agent-send (rary-node q2) "herdr-core:t2g")))
      (toko-herdr-agent-test--sent live)
      (toko-herdr--set-status "t2g" 'working)
      (toko-herdr-agent-use-screen live)
      (should (equal (plist-get (toko-card (toko-herdr-agent-test--answer q2)) :body) "> Done.")))))

(ert-deftest toko-herdr-agent-test-queue ()
  "A busy terminal: the send waits in its queue and starts when the terminal is idle."
  (toko-herdr-agent-test--with
    (toko-herdr--set-status "t2g" 'working)
    ;; When idle waits while the terminal works.
    (let* ((live (toko-agent-send (rary-node q) "herdr-core:t2g" :when 'idle))
           (run (toko-herdr-agent-test--run live)))
      (should (plist-get run :queued))
      (should (equal (rary-node-title (rary-node live)) "[queued 1] claude · rary / Emacs-Toko"))
      (should (equal (toko-herdr-agent-test--log) ""))
      (toko-herdr--set-status "t2g" 'idle)
      (should (toko-test--wait (lambda () (string-search "send -- t2g Refactor" (toko-herdr-agent-test--log)))))
      (let* ((started (cl-find "herdr-core:t2g" (toko-agent-runs) :key (lambda (r) (plist-get r :agent))
                               :test #'equal))
             (run (toko-herdr-agent-test--sent (plist-get started :live))))
        ;; A second send waits while the first one waits for its reply.
        (let ((q2 (toko-place-card (toko-card-create :title "Next"))))
          (should (plist-get (toko-herdr-agent-test--run (toko-agent-send (rary-node q2) "herdr-core:t2g"))
                             :queued))
          (toko-herdr-agent-test--reply run "First.")
          (toko-herdr--set-status "t2g" 'working)
          (toko-herdr--set-status "t2g" 'idle)
          (toko-herdr-agent-test--answer q)
          (should (toko-test--wait (lambda () (string-search "send -- t2g Next" (toko-herdr-agent-test--log))))))))))

(ert-deftest toko-herdr-agent-test-needs-you ()
  "A blocked agent: the question in the live node, the inbox, the keys, Esc."
  (toko-herdr-agent-test--with
    (let* ((live (toko-agent-send (rary-node q) "herdr-core:t2g"))
           (run (toko-herdr-agent-test--sent live)))
      (toko-herdr-test--file "screen-t2g" toko-herdr-test--claude-permission)
      (toko-herdr--set-status "t2g" 'blocked)
      (should (equal (plist-get run :word) "needs you"))
      (should (eql (rary-node-color (rary-node live)) (cdr (assoc "Yellow" rary-colors))))
      ;; The question shows from its top.
      (should (equal (plist-get (rary-node-data (rary-node live)) :live-view) "top"))
      (should (>= (rary-node-h (rary-node live)) 400))
      (should (toko-test--wait (lambda () (plist-get run :ask))))
      (should (string-search "Do you want to proceed?\n\n[1] Yes\n[2] Yes, and don't ask"
                             (plist-get run :shown)))
      (let ((item (car toko-tasks--items)))
        (should (eq (plist-get item :kind) 'needs-you))
        (should (equal (toko-tasks--what item) "claude needs you")))
      ;; The key 2 on the selected live node.
      (rary-select (list live))
      (let ((last-command-event ?2))
        (call-interactively #'toko-herdr-agent-digit))
      (should (toko-test--wait (lambda () (string-search "keys -- t2g 2" (toko-herdr-agent-test--log)))))
      (let ((last-command-event ?7))
        (call-interactively #'toko-herdr-agent-digit))
      (toko-herdr-agent-interrupt live)
      (should (toko-test--wait (lambda () (string-search "keys -- t2g esc" (toko-herdr-agent-test--log)))))
      (should-not (string-search "keys -- t2g 7" (toko-herdr-agent-test--log)))
      ;; The panel Answer: a text.
      (toko-herdr-agent-answer live)
      (should (equal (toko-ui-test--labels 'option) '("Yes" "Yes, and don't ask again for git log commands in /home/u/app" "No")))
      (rary-panel--set 'answer "Use git log -3")
      (rary-panel--press 'send)
      (should (toko-test--wait (lambda () (string-search "send -- t2g Use git log -3"
                                                         (toko-herdr-agent-test--log)))))
      ;; The agent works again: the item and the color go.
      (toko-herdr--set-status "t2g" 'working)
      (should-not (plist-get run :needs-you))
      (should (equal (plist-get (rary-node-data (rary-node live)) :live-view) "tail"))
      (should (= (rary-node-h (rary-node live)) (plist-get run :height)))
      (should-not toko-tasks--items)
      (should-not (rary-node-color (rary-node live)))
      ;; error is blocked, as in Toko.
      (toko-herdr--set-status "t2g" 'error)
      (should (plist-get run :needs-you)))))

(ert-deftest toko-herdr-agent-test-restart ()
  "A send that waits comes back after a restart, and its reply comes."
  (toko-herdr-agent-test--with
    (let* ((live (toko-agent-send (rary-node q) "herdr-core:t2g"))
           (run (toko-herdr-agent-test--sent live))
           (id (plist-get run :id)))
      ;; A restart of Emacs: no hook runs, the processes end.
      (process-put (plist-get run :process) 'toko-done t)
      (delete-process (plist-get run :process))
      (let ((kill-buffer-hook nil))
        (kill-buffer buf)
        (kill-buffer (plist-get run :view)))
      (setq toko-herdr-agent--runs nil)
      (toko-herdr-watch-stop)
      (toko-close)
      (toko-db)
      (should (toko-test--wait (lambda () toko-herdr-agent--runs)))
      (let ((again (car toko-herdr-agent--runs)))
        (should (equal (plist-get again :id) id))
        (should (equal (plist-get again :label) "claude · rary / Emacs-Toko"))
        (with-current-buffer (plist-get again :board)
          (should (rary-node (plist-get again :live)))
          (toko-herdr-agent-test--reply again "After the restart.")
          (toko-herdr--set-status "t2g" 'idle)
          (let ((node (toko--card-node (plist-get again :card))))
            (should (equal (plist-get (toko-card (toko-herdr-agent-test--answer (rary-node-id node))) :body)
                           "After the restart."))))))))

(ert-deftest toko-herdr-agent-test-follow-up ()
  "A reply to an answer of a terminal goes to the same terminal."
  (toko-herdr-agent-test--with
    (let* ((run (toko-herdr-agent-test--sent (toko-agent-send (rary-node q) "herdr-core:t2g"))))
      (toko-herdr-agent-test--reply run "---\ntitle: Pick one\nchoices:\n  - Push\n  - Wait\n---\nDone.")
      (toko-herdr--set-status "t2g" 'idle)
      (let* ((answer (toko-herdr-agent-test--answer q))
             (node (rary-node-id (toko--card-node answer))))
        ;; The Send dialog of a reply opens on the terminal of the answer.
        (let ((reply (toko-agent-follow-up node answer "Why?")))
          (toko-send-dialog (rary-node reply))
          (should (eq (alist-get 'tab (rary-panel-values)) 'herdr))
          (should (equal (alist-get 'terminal (rary-panel-values)) "t2g"))
          (rary-panel-cancel))
        ;; A choice goes to the terminal too.
        (toko-agent-choose-card answer 1)
        (should (toko-test--wait (lambda () (string-search "send -- t2g Push" (toko-herdr-agent-test--log)))))))))

;; The chat view of a thread replies to the same terminal, without
;; asking for an agent.
(ert-deftest toko-herdr-agent-test-thread-reply ()
  "r in the thread of a herdr-core answer writes to that terminal."
  (toko-herdr-agent-test--with
    (let ((run (toko-herdr-agent-test--sent (toko-agent-send (rary-node q) "herdr-core:t2g"))))
      (toko-herdr-agent-test--reply run "---\ntitle: First\n---\nDone.")
      (toko-herdr--set-status "t2g" 'idle)
      (let ((thread (toko-thread (toko-herdr-agent-test--answer q))))
        (unwind-protect
            (cl-letf (((symbol-function 'toko-agent--read)
                       (lambda (&rest _) (error "The agent must not be read"))))
              (with-current-buffer thread
                (should (string-search "Reply to claude · rary / Emacs-Toko..." (buffer-string)))
                (toko-thread-reply))
              (with-current-buffer "*toko reply*"
                (should (equal (nth 2 toko-thread--target) "herdr-core:t2g"))
                (should (equal toko-thread--label "Reply to claude · rary / Emacs-Toko"))
                (insert "Why?\nTell me more.")
                (toko-thread-send))
              (should (toko-test--wait
                       (lambda () (string-search "send -- t2g" (toko-herdr-agent-test--log))))))
          (when (buffer-live-p thread) (kill-buffer thread)))))))

(ert-deftest toko-herdr-agent-test-no-hc ()
  "Without hc: the tab says it, a send is refused, no hc process runs."
  (toko-herdr-agent-test--with
    (let ((toko-herdr-program "toko-no-such-hc"))
      (toko-herdr-watch-stop)
      (toko-send-dialog (rary-node q))
      (rary-panel--set 'tab 'herdr)
      (should (equal (plist-get (car (plist-get (nth 1 (plist-get (rary-panel) :sections)) :items)) :text)
                     "hc is not installed."))
      (rary-panel-cancel)
      (should-error (toko-agent-send (rary-node q) "herdr-core:t2g") :type 'user-error)
      (should-not (cl-find-if (lambda (r) (string-prefix-p "Send to herdr-core" (plist-get r :title)))
                              (toko-palette--rows "")))
      (should-not (cl-find-if (lambda (p) (string-prefix-p "toko-herdr" (process-name p))) (process-list))))))

(ert-deftest toko-herdr-agent-test-list-name ()
  "The lists of planned sends name a herdr-core agent by its terminal label."
  (let ((toko-herdr-agent--list
         '(:terminals ((:address "t2g" :agent "claude-code" :where "rary / Emacs-Toko" :agent-p t)))))
    (should (equal (toko-agent-display-name "herdr-core:t2g") "claude · rary / Emacs-Toko"))
    (should (equal (toko-agent-display-name "herdr-core:t2g" '(:label "pi · x")) "pi · x"))
    (should (equal (toko-agent-display-name "herdr-core:t99") "herdr-core t99"))
    (should (equal (toko-agent-display-name "claude") "claude"))))

(provide 'toko-herdr-agent-test)
;;; toko-herdr-agent-test.el ends here
