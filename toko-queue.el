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
;; - The inbox (`toko-tasks--items'): the answers and failures that
;;   came while no frame with the focus showed their board, and the due
;;   reminders of toko-remind.el.  A selection of the card, or
;;   `toko-tasks-open', removes an item.
;; - `toko-tasks' (i on a board): a panel with the running sends, the
;;   planned sends (`toko-queue-planned': queued and scheduled) and the
;;   inbox.  A planned send can change there: edit its choices, send it
;;   now, move it in its queue or cancel it.  The first toolbar button of
;;   each board shows while a send runs, waits or is scheduled, or while
;;   the inbox has items.  `toko-tasks-next' (J) opens the oldest item.
;; - `toko-agent-mode-line-mode': the number of running, queued and
;;   scheduled sends and of items in the mode line, with a spinner while a send
;;   runs.  `toko-runs' lists the sends, then the items.
;; - A toast on the board of the run, or on the board of the selected
;;   window, and a desktop notification when an answer comes or a run
;;   fails, as `toko-agent-notify' says.

;;; Code:

(require 'cl-lib)
(require 'tabulated-list)
(require 'toko)
(require 'toko-agent)
(require 'toko-capture)

(declare-function toko-stack-send-from "toko-stack" (cards fn))
(declare-function toko-send-dialog "toko-ui" (node &optional later planned))
(declare-function notifications-notify "notifications" (&rest params))
(declare-function toko-remind--due "toko-remind" (file card &optional quiet))

;;; Send later

(defvar toko-queue--timers (make-hash-table :test #'equal)
  "Hash table from (DATABASE-FILE . ID) to the timer of a scheduled send.")

(defun toko-queue--file ()
  "Return the file name of the database of `toko-directory'."
  (expand-file-name "toko.db" toko-directory))

(defun toko-queue--label (at &optional word)
  "Return the label of a send at the float time AT: \"later 18:00\".
WORD, for example \"remind\", replaces \"later\".  A time on another day
also shows the date."
  (format-time-string (concat (or word "later")
                              (if (equal (format-time-string "%F" at) (format-time-string "%F"))
                                  " %H:%M" " %F %H:%M"))
                      at))

(defun toko-queue--labels (card)
  "Return the labels of CARD: its queued and scheduled sends, then its reminder.
A queued send shows \"when idle #2\" (its place in the queue of its
agent).  A reminder shows \"remind 18:00\", and \"reminder due\" after
its time \(toko-remind.el)."
  (append (cl-loop for r in (toko-agent-runs)
                   when (and (plist-get r :queued) (equal (plist-get r :card) card))
                   collect (format "when idle #%d" (plist-get r :queued)))
          (mapcar (lambda (row) (toko-queue--label (car row)))
                  (toko--select "SELECT at FROM scheduled WHERE card = ? ORDER BY at" (list card)))
          (mapcar (lambda (row) (if (<= (car row) (float-time)) "reminder due"
                                  (toko-queue--label (car row) "remind")))
                  (toko--select "SELECT at FROM reminders WHERE card = ?" (list card)))))

(defun toko-queue--show-labels (card)
  "Show the labels of CARD (`toko-queue--labels') on all boards."
  (if-let* ((labels (toko-queue--labels card)))
      (puthash card labels toko--card-labels)
    (remhash card toko--card-labels))
  (toko--show-card card))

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
Each one is (TABLE ID ARGS LABEL): ARGS and LABEL are the ones of the
preset.  The sends of this session are not in the list: the user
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
function each time it opens.  Then the mode line shows the scheduled
sends."
  (let ((held (toko-queue--held)))
    (when (or held (toko--select "SELECT 1 FROM queued LIMIT 1"))
      ;; Not inside the open of the database: the sends open board buffers.
      (run-at-time 0 nil #'toko-queue-resume (toko-queue--file) held))
    (pcase-dolist (`(,id ,at) (toko--select "SELECT id, at FROM scheduled ORDER BY at"))
      (unless (cl-find-if (lambda (h) (and (equal (car h) "scheduled") (eql (cadr h) id))) held)
        (toko-queue--arm id at))))
  ;; The labels of the scheduled sends and of the reminders.
  (clrhash toko--card-labels)
  (pcase-dolist (`(,card) (toko--select "SELECT card FROM scheduled UNION SELECT card FROM reminders"))
    (puthash card (toko-queue--labels card) toko--card-labels))
  ;; The mode line counts the scheduled sends.
  (toko-queue--update-mode-line))

;;;###autoload
(defun toko-send-later (node agent time &optional context clear model extra)
  "Send the card of NODE to AGENT at TIME, a float time.
NODE can also be a list of 2 or more card nodes: see `toko-agent-send'.
CONTEXT, CLEAR, MODEL and EXTRA are the options of `toko-agent-send'.  The
table scheduled keeps the send until it starts.  At TIME the send goes
through the queue of AGENT.  Return the ID of the scheduled send.
AGENT nil shows the Send dialog of NODE and the time picker
\(`toko-send-dialog', `toko-ui-read-time') in place of a send.
Interactively, use the selected card, or the selected cards, and show
that dialog."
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
    (let ((buf (current-buffer)))
      (toko--tell (format "Scheduled: %s gets \"%s\" %s" agent (toko-queue--title card)
                          (toko-queue--when (list :at (float time))))
                  :action "Change" :hint (toko--key 'toko-tasks) :timeout 8
                  :callback (lambda ()
                              (when (buffer-live-p buf)
                                (with-current-buffer buf
                                  (toko-tasks (cons 'scheduled id)))))))
    id))

(defun toko-queue--start (card board agent model context clear extra cards)
  "Start a saved send of CARD on BOARD to AGENT, through the queue of AGENT.
The other arguments are the values of a row of the table scheduled or
queued.  The send does not ask again.  Return the ID of the live node,
or nil when the send does not start: then it shows as a failed run, or
a message says it."
  (let ((run (list :agent agent :card card :model model :context (intern context) :clear (eql clear 1)
                   :extra (toko-agent--unjson extra) :cards (toko-agent--unjson cards))))
    (condition-case err
        (with-current-buffer (toko-board-buffer board)
          (toko-agent--resend run :asked t))
      (error
       (if-let* ((buf (toko--board-buffer board))
                 (node (with-current-buffer buf (toko--card-node card))))
           (with-current-buffer buf
             (toko-agent--start-failed (cl-list* :question (rary-node-id node) :time (float-time) run)
                                       (error-message-string err)))
         (message "toko: the send to %s did not start: %s" agent (error-message-string err)))
       nil))))

(defun toko-queue--due (file id)
  "Start the scheduled send ID of the database FILE, and the earlier ones.
Timers with the same time do not run in their order."
  (remhash (cons file id) toko-queue--timers)
  (when (equal file (toko-queue--file))
    (pcase-dolist (`(,row) (toko--select "SELECT id FROM scheduled
                                          WHERE at <= (SELECT at FROM scheduled WHERE id = ?)
                                          ORDER BY at, id" (list id)))
      (toko-queue-send-now row))))

(defun toko-queue-send-now (id)
  "Start the scheduled send ID now, through the queue of its agent.
The send leaves the table scheduled after its start, or after it fails
to start."
  (pcase-let ((`(,card ,board ,agent ,model ,context ,clear ,extra ,cards)
               (car (toko--select "SELECT card, board, agent, model, context, clear, extra, cards
                                     FROM scheduled WHERE id = ?" (list id)))))
    (when card
      (toko-queue--start card board agent model context clear extra cards)
      (toko-queue-cancel id))))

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
                                      FROM queued ORDER BY place, id"))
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
  "Show the new state in the buffer of `toko-scheduled' and in the Tasks panels."
  (when-let* ((buf (get-buffer "*toko scheduled*")))
    (with-current-buffer buf
      (toko-scheduled-refresh)))
  (toko-tasks--changed))

(defvar-keymap toko-scheduled-mode-map
  :parent tabulated-list-mode-map
  "RET" #'toko-scheduled-show
  "N" #'toko-scheduled-send-now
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
                " " (toko-capture--button "Send now" #'toko-scheduled-send-now
                                          "Start the send at point now, through the queue of its agent (N)")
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
                    (list id (vector (if (string-empty-p title) "(no title)" title) (toko-agent-display-name agent)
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

(defun toko-scheduled-send-now ()
  "Start the scheduled send at point now (`toko-queue-send-now')."
  (interactive)
  (toko-queue-send-now (toko-scheduled--id)))

(defun toko-scheduled-cancel ()
  "Cancel the scheduled send at point, after a confirmation."
  (interactive)
  (let ((id (toko-scheduled--id)))
    (when (yes-or-no-p (format "Cancel the send of \"%s\"? "
                               (aref (tabulated-list-get-entry) 0)))
      (toko-queue-cancel id))))

;;; Inbox

(defvar toko-tasks--items nil
  "The inbox: the answers, failures and reminders that wait for the user.
A list of plists, the newest first: (:kind KIND :board BOARD :card CARD
:title TITLE :agent AGENT :time TIME :ack FUNCTION).  KIND is `answer',
`failed', `needs-you' or `reminder'.  CARD is the card to show: the
answer card, the question card of a failure or of an agent that needs
you, or the card of a reminder.  TITLE is the title of the question
card, or of the card of a reminder.  ACK, a function or nil, runs with
no argument when the item goes.  An item `needs-you' (a herdr-core
agent that waits for an answer, toko-herdr-agent.el) also has :live,
its live node.")

(defun toko-tasks-add (item)
  "Add ITEM to the inbox, in place of an item with the same kind and card."
  (setq toko-tasks--items
        (cons item (cl-remove-if (lambda (i) (and (eq (plist-get i :kind) (plist-get item :kind))
                                                  (equal (plist-get i :card) (plist-get item :card))))
                                 toko-tasks--items)))
  (toko-tasks--changed))

(defun toko-tasks-ack (item)
  "Remove ITEM from the inbox and call its :ack function."
  (when (memq item toko-tasks--items)
    (setq toko-tasks--items (delq item toko-tasks--items))
    (when-let* ((ack (plist-get item :ack)))
      (funcall ack))
    (toko-tasks--changed)))

(defun toko-tasks-ack-all ()
  "Remove all items from the inbox."
  (interactive)
  (mapc #'toko-tasks-ack toko-tasks--items))

(defun toko-tasks--failed-live (card)
  "Return the red live node of a failed run of CARD on this board, or nil."
  (and toko-agent--runs
       (cl-loop for live being the hash-keys of toko-agent--runs using (hash-values run)
                when (and (equal (plist-get run :card) card) (not (plist-get run :queued))
                          (not (process-live-p (plist-get run :process))) (rary-node live))
                return live)))

(defun toko-tasks-open (item)
  "Show the card of the inbox ITEM on its board, then remove ITEM.
For a failure, show the red live node of the run when it is still on
the board, else the question card.  For an agent that needs you, select
its live node."
  (with-current-buffer (toko-open-board (plist-get item :board))
    (if-let* ((live (pcase (plist-get item :kind)
                      ('failed (toko-tasks--failed-live (plist-get item :card)))
                      ('needs-you (plist-get item :live))))
              ((rary-node live)))
        (progn (rary-select (list live))
               (rary-reveal-node live))
      (toko-place-card (plist-get item :card))))
  (toko-tasks-ack item))

;;;###autoload
(defun toko-tasks-next ()
  "Open the oldest answer, failure or reminder of the inbox (`toko-tasks-open')."
  (interactive)
  (if-let* ((item (car (last toko-tasks--items))))
      (toko-tasks-open item)
    (message "No answer or reminder waits.")))

(defun toko-tasks--selected ()
  "Remove the items of this board whose card is selected.
This is in `rary-selection-changed-hook' of each board."
  (when toko-tasks--items
    (let ((cards (mapcar (lambda (id) (toko--node-card (rary-node id))) (rary-selected-nodes))))
      (dolist (item toko-tasks--items)
        (when (and (eql (plist-get item :board) toko--board)
                   (member (plist-get item :card) cards))
          (toko-tasks-ack item))))))

(defun toko-tasks--prune ()
  "Remove the items of the deleted cards and boards.
The reminder of a card that stays goes to another board: the reminder
belongs to the card, not to the deleted board.  This is in
`toko-cards-changed-hook'."
  (dolist (item toko-tasks--items)
    (cond ((not (toko-card (plist-get item :card))) (toko-tasks-ack item))
          ((toko-board-name (plist-get item :board)))
          ((eq (plist-get item :kind) 'reminder)
           (setq toko-tasks--items (delq item toko-tasks--items))
           (toko-remind--due (toko-queue--file) (plist-get item :card) t)
           (toko-tasks--changed))
          (t (toko-tasks-ack item)))))

(add-hook 'toko-cards-changed-hook #'toko-tasks--prune)

(defun toko-tasks--seen-p (buffer)
  "Return non-nil when a window of a frame with the focus shows BUFFER."
  (cl-some (lambda (w) (frame-focus-state (window-frame w)))
           (get-buffer-window-list buffer nil 'visible)))

(defun toko-tasks--what (item)
  "Return what happened to ITEM: \"claude answered\", \"claude failed\" or \"Reminder\".
An agent that waits for an answer gives \"claude needs you\"."
  (pcase (plist-get item :kind)
    ('answer (format "%s answered" (plist-get item :agent)))
    ('failed (format "%s failed" (plist-get item :agent)))
    ('needs-you (format "%s needs you" (plist-get item :agent)))
    (_ "Reminder")))

(defun toko-tasks--tell (item)
  "Tell the new ITEM on the board of the selected window, else in the echo area.
The toast of a reminder stays until the user acts."
  (let ((buf (window-buffer)))
    (if (buffer-local-value 'toko--board buf)
        (with-current-buffer buf
          (rary-show-toast (format "%s: %s" (toko-tasks--what item) (plist-get item :title))
                           :action (if (eq (plist-get item :kind) 'needs-you) "Answer" "Show")
                           :hint (toko--key 'toko-tasks-next)
                           :timeout (unless (eq (plist-get item :kind) 'reminder) 8)
                           :callback (lambda () (toko-tasks-open item))))
      (message "%s \"%s\" on board %s. Press i on a board or M-x toko-tasks-next"
               (toko-tasks--what item) (plist-get item :title)
               (toko-board-name (plist-get item :board))))))

(defun toko-tasks--report (item text action callback)
  "Tell that a run of the current board ended.
When a frame with the focus shows the board, show a toast TEXT on it,
with the button ACTION that calls CALLBACK, and return nil.  Else add
ITEM, a plist with :kind, :card, :title and :agent, to the inbox and
tell it (`toko-tasks--tell').  Return the new item."
  (if (toko-tasks--seen-p (current-buffer))
      (ignore (rary-show-toast text :action action :callback callback))
    (let ((item (append item (list :board toko--board :time (float-time)))))
      (toko-tasks-add item)
      (toko-tasks--tell item)
      item)))

(defun toko-queue--scheduled-count ()
  "Return the number of scheduled sends of the open database, or 0.
This function does not open the database."
  (if toko--db (caar (sqlite-select toko--db "SELECT count(*) FROM scheduled")) 0))

(defun toko-tasks--summary (runs items &optional scheduled)
  "Return the counts of RUNS, of SCHEDULED sends and of the inbox ITEMS, or \"\".
SCHEDULED is a number or nil.  For example \"2 running, 1 queued,
1 scheduled, 1 answered, 1 failed, 1 reminder\".  A count of zero does
not show."
  (let* ((queued (cl-count-if (lambda (r) (plist-get r :queued)) runs))
         (kinds (mapcar (lambda (i) (plist-get i :kind)) items)))
    (string-join
     (cl-loop for (n . label) in `((,(- (length runs) queued) . "running") (,queued . "queued")
                                   (,(or scheduled 0) . "scheduled")
                                   (,(cl-count 'answer kinds) . "answered")
                                   (,(cl-count 'failed kinds) . "failed")
                                   (,(cl-count 'needs-you kinds) . "need you")
                                   (,(cl-count 'reminder kinds)))
              when (> n 0)
              collect (if label (format "%d %s" n label) (toko--count n "reminder")))
     ", ")))

(defun toko-tasks--look (runs items)
  "Return (:color HEX :spin BOOL), the look of the tasks for RUNS and ITEMS.
Red with a failure in ITEMS, else amber with an agent that needs you,
else green with an item, else amber.  :spin is t while a send of RUNS
runs or waits."
  (list :color (cond ((memq 'failed (mapcar (lambda (i) (plist-get i :kind)) items)) "#dc2626")
                     ((memq 'needs-you (mapcar (lambda (i) (plist-get i :kind)) items)) "#d97706")
                     (items "#16a34a")
                     (t "#d97706"))
        :spin (and runs t)))

(defun toko-tasks--button ()
  "Return the toolbar button of the tasks, or nil.
It shows while a send runs, waits or is scheduled, or while the inbox
has items.  Its badge is the number of running, queued and scheduled
sends, else of items.  A full ring tells that nothing runs and items
wait.  The color and the ring that turns while sends run or wait come
from `toko-tasks--look'."
  (let* ((runs (toko-agent-runs))
         (scheduled (toko-queue--scheduled-count))
         (sends (+ (length runs) scheduled))
         (n (if (> sends 0) sends (length toko-tasks--items))))
    (when (> n 0)
      (append (list :key 'toko-tasks :icon (toko--icon "inbox")
                    :badge (if (> n 9) "9+" (number-to-string n))
                    :progress (and (not runs) toko-tasks--items 1)
                    :tip (toko--tip (concat "Tasks: " (toko-tasks--summary runs toko-tasks--items
                                                                           scheduled))
                                    'toko-tasks))
              (toko-tasks--look runs toko-tasks--items)))))

;; ponytail: the label hook and the Tasks panel read all runs at each
;; change of the queue; a cache when the queues get long.
(defvar toko-queue--queued-cards nil
  "The cards that show the label of a queued send.")

(defun toko-queue--queued-labels ()
  "Show the label \"when idle #N\" on the cards of the queued sends.
A card that left the queue loses it.  This is in
`toko-agent-runs-changed-hook'."
  (let ((cards (delete-dups (cl-loop for r in (toko-agent-runs)
                                     when (plist-get r :queued) collect (plist-get r :card)))))
    (dolist (card (delete-dups (append cards toko-queue--queued-cards)))
      (unless (equal (toko-queue--labels card) (gethash card toko--card-labels))
        (toko-queue--show-labels card)))
    (setq toko-queue--queued-cards cards)))

(add-hook 'toko-agent-runs-changed-hook #'toko-queue--queued-labels)

(defun toko-tasks--changed ()
  "Show the new state of the sends and of the inbox.
Update the toolbars of the boards, the mode line, the list of
`toko-runs' and the panel of `toko-tasks'.  This is in
`toko-agent-runs-changed-hook'."
  (let ((button (toko-tasks--button)))
    ;; A board in its kill has no canvas (`rary--free'): skip it.
    (dolist (buf (cl-remove-if-not (lambda (b) (buffer-local-value 'rary--board b)) (toko--boards)))
      (with-current-buffer buf
        (let ((has (cl-find 'toko-tasks (cadr (rary-toolbar)) :key (lambda (b) (plist-get b :key)))))
          (cond ((and button has) (apply #'rary-update-toolbar-button 'toko-tasks (cddr button)))
                ((or button has) (toko--set-toolbar))))
        (when (equal (plist-get (rary-panel) :title) "Tasks")
          (rary-panel-update (toko-tasks--spec))))))
  (toko-queue--update-mode-line)
  (toko-queue--runs-changed))

(add-hook 'toko-agent-runs-changed-hook #'toko-tasks--changed)

;;; Planned sends

(defun toko-queue-planned ()
  "Return the planned sends: the queued sends, then the scheduled sends.
Each one is a plist with :key (the value of its row in the Tasks panel),
:board (the board ID), :agent, :card, :cards, :model, :context, :clear
and :extra (the options of `toko-agent-send').  A queued send also has
:queued (its place N in the queue of its agent, from 1), :buffer (its
board buffer) and :live (its live node); its :key is (queued BUFFER .
LIVE).  A scheduled send also has :id (its ID in the table scheduled)
and :at (its time); its :key is (scheduled . ID)."
  (append
   (cl-loop for r in (toko-agent-runs)
            for buf = (plist-get r :board)
            for live = (plist-get r :live)
            for run = (and (plist-get r :queued) (toko-agent--queued-run buf live))
            when run
            collect (list :key (cl-list* 'queued buf live) :queued (plist-get r :queued)
                          :buffer buf :live live :board (buffer-local-value 'toko--board buf)
                          :agent (plist-get run :agent) :card (plist-get run :card)
                          :cards (plist-get run :cards) :model (plist-get run :model)
                          :context (plist-get run :context) :clear (plist-get run :clear)
                          :extra (plist-get run :extra)))
   (cl-loop for (id card board agent model context clear extra cards at)
            in (toko--select "SELECT id, card, board, agent, model, context, clear, extra, cards, at
                                FROM scheduled ORDER BY at, id")
            collect (list :key (cons 'scheduled id) :id id :at at :board board :agent agent :card card
                          :cards (toko-agent--unjson cards) :model model :context (intern context)
                          :clear (eql clear 1) :extra (toko-agent--unjson extra)))))

(defun toko-queue--planned (key)
  "Return the planned send whose :key is KEY, or signal a `user-error'."
  (or (cl-find key (toko-queue-planned) :key (lambda (p) (plist-get p :key)) :test #'equal)
      (user-error "This send is not planned any more")))

(defun toko-queue--when (planned)
  "Return when the PLANNED send starts.
For example \"when idle #2\" (its place in the queue), \"at 23:00\"
\(today), \"at Mon 9:00\" (in the next 6 days) or \"at 14 Dec 9:00\"."
  (if-let* ((n (plist-get planned :queued)))
      (format "when idle #%d" n)
    (let ((at (plist-get planned :at))
          (system-time-locale "C"))
      (format-time-string (cond ((equal (format-time-string "%F" at) (format-time-string "%F")) "at %-H:%M")
                                ((< at (+ (float-time) (* 6 86400))) "at %a %-H:%M")
                                (t "at %-e %b %-H:%M"))
                          at))))

(defun toko-queue--where (agent board)
  "Return \"AGENT · DIRECTORY\" for a send to AGENT from board BOARD (an ID)."
  (let* ((toko--board board)
         (dir (ignore-errors (plist-get (toko-agent--def agent) :directory))))
    (if dir (format "%s · %s" agent (abbreviate-file-name dir)) (toko-agent-display-name agent))))

(defun toko-queue-edit (planned)
  "Show the Send dialog of the PLANNED send, with its choices.
Send replaces PLANNED with the new choices (`toko-queue--replace'): a
send now, at a time, or to another agent.  Cancel keeps PLANNED."
  (with-current-buffer (toko-open-board (plist-get planned :board))
    (let ((nodes (mapcar (lambda (card) (or (toko--card-node card)
                                            (user-error "A card of the send is not on the board")))
                         (or (plist-get planned :cards) (list (plist-get planned :card))))))
      (toko-send-dialog (if (cdr nodes) nodes (car nodes)) nil
                        (cl-list* :replace (lambda (new) (toko-queue--replace planned new)) planned)))))

(defun toko-queue--replace (planned new)
  "Remove the PLANNED send that the send NEW of the Send dialog replaces.
NEW is the value of `toko-agent-send'.  When NEW waits in the queue of
the agent of a queued PLANNED, it takes the place of PLANNED."
  (if-let* ((id (plist-get planned :id)))
      (toko-queue-cancel id)
    (when-let* ((buf (plist-get planned :buffer))
                (old (cl-find-if (lambda (r) (and (eq (plist-get r :board) buf)
                                                  (equal (plist-get r :live) (plist-get planned :live))))
                                 (toko-agent-runs)))
                (place (plist-get old :queued)))
      (with-current-buffer buf
        (toko-agent-stop (plist-get planned :live))
        (when (equal (plist-get (toko-agent--queued-run buf new) :agent) (plist-get planned :agent))
          (toko-agent-queue-move buf new place))))))

(defun toko-queue-edit-text (planned)
  "Open the card of the PLANNED send in its editor, on the board of the send.
The send reads the text of its cards when it starts."
  (with-current-buffer (toko-open-board (plist-get planned :board))
    (let ((card (plist-get planned :card)))
      (if (toko-stack-hiding card)
          ;; A stack opens the editor of the card that it hides.
          (toko-place-card card)
        (rary-text-edit (toko-place-card card))))))

(defun toko-queue-now (planned)
  "Send the PLANNED send now.
A scheduled send starts through the queue of its agent.  A queued send
goes to the head of its queue: it starts next, or at once when its
agent does not run."
  (if-let* ((id (plist-get planned :id)))
      (toko-queue-send-now id)
    (toko-agent-queue-move (plist-get planned :buffer) (plist-get planned :live) 1)))

(defun toko-queue-move (planned delta)
  "Move the queued PLANNED send DELTA places in its queue: -1 up, 1 down."
  (unless (plist-get planned :queued)
    (user-error "Only a send that waits in a queue moves"))
  (toko-agent-queue-move (plist-get planned :buffer) (plist-get planned :live)
                         (+ (plist-get planned :queued) delta)))

(defun toko-queue-remove (planned)
  "Cancel the PLANNED send: it leaves its queue or the table scheduled."
  (if-let* ((id (plist-get planned :id)))
      (toko-queue-cancel id)
    (with-current-buffer (plist-get planned :buffer)
      (toko-agent-stop (plist-get planned :live)))))

;;; The Tasks panel

(defvar-local toko-tasks--pick nil
  "The value of the selected row of the Tasks panel of this board, or nil.
One row at most is selected in the three sections of the panel.")

(defun toko-tasks--planned-buttons (planned pick)
  "Return the buttons item of the section Planned.
PLANNED is the list of `toko-queue-planned', PICK the selected planned
send or nil.  The buttons act on PICK."
  (let* ((n (plist-get pick :queued))
         (last (cl-count-if (lambda (p) (and (plist-get p :queued)
                                             (equal (plist-get p :agent) (plist-get pick :agent))))
                            planned)))
    `(:type buttons
      :buttons ((:key edit-text :label "Edit text" :hint "e" :disabled ,(not pick))
                (:key now :label "Send now" :hint "N" :disabled ,(or (not pick) (eql n 1)))
                (:key up :label "Up" :hint "M-↑" :bind "M-<up>" :disabled ,(not (and n (> n 1))))
                (:key down :label "Down" :hint "M-↓" :bind "M-<down>" :disabled ,(not (and n (< n last))))
                (:key remove :label "Cancel" :hint "k" :disabled ,(not pick))))))

(defun toko-tasks--spec ()
  "Return the panel spec of `toko-tasks'.
The sections are Running, Planned (`toko-queue-planned') and To see
\(the inbox); a section without rows does not show.  The selected row
is `toko-tasks--pick'."
  (let* ((planned (toko-queue-planned))
         (lists
          `(("Running" running
             ,(cl-loop for r in (toko-agent-runs)
                       unless (plist-get r :queued)
                       collect (list :value (cons (plist-get r :board) (plist-get r :live))
                                     :title (toko-queue--title (plist-get r :card)) :icon (toko--icon "send")
                                     :detail (format "%s · %s" (toko-agent-display-name (plist-get r :agent) r)
                                                     (format-seconds "running %m:%02s"
                                                                     (- (float-time) (plist-get r :time)))))))
            ("Planned" planned
             ,(mapcar (lambda (p)
                        (list :value (plist-get p :key) :title (toko-queue--title (plist-get p :card))
                              :icon (toko--icon (if (plist-get p :id) "clock" "list"))
                              :detail (toko-queue--where (plist-get p :agent) (plist-get p :board))
                              :badge (toko-queue--when p)))
                      planned))
            ("To see" items
             ,(mapcar (lambda (i)
                        (list :value i :title (plist-get i :title)
                              :icon (toko--icon (pcase (plist-get i :kind)
                                                  ('answer "reply") ('failed "marks/exclamation")
                                                  ('needs-you "marks/question")
                                                  (_ "bell")))
                              :detail (format "%s · %s" (toko-tasks--what i)
                                              (format-time-string "%H:%M" (plist-get i :time)))))
                      toko-tasks--items))))
         (in (lambda (rows) (member toko-tasks--pick (mapcar (lambda (r) (plist-get r :value)) rows))))
         (pick (and (cl-loop for (_label _key rows) in lists thereis (funcall in rows))
                    toko-tasks--pick))
         (p (cl-find pick planned :key (lambda (p) (plist-get p :key)) :test #'equal))
         (sections (cl-loop for (label key rows) in lists
                            when rows
                            collect `(:label ,label
                                      :items ((:type choice :key ,key :radio nil :rows ,rows
                                               :value ,(and (funcall in rows) pick))
                                              ,@(and (eq key 'planned)
                                                     (list (toko-tasks--planned-buttons planned p))))))))
    (setq toko-tasks--pick pick)
    (list :title "Tasks" :icon (toko--icon "inbox") :width 480
          :sections (or sections '((:items ((:type text :face dim :text "No task runs and no answer waits.")))))
          :buttons (append (and toko-tasks--items '((:key ack-all :label "Mark all seen")))
                           '((:key runs :label "Runs list")
                             (:key close :label "Close" :hint "Esc"))
                           (and sections `((:key open :label ,(if p "Edit" "Open") :hint "RET" :primary t)))))))

(defun toko-tasks--run (value)
  "Open the row VALUE of `toko-tasks'.
An inbox item opens its card, a running send (BOARD . LIVE) shows its
live node, and a planned send shows its Send dialog (`toko-queue-edit')."
  (cond ((keywordp (car value)) (toko-tasks-open value))
        ((memq (car value) '(queued scheduled)) (toko-queue-edit (toko-queue--planned value)))
        (t (toko-queue--show-live (car value) (cdr value)))))

(defun toko-tasks--select (values)
  "Select the row of VALUES that changed, and no row of the other sections.
A click on a running send or on an item also opens it."
  (when-let* ((new (cl-loop for key in '(running planned items)
                            for v = (alist-get key values)
                            when (and v (not (equal v toko-tasks--pick))) return v)))
    (setq toko-tasks--pick new)
    (if (and (mouse-event-p last-input-event) (not (memq (car new) '(queued scheduled))))
        (progn (rary-hide-panel)
               (toko-tasks--run new))
      (rary-panel-update (toko-tasks--spec)))))

(defun toko-tasks--act (action)
  "Do the ACTION of a button of the section Planned on the selected row."
  (when-let* ((key toko-tasks--pick)
              ((memq (car-safe key) '(queued scheduled))))
    (let ((planned (toko-queue--planned key)))
      (pcase action
        ('edit-text (rary-hide-panel)
                    (toko-queue-edit-text planned))
        ('now (toko-queue-now planned))
        ('up (toko-queue-move planned -1))
        ('down (toko-queue-move planned 1))
        ('remove (toko-queue-remove planned))))))

(defun toko-tasks--callback (action values)
  "Answer the ACTION of the panel of `toko-tasks' with its VALUES.
A click on a running send or an item opens it; a key that moves in a
list only selects its row, and RET opens it.  A click on a planned send
selects it; RET shows its Send dialog."
  (pcase action
    ('change (toko-tasks--select values))
    ('open (when toko-tasks--pick (toko-tasks--run toko-tasks--pick)))
    ('ack-all (toko-tasks-ack-all))
    ('runs (toko-runs))
    ((or 'edit-text 'now 'up 'down 'remove) (toko-tasks--act action))))

;;;###autoload
(defun toko-tasks (&optional pick)
  "Show the running and planned sends, and the answers, failures and reminders.
On a board, show them in a panel: a click on a running send shows its
live node, a click on an answer, a failure or a reminder shows its card
and removes it from the list.  A planned send (queued or scheduled) has
Edit (RET), Edit text (e), Send now (N), Up (M-<up>), Down (M-<down>)
and Cancel (k).  PICK non-nil is the :key of a planned send, for
example (scheduled . ID): its row is selected.  Else, when the selected
card has a planned send, its row is selected.  Outside a board, show
`toko-runs'."
  (interactive)
  (if (not toko--board)
      (toko-runs)
    (rary-actions-hide t)
    (let ((card (when-let* ((id (car (rary-selected-nodes))))
                  (toko--node-card (rary-node id)))))
      (setq toko-tasks--pick (or pick (and card (plist-get (cl-find card (toko-queue-planned)
                                                           :key (lambda (p) (plist-get p :card))
                                                           :test #'equal)
                                                  :key)))))
    (rary-show-panel (toko-tasks--spec) #'toko-tasks--callback)))

;;; Running sends in the mode line

(defvar toko-queue--mode-line ""
  "The text of `toko-agent-mode-line-mode'.")
(put 'toko-queue--mode-line 'risky-local-variable t)

(defun toko-queue--title (card)
  "Return the title of CARD for a list."
  (let ((title (plist-get (toko-card card) :title)))
    (if (string-empty-p (or title "")) "(no title)" title)))

(defun toko-queue-mode-line-text (runs &optional items scheduled)
  "Return the mode line text of the RUNS of `toko-agent-runs' and the inbox ITEMS.
SCHEDULED is the number of scheduled sends, or nil.  For example
\"toko: 2 running, 3 queued, 1 scheduled, 1 answered\".  A count of zero
does not show; no run, no scheduled send and no item gives \"\"."
  (let ((summary (toko-tasks--summary runs items scheduled)))
    (if (string-empty-p summary) "" (concat "toko: " summary))))

(defconst toko-queue--frames "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"
  "The frames of the spinner of the mode line.")

(defvar toko-queue--spinner nil
  "The timer of the spinner of the mode line, or nil.  It runs while a send runs.")

(defvar toko-queue--frame 0 "The index of the frame of the spinner.")

(defun toko-queue--spin ()
  "Show the next frame of the spinner of the mode line."
  (setq toko-queue--frame (% (1+ toko-queue--frame) (length toko-queue--frames)))
  (toko-queue--update-mode-line))

(defun toko-queue--update-mode-line ()
  "Show the running, queued and scheduled sends and the inbox in the mode line.
While a send runs, a spinner turns before the text.  The text has the
color of `toko-tasks--look', in bold while the inbox has items."
  (let* ((runs (toko-agent-runs))
         (text (toko-queue-mode-line-text runs toko-tasks--items (toko-queue--scheduled-count))))
    (cond ((and runs (not toko-queue--spinner))
           (setq toko-queue--spinner (run-at-time 0.15 0.15 #'toko-queue--spin)))
          ((and (not runs) toko-queue--spinner)
           (cancel-timer toko-queue--spinner)
           (setq toko-queue--spinner nil)))
    (setq toko-queue--mode-line
          (if (string-empty-p text) ""
            (propertize (concat " " (and runs (string (aref toko-queue--frames toko-queue--frame) ?\s))
                                text " ")
                        'face (cons :foreground
                                    (cons (plist-get (toko-tasks--look runs toko-tasks--items) :color)
                                          (and toko-tasks--items '(:weight bold))))
                        'help-echo (concat (mapconcat (lambda (r)
                                                        (format "%s: %s (%s)\n" (plist-get r :agent)
                                                                (toko-queue--title (plist-get r :card))
                                                                (toko-queue--state r)))
                                                      runs "")
                                           (mapconcat (lambda (i)
                                                        (format "%s: %s\n" (toko-tasks--what i)
                                                                (plist-get i :title)))
                                                      toko-tasks--items "")
                                           "mouse-1: show the tasks")
                        'mouse-face 'mode-line-highlight
                        'local-map (make-mode-line-mouse-map 'mouse-1 #'toko-tasks))))
    (force-mode-line-update t)))

(define-minor-mode toko-agent-mode-line-mode
  "Show the number of running and queued sends to agents in the mode line.
The text shows only while a send runs, waits or is scheduled, or while
the inbox has items, for example \"toko: 1 running, 2 queued, 1
answered\".  A click on it shows `toko-tasks'."
  :global t
  :init-value t
  :group 'toko
  (setq global-mode-string (remove 'toko-queue--mode-line (or global-mode-string '(""))))
  (when toko-agent-mode-line-mode
    (setq global-mode-string (append global-mode-string '(toko-queue--mode-line)))))

;;; The list of the running sends

(defun toko-queue--state (run)
  "Return the state of RUN of `toko-agent-runs': \"running\" or \"queued N\"."
  (if (plist-get run :queued) (format "queued %d" (plist-get run :queued)) "running"))

(defvar-keymap toko-runs-mode-map
  :parent tabulated-list-mode-map
  "RET" #'toko-runs-show
  "N" #'toko-runs-send-now
  "k" #'toko-runs-stop
  "g" #'toko-runs-refresh)

(define-derived-mode toko-runs-mode tabulated-list-mode "Runs"
  "Major mode of the list of the running and the queued sends, then the inbox.
The inbox has the answers, failures and reminders that wait (see
`toko-tasks').  The list shows the new state when a run starts or ends.

\\{toko-runs-mode-map}"
  (setq tabulated-list-format [("Agent" 12 nil) ("Card" 40 nil) ("State" 10 nil) ("Time" 8 nil)
                               ("Arguments" 0 nil)]
        tabulated-list-padding 1
        tabulated-list-use-header-line nil
        header-line-format
        (concat " " (toko-capture--button "Show" #'toko-runs-show
                                             "Show the live node or the card on its board (RET)")
                " " (toko-capture--button "Send now" #'toko-runs-send-now
                                          "Move the queued send at point to the head of its queue (N)")
                " " (toko-capture--button "Stop" #'toko-runs-stop
                                          "Stop the send at point, or remove the answer from the list (k)")
                " " (toko-capture--button "Refresh" #'toko-runs-refresh "Read the list again (g)")
                " " (toko-capture--button "Quit" #'quit-window "Quit the window (q)")))
  (tabulated-list-init-header))

(defun toko-runs-refresh ()
  "Read the running and the queued sends, then the inbox, again.
The time of a send is the time since the start, or since the queue
time.  The time of an item of the inbox is the time it came."
  (interactive)
  (setq tabulated-list-entries
        (append
         (mapcar (lambda (r)
                   (list (cons (plist-get r :board) (plist-get r :live))
                         (vector (toko-agent-display-name (plist-get r :agent) r) (toko-queue--title (plist-get r :card))
                                 (toko-queue--state r)
                                 (format-seconds "%m:%02s" (- (float-time) (plist-get r :time)))
                                 (combine-and-quote-strings (plist-get r :extra)))))
                 (toko-agent-runs))
         (mapcar (lambda (i)
                   (list i (vector (or (plist-get i :agent) "") (plist-get i :title)
                                   (pcase (plist-get i :kind)
                                     ('answer "answered") ('failed "failed")
                                     ('needs-you "needs you") (_ "reminder"))
                                   (format-time-string "%H:%M" (plist-get i :time)) "")))
                 toko-tasks--items)))
  (tabulated-list-print t))

(defun toko-queue--runs-changed ()
  "Show the new state in the buffer of `toko-runs'."
  (when-let* ((buf (get-buffer "*toko runs*")))
    (with-current-buffer buf
      (toko-runs-refresh))))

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

(defun toko-runs--item ()
  "Return the item of the inbox at point, or nil."
  (let ((id (tabulated-list-get-id)))
    (and (keywordp (car-safe id)) id)))

(defun toko-queue--show-live (board live)
  "Show the LIVE node of a send in the board buffer BOARD."
  (pop-to-buffer-same-window board)
  (rary-select (list live))
  (rary-reveal-node live))

(defun toko-runs-show ()
  "Show the live node of the send at point on its board.
On an item of the inbox, show its card (`toko-tasks-open')."
  (interactive)
  (if-let* ((item (toko-runs--item)))
      (toko-tasks-open item)
    (pcase-let ((`(,board . ,live) (toko-runs--id)))
      (toko-queue--show-live board live))))

(defun toko-runs-send-now ()
  "Move the queued send at point to the head of the queue of its agent.
It starts next, or at once when its agent does not run."
  (interactive)
  (pcase-let ((`(,board . ,live) (if (toko-runs--item) (user-error "No send on this line") (toko-runs--id))))
    (unless (toko-agent--queued-run board live)
      (user-error "This send runs"))
    (toko-agent-queue-move board live 1)))

(defun toko-runs-stop ()
  "Stop the send at point.  For a running send, ask first.
On an item of the inbox, remove it from the list with no question."
  (interactive)
  (if-let* ((item (toko-runs--item)))
      (toko-tasks-ack item)
    (toko-runs--stop)))

(defun toko-runs--stop ()
  "Stop the send at point.  For a running send, ask first."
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
    (_ (not (toko-tasks--seen-p (current-buffer))))))

(defun toko-queue--desktop (title body show)
  "Show a desktop notification with TITLE and BODY.
Its action Show calls SHOW with no argument.  Without D-Bus, or on an
error, show a message."
  (unless (ignore-errors
            (when (featurep 'dbusbind)
              (require 'notifications)
              (notifications-notify
               :title title :body body :app-name "toko"
               :actions '("show" "Show")
               :on-action (lambda (_id key)
                            (when (equal key "show")
                              (funcall show))))
              t))
    (message "%s: %s" title body)))

(defun toko-queue--notify (title question card &optional item)
  "Show a notification with TITLE and the title of the QUESTION card.
Its action Show opens ITEM of the inbox (`toko-tasks-open') while ITEM
waits, else it opens the current board and shows CARD there.  See
`toko-queue--desktop'."
  (when (toko-queue--notify-p)
    (let ((board toko--board))
      (toko-queue--desktop title (toko-queue--title question)
                           (lambda ()
                             (if (memq item toko-tasks--items)
                                 (toko-tasks-open item)
                               (with-current-buffer (toko-open-board board)
                                 (toko-place-card card))))))))

(defun toko-queue--answered (question answer)
  "Tell that the ANSWER of QUESTION came (`toko-tasks--report'), and notify.
An answer with the status failed is a `failed' item.  This is in
`toko-agent-answer-functions'."
  (let* ((agent (toko-agent-display-name (plist-get (toko-thread-row answer) :agent)))
         (failed (eq (toko-agent-card-status answer) 'failed))
         (what (format (if failed "%s failed" "%s answered") agent)))
    (toko-queue--notify
     what question answer
     (toko-tasks--report (list :kind (if failed 'failed 'answer) :card answer :agent agent
                               :title (toko-queue--title question))
                         what "Show"
                         (lambda () (when (toko--card-node answer)
                                      (toko-place-card answer)))))))

(defun toko-queue--failed (question agent error)
  "Tell that the run of AGENT on QUESTION failed with ERROR, and notify.
A stop is not a failure.  This is in `toko-agent-fail-functions'."
  (unless (equal error "the run was stopped")
    (let ((live (toko-tasks--failed-live question))
          (agent (toko-agent-display-name agent)))
      (toko-queue--notify
       (format "%s failed" agent) question question
       (toko-tasks--report (list :kind 'failed :card question :agent agent
                                 :title (toko-queue--title question))
                           (format "%s could not answer" agent) "Details"
                           (lambda () (when (gethash live (toko-agent--runs))
                                        (toko-agent-show-details live))))))))

(add-hook 'toko-agent-answer-functions #'toko-queue--answered)
(add-hook 'toko-agent-fail-functions #'toko-queue--failed)

(when toko-agent-mode-line-mode
  (toko-agent-mode-line-mode 1))

(provide 'toko-queue)
;;; toko-queue.el ends here
