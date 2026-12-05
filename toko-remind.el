;;; toko-remind.el --- Reminders on cards  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; `toko-remind' (@ on a board, Remind me... in the menus) sets a
;; reminder on the selected cards: the panel Remind me gives the time.
;; The table reminders keeps one reminder per card, so it survives a
;; restart of Emacs.  The card shows the label "remind 18:00" after its
;; tags.  At the time, a timer puts the reminder in the inbox of
;; toko-queue.el: a toast (or a message) says it, the label becomes
;; "reminder due", and a desktop notification shows when no frame of
;; Emacs has the focus.  `toko-tasks-open' (Show, J) shows the card and
;; removes the reminder.
;;
;; `toko-diary' gives the reminders and the scheduled sends of a day to
;; the diary of the calendar and to the Org agenda: put the line
;; %%(toko-diary) in the diary file or in an Org agenda file.

;;; Code:

(require 'cl-lib)
(require 'toko)
(require 'toko-queue)
(require 'toko-ui)
(require 'rary-panel)

(defvar toko-remind--timers (make-hash-table :test #'equal)
  "Hash table from (DATABASE-FILE . CARD) to the timer of the reminder of CARD.")

(defun toko-remind--arm (card at)
  "Start the timer of the reminder of CARD at the float time AT.
A time in the past makes the reminder due at once."
  (let ((key (cons (toko-queue--file) card)))
    (when-let* ((old (gethash key toko-remind--timers)))
      (cancel-timer old))
    (puthash key (run-at-time (seconds-to-time at) nil #'toko-remind--due (car key) card)
             toko-remind--timers)))

(defun toko-remind--due (file card &optional quiet)
  "Put the reminder of CARD of the database FILE in the inbox.
Do nothing when CARD has no reminder: a delete of the card deletes it.
The item goes to a board with a node of CARD, the last opened one, else
to the last opened board.  With QUIET nil, tell it on the board of the
selected window (else in the echo area), and show a desktop
notification when no frame has the focus (see `toko-agent-notify')."
  (remhash (cons file card) toko-remind--timers)
  (when-let* (((equal file (toko-queue--file)))
              (at (caar (toko--select "SELECT at FROM reminders WHERE card = ?" (list card))))
              (board (caar (toko--select "SELECT b.id FROM boards b
                                            LEFT JOIN placements p ON p.board = b.id AND p.card = ?
                                           ORDER BY p.card IS NULL, b.opened DESC LIMIT 1"
                                         (list card)))))
    (toko-queue--show-labels card)
    (let ((item (list :kind 'reminder :board board :card card :title (toko-queue--title card)
                      :agent nil :time at
                      ;; A new reminder of the card has another time: it stays.
                      :ack (lambda ()
                             (toko--exec "DELETE FROM reminders WHERE card = ? AND at = ?" (list card at))
                             (toko-queue--show-labels card)))))
      (toko-tasks-add item)
      (unless quiet
        (toko-tasks--tell item)
        (when (pcase toko-agent-notify
                ('always t)
                ('never nil)
                (_ (not (cl-some #'frame-focus-state (frame-list)))))
          (toko-queue--desktop "Reminder" (plist-get item :title)
                               (lambda () (when (memq item toko-tasks--items)
                                            (toko-tasks-open item)))))))))

;;;###autoload
(defun toko-remind-restore ()
  "Start the timers of the reminders of the open database.
A reminder whose time passed while Emacs was closed is due at once, with
one message for all.  The database calls this function each time it
opens."
  (let ((due 0)
        (now (float-time)))
    (pcase-dolist (`(,card ,at) (toko--select "SELECT card, at FROM reminders ORDER BY at"))
      (if (> at now)
          (toko-remind--arm card at)
        (cl-incf due)
        (toko-remind--due (toko-queue--file) card t)))
    (when (> due 0)
      (message "%s %s due. Press J on a board." (toko--count due "reminder") (if (= due 1) "is" "are")))))

(defun toko-remind-clear (cards)
  "Clear the reminders of CARDS, a list of card IDs."
  (dolist (card cards)
    (when-let* ((timer (gethash (cons (toko-queue--file) card) toko-remind--timers)))
      (cancel-timer timer)
      (remhash (cons (toko-queue--file) card) toko-remind--timers))
    (toko--exec "DELETE FROM reminders WHERE card = ?" (list card))))

;;;###autoload
(defun toko-remind (cards at)
  "Remind me of CARDS, a list of card IDs, at the float time AT.
A card has one reminder: a new one replaces the old one, and its due
reminder leaves the inbox.  AT nil clears the reminders
\(`toko-remind-clear').  AT `ask' shows the panel Remind me.
Interactively, use the selected cards and show that panel."
  (interactive (list (or (mapcar #'toko--node-card (toko-agent-selected-cards))
                         (user-error "Select a card"))
                     'ask))
  (if (eq at 'ask)
      (toko-remind--dialog cards)
    (dolist (card cards)
      (when-let* ((item (cl-find-if (lambda (i) (and (eq (plist-get i :kind) 'reminder)
                                                     (equal (plist-get i :card) card)))
                                    toko-tasks--items)))
        (toko-tasks-ack item)))
    (if (not at)
        (toko-remind-clear cards)
      (dolist (card cards)
        (toko--exec "INSERT OR REPLACE INTO reminders (card, at) VALUES (?, ?)" (list card (float at)))
        (toko-remind--arm card at)))
    (mapc #'toko-queue--show-labels cards)
    (toko--tell (if at (concat "Reminder set: " (toko-ui--date at)) "Reminder cleared"))))

;;; The panel Remind me

(defconst toko-remind--chips
  '((300 . "In 5 minutes") (1800 . "In 30 minutes") (14400 . "In 4 hours")
    (tomorrow . "Tomorrow 9:00") (pick . "Date and time..."))
  "The choices of the panel Remind me: (VALUE . LABEL).
A number VALUE is seconds from now.")

(defvar-local toko-remind--cards nil "The cards of the panel Remind me.")
(defvar-local toko-remind--values nil "The values of the panel Remind me.")

(defun toko-remind--time (values)
  "Return the float time of the panel VALUES.
Signal a `user-error' when the time of Date and time... is bad."
  (pcase (alist-get 'when values)
    ((and (pred numberp) n) (+ (float-time) n))
    ('tomorrow (toko-ui--tomorrow-9))
    (_ (toko-ui--parse-time (alist-get 'at values)))))

(defun toko-remind--old ()
  "Return the time of a reminder of the cards of the panel, or nil."
  (caar (toko--select "SELECT at FROM reminders WHERE card IN (SELECT value FROM json_each(?))
                        ORDER BY at LIMIT 1"
                      (list (json-serialize (vconcat toko-remind--cards))))))

(defun toko-remind--text (time)
  "Return the float TIME as the text of the value at of the panel."
  (format-time-string "%F %H:%M" time))

(defun toko-remind--spec ()
  "Return the spec of the panel Remind me."
  (let* ((values toko-remind--values)
         (when (alist-get 'when values))
         (old (toko-remind--old))
         (time (ignore-errors (toko-remind--time values)))
         (card (car toko-remind--cards)))
    (list :title (if (cdr toko-remind--cards)
                     (format "Remind me: %d cards" (length toko-remind--cards))
                   (format "Remind me: \"%s\"" (truncate-string-to-width (toko-queue--title card)
                                                                        40 nil nil "...")))
          :icon (toko--icon "bell")
          :width 520
          :footer (cond ((and old (equal (alist-get 'at values) (toko-remind--text old)))
                         (concat "Now: " (toko-ui--date old)))
                        (time (concat "Reminds " (toko-ui--date time)))
                        (old (concat "Now: " (toko-ui--date old))))
          :sections
          `((:items ((:type chips :key when :value ,when
                      :options ,(mapcar (lambda (c) (list :value (car c) :label (cdr c)))
                                        toko-remind--chips))
                     ,@(and (eq when 'pick) time
                            `((:type buttons
                               :buttons ((:key pick-time :label ,(concat (toko-ui--date time) " · Change...")))))))))
          :buttons `(,@(and old '((:key clear :label "Clear reminder")))
                     (:key cancel-button :label "Cancel" :hint "Esc")
                     (:key set :label "Set" :hint "RET" :primary t)))))

(defun toko-remind--show ()
  "Show the panel Remind me."
  (rary-show-panel (toko-remind--spec) #'toko-remind--callback))

(defun toko-remind--pick (back)
  "Show the time picker of the panel Remind me.
Choose sets the value at and the chips to Date and time..., then shows
the panel again.  Cancel shows the panel again; when the value at is
not a good time, the chips get BACK."
  (toko-ui-read-time
   "Remind at" (ignore-errors (toko-ui--parse-time (alist-get 'at toko-remind--values)))
   (lambda (time)
     (setf (alist-get 'at toko-remind--values) (toko-remind--text time)
           (alist-get 'when toko-remind--values) 'pick)
     (toko-remind--show))
   (lambda ()
     (unless (ignore-errors (toko-ui--parse-time (alist-get 'at toko-remind--values)))
       (setf (alist-get 'when toko-remind--values) back))
     (toko-remind--show))))

(defun toko-remind--callback (action values)
  "Answer the ACTION of the panel Remind me with its VALUES.
Date and time... and the button of its time show the time picker."
  (let ((old toko-remind--values))
    ;; The value at is not an item of the panel: it stays.
    (setq toko-remind--values (append values (and (assq 'at old) (list (assq 'at old)))))
    (pcase action
      ('change
       (if (and (eq (alist-get 'when values) 'pick) (not (eq (alist-get 'when old) 'pick)))
           (toko-remind--pick (alist-get 'when old))
         (rary-panel-update (toko-remind--spec))))
      ('pick-time (toko-remind--pick (caar toko-remind--chips)))
      ('set
       (let ((time (condition-case err
                       (toko-remind--time toko-remind--values)
                     ;; A bad time: the time picker shows.
                     (user-error (toko-remind--pick (caar toko-remind--chips))
                                 (signal (car err) (cdr err))))))
         (toko-remind toko-remind--cards time)))
      ('clear (toko-remind toko-remind--cards nil)))))

(defun toko-remind--dialog (cards)
  "Show the panel Remind me of CARDS on the current board.
With a reminder, the panel starts with \"Date and time...\" and its time."
  (toko--board-check)
  (rary-actions-hide t)
  (setq toko-remind--cards cards
        toko-remind--values nil)
  (let ((old (toko-remind--old)))
    (setq toko-remind--values (if old
                                  (list (cons 'when 'pick) (cons 'at (toko-remind--text old)))
                                (list (cons 'when (caar toko-remind--chips))))))
  (toko-remind--show))

;;; Diary and Org agenda

(defvar org--diary-sexp-entry-cache)
(declare-function org-link-make-string "ol" (link &optional description))

(defun toko-diary--rows (start end)
  "Return the rows (AT AGENT CARD TITLE) between the float times START and END.
AGENT is nil for a reminder.  The rows come in the order of AT.  Read
the database of `toko-directory' only: when toko has not opened it, use
a read-only connection, so that no timer, send or backup starts."
  (let ((sql "SELECT r.at, NULL, c.id, c.title FROM reminders r JOIN cards c ON c.id = r.card
               WHERE r.at >= ?1 AND r.at < ?2
              UNION ALL
              SELECT s.at, s.agent, c.id, c.title FROM scheduled s JOIN cards c ON c.id = s.card
               WHERE s.at >= ?1 AND s.at < ?2
              ORDER BY 1")
        (file (toko-queue--file)))
    (cond ((and toko--db (equal toko--db-file file))
           (toko--select sql (list start end)))
          ((file-exists-p file)
           (let ((db (sqlite-open file t)))
             (unwind-protect (sqlite-select db sql (list start end))
               (sqlite-close db)))))))

;;;###autoload
(defun toko-diary ()
  "Return the reminders and the scheduled sends of the day `date'.
Use it in the line %%(toko-diary) of the diary file or of an Org agenda
file.  `date' is the calendar date (MONTH DAY YEAR) of the diary.  An
item is \"HH:MM Reminder: TITLE\" or \"HH:MM Send to AGENT: TITLE\", in
the order of the times.  In an Org buffer, TITLE is a link toko:ID to
the card, and the value is a list of strings: the Org agenda shows one
line per item.  Else the value is one string, one line per item.  No
item gives nil."
  (pcase-let* ((`(,month ,day ,year) (symbol-value 'date))
               (org (derived-mode-p 'org-mode))
               (items (mapcar
                       (pcase-lambda (`(,at ,agent ,card ,title))
                         (let ((title (if (string-empty-p title) "(no title)" title)))
                           (format "%s %s: %s" (format-time-string "%H:%M" at)
                                   (if agent (concat "Send to " (toko-agent-display-name agent)) "Reminder")
                                   (if org
                                       (progn (require 'ol)
                                              (org-link-make-string (concat "toko:" card) title))
                                     title))))
                       (toko-diary--rows (float-time (encode-time (list 0 0 0 day month year nil -1 nil)))
                                         (float-time (encode-time (list 0 0 0 (1+ day) month year nil -1 nil)))))))
    (and items (if org items (string-join items "\n")))))

(defun toko-diary--uncache ()
  "Remove the values of `toko-diary' from the cache of the Org agenda.
Org keeps the value of a diary sexp for a day until Emacs ends: without
this, a new reminder does not show when the agenda is built again."
  (when (boundp 'org--diary-sexp-entry-cache)
    (maphash (lambda (key _value)
               (when (string-match-p "\\`(toko-diary\\_>" (car key))
                 (remhash key org--diary-sexp-entry-cache)))
             org--diary-sexp-entry-cache)))

(with-eval-after-load 'org-agenda
  (add-hook 'org-agenda-finalize-hook #'toko-diary--uncache))

(provide 'toko-remind)
;;; toko-remind.el ends here
