;;; toko-tasks-test.el --- Tests of the tasks button and the inbox  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The tests use the macros of
;; toko-test.el and toko-queue-test.el.  In batch mode no frame has the
;; focus: each answer and each failure goes to the inbox.

;;; Code:

(require 'ert)
(require 'toko-queue-test (expand-file-name "toko-queue-test" (file-name-directory (macroexp-file-name))))
(require 'toko-send-test (expand-file-name "toko-send-test" (file-name-directory (macroexp-file-name))))
(require 'toko-ui-test (expand-file-name "toko-ui-test" (file-name-directory (macroexp-file-name))))

(defun toko-tasks-test--button ()
  "Return the tasks button of the toolbar of this board, or nil."
  (cl-find 'toko-tasks (cadr (rary-toolbar)) :key (lambda (b) (plist-get b :key))))

(defun toko-tasks-test--answer (q)
  "Send the card of the node Q to the agent \"fake\" and return the answer card."
  (toko-send-to-agent (rary-node q) "fake")
  (should (toko-test--wait (lambda () (toko-queue-test--answers q)) 20))
  (car (toko-queue-test--answers q)))

(ert-deftest toko-tasks-test-look ()
  "The color: amber while sends run, green with an item, red with a failure."
  (should (equal (toko-tasks--look '((:queued nil)) nil) '(:color "#d97706" :spin t)))
  (should (equal (toko-tasks--look '((:queued 1)) '((:kind answer))) '(:color "#16a34a" :spin t)))
  (should (equal (toko-tasks--look nil '((:kind answer) (:kind failed))) '(:color "#dc2626" :spin nil)))
  (should (equal (toko-tasks--look nil '((:kind reminder))) '(:color "#16a34a" :spin nil))))

(ert-deftest toko-tasks-test-mode-line ()
  "The mode line text counts the sends and the items."
  (should (equal (toko-queue-mode-line-text nil '((:kind answer) (:kind answer) (:kind failed)))
                 "toko: 2 answered, 1 failed"))
  (should (equal (toko-queue-mode-line-text '((:queued nil) (:queued 1))
                                            '((:kind reminder) (:kind reminder) (:kind answer)))
                 "toko: 1 running, 1 queued, 1 answered, 2 reminders"))
  (toko-queue-test--with-agent
    (toko-tasks-test--answer q)
    (should (equal (string-trim toko-queue--mode-line) "toko: 1 answered"))
    (should (equal (get-text-property 1 'face toko-queue--mode-line)
                   '(:foreground "#16a34a" :weight bold)))
    (should (eq (lookup-key (get-text-property 1 'local-map toko-queue--mode-line) [mode-line mouse-1])
                #'toko-tasks))
    (toko-tasks-ack-all)
    (should (equal toko-queue--mode-line ""))))

(ert-deftest toko-tasks-test-answer ()
  "An answer that no focused frame shows: an item, a toolbar button, a toast."
  (toko-queue-test--with-agent
    (should-not (toko-tasks-test--button))
    (let* ((toasts nil)
           (answer (cl-letf (((symbol-function 'rary-show-toast)
                              (lambda (text &rest props) (push (cons text props) toasts) t)))
                     (toko-tasks-test--answer q)))
           (item (car toko-tasks--items)))
      (should (= (length toko-tasks--items) 1))
      (should (equal (list (plist-get item :kind) (plist-get item :board) (plist-get item :card)
                           (plist-get item :title) (plist-get item :agent))
                     (list 'answer toko--board answer "Refactor the parser" "fake")))
      (should (equal (car (car toasts)) "fake answered: Refactor the parser"))
      (should (equal (plist-get (cdar toasts) :hint) "J"))
      ;; The first button of the toolbar, with the count of the items and a full ring.
      (should (eq (car (cadr (rary-toolbar))) (toko-tasks-test--button)))
      (should (equal (plist-get (toko-tasks-test--button) :badge) "1"))
      (should (equal (plist-get (toko-tasks-test--button) :progress) 1))
      (should (equal (plist-get (toko-tasks-test--button) :color) "#16a34a"))
      (should-not (plist-get (toko-tasks-test--button) :spin))
      (should (equal (plist-get (toko-tasks-test--button) :tip) "Tasks: 1 answered (i)"))
      ;; The runs list shows the item after the runs.
      (with-current-buffer (save-window-excursion (toko-runs) (get-buffer "*toko runs*"))
        (should (equal (append (cadr (car tabulated-list-entries)) nil)
                       (list "fake" "Refactor the parser" "answered"
                             (format-time-string "%H:%M" (plist-get item :time)) ""))))
      (toko-tasks-ack-all)
      (should-not toko-tasks--items)
      (should-not (toko-tasks-test--button))
      (with-current-buffer "*toko runs*"
        (should-not tabulated-list-entries)))))

(ert-deftest toko-tasks-test-running-button ()
  "While a send runs, the button counts the sends and has no ring."
  (toko-queue-test--with-agent
    (let ((live (toko-send-to-agent (rary-node q) "fake")))
      (should (equal (plist-get (toko-tasks-test--button) :badge) "1"))
      (should-not (plist-get (toko-tasks-test--button) :progress))
      (should (equal (plist-get (toko-tasks-test--button) :color) "#d97706"))
      (should (eq (plist-get (toko-tasks-test--button) :spin) t))
      (should toko-queue--spinner)
      (should (string-match-p "\\` [⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏] toko: 1 running \\'" toko-queue--mode-line))
      (should (equal (plist-get (cadr (car (plist-get (car (plist-get (toko-tasks--spec) :sections)) :items)))
                                :rows)
                     nil))
      (let ((row (car (plist-get (car (plist-get (car (plist-get (toko-tasks--spec) :sections)) :items))
                                 :rows))))
        (should (equal (plist-get row :title) "Refactor the parser"))
        (should (string-prefix-p "fake · running 0:0" (plist-get row :detail))))
      (toko-agent-stop live)
      ;; A stop is not a failure: no item.
      (should-not toko-tasks--items)
      (should-not toko-queue--spinner)
      (should-not (toko-tasks-test--button)))))

(ert-deftest toko-tasks-test-select-acks ()
  "A selection of the answer card removes its item."
  (toko-queue-test--with-agent
    (let ((answer (toko-tasks-test--answer q)))
      (should toko-tasks--items)
      (rary-select (list q))
      (should toko-tasks--items)
      (rary-select (list (rary-node-id (toko--card-node answer))))
      (should-not toko-tasks--items))))

(ert-deftest toko-tasks-test-open ()
  "`toko-tasks-open' opens the board, selects the card and removes the item."
  (toko-queue-test--with-agent
    (let* ((answer (toko-tasks-test--answer q))
           (item (car toko-tasks--items))
           (other (toko-test--open "Other")))
      (should (eq (window-buffer) other))
      (toko-tasks-next)
      (should (eq (window-buffer) buf))
      (with-current-buffer buf
        (should (equal (rary-selected-nodes) (list (rary-node-id (toko--card-node answer))))))
      (should-not (memq item toko-tasks--items))
      (let ((messages nil))
        (cl-letf (((symbol-function 'message)
                   (lambda (fmt &rest args) (push (apply #'format fmt args) messages))))
          (toko-tasks-next))
        (should (equal messages '("No answer or reminder waits.")))))))

(ert-deftest toko-tasks-test-failed ()
  "A failure adds a failed item: red, and its open selects the red live node."
  (toko-queue-test--with-agent
    (let ((live (let ((process-environment (cons "FAKE_AGENT_FAIL=1" process-environment)))
                  (toko-send-to-agent (rary-node q) "fake"))))
      (should (toko-test--wait (lambda () toko-tasks--items) 20))
      (let ((item (car toko-tasks--items)))
        (should (eq (plist-get item :kind) 'failed))
        (should (equal (plist-get item :card) (toko--node-card (rary-node q))))
        (should (equal (plist-get (toko-tasks--look nil toko-tasks--items) :color) "#dc2626"))
        (should (string-match-p "1 failed" toko-queue--mode-line))
        (rary-select nil)
        (toko-tasks-open item)
        (should (equal (rary-selected-nodes) (list live)))
        (should-not toko-tasks--items)))))

(ert-deftest toko-tasks-test-failed-reply ()
  "An answer with the status failed adds a failed item; its open selects the answer card."
  (toko-send-test--with-reply "---\nstatus: failed\n---\nThe tests do not run."
    (let ((item (car toko-tasks--items)))
      (should (= (length toko-tasks--items) 1))
      (should (eq (plist-get item :kind) 'failed))
      (should (equal (plist-get item :card) (toko--node-card (rary-node answer))))
      (rary-select nil)
      (toko-tasks-open item)
      (should (equal (rary-selected-nodes) (list answer)))
      (should-not toko-tasks--items))))

(ert-deftest toko-tasks-test-panel ()
  "The panel: the empty text, then the rows of the items and Mark all seen."
  (toko-queue-test--with-agent
    (let ((spec nil))
      (cl-letf (((symbol-function 'rary-show-panel) (lambda (s _cb) (setq spec s) t)))
        (toko-tasks))
      (should (equal (plist-get (car (plist-get (car (plist-get spec :sections)) :items)) :text)
                     "No task runs and no answer waits."))
      (toko-tasks-test--answer q)
      (setq spec (toko-tasks--spec))
      (let ((row (car (plist-get (car (plist-get (car (plist-get spec :sections)) :items)) :rows))))
        (should (eq (plist-get row :value) (car toko-tasks--items)))
        (should (string-prefix-p "fake answered · " (plist-get row :detail))))
      (should (equal (mapcar (lambda (b) (plist-get b :key)) (plist-get spec :buttons))
                     '(ack-all runs close open))))))

(ert-deftest toko-tasks-test-deleted-card ()
  "A deleted card removes its item."
  (toko-queue-test--with-agent
    (let ((answer (toko-tasks-test--answer q)))
      (should toko-tasks--items)
      (toko-delete-cards (list answer))
      (should-not toko-tasks--items))))

;;; Planned sends

(defmacro toko-tasks-test--with-queue (&rest body)
  "Run BODY as `toko-queue-test--with-agent', with a running send of `q'.
The fake agent waits 30 seconds: the queue does not move by itself.
`q2' and `q3' are the nodes of two more cards, `c2' and `c3' their
cards, and `l1' the live node of the running send."
  (declare (indent 0) (debug t))
  `(toko-queue-test--with-agent
     (let* ((process-environment (cons "FAKE_AGENT_DELAY=30" process-environment))
            (rary-animate nil)
            (q2 (toko-queue-test--card "Second card"))
            (q3 (toko-queue-test--card "Third card"))
            (c2 (toko--node-card (rary-node q2)))
            (c3 (toko--node-card (rary-node q3)))
            (l1 (toko-send-to-agent (rary-node q) "fake")))
       (ignore c2 c3 l1)
       ,@body)))

(defun toko-tasks-test--planned ()
  "Return the rows of the section Planned of the Tasks panel: (TITLE BADGE)."
  (let ((section (cl-find "Planned" (plist-get (toko-tasks--spec) :sections)
                          :key (lambda (s) (plist-get s :label)) :test #'equal)))
    (mapcar (lambda (r) (list (plist-get r :title) (plist-get r :badge)))
            (plist-get (car (plist-get section :items)) :rows))))

(defun toko-tasks-test--queue ()
  "Return the queued sends: (CARD PLACE MODEL), in the order of `toko-agent-runs'."
  (cl-loop for p in (toko-queue-planned)
           when (plist-get p :queued)
           collect (list (plist-get p :card) (plist-get p :queued) (plist-get p :model))))

(defun toko-tasks-test--key (key)
  "Press the one-character KEY of the panel that shows."
  (let ((last-command-event key))
    (rary-panel-hint-key)))

(defun toko-tasks-test--open (node)
  "Select NODE and show the Tasks panel."
  (rary-select (list node))
  (toko-tasks)
  (should (equal (plist-get (rary-panel) :title) "Tasks")))

(ert-deftest toko-tasks-test-planned-rows ()
  "The section Planned: the queued sends of each queue, then the scheduled sends."
  (toko-tasks-test--with-queue
    (toko-send-to-agent (rary-node q2) "fake")
    (toko-send-to-agent (rary-node q3) "fake")
    (let ((soon (+ (float-time) 60))
          (days (+ (float-time) (* 3 86400)))
          (far (+ (float-time) (* 10 86400))))
      (toko-send-later (rary-node q) "fake" far)
      (toko-send-later (rary-node q2) "fake" soon)
      (toko-send-later (rary-node q3) "fake" days)
      (let ((rows (toko-tasks-test--planned))
            (system-time-locale "C"))
        (should (equal (mapcar #'car rows)
                       '("Second card" "Third card" "Second card" "Third card" "Refactor the parser")))
        (should (equal (mapcar #'cadr rows)
                       (list "when idle #1" "when idle #2"
                             (format-time-string "at %-H:%M" soon)
                             (format-time-string "at %a %-H:%M" days)
                             (format-time-string "at %-e %b %-H:%M" far)))))
      (let* ((spec (toko-tasks--spec))
             (row (car (plist-get (car (plist-get (nth 1 (plist-get spec :sections)) :items)) :rows))))
        (should (equal (mapcar (lambda (s) (plist-get s :label)) (plist-get spec :sections))
                       '("Running" "Planned")))
        (should (equal (plist-get row :detail)
                       (concat "fake · " (abbreviate-file-name (toko-board-directory)))))))))

(ert-deftest toko-tasks-test-label ()
  "The card of a queued send shows \"when idle #N\"; the label follows the queue."
  (toko-tasks-test--with-queue
    (let ((l2 (toko-send-to-agent (rary-node q2) "fake")))
      (toko-send-to-agent (rary-node q3) "fake")
      (should (equal (gethash c2 toko--card-labels) '("when idle #1")))
      (should (equal (gethash c3 toko--card-labels) '("when idle #2")))
      (should (string-match-p "<i>when idle #2</i>" (toko--format (rary-node q3))))
      (toko-agent-stop l2)
      (should-not (gethash c2 toko--card-labels))
      (should (equal (gethash c3 toko--card-labels) '("when idle #1")))
      ;; A queued and a scheduled send of one card.
      (let ((at (+ (float-time) 3600)))
        (toko-send-later (rary-node q3) "fake" at)
        (should (equal (gethash c3 toko--card-labels) (list "when idle #1" (toko-queue--label at))))))))

(ert-deftest toko-tasks-test-order ()
  "M-<up> and M-<down> move a queued send; the order survives a restart."
  (toko-tasks-test--with-queue
    (let ((board toko--board)
          (l3 (progn (toko-send-to-agent (rary-node q2) "fake")
                     (toko-send-to-agent (rary-node q3) "fake"))))
      ;; The selected card has a planned send: its row is selected.
      (toko-tasks-test--open q3)
      (should (equal (alist-get 'planned (rary-panel-values)) (cl-list* 'queued buf l3)))
      (should (equal (toko-ui-test--button 'open) "Edit"))
      (funcall (lookup-key (alist-get 'rary-panel--mode minor-mode-overriding-map-alist) (kbd "M-<up>")))
      (should (equal (toko-tasks-test--queue) `((,c3 1 nil) (,c2 2 nil))))
      (should (string-prefix-p "[queued 1] fake" (toko-queue-test--title l3)))
      (should (equal (gethash c3 toko--card-labels) '("when idle #1")))
      ;; The panel follows, and the row stays selected.
      (should (equal (mapcar #'car (toko-tasks-test--planned)) '("Third card" "Second card")))
      (should (equal (alist-get 'planned (rary-panel-values)) (cl-list* 'queued buf l3)))
      (should (equal (mapcar #'car (toko--select "SELECT card FROM queued ORDER BY place"))
                     (list c3 c2)))
      (call-interactively (keymap-lookup (alist-get 'rary-panel--mode minor-mode-overriding-map-alist) "M-<down>"))
      (should (equal (toko-tasks-test--queue) `((,c2 1 nil) (,c3 2 nil))))
      (call-interactively (keymap-lookup (alist-get 'rary-panel--mode minor-mode-overriding-map-alist) "M-<up>"))
      (should (equal (toko-tasks-test--queue) `((,c3 1 nil) (,c2 2 nil))))
      ;; A restart: the first send of the saved order starts.
      (rary-panel-cancel)
      (toko-queue-test--restart buf)
      (with-current-buffer (toko--board-buffer board)
        (should (equal (mapcar (lambda (r) (list (plist-get r :card) (plist-get r :queued))) (toko-agent-runs))
                       `((,c3 nil) (,c2 1))))))))

(ert-deftest toko-tasks-test-send-now ()
  "Send now: a queued send goes to the head; with its agent idle it starts."
  (toko-tasks-test--with-queue
    (toko-send-to-agent (rary-node q2) "fake")
    (toko-send-to-agent (rary-node q3) "fake")
    (toko-tasks-test--open q3)
    (toko-tasks-test--key ?N)
    (should (equal (toko-tasks-test--queue) `((,c3 1 nil) (,c2 2 nil))))
    (rary-panel-cancel)
    ;; The agent does not run: Send now (N in `toko-runs') starts the send.
    (toko-agent--forget l1)
    (with-current-buffer (save-window-excursion (toko-runs) (get-buffer "*toko runs*"))
      (toko-queue-test--goto 1)
      (should (equal (aref (tabulated-list-get-entry) 1) "Second card"))
      (toko-runs-send-now))
    (should (toko-queue-test--running q2))
    (should (equal (toko-tasks-test--queue) `((,c3 1 nil))))))

(ert-deftest toko-tasks-test-send-now-scheduled ()
  "Send now of a scheduled send: it goes through the queue of its agent."
  (toko-tasks-test--with-queue
    (toko-send-later (rary-node q2) "fake" (+ (float-time) 3600))
    (toko-send-later (rary-node q3) "fake" (+ (float-time) 7200))
    (toko-tasks-test--open q2)
    (should (equal (car (alist-get 'planned (rary-panel-values))) 'scheduled))
    (toko-tasks-test--key ?N)
    ;; The agent runs: the send waits in its queue.
    (should (equal (toko-tasks-test--queue) `((,c2 1 nil))))
    (should (equal (mapcar #'car (toko--select "SELECT card FROM scheduled")) (list c3)))
    (should (equal (gethash c2 toko--card-labels) '("when idle #1")))
    (should (equal (mapcar #'car (toko-tasks-test--planned)) '("Second card" "Third card")))
    (rary-panel-cancel)
    ;; N in `toko-scheduled'.
    (with-current-buffer (save-window-excursion (toko-scheduled) (get-buffer "*toko scheduled*"))
      (toko-queue-test--goto 0)
      (toko-scheduled-send-now)
      (should-not tabulated-list-entries))
    (should (equal (toko-tasks-test--queue) `((,c2 1 nil) (,c3 2 nil))))))

(ert-deftest toko-tasks-test-cancel ()
  "Cancel (k) removes a queued or a scheduled send, its node and its label."
  (toko-tasks-test--with-queue
    (let ((l2 (toko-send-to-agent (rary-node q2) "fake")))
      (toko-send-later (rary-node q3) "fake" (+ (float-time) 3600))
      (toko-tasks-test--open q2)
      (toko-tasks-test--key ?k)
      (should-not (rary-node l2))
      (should-not (toko-tasks-test--queue))
      (should-not (gethash c2 toko--card-labels))
      (should-not (toko--select "SELECT 1 FROM queued"))
      ;; No row is selected: the buttons do nothing.
      (should (plist-get (car (plist-get (cadr (plist-get (nth 1 (plist-get (rary-panel) :sections)) :items))
                                         :buttons))
                         :disabled))
      (rary-panel--set 'planned (cons 'scheduled (caar (toko--select "SELECT id FROM scheduled"))))
      (toko-tasks-test--key ?k)
      (should-not (toko--select "SELECT 1 FROM scheduled"))
      (should-not (gethash c3 toko--card-labels))
      ;; The section Planned goes.
      (should (equal (mapcar (lambda (s) (plist-get s :label)) (plist-get (rary-panel) :sections))
                     '("Running"))))))

(ert-deftest toko-tasks-test-scheduled ()
  "A scheduled send shows the tasks button; its toast opens Tasks on its row."
  (toko-queue-test--with-agent
    (let* ((toast nil)
           (id (cl-letf (((symbol-function 'rary-show-toast) (lambda (&rest args) (setq toast args))))
                 (toko-send-later (rary-node q) "fake" (+ (float-time) 3600))))
           (button (toko-tasks-test--button)))
      (should (equal (car toast) (format "Scheduled: fake gets \"Refactor the parser\" %s"
                                         (toko-queue--when (list :at (+ (float-time) 3600))))))
      (should (equal (plist-get (cdr toast) :action) "Change"))
      (should (equal (plist-get button :badge) "1"))
      (should-not (plist-get button :progress))
      (should (string-search "1 scheduled" (plist-get button :tip)))
      (should (equal (toko-queue-test--mode-line) "toko: 1 scheduled"))
      ;; Change: the Tasks panel opens with the row of the send.
      (with-temp-buffer
        (funcall (plist-get (cdr toast) :callback)))
      (should (equal (plist-get (rary-panel) :title) "Tasks"))
      (should (equal (alist-get 'planned (rary-panel-values)) (cons 'scheduled id)))
      (rary-panel-cancel)
      (toko-queue-cancel id)
      (should-not (toko-tasks-test--button))
      (should (equal toko-queue--mode-line "")))))

(ert-deftest toko-tasks-test-edit ()
  "Edit (RET) shows the Send dialog with the planned choices; Send replaces the send."
  (toko-tasks-test--with-queue
    (let ((toko-ui--send-more nil))
      (toko-send-to-agent (rary-node q2) "fake")
      (toko-agent-send (rary-node q3) "fake" :model "opus" :clear t :extra '("--effort" "high"))
      ;; Cancel in the dialog keeps the send.
      (toko-tasks-test--open q3)
      (rary-panel-accept)
      (should (equal (plist-get (rary-panel) :title) "Send \"Third card\""))
      (should (equal (toko-ui-test--value 'model) "opus"))
      (should (eq (toko-ui-test--value 'clear) t))
      (should (equal (toko-ui-test--value 'flag:High\ effort) t))
      (should (eq (toko-ui-test--value 'when) 'now))
      (rary-panel-cancel)
      (should (equal (toko-tasks-test--queue) `((,c2 1 nil) (,c3 2 "opus"))))
      ;; Send: the new send takes the place of the old one.
      (toko-tasks-test--open q2)
      (rary-panel-accept)
      (rary-panel--set 'model "sonnet")
      (rary-panel-accept)
      (should (equal (toko-tasks-test--queue) `((,c2 1 "sonnet") (,c3 2 "opus"))))
      (should (= (length toko-agent--queue) 2))
      ;; A send at a time in place of a queued send.
      (toko-tasks-test--open q3)
      (rary-panel-accept)
      (rary-panel--set 'when 'hour)
      (rary-panel-accept)
      (should (equal (toko-tasks-test--queue) `((,c2 1 "sonnet"))))
      (should (equal (toko--select "SELECT card, model, clear, extra FROM scheduled")
                     `((,c3 "opus" 1 "[\"--effort\",\"high\"]"))))
      ;; The dialog of a scheduled send has its time; Send now replaces it.
      (toko-tasks-test--open q3)
      (rary-panel-accept)
      (should (eq (toko-ui-test--value 'when) 'pick))
      (should (equal (alist-get 'at (plist-get toko-ui--send :values))
                     (format-time-string "%F %H:%M" (caar (toko--select "SELECT at FROM scheduled")))))
      (rary-panel--set 'when 'now)
      (rary-panel-accept)
      (should-not (toko--select "SELECT 1 FROM scheduled"))
      (should (equal (toko-tasks-test--queue) `((,c2 1 "sonnet") (,c3 2 "opus")))))))

(ert-deftest toko-tasks-test-edit-text ()
  "Edit text (e) opens the card in its editor; the send reads the text at its start."
  (toko-queue-test--with-agent
    (toko-test--with-prompts
      (let* ((q2 (toko-queue-test--card "Second card"))
             (q3 (toko-queue-test--card "Third card"))
             (c2 (toko--node-card (rary-node q2)))
             (c3 (toko--node-card (rary-node q3)))
             (rary-animate nil)
             (edited nil))
        (toko-send-to-agent (rary-node q) "fake")
        (toko-send-to-agent (rary-node q2) "fake")
        (toko-send-later (rary-node q3) "fake" (+ (float-time) 2))
        (toko-tasks-test--open q2)
        (cl-letf (((symbol-function 'rary-text-edit) (lambda (id) (push id edited))))
          (toko-tasks-test--key ?e))
        (should (equal edited (list q2)))
        (should-not (rary-panel))
        (toko-card-update c2 :body "New text of the second card.")
        (toko-card-update c3 :body "New text of the third card.")
        (should (toko-test--wait (lambda () (and (toko-queue-test--answers q2) (toko-queue-test--answers q3)))
                                 30))
        (should (cl-find-if (lambda (p) (string-match-p "New text of the second card" p)) prompts))
        (should (cl-find-if (lambda (p) (string-match-p "New text of the third card" p)) prompts))))))

(provide 'toko-tasks-test)
;;; toko-tasks-test.el ends here
