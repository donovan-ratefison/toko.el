;;; toko-queue.el --- Send later, running sends and notifications  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; The queue of each agent is in toko-agent.el.  This file adds:
;;
;; - `toko-queue-resume': the queued sends of the table queued come back
;;   when the database opens, so a restart of Emacs keeps them.
;; - `toko-send-later': a send at a later time.  The table scheduled
;;   keeps it, so it survives a restart of Emacs.  A timer starts it,
;;   and the send goes through the queue of its agent.  The card shows
;;   the label "later TIME" after its tags.  `toko-scheduled' lists the
;;   scheduled sends.
;; - `toko-agent-mode-line-mode': the number of running and queued
;;   sends in the mode line.  `toko-runs' lists them.
;; - A desktop notification when an answer comes or a run fails, as
;;   `toko-agent-notify' says.

;;; Code:

(require 'cl-lib)
(require 'tabulated-list)
(require 'toko)
(require 'toko-agent)
(require 'toko-capture)

(declare-function toko-stack-send-from "toko-stack" (cards fn))
(declare-function toko-send-dialog "toko-ui" (node &optional later))
(declare-function notifications-notify "notifications" (&rest params))

;;; Send later

(defvar toko-queue--timers (make-hash-table :test #'equal)
  "Hash table from (DATABASE-FILE . ID) to the timer of a scheduled send.")

(defun toko-queue--file ()
  "Return the file name of the database of `toko-directory'."
  (expand-file-name "toko.db" toko-directory))

(defun toko-queue--label (at)
  "Return the label of a send at the float time AT: \"later 18:00\".
A send on another day also shows the date."
  (format-time-string (if (equal (format-time-string "%F" at) (format-time-string "%F"))
                          "later %H:%M" "later %F %H:%M")
                      at))

(defun toko-queue--show-labels (card)
  "Show the labels of the scheduled sends of CARD on all boards."
  (let ((labels (mapcar (lambda (row) (toko-queue--label (car row)))
                        (toko--select "SELECT at FROM scheduled WHERE card = ? ORDER BY at"
                                      (list card)))))
    (if labels
        (puthash card labels toko--card-labels)
      (remhash card toko--card-labels))
    (toko--show-card card)))

(defun toko-queue--arm (id at)
  "Start the timer of the scheduled send ID at the float time AT.
A time in the past starts the send at once.  The timers run in the
order of their times."
  (let ((key (cons (toko-queue--file) id)))
    (when-let* ((old (gethash key toko-queue--timers)))
      (cancel-timer old))
    (puthash key (run-at-time (seconds-to-time at) nil #'toko-queue--due (car key) id)
             toko-queue--timers)))

(defun toko-queue--waiting ()
  "Return the rows of the table queued of the sends that wait in memory."
  (mapcar (lambda (r) (plist-get (toko-agent--queued-run (car r) (cdr r)) :row))
          toko-agent--queue))

(defun toko-queue--held ()
  "Return the saved sends of the last session with a dangerous preset.
Each one is (TABLE ID ARGS LABEL): TABLE is \"queued\" or \"scheduled\",
ARGS and LABEL are the arguments and the label of the preset (see
`toko-agent--danger').  The sends of this session (a queued send in
memory, a scheduled send with a timer) are not in the list: the user
accepted them."
  (let ((file (toko-queue--file))
        (waiting (toko-queue--waiting)))
    (cl-loop
     for table in '("queued" "scheduled")
     nconc (cl-loop
            for (id agent extra) in (toko--select (format "SELECT id, agent, extra FROM %s ORDER BY id"
                                                          table))
            for kind = (plist-get (ignore-errors (toko-agent--def agent)) :kind)
            for args = (and kind
                            (not (if (equal table "queued") (memql id waiting)
                                   (gethash (cons file id) toko-queue--timers)))
                            (toko-agent--danger kind (toko-agent--unjson extra)))
            when args
            collect (list table id args
                          (car (cl-find args (toko-agent--presets kind) :key #'cadr :test #'equal)))))))

(defun toko-queue--ask-held (held)
  "Ask once if the dangerous sends HELD of the last session can run.
HELD is a list of `toko-queue--held'.  Yes: arm the scheduled sends of
HELD; the queued ones resume.  No: remove the sends of HELD."
  (let ((n (length held)))
    (if (yes-or-no-p (format "%d %s from the last session use %s. Keep them? "
                             n (if (= n 1) "send" "sends")
                             (string-join (delete-dups (mapcar (lambda (h) (string-join (nth 2 h) " "))
                                                               held))
                                          ", ")))
        (pcase-dolist (`(,table ,id) held)
          (when (equal table "scheduled")
            (toko-queue--arm id (caar (toko--select "SELECT at FROM scheduled WHERE id = ?"
                                                    (list id))))))
      (pcase-dolist (`(,table ,id) held)
        (let ((card (caar (toko--select (format "SELECT card FROM %s WHERE id = ?" table) (list id)))))
          (toko--exec (format "DELETE FROM %s WHERE id = ?" table) (list id))
          (toko-queue--show-labels card)))
      (toko-queue--scheduled-changed)
      (message "toko: %d %s with %s removed" n (if (= n 1) "send" "sends")
               (string-join (delete-dups (mapcar (lambda (h) (nth 3 h)) held)) " or ")))))

(defun toko-scheduled-restore ()
  "Start the timers of the scheduled sends of the open database.
A send whose time passed while Emacs was closed starts at once.  Then
the queued sends of the table queued come back (`toko-queue-resume').
A saved send of the last session with a dangerous preset waits: the
resume asks first (`toko-queue--ask-held').  The database calls this
function each time it opens."
  (let ((held (toko-queue--held)))
    (when (or held (toko--select "SELECT 1 FROM queued LIMIT 1"))
      ;; Not inside the open of the database: the sends open board buffers.
      (run-at-time 0 nil #'toko-queue-resume (toko-queue--file) held))
    (clrhash toko--card-labels)
    (pcase-dolist (`(,id ,card ,at) (toko--select "SELECT id, card, at FROM scheduled ORDER BY at"))
      (unless (cl-find-if (lambda (h) (and (equal (car h) "scheduled") (eql (cadr h) id))) held)
        (toko-queue--arm id at))
      (push (toko-queue--label at) (gethash card toko--card-labels))))
  (maphash (lambda (card labels) (puthash card (nreverse labels) toko--card-labels))
           toko--card-labels))

;;;###autoload
(defun toko-send-later (node agent time &optional context clear model extra)
  "Send the card of NODE to AGENT at TIME, a float time.
NODE can also be a list of 2 or more card nodes: see `toko-agent-send'.
CONTEXT, CLEAR, MODEL and EXTRA are the options of `toko-agent-send'.  The
table scheduled keeps the send until it starts.  At TIME the send goes
through the queue of AGENT.  Return the ID of the scheduled send.
AGENT nil shows the Send dialog of NODE with the field Send at
\(`toko-send-dialog') in place of a send.  Interactively, use the
selected card, or the selected cards, and show that dialog."
  (interactive (list (toko-agent--selection) nil nil))
  (if agent
      (toko-agent-send node agent :when time :model model :context context :clear clear :extra extra)
    (toko-send-dialog node t)))

(defun toko-queue-schedule (card agent time model context clear &optional extra cards)
  "Save the send of CARD to AGENT at TIME in the table scheduled.
MODEL, CONTEXT, CLEAR and EXTRA are the options of the send.  CARDS
non-nil is the list of the cards of a send of several cards, CARD
first.  EXTRA and CARDS are saved as JSON lists.  Use
`toko-agent-send': it checks the agent and asks first.  Return the ID
of the scheduled send."
  (toko--exec "INSERT INTO scheduled (card, board, agent, model, context, clear, at, extra, cards)
               VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)"
              (list card toko--board agent model (symbol-name (or context 'card)) (if clear 1 0)
                    (float time) (toko-agent--json extra) (toko-agent--json cards)))
  (let ((id (caar (toko--select "SELECT last_insert_rowid()"))))
    (toko-queue--arm id time)
    (toko-queue--show-labels card)
    (toko-queue--scheduled-changed)
    (message "%s gets \"%s\" at %s" agent (plist-get (toko-card card) :title)
             (format-time-string "%F %H:%M" time))
    id))

(defun toko-queue--start (card board agent model context clear extra cards)
  "Start a saved send of CARD on BOARD to AGENT, through the queue of AGENT.
MODEL, CONTEXT, CLEAR, EXTRA and CARDS are the values of a row of the
table scheduled or queued.  The send opens its board buffer without a
window.  A card that a stack hides sends from the stack (see
`toko-stack-send-from').  The user accepted the send before: it does
not ask again.  Return the ID of the live node, or nil when the send
does not start: then it shows as a failed run on its board
\(`toko-agent--start-failed'), or a message says it when its card is
not on its board."
  (let ((options (list :model model :context (intern context) :clear (eql clear 1)
                       :extra (toko-agent--unjson extra) :cards (toko-agent--unjson cards))))
    (condition-case err
        (with-current-buffer (toko-board-buffer board)
          (toko-stack-send-from
           (or (toko-agent--unjson cards) card)
           (lambda (nodes)
             (apply #'toko-agent--start (car (ensure-list nodes)) agent :asked t options))))
      (error
       (if-let* ((buf (toko--board-buffer board))
                 (node (with-current-buffer buf (toko--card-node card))))
           (with-current-buffer buf
             (toko-agent--start-failed (cl-list* :agent agent :question (rary-node-id node) :card card
                                                 :time (float-time) options)
                                       (error-message-string err)))
         (message "toko: the send to %s did not start: %s" agent (error-message-string err)))
       nil))))

(defun toko-queue--due (file id)
  "Start the scheduled send ID of the database FILE.
Do nothing when FILE is not the database of `toko-directory'.  The
sends with the same time or an earlier one start too, in the order of
their times and IDs: timers with the same time do not run in their
order.  Each send goes through the queue of its agent (see
`toko-queue--start').  A send leaves the table scheduled after its
start, or after it fails to start."
  (remhash (cons file id) toko-queue--timers)
  (when (equal file (toko-queue--file))
    (pcase-dolist (`(,row ,card ,board ,agent ,model ,context ,clear ,extra ,cards)
                   (toko--select "SELECT id, card, board, agent, model, context, clear, extra, cards
                                    FROM scheduled
                                   WHERE at <= (SELECT at FROM scheduled WHERE id = ?)
                                   ORDER BY at, id" (list id)))
      (toko-queue--start card board agent model context clear extra cards)
      (toko--exec "DELETE FROM scheduled WHERE id = ?" (list row))
      (toko-queue--show-labels card)
      (toko-queue--scheduled-changed))))

(defun toko-queue-resume (file &optional held)
  "Bring back the queued sends of the table queued of the database FILE.
Do nothing when FILE is not the database of `toko-directory'.  HELD is
the list of the dangerous sends of the last session
\(`toko-queue--held'): one question first keeps or removes them all.
The sends come back in their order: each one opens its board buffer
without a window and goes through the queue of its agent, so the first
send of each agent starts.  A send whose card is not on its board goes,
with a message.  The database calls this function when it opens."
  (when (equal file (toko-queue--file))
    (when held
      (toko-queue--ask-held held))
    (let ((n 0)
          ;; The database can open again in the same session: the sends
          ;; that still wait in memory do not come twice.
          (waiting (toko-queue--waiting)))
      (pcase-dolist (`(,id ,card ,board ,agent ,model ,context ,clear ,extra ,cards)
                     (toko--select "SELECT id, card, board, agent, model, context, clear, extra, cards
                                      FROM queued ORDER BY id"))
        (unless (memql id waiting)
          (when (toko-queue--start card board agent model context clear extra cards)
            (cl-incf n))
          ;; The send has a new row when it waits again.
          (toko--exec "DELETE FROM queued WHERE id = ?" (list id))))
      (when (> n 0)
        (message "toko: %d queued %s resumed" n (if (= n 1) "send" "sends"))))))

(defun toko-queue-cancel (id)
  "Cancel the scheduled send ID."
  (let ((card (caar (toko--select "SELECT card FROM scheduled WHERE id = ?" (list id))))
        (key (cons (toko-queue--file) id)))
    (when-let* ((timer (gethash key toko-queue--timers)))
      (cancel-timer timer)
      (remhash key toko-queue--timers))
    (toko--exec "DELETE FROM scheduled WHERE id = ?" (list id))
    (when card
      (toko-queue--show-labels card))
    (toko-queue--scheduled-changed)))

;;; The list of the scheduled sends

(defun toko-queue--scheduled-changed ()
  "Show the new state in the buffer of `toko-scheduled'."
  (when-let* ((buf (get-buffer "*toko scheduled*")))
    (with-current-buffer buf
      (toko-scheduled-refresh))))

(defvar-keymap toko-scheduled-mode-map
  :parent tabulated-list-mode-map
  "RET" #'toko-scheduled-show
  "k" #'toko-scheduled-cancel
  "g" #'toko-scheduled-refresh)

(define-derived-mode toko-scheduled-mode tabulated-list-mode "Scheduled"
  "Major mode of the list of the scheduled sends.

\\{toko-scheduled-mode-map}"
  (setq tabulated-list-format [("Card" 40 nil) ("Agent" 12 nil) ("Time" 17 t) ("Board" 20 nil)]
        tabulated-list-padding 1
        tabulated-list-use-header-line nil
        header-line-format
        (concat " " (toko-capture--button "Show" #'toko-scheduled-show "Show the card on its board (RET)")
                " " (toko-capture--button "Cancel" #'toko-scheduled-cancel "Cancel the send at point (k)")
                " " (toko-capture--button "Refresh" #'toko-scheduled-refresh "Read the list again (g)")
                " " (toko-capture--button "Quit" #'quit-window "Quit the window (q)")))
  (tabulated-list-init-header))

(defun toko-scheduled-refresh ()
  "Read the scheduled sends again."
  (interactive)
  (setq tabulated-list-entries
        (mapcar (lambda (row)
                  (pcase-let ((`(,id ,title ,agent ,at ,board) row))
                    (list id (vector (if (string-empty-p title) "(no title)" title) agent
                                     (format-time-string "%F %H:%M" at) board))))
                (toko--select "SELECT s.id, c.title, s.agent, s.at, b.name FROM scheduled s
                                 JOIN cards c ON c.id = s.card JOIN boards b ON b.id = s.board
                                 ORDER BY s.at")))
  (tabulated-list-print t))

;;;###autoload
(defun toko-scheduled ()
  "Show the list of the scheduled sends."
  (interactive)
  (with-current-buffer (get-buffer-create "*toko scheduled*")
    (toko-scheduled-mode)
    (toko-scheduled-refresh)
    (pop-to-buffer (current-buffer))))

(defun toko-scheduled--id ()
  "Return the ID of the scheduled send at point, or signal a `user-error'."
  (or (tabulated-list-get-id) (user-error "No scheduled send on this line")))

(defun toko-scheduled-show ()
  "Show the card of the scheduled send at point on its board."
  (interactive)
  (pcase-let ((`(,card ,board) (car (toko--select "SELECT card, board FROM scheduled WHERE id = ?"
                                                  (list (toko-scheduled--id))))))
    (with-current-buffer (toko-open-board board)
      (toko-place-card card))))

(defun toko-scheduled-cancel ()
  "Cancel the scheduled send at point, after a confirmation."
  (interactive)
  (let ((id (toko-scheduled--id)))
    (when (yes-or-no-p (format "Cancel the send of \"%s\"? "
                               (aref (tabulated-list-get-entry) 0)))
      (toko-queue-cancel id))))

;;; Running sends in the mode line

(defvar toko-queue--mode-line ""
  "The text of `toko-agent-mode-line-mode'.")
(put 'toko-queue--mode-line 'risky-local-variable t)

(defun toko-queue--title (card)
  "Return the title of CARD for a list."
  (let ((title (plist-get (toko-card card) :title)))
    (if (string-empty-p (or title "")) "(no title)" title)))

(defun toko-queue-mode-line-text (runs)
  "Return the mode line text of the RUNS of `toko-agent-runs'.
For example \"toko: 2 running, 3 queued\".  A count of zero does not
show; no run gives \"\"."
  (let* ((queued (cl-count-if (lambda (r) (plist-get r :queued)) runs))
         (running (- (length runs) queued))
         (parts (delq nil (list (and (> running 0) (format "%d running" running))
                                (and (> queued 0) (format "%d queued" queued))))))
    (if parts (concat "toko: " (string-join parts ", ")) "")))

(defun toko-queue--update-mode-line ()
  "Show the running and the queued sends in the mode line.
This is in `toko-agent-runs-changed-hook'."
  (let* ((runs (toko-agent-runs))
         (text (toko-queue-mode-line-text runs)))
    (setq toko-queue--mode-line
          (if (string-empty-p text) ""
            (propertize (concat " " text " ")
                        'help-echo (concat (mapconcat (lambda (r)
                                                        (format "%s: %s (%s)" (plist-get r :agent)
                                                                (toko-queue--title (plist-get r :card))
                                                                (toko-queue--state r)))
                                                      runs "\n")
                                           "\nmouse-1: show the list")
                        'mouse-face 'mode-line-highlight
                        'local-map (make-mode-line-mouse-map 'mouse-1 #'toko-runs))))
    (force-mode-line-update t)))

(define-minor-mode toko-agent-mode-line-mode
  "Show the number of running and queued sends to agents in the mode line.
The text shows only while a send runs or waits, for example \"toko: 1
running, 2 queued\".  A click on it shows `toko-runs'."
  :global t
  :init-value t
  :group 'toko
  (setq global-mode-string (remove 'toko-queue--mode-line (or global-mode-string '(""))))
  (when toko-agent-mode-line-mode
    (setq global-mode-string (append global-mode-string '(toko-queue--mode-line)))))

(add-hook 'toko-agent-runs-changed-hook #'toko-queue--update-mode-line)

;;; The list of the running sends

(defun toko-queue--state (run)
  "Return the state of RUN of `toko-agent-runs': \"running\" or \"queued N\"."
  (if (plist-get run :queued) (format "queued %d" (plist-get run :queued)) "running"))

(defun toko-queue--duration (seconds)
  "Return SECONDS as \"M:SS\"."
  (let ((s (truncate seconds)))
    (format "%d:%02d" (/ s 60) (% s 60))))

(defvar-keymap toko-runs-mode-map
  :parent tabulated-list-mode-map
  "RET" #'toko-runs-show
  "k" #'toko-runs-stop
  "g" #'toko-runs-refresh)

(define-derived-mode toko-runs-mode tabulated-list-mode "Runs"
  "Major mode of the list of the running and the queued sends.
The list shows the new state when a run starts or ends.

\\{toko-runs-mode-map}"
  (setq tabulated-list-format [("Agent" 12 nil) ("Card" 40 nil) ("State" 10 nil) ("Time" 8 nil)
                               ("Arguments" 0 nil)]
        tabulated-list-padding 1
        tabulated-list-use-header-line nil
        header-line-format
        (concat " " (toko-capture--button "Show" #'toko-runs-show "Show the live node on its board (RET)")
                " " (toko-capture--button "Stop" #'toko-runs-stop "Stop the send at point (k)")
                " " (toko-capture--button "Refresh" #'toko-runs-refresh "Read the list again (g)")
                " " (toko-capture--button "Quit" #'quit-window "Quit the window (q)")))
  (tabulated-list-init-header))

(defun toko-runs-refresh ()
  "Read the running and the queued sends again.
The time is the time since the start, or since the queue time."
  (interactive)
  (setq tabulated-list-entries
        (mapcar (lambda (r)
                  (list (cons (plist-get r :board) (plist-get r :live))
                        (vector (plist-get r :agent) (toko-queue--title (plist-get r :card))
                                (toko-queue--state r)
                                (toko-queue--duration (- (float-time) (plist-get r :time)))
                                (combine-and-quote-strings (plist-get r :extra)))))
                (toko-agent-runs)))
  (tabulated-list-print t))

(defun toko-queue--runs-changed ()
  "Show the new state in the buffer of `toko-runs'.
This is in `toko-agent-runs-changed-hook'."
  (when-let* ((buf (get-buffer "*toko runs*")))
    (with-current-buffer buf
      (toko-runs-refresh))))

(add-hook 'toko-agent-runs-changed-hook #'toko-queue--runs-changed)

;;;###autoload
(defun toko-runs ()
  "Show the list of the running and the queued sends."
  (interactive)
  (with-current-buffer (get-buffer-create "*toko runs*")
    (toko-runs-mode)
    (toko-runs-refresh)
    (pop-to-buffer (current-buffer))))

(defun toko-runs--id ()
  "Return (BOARD . LIVE) of the send at point, or signal a `user-error'."
  (let ((id (or (tabulated-list-get-id) (user-error "No send on this line"))))
    (unless (and (buffer-live-p (car id))
                 (gethash (cdr id) (buffer-local-value 'toko-agent--runs (car id))))
      (user-error "This send ended; press g"))
    id))

(defun toko-runs-show ()
  "Show the live node of the send at point on its board."
  (interactive)
  (pcase-let ((`(,board . ,live) (toko-runs--id)))
    (pop-to-buffer-same-window board)
    (rary-select (list live))
    (rary-reveal-node live)))

(defun toko-runs-stop ()
  "Stop the send at point.  For a running send, ask first."
  (interactive)
  (pcase-let ((`(,board . ,live) (toko-runs--id)))
    (when (or (string-prefix-p "queued" (aref (tabulated-list-get-entry) 2))
              (yes-or-no-p (format "Stop the run of %s on \"%s\"? "
                                   (aref (tabulated-list-get-entry) 0)
                                   (aref (tabulated-list-get-entry) 1))))
      (with-current-buffer board
        (toko-agent-stop live)))))

;;; Notifications

(defcustom toko-agent-notify (if noninteractive 'never 'hidden)
  "When to show a desktop notification for an answer or a failure.
`hidden': when no focused frame shows the board of the run.
`always': at each answer and failure.  `never': no notification.
A message shows in all cases.  In batch mode the default is `never'."
  :type '(choice (const hidden) (const always) (const never))
  :group 'toko)

(defun toko-queue--notify-p ()
  "Return non-nil when the run of the current board needs a notification."
  (pcase toko-agent-notify
    ('always t)
    ('never nil)
    (_ (not (cl-some (lambda (w) (frame-focus-state (window-frame w)))
                     (get-buffer-window-list (current-buffer) nil 'visible))))))

(defun toko-queue--notify (title question card)
  "Show a notification with TITLE and the title of the QUESTION card.
Its action Show opens the current board and shows CARD there.  Without
D-Bus, or on an error, show a message."
  (when (toko-queue--notify-p)
    (let ((board toko--board)
          (body (toko-queue--title question)))
      (unless (ignore-errors
                (when (featurep 'dbusbind)
                  (require 'notifications)
                  (notifications-notify
                   :title title :body body :app-name "toko"
                   :actions '("show" "Show")
                   :on-action (lambda (_id key)
                                (when (equal key "show")
                                  (with-current-buffer (toko-open-board board)
                                    (toko-place-card card)))))
                  t))
        (message "%s: %s" title body)))))

(defun toko-queue--answered (question answer)
  "Notify that the ANSWER of QUESTION came.
This is in `toko-agent-answer-functions'."
  (toko-queue--notify (format "%s answered" (plist-get (toko-thread-row answer) :agent))
                      question answer))

(defun toko-queue--failed (question agent error)
  "Notify that the run of AGENT on QUESTION failed with ERROR.
A stop is not a failure.  This is in `toko-agent-fail-functions'."
  (unless (equal error "the run was stopped")
    (toko-queue--notify (format "%s failed" agent) question question)))

(add-hook 'toko-agent-answer-functions #'toko-queue--answered)
(add-hook 'toko-agent-fail-functions #'toko-queue--failed)

(when toko-agent-mode-line-mode
  (toko-agent-mode-line-mode 1))

(provide 'toko-queue)
;;; toko-queue.el ends here
