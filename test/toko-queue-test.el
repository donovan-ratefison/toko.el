;;; toko-queue-test.el --- Tests of the queue, Send later and notifications  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The tests use the macros of
;; toko-test.el: each test has a new database in a temporary directory.
;; The fake agent waits 1 second, so that two sends can overlap.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-queue)
(require 'toko-stack)
;; Load it now: a load inside a test replaces the stub of `notifications-notify'.
(when (featurep 'dbusbind)
  (require 'notifications))

(defmacro toko-queue-test--with-agent (&rest body)
  "Run BODY with a new database, a board and the fake claude agent \"fake\".
The variables `buf' and `q' are the board buffer and the node of its
card, and `log' is the file of the arguments of the runs.  The fake
agent waits 1 second."
  (declare (indent 0) (debug t))
  `(toko-test--with-db
     (unwind-protect
         (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
           (toko-test--with-fake-claude
             (let ((process-environment (cons "FAKE_AGENT_DELAY=1" process-environment))
                   (toko-agent-notify 'never))
               (with-current-buffer buf
                 ,@body))))
       (dolist (name '("*toko runs*" "*toko scheduled*"))
         (when (get-buffer name)
           (kill-buffer name))))))

(defun toko-queue-test--answers (node)
  "Return the answer cards of the card of NODE, the oldest first."
  (cl-remove-if-not (lambda (c) (equal (plist-get (toko-thread-row c) :role) "answer"))
                    (toko-thread-children (toko--node-card (rary-node node)))))

(defun toko-queue-test--card (title)
  "Add a card TITLE to the current board and return its node ID."
  (toko-place-card (toko-card-create :title title :body "More.")))

(defun toko-queue-test--processes ()
  "Return the number of live processes of the runs of the agents."
  (cl-count-if (lambda (p) (and (process-live-p p) (process-get p 'toko-live))) (process-list)))

(defun toko-queue-test--title (id)
  "Return the title of node ID, or nil."
  (and (rary-node id) (rary-node-title (rary-node id))))

(defun toko-queue-test--mode-line ()
  "Return the text of the mode line without its spinner and its spaces."
  (string-trim (replace-regexp-in-string "[⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏]" "" toko-queue--mode-line)))

(defun toko-queue-test--goto (n)
  "Go to the entry N (from 0) of the current tabulated list."
  (goto-char (point-min))
  (while (not (tabulated-list-get-id))
    (forward-line 1))
  (forward-line n))

(defun toko-queue-test--running (question)
  "Return the live node of the running send of the node QUESTION, or nil."
  (cl-loop for live being the hash-keys of toko-agent--runs using (hash-values run)
           when (and (equal (plist-get run :question) question)
                     (process-live-p (plist-get run :process)))
           return live))

(ert-deftest toko-queue-test-one-at-a-time ()
  "Two sends to one agent: one process at a time, in order, in one session."
  (toko-queue-test--with-agent
    (let* ((q2 (toko-queue-test--card "Second card"))
           (l1 (toko-send-to-agent (rary-node q) "fake"))
           (l2 (toko-send-to-agent (rary-node q2) "fake"))
           (most 0))
      (should (equal (toko-queue-test--title l1) "[running 0:00] fake · Default model"))
      (should (equal (toko-queue-test--title l2) "[queued 1] fake · Default model "))
      (should (equal (with-current-buffer (plist-get (gethash l2 toko-agent--runs) :view)
                       (buffer-string))
                     "Waiting for fake:\n1 send before this one.\n"))
      ;; A queued send has a dashed edge; it flows when the send runs.
      (should (cl-find-if (lambda (e) (and (eq (rary-edge-kind e) 'dashed) (equal (rary-edge-from e) q2)))
                          (rary-node-edges l2)))
      (should (toko-test--wait
               (lambda ()
                 (setq most (max most (toko-queue-test--processes)))
                 ;; The second send waits while the first runs.
                 (when (rary-node l1)
                   (should (string-prefix-p "[queued 1] fake" (toko-queue-test--title l2))))
                 (toko-queue-test--answers q2))
               20))
      (should (= most 1))
      (let ((a1 (car (toko-queue-test--answers q)))
            (a2 (car (toko-queue-test--answers q2))))
        (should a1)
        (should (<= (plist-get (toko-thread-row a1) :created) (plist-get (toko-thread-row a2) :created)))
        ;; The second run continues the session that the first one made.
        (should (equal (toko-test--log log)
                       '("-p --output-format stream-json --verbose --include-partial-messages" "-p --output-format stream-json --verbose --include-partial-messages --resume fake-session-1")))
        (should (string-match-p "Turn 2 of the conversation fake-session-1"
                                (plist-get (toko-card a2) :body))))
      (should-not toko-agent--queue))))

(ert-deftest toko-queue-test-live-title ()
  "The title of a live node is the agent and the model, never a \"<2>\"."
  (toko-queue-test--with-agent
    (let* ((long (toko-queue-test--card (make-string 60 ?x)))
           (l1 (toko-send-to-agent (rary-node q) "fake"))
           (l2 (toko-agent-send (rary-node long) "fake" :model "opus"))
           (l3 (toko-send-to-agent (rary-node long) "fake")))
      (should (equal (toko-queue-test--title l2) "[queued 1] fake · opus"))
      (should (equal (toko-queue-test--title l3) "[queued 2] fake · Default model "))
      (toko-agent-stop l3)
      (toko-agent-stop l2)
      (toko-agent-stop l1))))

(ert-deftest toko-queue-test-failure-continues ()
  "A failure of the first run does not stop the queue."
  (toko-queue-test--with-agent
    (let* ((q2 (toko-queue-test--card "Second card"))
           (l1 (let ((process-environment (cons "FAKE_AGENT_FAIL=1" process-environment)))
                 (toko-send-to-agent (rary-node q) "fake"))))
      (toko-send-to-agent (rary-node q2) "fake")
      (should (toko-test--wait (lambda () (toko-queue-test--answers q2)) 20))
      (should (equal "fake could not answer" (toko-queue-test--title l1)))
      (should-not (toko-queue-test--answers q)))))

(ert-deftest toko-queue-test-start-fails ()
  "A queued send that does not start stays on the board as a failed run."
  (toko-queue-test--with-agent
    (let* ((q2 (toko-queue-test--card "Second card"))
           (failed nil)
           (toko-agent-fail-functions (list (lambda (&rest args) (push args failed))))
           (l1 (toko-send-to-agent (rary-node q) "fake"))
           (l2 (toko-send-to-agent (rary-node q2) "fake")))
      (should (toko-queue-test--rows))
      ;; The second send does not start: here its folder is not there.
      (cl-letf (((symbol-function 'toko-agent--check) (lambda (&rest _) (user-error "No folder"))))
        (should (toko-test--wait (lambda () (null (rary-node l1))) 20)))
      (let ((run (gethash l2 toko-agent--runs)))
        (should-not (plist-get run :queued))
        (should (equal (toko-queue-test--title l2) "fake could not answer"))
        (should (equal (with-current-buffer (plist-get run :view) (buffer-string)) "No folder\n"))
        (should (equal (mapcar #'toko-agent--edge-state (rary-node-edges l2)) '(failed))))
      (should (equal failed `((,(toko--node-card (rary-node q2)) "fake" "No folder"))))
      (should-not (toko-queue-test--rows))
      (should-not (toko-agent-runs))
      (with-current-buffer (save-window-excursion (toko-agent-show-details l2) (get-buffer "*toko run details*"))
        (should (string-match-p "^Status: not started$" (buffer-string)))
        (kill-buffer))
      ;; Run again starts it.
      (toko-agent-run-again l2)
      (should (toko-test--wait (lambda () (toko-queue-test--answers q2)) 20)))))

(ert-deftest toko-queue-test-queued-session ()
  "A queued send has the session that it continues: Open in terminal refuses it."
  (toko-queue-test--with-agent
    (let ((a1 (toko-test--send q))
          (q2 (toko-queue-test--card "Second card"))
          (q3 (toko-queue-test--card "Third card")))
      ;; A new conversation runs; the queued send continues the old one.
      (toko-send-to-agent (rary-node q2) "fake" nil t)
      (toko-send-to-agent (rary-node q3) "fake")
      (should (equal (mapcar (lambda (r) (plist-get r :session)) (toko-agent-runs)) '(nil "fake-session-1")))
      (should (equal (cadr (should-error (toko-agent-open-terminal a1) :type 'user-error))
                     "A send of toko continues this conversation now: wait for its answer"))
      (dolist (r (reverse (toko-agent-runs)))
        (toko-agent-stop (plist-get r :live))))))

(ert-deftest toko-queue-test-remove-queued ()
  "Stop on a queued node removes it; the places of the others change."
  (toko-queue-test--with-agent
    (let* ((q2 (toko-queue-test--card "Second card"))
           (q3 (toko-queue-test--card "Third card"))
           (l1 (toko-send-to-agent (rary-node q) "fake"))
           (l2 (toko-send-to-agent (rary-node q2) "fake"))
           (l3 (toko-send-to-agent (rary-node q3) "fake")))
      (should (equal (toko-queue-test--title l3) "[queued 2] fake · Default model  "))
      (should (string-match-p "2 sends before"
                              (with-current-buffer (plist-get (gethash l3 toko-agent--runs) :view)
                                (buffer-string))))
      ;; The menu of a queued node: Remove from the queue, no Run again.
      (let ((menu (rary-context-menu (list 'node l2) 0 0)))
        (should (equal (nth 2 (assq 'toko-agent-stop menu)) "Remove from the queue"))
        (should-not (lookup-key menu [toko-agent-again])))
      (should-not (toko-agent--buttons (rary-node l2)))
      (toko-agent-stop l2)
      (should-not (rary-node l2))
      (should (equal (toko-queue-test--title l3) "[queued 1] fake · Default model  "))
      (should (string-match-p "1 send before"
                              (with-current-buffer (plist-get (gethash l3 toko-agent--runs) :view)
                                (buffer-string))))
      (should (= (length toko-agent--queue) 1))
      ;; A stop of the running send starts the next one at once.
      (toko-agent-stop l1)
      (should-not (rary-node l3))
      (let ((live (toko-queue-test--running q3)))
        (should (string-prefix-p "[running 0:00] fake" (toko-queue-test--title live)))
        (toko-agent-stop live))
      (should-not toko-agent--queue)
      (should (= (length (rary-nodes)) 3)))))

(ert-deftest toko-queue-test-board-killed ()
  "A kill of a board buffer stops its sends; the send of another board starts."
  (toko-queue-test--with-agent
    (let* ((q2 (toko-queue-test--card "Second card"))
           (l1 (toko-send-to-agent (rary-node q) "fake"))
           (proc (plist-get (gethash l1 toko-agent--runs) :process))
           (l2 (toko-send-to-agent (rary-node q2) "fake"))
           (buf-b (toko-test--open "B"))
           (qb (with-current-buffer buf-b
                 (toko-place-card (toko-card-create :title "Card of B" :body "More."))))
           (lb (with-current-buffer buf-b (toko-send-to-agent (rary-node qb) "fake")))
           (most 0))
      (with-current-buffer buf
        (should (string-prefix-p "[queued 1] fake" (toko-queue-test--title l2))))
      (with-current-buffer buf-b
        (should (string-prefix-p "[queued 2] fake" (toko-queue-test--title lb))))
      (kill-buffer buf)
      (should-not (process-live-p proc))
      (with-current-buffer buf-b
        (should-not (rary-node lb))
        (should (string-prefix-p "[running 0:00] fake" (toko-queue-test--title (toko-queue-test--running qb))))
        (should (equal (mapcar (lambda (r) (plist-get r :card)) (toko-agent-runs))
                       (list (toko--node-card (rary-node qb)))))
        (should (equal (toko-queue-test--mode-line) "toko: 1 running"))
        (should-not toko-agent--queue)
        (should (toko-test--wait
                 (lambda ()
                   (setq most (max most (toko-queue-test--processes)))
                   (toko-queue-test--answers qb))
                 20))
        (should (= most 1))))))

(ert-deftest toko-queue-test-two-agents ()
  "The queue is per agent: two agents run at the same time."
  (toko-queue-test--with-agent
    (let* ((toko-agents `(("fake" :kind claude :program ,toko-test--fake-agent)
                          ("other" :kind claude :program ,toko-test--fake-agent)))
           (q2 (toko-queue-test--card "Second card"))
           (l1 (toko-send-to-agent (rary-node q) "fake"))
           (l2 (toko-send-to-agent (rary-node q2) "other")))
      (should (string-prefix-p "[running 0:00] fake" (toko-queue-test--title l1)))
      (should (string-prefix-p "[running 0:00] other" (toko-queue-test--title l2)))
      (should (= (toko-queue-test--processes) 2))
      (should (toko-test--wait (lambda () (and (toko-queue-test--answers q) (toko-queue-test--answers q2)))
                               20)))))

(ert-deftest toko-queue-test-send-later ()
  "A send later: a row and a label before, the answer and no row after."
  (toko-queue-test--with-agent
    (let* ((card (toko--node-card (rary-node q)))
           (at (+ (float-time) 1))
           (id (toko-send-later (rary-node q) "fake" at)))
      (should (equal (toko--select "SELECT card, agent, context, clear FROM scheduled WHERE id = ?"
                                   (list id))
                     (list (list card "fake" "card" 0))))
      (should (equal (gethash card toko--card-labels) (list (toko-queue--label at))))
      (should (string-match-p (format "<i>%s</i>" (toko-queue--label at))
                              (toko--format (rary-node q))))
      (should (lookup-key (rary-context-menu (list 'node q) 0 0) [toko-menu-send toko-send-later]))
      (should (toko-test--wait (lambda () (toko-queue-test--answers q)) 20))
      (should-not (toko--select "SELECT 1 FROM scheduled"))
      (should-not (gethash card toko--card-labels))
      (should-not (string-match-p "later" (toko--format (rary-node q)))))))

(ert-deftest toko-queue-test-send-later-past ()
  "A send whose time passed while Emacs was closed runs when the database opens."
  (toko-queue-test--with-agent
    (let ((card (toko--node-card (rary-node q)))
          (board toko--board))
      (toko--exec "INSERT INTO scheduled (card, board, agent, context, clear, at)
                   VALUES (?, ?, 'fake', 'card', 0, ?)" (list card board (- (float-time) 3600)))
      ;; Emacs closes: no board buffer, no database.
      (kill-buffer buf)
      (toko-close)
      (toko-db)
      (should (equal (gethash card toko--card-labels)
                     (list (toko-queue--label (- (float-time) 3600)))))
      (should (toko-test--wait (lambda () (toko-thread-children card)) 20))
      ;; The board buffer is back, but no window shows it.
      (let ((board-buf (toko--board-buffer board)))
        (should board-buf)
        (should-not (get-buffer-window board-buf))
        (with-current-buffer board-buf
          (should (toko-test--wait (lambda () (toko-queue-test--answers (rary-node-id (toko--card-node card))))
                                   20))))
      (should-not (toko--select "SELECT 1 FROM scheduled")))))

(ert-deftest toko-queue-test-send-later-fails ()
  "A scheduled send that does not start shows on the board as a failed run."
  (toko-queue-test--with-agent
    (let ((card (toko--node-card (rary-node q))))
      (toko-send-later (rary-node q) "fake" (+ (float-time) 0.5))
      (cl-letf (((symbol-function 'toko-agent--check) (lambda (&rest _) (user-error "No folder"))))
        (should (toko-test--wait (lambda () (not (toko--select "SELECT 1 FROM scheduled"))))))
      (let ((live (cl-loop for live being the hash-keys of toko-agent--runs return live)))
        (should (equal (toko-queue-test--title live) "fake could not answer"))
        (should (equal (mapcar (lambda (e) (list (rary-edge-from e) (toko-agent--edge-state e)))
                               (rary-node-edges live))
                       `((,q failed)))))
      (should-not (gethash card toko--card-labels)))))

(ert-deftest toko-queue-test-send-later-deleted-card ()
  "A deleted card removes its scheduled send; `toko-scheduled' lists and cancels."
  (toko-queue-test--with-agent
    (let* ((card (toko--node-card (rary-node q)))
           (q2 (toko-queue-test--card "Second card"))
           (card2 (toko--node-card (rary-node q2))))
      (toko-send-later (rary-node q) "fake" (+ (float-time) 3600))
      (toko-send-later (rary-node q2) "fake" (+ (float-time) 7200) 'last t)
      (toko--exec "DELETE FROM cards WHERE id = ?" (list card))
      (should (equal (toko--select "SELECT card, context, clear FROM scheduled")
                     (list (list card2 "last" 1))))
      (with-current-buffer (save-window-excursion (toko-scheduled) (get-buffer "*toko scheduled*"))
        (should (= (length tabulated-list-entries) 1))
        (toko-queue-test--goto 0)
        (should (equal (aref (tabulated-list-get-entry) 0) "Second card"))
        (should (equal (aref (tabulated-list-get-entry) 3) "A"))
        (should (string-match-p "Cancel" header-line-format))
        (toko-scheduled-cancel)
        (should-not tabulated-list-entries))
      (should-not (toko--select "SELECT 1 FROM scheduled"))
      (should-not (gethash card2 toko--card-labels)))))

(ert-deftest toko-queue-test-mode-line ()
  "The mode line text for no run, one running, one running and two queued."
  (should (equal (toko-queue-mode-line-text nil) ""))
  (should (equal (toko-queue-mode-line-text '((:queued nil))) "toko: 1 running"))
  (should (equal (toko-queue-mode-line-text '((:queued nil) (:queued 1) (:queued 2)))
                 "toko: 1 running, 2 queued"))
  (should (memq 'toko-queue--mode-line global-mode-string))
  (toko-queue-test--with-agent
    (let* ((q2 (toko-queue-test--card "Second card"))
           (l1 (toko-send-to-agent (rary-node q) "fake"))
           (l2 (toko-send-to-agent (rary-node q2) "fake")))
      (should (equal (toko-queue-test--mode-line) "toko: 1 running, 1 queued"))
      (should (equal (get-text-property 1 'help-echo toko-queue--mode-line)
                     (concat "fake: Refactor the parser (running)\n"
                             "fake: Second card (queued 1)\nmouse-1: show the tasks")))
      (should (eq (lookup-key (get-text-property 1 'local-map toko-queue--mode-line)
                              [mode-line mouse-1])
                  #'toko-tasks))
      (toko-agent-stop l2)
      (toko-agent-stop l1)
      (should (equal toko-queue--mode-line "")))))

(ert-deftest toko-queue-test-notify ()
  "The notification of an answer: title, body, action; never; hidden."
  (skip-unless (featurep 'dbusbind))
  (toko-queue-test--with-agent
    (let* ((calls nil)
           (qcard (toko--node-card (rary-node q))))
      (cl-letf (((symbol-function 'notifications-notify) (lambda (&rest args) (push args calls) 1)))
        (let ((toko-agent-notify 'always))
          (toko-send-to-agent (rary-node q) "fake")
          (should (toko-test--wait (lambda () calls) 20)))
        (let ((call (car calls))
              (answer (car (toko-queue-test--answers q))))
          (should (equal (plist-get call :title) "fake answered"))
          (should (equal (plist-get call :body) "Refactor the parser"))
          (should (equal (plist-get call :actions) '("show" "Show")))
          ;; Show: the board shows, with the answer card selected.
          (rary-select nil)
          (funcall (plist-get call :on-action) 1 "show")
          (should (equal (rary-selected-nodes) (list (rary-node-id (toko--card-node answer)))))
          (setq calls nil)
          (let ((toko-agent-notify 'never))
            (toko-queue--answered qcard answer)
            (should-not calls))
          ;; hidden: the board is in the selected window of a focused frame.
          (let ((toko-agent-notify 'hidden))
            (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) t)))
              (toko-queue--answered qcard answer)
              (should-not calls))
            (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) nil)))
              (toko-queue--answered qcard answer)
              (should (= (length calls) 1))))
          ;; A failure notifies too; a stop does not.
          (let ((toko-agent-notify 'always))
            (setq calls nil)
            (toko-queue--failed qcard "fake" "exit 3")
            (should (equal (plist-get (car calls) :title) "fake failed"))
            (toko-queue--failed qcard "fake" "the run was stopped")
            (should (= (length calls) 1))))))))

(ert-deftest toko-queue-test-notify-error ()
  "A notification error shows a message and does not stop the run."
  (skip-unless (featurep 'dbusbind))
  (toko-queue-test--with-agent
    (let ((toko-agent-notify 'always)
          (messages nil))
      (cl-letf (((symbol-function 'notifications-notify) (lambda (&rest _) (error "No bus")))
                ((symbol-function 'message)
                 (lambda (fmt &rest args) (push (apply #'format fmt args) messages))))
        (toko-send-to-agent (rary-node q) "fake")
        (should (toko-test--wait (lambda () (toko-queue-test--answers q)) 20))
        (should (member "fake answered: Refactor the parser" messages))))))

(ert-deftest toko-queue-test-runs-list ()
  "`toko-runs' lists a running and a queued send, and follows the changes."
  (toko-queue-test--with-agent
    (let* ((q2 (toko-queue-test--card "Second card"))
           (l1 (toko-send-to-agent (rary-node q) "fake"))
           (l2 (toko-send-to-agent (rary-node q2) "fake"))
           (runs (save-window-excursion (toko-runs) (get-buffer "*toko runs*"))))
      (with-current-buffer runs
        (should (equal (mapcar (lambda (e) (list (aref (cadr e) 0) (aref (cadr e) 1) (aref (cadr e) 2)))
                               tabulated-list-entries)
                       '(("fake" "Refactor the parser" "running")
                         ("fake" "Second card" "queued 1"))))
        (should (string-match-p "\\`[0-9]+:[0-9][0-9]\\'" (aref (cadr (car tabulated-list-entries)) 3)))
        (should (string-match-p "Stop" header-line-format))
        ;; RET shows the queued node on its board.
        (toko-queue-test--goto 1)
        (save-window-excursion
          (toko-runs-show)
          (should (eq (current-buffer) buf))
          (should (equal (rary-selected-nodes) (list l2)))))
      ;; k on the running send asks, stops it, and the queued one starts.
      (with-current-buffer runs
        (toko-queue-test--goto 0)
        (toko-runs-stop))
      (should-not (rary-node l1))
      (with-current-buffer runs
        (should (equal (mapcar (lambda (e) (aref (cadr e) 2)) tabulated-list-entries) '("running"))))
      (toko-agent-stop (toko-queue-test--running q2))
      (with-current-buffer runs
        (should-not tabulated-list-entries)))))

;;; The queue survives a restart

(defun toko-queue-test--rows ()
  "Return the rows of the table queued: (CARD AGENT MODEL EXTRA CARDS), in order."
  (toko--select "SELECT card, agent, model, extra, cards FROM queued ORDER BY id"))

(defun toko-queue-test--restart (buf)
  "Act as a restart of Emacs for the board buffer BUF, then open the database.
No hook runs: the board buffer goes, the processes end, the queue in
memory is empty and the database closes.  Return the messages of the
resume, the newest first, after the queued sends came back."
  (let ((runs (when-let* ((table (buffer-local-value 'toko-agent--runs buf)))
                (cl-loop for run being the hash-values of table collect run)))
        (messages nil))
    (with-current-buffer buf
      (let ((kill-buffer-hook nil))
        (kill-buffer buf)))
    (dolist (run runs)
      (when (process-live-p (plist-get run :process))
        (delete-process (plist-get run :process)))
      (dolist (b (list (plist-get run :view) (plist-get run :out) (plist-get run :err)))
        (when (buffer-live-p b)
          (kill-buffer b))))
    (setq toko-agent--queue nil)
    (maphash (lambda (_key timer) (cancel-timer timer)) toko-queue--timers)
    (clrhash toko-queue--timers)
    (toko-close)
    (cl-letf (((symbol-function 'message)
               (lambda (fmt &rest args) (when fmt (push (apply #'format fmt args) messages)))))
      (toko-db)
      (should (toko-test--wait (lambda () (cl-find-if (lambda (m) (string-prefix-p "toko: " m))
                                                      messages)))))
    messages))

(ert-deftest toko-queue-test-restart ()
  "A queued send is saved; after a restart it comes back and runs in order."
  (toko-queue-test--with-agent
    (let* ((board toko--board)
           (q2 (toko-queue-test--card "Second card"))
           (q3 (toko-queue-test--card "Third card"))
           (q4 (toko-queue-test--card "Fourth card"))
           (c2 (toko--node-card (rary-node q2)))
           (c3 (toko--node-card (rary-node q3)))
           (c4 (toko--node-card (rary-node q4))))
      (toko-send-to-agent (rary-node q) "fake")
      (toko-agent-send (rary-node q2) "fake" :model "opus" :extra '("--effort" "high"))
      ;; A send of two cards keeps its cards.
      (toko-agent-send (list (rary-node q3) (rary-node q4)) "fake")
      (should (equal (toko-queue-test--rows)
                     `((,c2 "fake" "opus" "[\"--effort\",\"high\"]" nil)
                       (,c3 "fake" nil nil ,(format "[%S,%S]" c3 c4)))))
      (should (equal (toko-queue-test--mode-line) "toko: 1 running, 2 queued"))
      ;; The first send has its prompt after the snapshot of its folder.
      (should (toko-test--wait (lambda () (file-exists-p log))))
      (let ((messages (toko-queue-test--restart buf)))
        (should (member "toko: 2 queued sends resumed" messages)))
      ;; The board is back without a window; the first send runs, the
      ;; second one waits in the queue, with a new row.
      (let ((buf (toko--board-buffer board)))
        (should buf)
        (should-not (get-buffer-window buf))
        (with-current-buffer buf
          (let ((runs (toko-agent-runs)))
            (should (equal (mapcar (lambda (r) (list (plist-get r :card) (plist-get r :queued))) runs)
                           `((,c2 nil) (,c3 1))))
            (should (equal (rary-node-title (rary-node (plist-get (nth 1 runs) :live)))
                           "[queued 1] fake · Default model")))
          (should (equal (toko-queue-test--rows) `((,c3 "fake" nil nil ,(format "[%S,%S]" c3 c4)))))
          (should (equal (toko-queue-test--mode-line) "toko: 1 running, 1 queued"))
          (with-current-buffer (save-window-excursion (toko-runs) (get-buffer "*toko runs*"))
            (should (equal (mapcar (lambda (e) (aref (cadr e) 1)) tabulated-list-entries)
                           '("Second card" "Third card"))))
          (should (toko-test--wait (lambda () (toko-queue-test--answers (rary-node-id (toko--card-node c3))))
                                   20))
          (let ((a2 (car (toko-queue-test--answers (rary-node-id (toko--card-node c2)))))
                (a3 (car (toko-queue-test--answers (rary-node-id (toko--card-node c3))))))
            (should (<= (plist-get (toko-thread-row a2) :created) (plist-get (toko-thread-row a3) :created)))
            ;; The options came back; the send of two cards has an edge from each.
            (should (string-match-p "--model opus --effort high" (nth 1 (toko-test--log log))))
            (let ((answer (rary-node-id (toko--card-node a3))))
              (should (equal (sort (mapcar (lambda (e) (toko--node-card (rary-node (rary-edge-from e))))
                                           (cl-remove-if-not (lambda (e) (equal (rary-edge-to e) answer))
                                                             (rary-node-edges answer)))
                                   #'string<)
                             (sort (list c3 c4) #'string<)))))
          (should-not (toko-queue-test--rows))
          (should-not toko-agent--queue))))))

(ert-deftest toko-queue-test-restart-dropped ()
  "After a restart, a send whose card left its board goes with a message."
  (toko-queue-test--with-agent
    (let* ((q2 (toko-queue-test--card "Second card"))
           (q3 (toko-queue-test--card "Third card"))
           (q4 (toko-queue-test--card "Fourth card"))
           (c2 (toko--node-card (rary-node q2)))
           (c3 (toko--node-card (rary-node q3)))
           (c4 (toko--node-card (rary-node q4))))
      (toko-send-to-agent (rary-node q) "fake")
      (toko-send-to-agent (rary-node q2) "fake")
      (toko-send-to-agent (rary-node q3) "fake")
      (toko-send-to-agent (rary-node q4) "fake")
      ;; A deleted card takes its row with it.
      (toko--exec "DELETE FROM cards WHERE id = ?" (list c4))
      (should (equal (mapcar #'car (toko-queue-test--rows)) (list c2 c3)))
      (toko--exec "DELETE FROM placements WHERE card = ?" (list c2))
      (let ((messages (toko-queue-test--restart buf)))
        (should (member "toko: the send to fake did not start: The card is not on its board"
                        messages))
        (should (member "toko: 1 queued send resumed" messages)))
      (should (equal (mapcar (lambda (r) (plist-get r :card)) (toko-agent-runs)) (list c3)))
      (should-not (toko-queue-test--rows))
      (with-current-buffer (plist-get (car (toko-agent-runs)) :board)
        (toko-agent-stop (plist-get (car (toko-agent-runs)) :live))))))

(ert-deftest toko-queue-test-restart-hidden-card ()
  "After a restart, a queued send of a card that a stack hides runs from the stack."
  (toko-queue-test--with-agent
    (let* ((board toko--board)
           (q2 (toko-queue-test--card "Second card"))
           (q3 (toko-queue-test--card "Third card"))
           (c2 (toko--node-card (rary-node q2))))
      (ignore q)
      (rary-add-edge q2 q3)
      (toko-flush)
      (toko-stack-collapse q2)
      (should-not (toko--card-node c2))
      ;; The send waited in the queue when Emacs stopped.
      (toko--exec "INSERT INTO queued (card, board, agent, context, clear, created)
                   VALUES (?, ?, 'fake', 'card', 0, ?)" (list c2 board (float-time)))
      (should (member "toko: 1 queued send resumed" (toko-queue-test--restart buf)))
      (with-current-buffer (toko--board-buffer board)
        (should (toko-test--wait (lambda () (toko-thread-children c2)) 20))
        ;; The stack stays collapsed and the answer joins it.
        (let ((stack (toko-stack-hiding c2)))
          (should stack)
          (should (equal (car (last (toko-stack-members stack))) (car (toko-thread-children c2)))))
        (should-not (toko-queue-test--rows))))))

(ert-deftest toko-queue-test-queued-rows ()
  "Each path that drops a queued send deletes its row."
  (toko-queue-test--with-agent
    (let* ((q2 (toko-queue-test--card "Second card"))
           (q3 (toko-queue-test--card "Third card"))
           (q4 (toko-queue-test--card "Fourth card"))
           (c4 (toko--node-card (rary-node q4)))
           (l1 (toko-send-to-agent (rary-node q) "fake"))
           (l2 (toko-send-to-agent (rary-node q2) "fake"))
           (l3 (toko-send-to-agent (rary-node q3) "fake")))
      (toko-send-to-agent (rary-node q4) "fake")
      (should (= (length (toko-queue-test--rows)) 3))
      ;; Remove from the queue.
      (toko-agent-stop l2)
      (should (= (length (toko-queue-test--rows)) 2))
      ;; Stop in the list of the running sends.
      (with-current-buffer (save-window-excursion (toko-runs) (get-buffer "*toko runs*"))
        (toko-queue-test--goto 1)
        (should (equal (aref (tabulated-list-get-entry) 1) "Third card"))
        (toko-runs-stop))
      (should-not (rary-node l3))
      (should (equal (mapcar #'car (toko-queue-test--rows)) (list c4)))
      ;; A delete of the live node.
      (let ((l4 (plist-get (cl-find c4 (toko-agent-runs) :key (lambda (r) (plist-get r :card))
                                    :test #'equal)
                           :live)))
        (rary-delete-node l4))
      (should-not (toko-queue-test--rows))
      ;; The send starts: its row goes.
      (let ((l5 (toko-send-to-agent (rary-node q2) "fake")))
        (should (toko-queue-test--rows))
        (toko-agent-stop l1)
        (should-not (rary-node l5))
        (should-not (toko-queue-test--rows))
        ;; The kill of the board buffer.
        (toko-send-to-agent (rary-node q3) "fake")
        (should (toko-queue-test--rows))
        (kill-buffer buf)
        (should-not (toko-queue-test--rows))))))

(ert-deftest toko-queue-test-later-same-time ()
  "Scheduled sends with the same time start in the order of their IDs."
  (toko-queue-test--with-agent
    (let* ((nodes (list q (toko-queue-test--card "Second card") (toko-queue-test--card "Third card")))
           (at (+ (float-time) 1)))
      (dolist (n nodes)
        (toko-send-later (rary-node n) "fake" at))
      (should (toko-test--wait (lambda () (toko-queue-test--answers (car (last nodes)))) 30))
      (let ((times (mapcar (lambda (n) (plist-get (toko-thread-row (car (toko-queue-test--answers n)))
                                                  :created))
                           nodes)))
        (should (equal times (sort (copy-sequence times) #'<))))
      (should-not (toko--select "SELECT 1 FROM scheduled")))))

;;; Dangerous sends after a restart

(defun toko-queue-test--held (buf q extra answer)
  "Queue and schedule a send with EXTRA, restart, and give ANSWER.
BUF is the board buffer and Q the node of a card: its send runs.
Return (PROMPTS MESSAGES): the questions and the messages of the restart."
  (let ((q2 (toko-queue-test--card "Second card"))
        (q3 (toko-queue-test--card "Third card"))
        (prompts nil))
    (toko-send-to-agent (rary-node q) "fake")
    (should (plist-get (gethash (toko-agent-send (rary-node q2) "fake" :extra extra)
                                toko-agent--runs)
                       :queued))
    (toko-agent-send (rary-node q3) "fake" :extra extra :when (+ (float-time) 3600))
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (p) (push p prompts) answer)))
      (let ((messages (toko-queue-test--restart buf)))
        (list prompts messages)))))

(ert-deftest toko-queue-test-held-yes ()
  "After a restart, the sends with Skip all ask once; yes keeps them."
  (toko-queue-test--with-agent
    (pcase-let ((`(,prompts ,messages) (toko-queue-test--held buf q '("--dangerously-skip-permissions") t)))
      (should (equal prompts '("2 sends from the last session use --dangerously-skip-permissions. Keep them? ")))
      (should (member "toko: 1 queued send resumed" messages))
      (should (= (length (toko-agent-runs)) 1))
      (let ((id (caar (toko--select "SELECT id FROM scheduled"))))
        (should (gethash (cons (toko-queue--file) id) toko-queue--timers))))))

(ert-deftest toko-queue-test-held-no ()
  "After a restart, no to the question removes the sends with Skip all."
  (toko-queue-test--with-agent
    (pcase-let ((`(,prompts ,messages) (toko-queue-test--held buf q '("--dangerously-skip-permissions") nil)))
      (should (= (length prompts) 1))
      (should (member "toko: 2 sends with Skip all removed" messages))
      (should-not (cl-find-if (lambda (m) (string-match-p "resumed" m)) messages))
      (should-not (toko-agent-runs))
      (should-not (toko--select "SELECT 1 FROM queued"))
      (should-not (toko--select "SELECT 1 FROM scheduled"))
      (should-not (cl-loop for key being the hash-keys of toko-queue--timers
                           thereis (equal (car key) (toko-queue--file)))))))

(ert-deftest toko-queue-test-held-none ()
  "After a restart, sends without a dangerous preset resume with no question."
  (toko-queue-test--with-agent
    (pcase-let ((`(,prompts ,messages) (toko-queue-test--held buf q '("--effort" "high") t)))
      (should-not prompts)
      (should (member "toko: 1 queued send resumed" messages))
      (let ((id (caar (toko--select "SELECT id FROM scheduled"))))
        (should (gethash (cons (toko-queue--file) id) toko-queue--timers))))))

(provide 'toko-queue-test)
;;; toko-queue-test.el ends here
