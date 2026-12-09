;;; toko-ui.el --- Panels of toko: Send dialog, welcome, boards  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; The dialogs of toko are rary panels on the board:
;;
;; - `toko-send-dialog' (`a'): the agent, the model, the options (the
;;   presets and the extra arguments), the context, the clear choice
;;   and the time of a send, with the prompt preview and the command
;;   line.  It starts with the last choices
;;   (`toko-agent-send-defaults'), so `a' then `RET' sends at once.
;; - `toko-help' (`?', the help button of the toolbar): the welcome
;;   panel, with the animated logo of toko (toko-logo.el).  It opens
;;   once by itself on a new database.
;; - `toko-boards-panel' (`b', a click on the board title): the boards,
;;   with a search field.
;; - `toko-look' (`B', the palette button of the toolbar, the background
;;   menu, Look... of the boards panel): the appearance of all of toko
;;   (Auto, Light or Dark, `toko-appearance'), and the colors (Toko or
;;   Emacs theme), background color and pattern of the board, and the
;;   look of the new boards.  The Toko look is the default: the colors
;;   of the Toko app (`toko-look-colors').
;; - `toko-ui-read-time': the time picker of a scheduled send (Date and
;;   time... of the Send dialog, `A') and of a reminder: quick times, a
;;   calendar and the field Time ("18:00", "in 10 min", "fri 9:00").
;;
;; A board also gets its title pill ("NAME  N cards") and its empty
;; hint.  A free text (a custom model, the extra arguments, a time, a
;; new agent, a board name) is a field of the panel: the minibuffer
;; edits it and the panel shows the text as you type.

;;; Code:

(require 'cl-lib)
(require 'toko)
(require 'toko-agent)
(require 'toko-herdr-agent)
(require 'toko-logo)
(require 'rary-panel)

(declare-function org-read-date-analyze "org" (ans def defdecode))
(declare-function toko-import "toko-import" (file))
(declare-function toko-export-board "toko-export" (board file))
(declare-function toko-export--read-file "toko-export" (board))
(declare-function toko-stack-members "toko-stack" (id))

(defun toko-ui--capture-key ()
  "Return the global key of `toko-capture', else \"M-x toko-capture\"."
  (if-let* ((key (where-is-internal #'toko-capture nil t))) (key-description key) "M-x toko-capture"))

;;; The Send dialog

(defvar-local toko-ui--send nil
  "In a board buffer, the state of the Send dialog that shows, a plist.
:node     The ID of the card node, or of the first selected card.
:nodes    nil, or the IDs of 2 or more selected card nodes, in reading
          order: then the dialog sends these cards.
:options  The value of `toko-agent-send-options'.
:values   The alist (KEY . VALUE) of the panel: agent (a name or
          `custom'), model (`default', a name or `custom'), custom-model
          (the text of the field Custom model), one key per group of
          presets (see `toko-ui--group-key') and per other preset (see
          `toko-ui--flag-key') of the agent, clear, extra (the text of the
          field Extra arguments), context, when (`now', `hour',
          `tomorrow' or `pick'), at (the time of Date and time..., a
          text \"%F %H:%M\", see `toko-ui--send-pick') and,
          with several cards, cards (`together' or `each').
:history  The agent of `toko-ui--extra-history', or nil.
:more     Non-nil when the dialog shows all its options.")

(defvar toko-ui--send-more nil
  "Non-nil when the Send dialog shows all its options (More options).
A new dialog starts with the last choice of the Emacs session.")

(defvar toko-ui--model-history nil "History of the field Custom model: the custom models of the agent.")
(defvar toko-ui--extra-history nil "History of the field Extra arguments of the agent of the dialog.")
(defvar toko-ui--extra-histories nil
  "An alist (AGENT . HISTORY) of the extra arguments of each agent.")

(defun toko-ui--flag-key (label)
  "Return the panel key of the preset LABEL."
  (intern (concat "flag:" label)))

(defun toko-ui--group-key (group)
  "Return the panel key of the preset GROUP."
  (intern (concat "group:" group)))

(defun toko-ui--groups (presets)
  "Return the names of the groups of PRESETS, in order."
  (delete-dups (delq nil (mapcar (lambda (p) (nth 4 p)) presets))))

(defun toko-ui--flags (agent values)
  "Return the labels of the presets of AGENT that are on in VALUES."
  (cl-loop for (label _args _detail _danger group)
           in (toko-agent--presets (plist-get (toko-ui--agent agent) :kind))
           when (if group
                    (equal (alist-get (toko-ui--group-key group) values) label)
                  (alist-get (toko-ui--flag-key label) values))
           collect label))

(defun toko-ui--error (fn &rest args)
  "Return the message of the `user-error' of FN called with ARGS, or nil."
  (condition-case err
      (progn (apply fn args) nil)
    (user-error (error-message-string err))))

(defun toko-ui--extra (agent values)
  "Return the extra arguments of the dialog for AGENT and VALUES, presets included.
The text of the field Extra arguments is split as a shell does, with
quotes, but no shell runs.  Signal a `user-error' when it is bad."
  (let ((kind (plist-get (toko-ui--agent agent) :kind)))
    (toko-agent-join-extra
     kind (toko-ui--flags agent values)
     (toko-agent--check-extra kind (condition-case nil
                                       (split-string-and-unquote (or (alist-get 'extra values) ""))
                                     (error (user-error "A quote is not closed")))))))

(defun toko-ui--model (values)
  "Return the model of the dialog VALUES: nil for the default, else a name.
Signal a `user-error' when the custom model is not a valid name."
  (let ((model (alist-get 'model values)))
    (if (not (eq model 'custom))
        (and (stringp model) model)
      (let ((name (string-trim (or (alist-get 'custom-model values) ""))))
        (when (string-empty-p name)
          (user-error "Type a model name"))
        (toko-agent--check-model name)))))

(defun toko-ui--agent (agent)
  "Return the plist of AGENT in the options of the Send dialog, or nil."
  (cl-find agent (plist-get (plist-get toko-ui--send :options) :agents)
           :key (lambda (a) (plist-get a :name)) :test #'equal))

(defun toko-ui--models (agent)
  "Return the models of AGENT in the Send dialog: its models, then its custom ones."
  (let ((a (toko-ui--agent agent)))
    (unless (eq (plist-get a :kind) 'plain)
      (plist-get a :models))))

(defun toko-ui--tokens (n)
  "Return the token count N in short: \"~640 tokens\" or \"~1.2k tokens\"."
  (if (< n 1000) (format "~%d tokens" n) (format "~%.1fk tokens" (/ n 1000.0))))

(defun toko-ui--tomorrow-9 ()
  "Return the float time of tomorrow at 9:00."
  (let ((d (decode-time)))
    (float-time (encode-time (list 0 0 9 (1+ (decoded-time-day d)) (decoded-time-month d)
                                   (decoded-time-year d) nil -1 nil)))))

(defun toko-ui--parse-time (text)
  "Return the float time of TEXT, a time from now or an Org date with a time.
A time from now is a number and a unit, with \"in\" or \"+\" before it
or not: \"in 10 min\", \"10m\", \"+2h\", \"in 3 days\", \"1w\".  The units are
m, min, mins, minute, minutes, h, hr, hrs, hour, hours, d, day, days,
w, week and weeks, in any case.  Thus \"+1m\" is 1 minute here, not 1
month as in Org.  Another TEXT goes to Org: for example \"18:00\",
\"fri 9:00\", \"tomorrow 9:00\" or \"+2d 10:00\".  Signal a `user-error'
when TEXT is empty, unknown, or past."
  (require 'org)
  (let* ((now (decode-time))
         (read (lambda (s) (ignore-errors (float-time (encode-time (org-read-date-analyze s now now))))))
         (case-fold-search t)
         (text (string-trim (or text "")))
         (time (if (string-match "\\`\\(?:in\\s-*\\|\\+\\s-*\\)?\\([0-9]+\\)\\s-*\\(m\\|mins?\\|minutes?\\|h\\|hrs?\\|hours?\\|d\\|days?\\|w\\|weeks?\\)\\'"
                                 text)
                   (+ (float-time) (* (string-to-number (match-string 1 text))
                                      (alist-get (downcase (aref (match-string 2 text) 0))
                                                 '((?m . 60) (?h . 3600) (?d . 86400) (?w . 604800)))))
                 (funcall read (replace-regexp-in-string "\\_<tomorrow\\_>" "+1d" text t t)))))
    (cond ((string-empty-p text) (user-error "Type a time"))
          ;; Org reads a text that it does not know as now.
          ((or (null time) (= time (funcall read ""))) (user-error "Cannot read this time"))
          ((< time (float-time)) (user-error "This time is past"))
          (t time))))

(defun toko-ui--date (time)
  "Return the float TIME in short, in English: \"Tue 1 Dec, 18:00\"."
  (let ((system-time-locale "C"))
    (format-time-string "%a %-e %b, %H:%M" time)))

(defun toko-ui--time (values)
  "Return the float time of the dialog VALUES, or nil for now.
Signal a `user-error' when the time of Date and time... is bad."
  (pcase (alist-get 'when values)
    ('hour (+ (float-time) 3600))
    ('tomorrow (toko-ui--tomorrow-9))
    ('pick (toko-ui--parse-time (alist-get 'at values)))))

;;; The time picker

(defun toko-ui--ymd (time)
  "Return the day of the float TIME as (YEAR MONTH DAY), the dates of rary."
  (let ((d (decode-time time)))
    (list (decoded-time-year d) (decoded-time-month d) (decoded-time-day d))))

(defun toko-ui--at (day hour minute)
  "Return the float time of DAY (YEAR MONTH DAY) at HOUR:MINUTE.
A DAY or an HOUR out of range goes to the next month or day."
  (float-time (encode-time (list 0 minute hour (nth 2 day) (nth 1 day) (car day) nil -1 nil))))

(defun toko-ui--clock (text)
  "Return (HOUR MINUTE) when TEXT is a time of day only, else nil.
For example \"18\", \"18:00\", \"9:05\", \"18h\" or \"18h30\"."
  (let ((text (string-trim text))
        (case-fold-search t))
    (when (string-match "\\`\\([0-9]\\{1,2\\}\\)\\(?:[:h]\\([0-9]\\{2\\}\\)?\\)?\\'" text)
      (let ((hour (string-to-number (match-string 1 text)))
            (minute (string-to-number (or (match-string 2 text) "0"))))
        (and (< hour 24) (< minute 60) (list hour minute))))))

(defun toko-ui--in (time)
  "Return the delay from now to the float TIME in short.
For example \"in 8 min\", \"in 3 h 20 min\" or \"in 2 days\"."
  (let ((minutes (round (- time (float-time)) 60)))
    (cond ((< minutes 60) (format "in %d min" minutes))
          ((< minutes 1440) (format "in %d h%s" (/ minutes 60)
                                    (if (zerop (% minutes 60)) "" (format " %d min" (% minutes 60)))))
          (t (concat "in " (toko--count (round minutes 1440) "day"))))))

(defconst toko-ui--quick-times
  '((min10 . "In 10 min") (hour . "In 1 hour") (tomorrow . "Tomorrow 9:00") (monday . "Monday 9:00"))
  "The quick times of `toko-ui-read-time': (KEY . LABEL).")

(defun toko-ui--quick-time (key)
  "Return the float time of the quick time KEY of `toko-ui--quick-times'.
Monday is the next Monday, never today."
  (let ((d (decode-time)))
    (pcase key
      ('min10 (+ (float-time) 600))
      ('hour (+ (float-time) 3600))
      ('tomorrow (toko-ui--tomorrow-9))
      ('monday (toko-ui--at (list (decoded-time-year d) (decoded-time-month d)
                                  (+ (decoded-time-day d) 1 (mod (- (decoded-time-weekday d)) 7)))
                            9 0)))))

(defun toko-ui--time-spec (title quick day text time error)
  "Return the spec of the time panel TITLE.
QUICK is the key of the quick time or nil, DAY the day of the calendar,
TEXT the text of the field Time.  TIME is the float time that the panel
gives, ERROR the error of the field or nil."
  (list :title title :icon (toko--icon "clock") :width 440
        :sections
        `((:items ((:type chips :key quick :value ,quick
                    :options ,(mapcar (lambda (q) (list :value (car q) :label (cdr q))) toko-ui--quick-times))
                   (:type calendar :key day :value ,day :month ,(take 2 day)
                    :today ,(toko-ui--ymd (float-time)) :first-day 1)
                   (:type field :key text :label "Time" :value ,text
                    :placeholder "18:00, in 10 min, fri 9:00" :submit t
                    :detail ,(and (not error) (concat (toko-ui--date time) " · " (toko-ui--in time)))
                    :error ,error))))
        :buttons '((:key cancel-button :label "Cancel" :hint "Esc")
                   (:key ok :label "Choose" :hint "RET" :primary t))
        :focus 'text))

(defun toko-ui-read-time (title default callback &optional cancel)
  "Show a panel TITLE that reads a time, then call CALLBACK with it.
The time is a float time.  The panel has quick times (in 10 min, in 1
hour, tomorrow 9:00, next Monday 9:00), a calendar of the month and the
field Time.  A quick time gives the day and the time of day.  A day of
the calendar keeps the time of day.  A text that is a time of day only
\(\"18:00\", \"18h30\") is on the day of the calendar; another text is
read by `toko-ui--parse-time' (\"in 10 min\", \"fri 9:00\") and the
calendar goes to its day.  The detail of the field shows the time and
the delay, or an error.  A double click on a day chooses it.  DEFAULT
is the first time, or nil for the next full hour.  CALLBACK runs in the
current buffer.  A cancel calls CANCEL with no argument, when it is
non-nil.  The panel replaces the panel that shows."
  (let* ((board (current-buffer))
         (time (or default (toko-ui--at (toko-ui--ymd (float-time)) (1+ (decoded-time-hour (decode-time))) 0)))
         (quick nil)
         (day (toko-ui--ymd time))
         ;; Empty: a typed character starts a new text, and the detail
         ;; of the field shows the time.
         (text "")
         (error nil))
    (cl-labels
        ((on-day (clock)
           ;; The time of day CLOCK (HOUR MINUTE) on the day of the calendar.
           (setq time (toko-ui--at day (car clock) (cadr clock))
                 error (and (< time (float-time)) "This time is past")))
         (answer (action values)
           (let ((new-quick (alist-get 'quick values))
                 (new-day (alist-get 'day values))
                 (new-text (or (alist-get 'text values) "")))
             (cond ((and new-quick (not (eq new-quick quick)))
                    (setq quick new-quick
                          time (toko-ui--quick-time quick)
                          day (toko-ui--ymd time)
                          text ""
                          error nil))
                   ((and new-day (not (equal new-day day)))
                    (let ((clock (or (toko-ui--clock text)
                                     (let ((d (decode-time time)))
                                       (list (decoded-time-hour d) (decoded-time-minute d))))))
                      (setq quick nil day new-day text (if (toko-ui--clock text) text ""))
                      (on-day clock)))
                   ((not (equal new-text text))
                    (setq quick nil text new-text)
                    (if-let* ((clock (toko-ui--clock text)))
                        (on-day clock)
                      (if (string-blank-p text)
                          (setq error nil)
                      (condition-case err
                          (setq time (toko-ui--parse-time text)
                                day (toko-ui--ymd time)
                                error nil)
                        (user-error
                         (setq error (let ((m (error-message-string err)))
                                       (if (equal m "Cannot read this time")
                                           "Cannot read this time: try 18:00, in 10 min or fri 9:00"
                                         m)))))))))
             (pcase action
               ('change (rary-panel-update (toko-ui--time-spec title quick day text time error)))
               ('ok (when (and (not error) (< time (float-time)))
                      (setq error "This time is past"))
                    (if error
                        (rary-show-panel (toko-ui--time-spec title quick day text time error) #'answer)
                      (when (buffer-live-p board)
                        (with-current-buffer board
                          (funcall callback time)))))
               ((or 'cancel 'cancel-button)
                (when (and cancel (buffer-live-p board))
                  (with-current-buffer board
                    (funcall cancel))))))))
      (rary-show-panel (toko-ui--time-spec title quick day text time error) #'answer))))

(defun toko-ui--agent-row (a clear card)
  "Return the choice row of the agent plist A.
CLEAR non-nil is a new conversation.  CARD is the card ID."
  (let* ((name (plist-get a :name))
         (session (and (not clear) (plist-get a :session)))
         (state (plist-get a :state))
         (program (plist-get a :program-found)))
    (list :value name :title name
          :detail (if program
                      (string-join
                       (delq nil (list (symbol-name (plist-get a :kind))
                                       (abbreviate-file-name (plist-get a :directory))
                                       (cond ((eq (plist-get a :kind) 'plain) nil)
                                             ((null session) "New conversation")
                                             ((toko-agent--fork-p name card)
                                              (format "Forks conversation %.8s" session))
                                             (t (format "Continues conversation %.8s" session)))))
                       " · ")
                    (format "Not installed: %s is not on the PATH"
                            (ignore-errors (plist-get (toko-agent--def name) :program))))
          :badge (pcase state
                   ('running "running")
                   (`(queued ,n) (format "%d queued" n)))
          :disabled (not program))))

(defconst toko-ui--preset-icons
  '(("Ask" . "marks/question") ("Plan" . "list") ("Accept edits" . "edit"))
  "Icons of the presets of `toko-agent-flag-presets' in the Send dialog, by label.
A name for `toko--icon'.  A preset with no icon here shows its label only.")

(defun toko-ui--preset-icon (label)
  "Return the icon file of the preset LABEL, or nil."
  (when-let* ((name (cdr (assoc label toko-ui--preset-icons))))
    (toko--icon name)))

(defconst toko-ui--contexts
  '((card . "This card") (exchange . "Last exchange") (chain . "Whole chain"))
  "The contexts of a send and their labels.")

(defun toko-ui--context-item (context opts)
  "Return the chips of the CONTEXT of a send, with the contexts of OPTS.
OPTS is the value of `toko-agent-send-options'."
  `(:type chips :key context :value ,context
    :options ,(cl-loop for (key . label) in toko-ui--contexts
                       collect (list :value key :label label
                                     :icon (toko--icon (format "context-%s" key))
                                     :disabled (not (plist-get (alist-get key (plist-get opts :contexts))
                                                               :available))))))

(defconst toko-ui--tabs
  `((:value direct :label "Direct" :icon ,(toko--icon "zap"))
    (:value herdr :label "herdr-core" :icon ,(toko--icon "terminal")))
  "The tabs of the Send dialog: the agents of toko, and the terminals of hc.")

(defun toko-ui--columns (more)
  "Return the columns of the Send dialog, short or MORE.
The two tabs have the same outer width: the short tab Direct has one
column of this width (see `toko-ui--direct-spec')."
  (if more '(460 440) '(400 392)))

(defun toko-ui--send-spec ()
  "Return the panel spec of the Send dialog of `toko-ui--send', on its tab."
  (if (eq (alist-get 'tab (plist-get toko-ui--send :values)) 'herdr)
      (toko-ui--herdr-spec)
    (toko-ui--direct-spec)))

(defun toko-ui--direct-spec ()
  "Return the panel spec of the tab Direct of the Send dialog.
The short dialog has the agent, the model and Send.  The long one
\(`toko-ui--send-more') has two columns and fits in a 1080p frame."
  (let* ((opts (plist-get toko-ui--send :options))
         (values (plist-get toko-ui--send :values))
         (card (plist-get (plist-get opts :card) :id))
         (cards (plist-get opts :cards))
         (each (and cards (eq (alist-get 'cards values) 'each)))
         (agent (alist-get 'agent values))
         (a (toko-ui--agent agent))
         (model (alist-get 'model values))
         ;; Together has no Context row: then the value is not in VALUES.
         (context (or (alist-get 'context values) 'card))
         (clear (alist-get 'clear values))
         (when (alist-get 'when values))
         (presets (toko-agent--presets (plist-get a :kind)))
         (c (alist-get context (plist-get opts :contexts)))
         (size (cond ((not cards) c)
                     (each (list :tokens (round (cl-loop for id in cards
                                                         sum (length (toko-agent-context-prompt id context)))
                                                4.0)))
                     (t (plist-get opts :together))))
         (time (ignore-errors (toko-ui--time values)))
         (more (plist-get toko-ui--send :more)))
    (list
     :title (if cards
                (format "Send %d cards" (length cards))
              (format "Send \"%s\"" (truncate-string-to-width
                                      (plist-get (plist-get opts :card) :title) 48 nil nil "...")))
     :icon (toko--icon "send")
     ;; The outer width of the short tab herdr-core: the dialog does not
     ;; jump when the tab changes.
     :width 860
     ;; The long dialog: the agent at the left, the options and the context at the right.
     :columns (and more (toko-ui--columns t))
     :footer (cond (time (concat "Sends " (toko-ui--date time)))
                   (more nil)
                   ((not cards)
                    (format "%s · %s" (alist-get context toko-ui--contexts)
                            (toko-ui--tokens (plist-get size :tokens))))
                   (each (format "One send per card · %s" (toko-ui--tokens (plist-get size :tokens))))
                   (t (format "%d cards in one prompt · %s" (length cards)
                              (toko-ui--tokens (plist-get size :tokens)))))
     :sections
     `((:items ((:type chips :key tab :value direct :options ,toko-ui--tabs)))
       (:label "Agent"
        :items ((:type choice :key agent :value ,agent
                 :rows ,(append (mapcar (lambda (a) (toko-ui--agent-row a clear card))
                                        (plist-get opts :agents))
                                (list (list :value 'custom :title "Add an agent..."
                                            :icon (toko--icon "plus")))))
                ;; The model of the agent, under it: one section label less.
                (:type chips :key model :value ,model
                 :options ,(append '((:value default :label "Default model"))
                                   (mapcar (lambda (m) (list :value m :label m))
                                           (toko-ui--models agent))
                                   (when (memq (plist-get a :kind) '(claude pi))
                                     '((:value custom :label "Custom...")))))
                ,@(and (eq model 'custom)
                       `((:type field :key custom-model :prompt "Custom model"
                          :value ,(alist-get 'custom-model values) :placeholder "A model name"
                          :history toko-ui--model-history
                          :error ,(toko-ui--error #'toko-ui--model values))))))
       ,@(and more `(
       ;; A switch shows no detail (see `toko-agent-flag-presets'), but a
       ;; dangerous one does, and the extra arguments and the time have
       ;; no section of their own.
       (:label "Options" :column 2
        :items ,(append
                 ;; A group of presets is one row of choices (for example
                 ;; Permissions).  A dangerous choice shows its detail as a
                 ;; caution when it is selected; rary has no warning face
                 ;; for a text.
                 (cl-loop for group in (toko-ui--groups presets)
                          for key = (toko-ui--group-key group)
                          for selected = (assoc (alist-get key values) presets)
                          collect `(:type chips :key ,key :value ,(car selected)
                                    ;; A red dot marks a dangerous choice.
                                    :options ,(cl-loop for (label _args _detail danger g) in presets
                                                       when (equal g group)
                                                       collect (list :value label :label label
                                                                     :color (and danger "#dc2626")
                                                                     :icon (and (not danger)
                                                                                (toko-ui--preset-icon label)))))
                          when (nth 3 selected)
                          collect `(:type text :face dim :text ,(concat "Caution: " (nth 2 selected))))
                 (cl-loop for (label _args detail danger group) in presets
                          unless group
                          collect (list :type 'toggle :key (toko-ui--flag-key label) :label label
                                        :detail (and danger (concat "Caution: " detail))
                                        :value (and (alist-get (toko-ui--flag-key label) values) t)))
                 `((:type toggle :key clear :label "Clear context first" :value ,clear)
                   ;; No label: the placeholder names the field, one line less.
                   (:type field :key extra :prompt "Extra arguments" :value ,(alist-get 'extra values)
                    :placeholder "Extra arguments: --flag value" :history toko-ui--extra-history
                    :error ,(and (stringp agent) (toko-ui--error #'toko-ui--extra agent values)))
                   (:type chips :key when :value ,when
                    :options ((:value now :label "Send now") (:value hour :label "In 1 hour")
                              (:value tomorrow :label "Tomorrow 9:00")
                              (:value pick :label "Date and time...")))
                   ,@(and (eq when 'pick) time
                          `((:type buttons
                             :buttons ((:key pick-time :label ,(concat (toko-ui--date time) " · Change...")))))))))
       ;; The context makes the prompt: its preview and the command line
       ;; come under it.  With several cards, the row Cards comes first;
       ;; Together has no Context row (the cards are the context), and
       ;; One per card has no preview (each card has its own prompt).
       (:column 2
        :label ,(cond ((not cards)
                       (format "Context · %s · %s" (toko--count (plist-get c :cards) "card")
                               (toko-ui--tokens (plist-get size :tokens))))
                      (each (format "Cards · %d sends · %s" (length cards)
                                    (toko-ui--tokens (plist-get size :tokens))))
                      (t (format "Cards · %d in one prompt · %s" (length cards)
                                 (toko-ui--tokens (plist-get size :tokens)))))
        :items (,@(and cards
                       `((:type chips :key cards :value ,(if each 'each 'together)
                          :options ((:value together :label "Together")
                                    (:value each :label "One per card")))))
                ,@(and (or (not cards) each)
                       (list (toko-ui--context-item context opts)))
                ,@(and (not each)
                       `((:type text :face code
                          ;; 2 lines with text: the dialog fits in a 1080p frame.
                          :text ,(let ((p (plist-get size :preview)))
                                   (if (string-empty-p p) "(empty card)"
                                     (string-join (take 2 (split-string p "\n" t "[ \t]*")) "\n"))))))
                ;; Not the footer: a footer has one line, and a long
                ;; command loses its end there.  A bad field leaves its
                ;; part out; its detail says why.
                (:type text :face dim
                 :text ,(or (and (stringp agent)
                                 (ignore-errors
                                   (toko-agent-describe-command
                                    agent (ignore-errors (toko-ui--model values)) context clear card
                                    (or (ignore-errors (toko-ui--extra agent values))
                                        (toko-agent-join-extra (plist-get a :kind)
                                                               (toko-ui--flags agent values) nil)))))
                            "No agent")))))))
     :buttons `((:key more :label ,(if more "Fewer options" "More options"))
                (:key cancel-button :label "Cancel" :hint "Esc")
                (:key send :label ,(if (eq when 'now) "Send" "Schedule") :hint "RET" :primary t)))))

(defun toko-ui--histories (agent)
  "Keep the history of the field Extra arguments, then load the one of AGENT.
AGENT nil loads nothing.  The field Custom model gets the custom models
of AGENT as its history."
  (when-let* ((old (plist-get toko-ui--send :history)))
    (setf (alist-get old toko-ui--extra-histories nil nil #'equal) toko-ui--extra-history))
  (setf (plist-get toko-ui--send :history) agent)
  (when agent
    (setq toko-ui--extra-history (alist-get agent toko-ui--extra-histories nil nil #'equal)
          toko-ui--model-history (toko-agent--custom-models agent))))

(defun toko-ui--agent-choices (agent &optional last)
  "Set the choices of the dialog to the last choices of AGENT.
LAST non-nil is a plist with the keys of the setting \"send:AGENT\"
\(`toko-agent--remember') that replaces them.  A model that the agent
does not have becomes Default, a context that the card does not have
becomes This card."
  (toko-ui--histories agent)
  (let* ((last (or last (toko-setting (concat "send:" agent))))
         (values (plist-get toko-ui--send :values))
         (model (plist-get last :model))
         (context (or (and (plist-get last :context) (intern (plist-get last :context)))
                      (alist-get 'context values))))
    (setf (alist-get 'model values) (if (member model (toko-ui--models agent)) model 'default)
          (alist-get 'context values)
          (if (plist-get (alist-get context (plist-get (plist-get toko-ui--send :options) :contexts))
                         :available)
              context 'card)
          (alist-get 'extra values) (combine-and-quote-strings (plist-get last :extra)))
    (let ((presets (toko-agent--presets (plist-get (toko-ui--agent agent) :kind)))
          (flags (plist-get last :flags)))
      (dolist (group (toko-ui--groups presets))
        (setf (alist-get (toko-ui--group-key group) values)
              ;; The first preset of GROUP without arguments, else the first one.
              (car (or (cl-find-if (lambda (p) (and (equal (nth 4 p) group) (null (nth 1 p)))) presets)
                       (cl-find group presets :key (lambda (p) (nth 4 p)) :test #'equal)))))
      (pcase-dolist (`(,label ,_args ,_detail ,_danger ,group) presets)
        (if group
            (when (member label flags)
              (setf (alist-get (toko-ui--group-key group) values) label))
          (setf (alist-get (toko-ui--flag-key label) values) (and (member label flags) t)))))
    (setf (plist-get toko-ui--send :values) values)))

(defun toko-ui--send-values (values)
  "Return the values of `toko-ui--send' with the panel VALUES over them.
The short dialog does not show all items: the others keep their values."
  (let ((all (copy-alist (plist-get toko-ui--send :values))))
    (pcase-dolist (`(,key . ,value) values)
      (setf (alist-get key all) value))
    all))

(defun toko-ui--send-show (&optional focus)
  "Show the Send dialog of `toko-ui--send', with the focus on the item FOCUS.
An item that the short dialog does not have shows the long dialog.  The
tab herdr-core has all its items in the short dialog."
  (when (and focus (not (memq focus '(agent model custom-model search terminal hc-when))))
    (setf (plist-get toko-ui--send :more) t))
  (rary-show-panel (append (and focus (list :focus focus)) (toko-ui--send-spec))
                   #'toko-ui--send-callback)
  (setf (plist-get toko-ui--send :values) (toko-ui--send-values (rary-panel-values))))

(defun toko-ui--send-change (values)
  "Answer a change of the Send dialog to VALUES, then show the new state.
\"Add an agent...\" shows the panel Add an agent.  \"Custom...\" shows
its field and starts its edit.  \"Date and time...\" shows the time
picker (see `toko-ui--send-pick')."
  (let* ((old (plist-get toko-ui--send :values))
         (key (car (cl-find-if-not (lambda (kv) (equal (cdr kv) (alist-get (car kv) old))) values)))
         (value (alist-get key values)))
    (setf (plist-get toko-ui--send :values) (toko-ui--send-values values))
    (if (and (eq key 'agent) (eq value 'custom))
        (progn (setf (alist-get 'agent (plist-get toko-ui--send :values)) (alist-get 'agent old))
               (toko-ui--add-panel))
      (when (eq key 'agent)
        (toko-ui--agent-choices value))
      (when (eq key 'tab)
        (toko-set-setting "send-tab" (symbol-name value))
        (when (eq value 'herdr)
          (toko-ui--herdr-refresh)))
      (rary-panel-update (toko-ui--send-spec))
      ;; The next change compares with the values that show.
      (setf (plist-get toko-ui--send :values) (toko-ui--send-values (rary-panel-values)))
      (pcase (cons key value)
        ('(model . custom) (rary-panel-edit 'custom-model))
        ('(when . pick) (toko-ui--send-pick 'at (alist-get 'when old)))
        ('(hc-when . pick) (toko-ui--send-pick 'hc-at (alist-get 'hc-when old)))))))

(defun toko-ui--send-pick (key back)
  "Show the time picker of the Send dialog for the value KEY, `at' or `hc-at'.
Choose sets KEY to the time as a text \"%F %H:%M\" and its chips
\(`when' or `hc-when') to `pick', then shows the dialog again.  Cancel
shows the dialog again; when KEY has no good time, the chips get BACK."
  (let ((chips (if (eq key 'at) 'when 'hc-when)))
    (toko-ui-read-time
     "Send at" (ignore-errors (toko-ui--parse-time (alist-get key (plist-get toko-ui--send :values))))
     (lambda (time)
       (setf (alist-get key (plist-get toko-ui--send :values)) (format-time-string "%F %H:%M" time)
             (alist-get chips (plist-get toko-ui--send :values)) 'pick)
       (toko-ui--send-show chips))
     (lambda ()
       (unless (ignore-errors (toko-ui--parse-time (alist-get key (plist-get toko-ui--send :values))))
         (setf (alist-get chips (plist-get toko-ui--send :values)) back))
       (toko-ui--send-show chips)))))

(defun toko-ui--send-target ()
  "Return the node of the card of the Send dialog, or the list of its nodes.
A list has 2 or more nodes, in reading order.  A node that went is nil."
  (if-let* ((nodes (plist-get toko-ui--send :nodes)))
      (mapcar #'rary-node nodes)
    (rary-node (plist-get toko-ui--send :node))))

(defun toko-ui--send-go (values)
  "Send the card or the cards of the dialog with VALUES.
A bad field shows the dialog again with the focus on it; a bad time
shows the time picker."
  (if (eq (alist-get 'tab values) 'herdr)
      (toko-ui--herdr-go values)
    (toko-ui--direct-go values)))

(defun toko-ui--direct-go (values)
  "Send the card or the cards of the tab Direct with VALUES."
  (let ((node (toko-ui--send-target))
        (agent (alist-get 'agent values))
        (field 'custom-model))
    (unless (and (stringp agent) (if (consp node) (cl-every #'identity node) node))
      (setq toko-ui--send nil)
      (user-error (if (stringp agent) "The card is not on the board" "Choose an agent, or add one")))
    (pcase-let ((`(,model ,extra ,time)
                 (condition-case err
                     (list (toko-ui--model values)
                           (progn (setq field 'extra) (toko-ui--extra agent values))
                           (progn (setq field 'at) (toko-ui--time values)))
                   (user-error
                    (setf (plist-get toko-ui--send :values) values)
                    (if (eq field 'at)
                        (toko-ui--send-pick 'at 'now)
                      (toko-ui--send-show field))
                    (signal (car err) (cdr err))))))
      (toko-ui--histories nil)
      (let ((replace (plist-get toko-ui--send :replace))
            (send (lambda (node)
                    (toko-agent-send node agent :model model :context (alist-get 'context values)
                                     :clear (alist-get 'clear values) :when time :extra extra))))
        (setq toko-ui--send nil)
        (let ((new (if (and (consp node) (eq (alist-get 'cards values) 'each))
                       (car (last (mapcar send node)))
                     (funcall send node))))
          (when replace
            (funcall replace new))
          new)))))

(defun toko-ui--send-callback (action values)
  "Answer the ACTION of the Send dialog with its VALUES.
More options and Fewer options show the dialog again, long or short.
The button of the chosen time shows the time picker again."
  (pcase action
    ('change (toko-ui--send-change values))
    ('send (toko-ui--send-go (toko-ui--send-values values)))
    ('new-session (setf (plist-get toko-ui--send :values) (toko-ui--send-values values))
                  (toko-ui--session-panel))
    ('refresh (toko-ui--herdr-refresh))
    ('add-machine (setf (plist-get toko-ui--send :values) (toko-ui--send-values values))
                  (toko-ui--machine-panel))
    ((or 'pick-time 'hc-pick-time)
     (setf (plist-get toko-ui--send :values) (toko-ui--send-values values))
     (toko-ui--send-pick (if (eq action 'pick-time) 'at 'hc-at) 'now))
    ('more (setf (plist-get toko-ui--send :values) (toko-ui--send-values values))
           (setq toko-ui--send-more (not (plist-get toko-ui--send :more)))
           (setf (plist-get toko-ui--send :more) toko-ui--send-more)
           (toko-ui--send-show))
    (_ (toko-ui--histories nil)
       (setq toko-ui--send nil))))

;;;###autoload
(defun toko-send-dialog (node &optional later planned)
  "Show the Send dialog of the card NODE on its board.
NODE can also be a list of 2 or more card nodes, in reading order: the
dialog sends these cards, Together (one send, the default) or One per
card.  It starts with the last choices: `RET' sends at once.  The
dialog is short (the agent and the model); its button More options
shows all options, and the next dialog of the session is long too.
With LATER non-nil, the dialog is long, the time is \"Date and
time...\" and the time picker shows over it at once (see
`toko-ui--send-pick'): Choose shows the dialog ready to schedule.  A
planned send with a time shows its time.  PLANNED non-nil is a planned
send of `toko-queue-planned' with the key :replace, a function: the
dialog is long and starts with the choices of PLANNED, and Send calls
:replace with the value of `toko-agent-send'.
The dialog opens on the tab of the last send, Direct or herdr-core.
The tab herdr-core sends to a terminal of hc: see `toko-ui--herdr-spec'.
A reply to an answer of a terminal of hc, and a planned send to it,
open on that tab with that terminal.  Interactively, use the selected
card or cards."
  (interactive (list (toko-agent--selection)))
  (let* ((nodes (and (consp node) (cdr node) (mapcar #'rary-node-id node)))
         (node (if (consp node) (car node) node))
         (opts (toko-agent-send-options (or (mapcar #'rary-node nodes) node)))
         (d (plist-get opts :defaults))
         (agents (plist-get opts :agents))
         (agent (plist-get d :agent))
         (herdr (or (and (toko-agent--herdr-p (plist-get planned :agent))
                         (toko-herdr-agent--address (plist-get planned :agent)))
                    (and (not planned) (toko-herdr-agent-parent (plist-get (plist-get opts :card) :id)))))
         (planned-herdr (and herdr planned))
         (planned (and (not planned-herdr) planned))
         (agent (cond (planned (plist-get planned :agent))
                      ((plist-get (cl-find agent agents :key (lambda (a) (plist-get a :name)) :test #'equal)
                                  :program-found)
                       agent)
                      (t (plist-get (cl-find-if (lambda (a) (plist-get a :program-found)) agents) :name))))
         (at (plist-get planned :at)))
    (setq toko-ui--send (list :node (rary-node-id node) :nodes nodes :options opts
                              :more (or (and planned t) toko-ui--send-more)
                              :replace (plist-get planned :replace)
                              :values (append (list (cons 'agent agent)
                                                    (cons 'model 'default)
                                                    (cons 'context (plist-get d :context))
                                                    (cons 'clear (plist-get planned :clear))
                                                    (cons 'when (if (or later at) 'pick 'now)))
                                              (and at (list (cons 'at (format-time-string "%F %H:%M" at))))
                                              (and nodes (list (cons 'cards 'together)))
                                              (toko-ui--herdr-values herdr planned-herdr later))))
    (when agent
      (toko-ui--agent-choices
       agent (and planned
                  (pcase-let ((`(,flags . ,rest) (toko-agent-split-extra (plist-get (toko-ui--agent agent) :kind)
                                                                          (plist-get planned :extra))))
                    (list :model (plist-get planned :model) :flags flags :extra rest
                          :context (symbol-name (or (plist-get planned :context) 'card)))))))
    (let ((model (if planned (plist-get planned :model) (plist-get d :model)))
          (values (plist-get toko-ui--send :values)))
      ;; The model of the defaults is the last model of the last agent.
      (cond ((and (not planned) (not (equal agent (plist-get d :agent)))))
            ((member model (toko-ui--models agent)) (setf (alist-get 'model values) model))
            ;; A planned send keeps its custom model.
            ((and planned model) (setf (alist-get 'model values) 'custom
                                       (alist-get 'custom-model values) model)))
      (setf (plist-get toko-ui--send :values) values))
    (let ((hc (eq (alist-get 'tab (plist-get toko-ui--send :values)) 'herdr)))
      (when hc
        (toko-ui--herdr-refresh))
      (toko-ui--send-show (cond ((not hc) (and later 'when))
                                (later 'hc-when)
                                (t (toko-ui--herdr-focus herdr))))
      (when later
        (toko-ui--send-pick (if hc 'hc-at 'at) 'now)))))

;;; The tab herdr-core

(defun toko-ui--herdr-values (address planned later)
  "Return the first values of the tab herdr-core of a new Send dialog.
ADDRESS non-nil is the terminal to select, and the tab is herdr-core;
else the tab and the terminal are the ones of the last send.  PLANNED
is a planned send to a terminal, LATER non-nil asks for a time."
  (let ((at (plist-get planned :at)))
    (append (list (cons 'tab (if (or address (equal (toko-setting "send-tab") "herdr")) 'herdr 'direct))
                  (cons 'terminal (or address (toko-setting "herdr-terminal")))
                  (cons 'search "")
                  (cons 'hc-when (cond ((or later at) 'pick) (planned 'idle) (t 'now)))
                  (cons 'hc-clear (plist-get planned :clear)))
            (and at (list (cons 'hc-at (format-time-string "%F %H:%M" at)))))))

(defun toko-ui--herdr-focus (address)
  "Return the item that has the focus first on the tab herdr-core, or nil.
The list of the terminals when ADDRESS shows in it (a reply goes to its
terminal: RET sends), else the search field."
  (and (toko-herdr-agent-installed-p)
       (if (and address (cl-find address (toko-herdr-agent-terminals)
                                 :key (lambda (term) (plist-get term :address)) :test #'equal))
           'terminal
         'search)))

(defun toko-ui--herdr-refresh ()
  "List the terminals of hc again, then show them in the Send dialog."
  (let ((board (current-buffer)))
    (toko-herdr-agent-refresh
     (lambda ()
       (when (buffer-live-p board)
         (with-current-buffer board
           (when (and toko-ui--send (rary-panel)
                      (eq (alist-get 'tab (plist-get toko-ui--send :values)) 'herdr)
                      (equal (plist-get (rary-panel) :title) (plist-get (toko-ui--herdr-spec) :title)))
             (rary-panel-update (toko-ui--herdr-spec)))))))))

(defun toko-ui--herdr-match (query term)
  "Return non-nil when each word of QUERY is in a field of the terminal TERM.
The fields are the name, the place, the folder, the agent and the
machine."
  (let ((text (downcase (string-join (delq nil (list (plist-get term :name) (plist-get term :where)
                                                     (plist-get term :cwd) (plist-get term :agent)
                                                     (or (plist-get term :machine) "this computer")))
                                     " "))))
    (cl-every (lambda (word) (string-search word text)) (split-string (downcase query) nil t))))

;; Ready terminals first: the user sees at once where a send can go.
(defconst toko-ui--statuses
  '((idle 0 "#16a34a") (done 0 "#16a34a") (working 1 "#2563eb") (blocked 2 "#d97706"))
  "The order and the dot color of the statuses of a terminal of hc.
Idle and done are ready: done is a turn that ended.  Another status
comes last, with a gray dot.")

(defun toko-ui--herdr-row (term runs &optional machine)
  "Return the choice row of the terminal TERM of hc.
RUNS is the value of `toko-agent-runs'.  The dot and the badge show the
status, the badge also the number of queued sends.  MACHINE non-nil
shows the machine of TERM in the detail."
  (let* ((address (plist-get term :address))
         (key (toko-herdr-agent-key address))
         (status (toko-herdr-agent--status address))
         (queued (cl-count-if (lambda (r) (and (equal (plist-get r :agent) key) (plist-get r :queued)))
                              runs))
         (where (plist-get term :where))
         (title (or (plist-get term :name) where address))
         (cwd (plist-get term :cwd)))
    (list :value address :title title
          :color (or (nth 2 (assq status toko-ui--statuses)) "#9ca3af")
          :detail (string-join
                   (delq nil (list (toko-herdr-agent--program (plist-get term :agent))
                                   (and machine (plist-get term :machine))
                                   (and (not (equal where title)) where)
                                   (and cwd (if (plist-get term :machine) cwd (abbreviate-file-name cwd)))))
                   " · ")
          :badge (concat (if (eq status 'blocked) "needs you" (symbol-name (or status 'unknown)))
                         (and (> queued 0) (format " · %d queued" queued))))))

(defun toko-ui--herdr-rows (query)
  "Return the rows of the terminals of hc that match QUERY.
Recent comes first: the last 3 terminals of a send (the setting
\"herdr-recent\").  Then this computer, then each machine, with its
other terminals, ready ones first.  A group is a header row that
cannot be selected, with its number of terminals; an unreachable
machine shows its short reason."
  (let* ((list toko-herdr-agent--list)
         (terms (cl-remove-if-not (lambda (term) (toko-ui--herdr-match query term))
                                  (toko-herdr-agent-terminals)))
         (recent (take 3 (delq nil (mapcar (lambda (address)
                                             (cl-find address terms :key (lambda (term) (plist-get term :address))
                                                      :test #'equal))
                                           (toko-setting "herdr-recent")))))
         (terms (cl-stable-sort (cl-remove-if (lambda (term) (memq term recent)) terms) #'<
                                :key (lambda (term)
                                       (or (nth 1 (assq (toko-herdr-agent--status (plist-get term :address))
                                                        toko-ui--statuses))
                                           3))))
         (runs (toko-agent-runs)))
    (append
     (and recent
          (cons '(:value recent :title "Recent" :disabled t)
                (mapcar (lambda (term) (toko-ui--herdr-row term runs t)) recent)))
     (cl-loop
      for machine in (delete-dups (append (list nil)
                                          (mapcar (lambda (m) (plist-get m :name)) (plist-get list :machines))
                                          (mapcar (lambda (term) (plist-get term :machine)) terms)))
      for mine = (cl-remove-if-not (lambda (term) (equal (plist-get term :machine) machine)) terms)
      for info = (cl-find machine (plist-get list :machines) :key (lambda (m) (plist-get m :name))
                          :test #'equal)
      for down = (and info (not (equal (plist-get info :state) "connected")))
      when (or mine (and down (toko-ui--herdr-match query (list :machine machine))))
      collect (list :value (cons 'machine machine) :disabled t
                    :title (format "%s · %s" (or machine "This computer")
                                   (if down (string-replace "_" " " (plist-get info :state)) (length mine)))
                    :detail (and down (plist-get info :why)
                                 (car (last (split-string (plist-get info :why) ": ")))))
      and append (mapcar (lambda (term) (toko-ui--herdr-row term runs)) mine)))))

(defun toko-ui--herdr-time (values)
  "Return the float time of the tab herdr-core VALUES, or nil.
Signal a `user-error' when the time of Date and time... is bad."
  (and (eq (alist-get 'hc-when values) 'pick)
       (toko-ui--parse-time (alist-get 'hc-at values))))

(defun toko-ui--herdr-spec ()
  "Return the panel spec of the tab herdr-core of the Send dialog.
Two columns.  At the left: a search field over the agent terminals of
hc (name, place, folder, agent and machine), the list of the terminals
\(see `toko-ui--herdr-rows'), and the buttons New session... (claude or
pi in a new terminal, then the send), Add a machine... (see
`toko-ui--machine-panel') and Refresh.  At
the right: When (Now, When idle, Date and time...), the context and Clear
context first.  Without hc, it says so."
  (let* ((opts (plist-get toko-ui--send :options))
         (values (plist-get toko-ui--send :values))
         (cards (plist-get opts :cards))
         (query (or (alist-get 'search values) ""))
         (installed (toko-herdr-agent-installed-p))
         (rows (and installed (toko-ui--herdr-rows query)))
         (enabled (mapcar (lambda (r) (plist-get r :value))
                          (cl-remove-if (lambda (r) (plist-get r :disabled)) rows)))
         (terminal (if (member (alist-get 'terminal values) enabled) (alist-get 'terminal values) (car enabled)))
         (term (and terminal (toko-herdr-agent--terminal terminal)))
         (when (alist-get 'hc-when values))
         (time (ignore-errors (toko-ui--herdr-time values)))
         (context (or (alist-get 'context values) 'card))
         (error (and (toko-herdr-error-p toko-herdr-agent--list) (plist-get toko-herdr-agent--list :error))))
    (list
     :title (if cards
                (format "Send %d cards" (length cards))
              (format "Send \"%s\"" (truncate-string-to-width
                                     (plist-get (plist-get opts :card) :title) 48 nil nil "...")))
     :icon (toko--icon "send")
     :columns (toko-ui--columns (plist-get toko-ui--send :more))
     :footer (cond ((not term) nil)
                   (time (format "To %s · %s" (toko-herdr-agent-label term) (toko-ui--date time)))
                   (t (format "To %s" (toko-herdr-agent-label term))))
     :sections
     `((:items ((:type chips :key tab :value herdr :options ,toko-ui--tabs)))
       (:label "Terminal"
        :items
        ,(if (not installed)
             '((:type text :text "hc is not installed.")
               (:type text :face dim
                :text "Install Herdr: hc runs claude and pi in terminals that stay alive. Then its agents show here."))
           `((:type field :key search :list terminal :submit t :prompt "Search" :value ,query
              :placeholder "Search: name, place, folder, agent, machine")
             ,(if rows
                  `(:type choice :key terminal :radio nil :value ,terminal :rows ,rows)
                `(:type text :face dim
                  :text ,(cond (error (format "hc failed: %s" error))
                               ((not toko-herdr-agent--list) "Reading the terminals of hc...")
                               ((not (string-empty-p query)) "Nothing matches.")
                               (t "No agent runs in a terminal of hc. Use New session..."))))
             (:type buttons :buttons ((:key new-session :label "New session...")
                                      (:key add-machine :label "Add a machine...")
                                      (:key refresh :label "Refresh"))))))
       (:label "When" :column 2
        :items ((:type chips :key hc-when :value ,when
                 :options ((:value now :label "Now") (:value idle :label "When idle")
                           (:value pick :label "Date and time...")))
                ,@(and (eq when 'pick) time
                       `((:type buttons
                          :buttons ((:key hc-pick-time :label ,(concat (toko-ui--date time) " · Change..."))))))))
       (:label "Context" :column 2
        :items (,@(and (not cards) (list (toko-ui--context-item context opts)))
                (:type toggle :key hc-clear :label "Clear context first" :value ,(alist-get 'hc-clear values)))))
     :buttons `((:key cancel-button :label "Cancel" :hint "Esc")
                (:key send :label ,(if (eq when 'pick) "Schedule" "Send") :hint "RET" :primary t)))))

(defun toko-ui--herdr-go (values)
  "Send the card or the cards of the dialog to the terminal of hc of VALUES.
Several cards go in one prompt.  A bad time shows the time picker."
  (let ((node (toko-ui--send-target))
        (address (alist-get 'terminal values)))
    (unless (and (stringp address) (toko-herdr-agent-installed-p))
      (user-error "Choose a terminal of hc"))
    (unless (if (consp node) (cl-every #'identity node) node)
      (setq toko-ui--send nil)
      (user-error "The card is not on the board"))
    (let ((when (condition-case err
                    (or (toko-ui--herdr-time values) (and (eq (alist-get 'hc-when values) 'idle) 'idle))
                  (user-error
                   (setf (plist-get toko-ui--send :values) values)
                   (toko-ui--send-pick 'hc-at 'now)
                   (signal (car err) (cdr err)))))
          (replace (plist-get toko-ui--send :replace)))
      (setq toko-ui--send nil)
      (let ((new (toko-agent-send node (toko-herdr-agent-key address)
                                  :context (alist-get 'context values) :clear (alist-get 'hc-clear values)
                                  :when when)))
        (when replace
          (funcall replace new))
        new))))

(defun toko-ui--session-spec (values)
  "Return the panel spec of New session, with its VALUES."
  (let ((machines (cl-loop for m in (plist-get toko-herdr-agent--list :machines)
                           when (equal (plist-get m :state) "connected")
                           collect (list :value (plist-get m :name) :label (plist-get m :name)))))
    (list :title "New session" :icon (toko--icon "plus") :width 460
          :sections
          `((:items ((:type field :key name :label "Name" :value ,(alist-get 'name values)
                      :placeholder "toko")
                     (:type field :key folder :label "Folder" :value ,(alist-get 'folder values)
                      :detail "On another machine, a folder without a leading / starts at its home.")
                     ;; The dialog shows the folders of this computer only.
                     (:type buttons :buttons ((:key browse :label "Browse..."
                                               :disabled ,(not (eq (alist-get 'machine values) 'local)))))
                     (:type chips :key program :value ,(alist-get 'program values)
                      :options ((:value "claude" :label "claude") (:value "pi" :label "pi")))
                     (:type chips :key machine :value ,(alist-get 'machine values)
                      :options ((:value local :label "This computer") ,@machines)))))
          :buttons '((:key cancel-button :label "Cancel" :hint "Esc")
                     (:key start :label "Start and send" :hint "RET" :primary t)))))

(defun toko-ui--session-panel ()
  "Show the panel New session in place of the Send dialog.
Start and send starts the program, then sends the card to the new
terminal.  Browse... chooses the folder in the file dialog.  Cancel
goes back to the Send dialog."
  (rary-show-panel
   (toko-ui--session-spec (list (cons 'name "toko")
                                (cons 'folder (abbreviate-file-name (toko-board-directory)))
                                (cons 'program "claude")
                                (cons 'machine 'local)))
   (lambda (action values)
     (pcase action
       ('change (rary-panel-update (toko-ui--session-spec values)))
       ('browse (when-let* ((dir (toko-ui--browse "Folder: " (alist-get 'folder values) t)))
                  (setf (alist-get 'folder values) (abbreviate-file-name dir)))
                (rary-panel-update (toko-ui--session-spec values)))
       ('start (toko-ui--session-start values))
       (_ (toko-ui--send-show))))))

(defun toko-ui--browse (prompt value &optional directory-p)
  "Return a file chosen in the file dialog of the system, or nil.
PROMPT is the dialog title.  VALUE is the text of the field: the dialog
opens at that folder, else at its parent folder, else at the board
directory.  DIRECTORY-P non-nil chooses a folder."
  (let* ((path (expand-file-name (string-trim (or value "")) (toko-board-directory)))
         (dir (if (file-directory-p path) path (file-name-directory path))))
    (toko-browse-path prompt (file-name-as-directory
                              (if (file-directory-p dir) dir (expand-file-name (toko-board-directory))))
                      directory-p)))

(defun toko-ui--session-start (values)
  "Start the program of VALUES of New session in a new terminal of hc.
Then send the card of the Send dialog to it, with the options of the
dialog.  The send waits until the new agent is idle, or until its time."
  (let* ((name (string-trim (alist-get 'name values "")))
         (folder (string-trim (alist-get 'folder values "")))
         (machine (and (stringp (alist-get 'machine values)) (alist-get 'machine values)))
         (program (alist-get 'program values))
         (send toko-ui--send)
         (board (current-buffer)))
    (setq toko-ui--send nil)
    (message "Starting %s..." program)
    (toko-herdr-start
     (if (string-empty-p name) "toko" name) (and (not (string-empty-p folder)) folder)
     (list program) machine
     (lambda (address)
       (if (toko-herdr-error-p address)
           (message "toko: %s did not start: %s" program (plist-get address :error))
         (toko-herdr-agent-refresh)
         (when (buffer-live-p board)
           (with-current-buffer board
             (let* ((toko-ui--send send)
                    (values (plist-get send :values)))
               (toko-ui--herdr-go (append (list (cons 'terminal address)
                                                (cons 'hc-when (if (eq (alist-get 'hc-when values) 'pick)
                                                                   'pick 'idle)))
                                          values))))))))))

;;; Add a machine

(defun toko-ui--ssh-hosts ()
  "Return the Host names of ~/.ssh/config, without the patterns."
  (when (file-readable-p "~/.ssh/config")
    (with-temp-buffer
      (insert-file-contents "~/.ssh/config")
      (let ((case-fold-search t) (hosts nil))
        (while (re-search-forward "^[ \t]*Host[ \t]+\\(.+\\)" nil t)
          (dolist (host (split-string (match-string 1)))
            (unless (string-match-p "[*?!]" host)
              (push host hosts))))
        (nreverse hosts)))))

(defun toko-ui--machine-spec (values &optional error)
  "Return the panel spec of Add a machine, with its VALUES.
ERROR non-nil is the error of the field SSH target."
  (list :title "Add a machine" :icon (toko--icon "terminal") :width 460
        :sections
        `((:items ((:type field :key target :label "SSH target" :value ,(alist-get 'target values)
                    :placeholder "tower, user@10.0.0.7, user@host:2222" :submit t
                    :completions ,(toko-ui--ssh-hosts) :error ,error)
                   (:type field :key name :label "Name" :value ,(alist-get 'name values)
                    :placeholder "the host name" :submit t)
                   (:type text :face dim
                    :text "hc reaches the machine with ssh. The ssh key must work without a password. hc copies itself to the machine when it has no hc."))))
        :buttons '((:key cancel-button :label "Cancel" :hint "Esc")
                   (:key add :label "Add" :hint "RET" :primary t))))

(defun toko-ui--machine-panel (&optional values error)
  "Show the panel Add a machine in place of the Send dialog.
VALUES are its values, ERROR the error of its field SSH target.  Add
runs \"hc machine add\"; Cancel goes back to the Send dialog."
  (rary-show-panel
   (toko-ui--machine-spec values error)
   (lambda (action values)
     (pcase action
       ('change (rary-panel-update (toko-ui--machine-spec values)))
       ('add (toko-ui--machine-add values))
       (_ (toko-ui--send-show))))))

(defun toko-ui--machine-add (values)
  "Add the machine of VALUES of the panel Add a machine to hc.
Then list the terminals again and show the Send dialog on the tab
herdr-core.  A failure shows the panel again with the error of hc."
  (let ((target (string-trim (alist-get 'target values "")))
        (name (string-trim (alist-get 'name values "")))
        (board (current-buffer)))
    (if (string-empty-p target)
        (toko-ui--machine-panel values "Type the ssh target of the machine")
      (message "Adding %s..." target)
      (toko-herdr-machine-add
       target (and (not (string-empty-p name)) name)
       (lambda (result)
         (when (buffer-live-p board)
           (with-current-buffer board
             ;; The dialog shows again only when no other panel came.
             (let ((back (and toko-ui--send (not (rary-panel)))))
               (cond ((not (toko-herdr-error-p result))
                      (message "Machine %s added" result)
                      (when back
                        (toko-ui--send-show))
                      (toko-ui--herdr-refresh))
                     (back (toko-ui--machine-panel values (plist-get result :error)))
                     (t (message "toko: %s was not added: %s" target (plist-get result :error))))))))))))

;;; Add an agent

(defconst toko-ui--kinds
  '((claude . "Claude Code in print mode, with conversations")
    (pi . "pi in print mode, with conversations")
    (plain . "Any program that reads the prompt on its standard input"))
  "The kinds of an agent, with their description.")

(defvar-local toko-ui--add nil
  "In a board buffer, the values of the panel Add an agent, an alist.")

(defun toko-ui--agent-name (kind program)
  "Return the default name of a new agent of KIND and PROGRAM.
It is the kind name, or PROGRAM for a plain agent, with a number when
an agent has that name."
  (let ((base (if (eq kind 'plain) (if (string-empty-p program) "agent" program) (symbol-name kind))))
    (cl-loop for n from 1
             for name = (if (= n 1) base (format "%s %d" base n))
             unless (assoc name (toko-agent-list)) return name)))

(defun toko-ui--add-directory (dir)
  "Return the directory DIR of a new agent, or nil for the board directory.
Signal a `user-error' when DIR does not exist."
  (let ((dir (string-trim dir)))
    (unless (and (not (string-empty-p dir)) (file-directory-p (expand-file-name dir)))
      (user-error "This directory does not exist"))
    ;; The board directory: the agent follows the board.
    (unless (equal (file-name-as-directory (expand-file-name dir))
                   (file-name-as-directory (expand-file-name (toko-board-directory))))
      (abbreviate-file-name (file-name-as-directory (expand-file-name dir))))))

(defun toko-ui--add-spec ()
  "Return the panel spec of Add an agent, with the values of `toko-ui--add'."
  (let* ((v toko-ui--add)
         (kind (alist-get 'kind v))
         (program (string-trim (alist-get 'program v "")))
         (name (string-trim (alist-get 'name v "")))
         (models (alist-get 'models v ""))
         (dir (alist-get 'directory v "")))
    (list :title "Add an agent"
          :icon (toko--icon "plus")
          ;; The kind and the name at the left, the models and the directory at the right.
          :columns '(340 340)
          :sections
          `((:label "Kind"
             :items ((:type chips :key kind :value ,kind
                      :options ,(mapcar (lambda (k) (list :value (car k) :label (symbol-name (car k))))
                                        toko-ui--kinds))
                     (:type text :face dim :text ,(alist-get kind toko-ui--kinds))))
            (:items (,@(and (eq kind 'plain)
                            `((:type field :key program :label "Program" :value ,(alist-get 'program v)
                               :placeholder "A program on the PATH"
                               :error ,(and (not (string-empty-p program))
                                             (not (toko-agent--find-program
                                                   program (and (not (string-blank-p dir)) (string-trim dir))))
                                             (format "%s is not on the PATH" program)))
                              (:type buttons :buttons ((:key browse-program :label "Browse...")))))
                     (:type field :key name :label "Name" :value ,(alist-get 'name v)
                      :placeholder ,(toko-ui--agent-name kind program)
                      :error ,(and (assoc name (toko-agent-list)) (format "The agent %s exists" name)))))
            (:column 2
             :items (,@(unless (eq kind 'plain)
                         `((:type field :key models :label "Models" :value ,models
                            :placeholder "opus sonnet (empty: the default model)"
                            :error ,(toko-ui--error (lambda () (mapc #'toko-agent--check-model
                                                                     (split-string models)))))))
                     (:type field :key directory :label "Directory" :value ,dir
                      ,@(condition-case err
                            (and (not (toko-ui--add-directory dir))
                                 '(:detail "The board directory: the agent follows the board"))
                          (user-error (list :error (error-message-string err)))))
                     (:type buttons :buttons ((:key browse-directory :label "Browse..."))))))
          :buttons '((:key cancel-button :label "Cancel" :hint "Esc")
                     (:key add :label "Add" :hint "RET" :primary t)))))

(defun toko-ui--add-agent (values)
  "Add the agent of the VALUES of the panel Add an agent to the table agents.
Return its name.  A bad value is a `user-error'."
  (let* ((kind (alist-get 'kind values))
         (program (string-trim (alist-get 'program values "")))
         (name (string-trim (alist-get 'name values "")))
         (dir (toko-ui--add-directory (alist-get 'directory values ""))))
    (toko-agent-add (if (string-empty-p name) (toko-ui--agent-name kind program) name) kind
                    :program (and (eq kind 'plain) (not (string-empty-p program)) program)
                    :models (and (not (eq kind 'plain)) (split-string (alist-get 'models values "")))
                    :directory dir)))

(defun toko-ui--add-callback (action values)
  "Answer the ACTION of the panel Add an agent with its VALUES.
Add and Cancel go back to the Send dialog; after Add, the new agent is
selected there.  A bad value shows the panel again.  Browse... chooses
the program or the directory in the file dialog."
  (setq toko-ui--add values)
  (pcase action
    ('change (rary-panel-update (toko-ui--add-spec)))
    ;; A program file: its absolute name, a process does not expand "~".
    ('browse-program
     (when-let* ((file (toko-ui--browse "Program: " (alist-get 'program values))))
       (setf (alist-get 'program toko-ui--add) file))
     (rary-panel-update (toko-ui--add-spec)))
    ('browse-directory
     (when-let* ((dir (toko-ui--browse "Directory: " (alist-get 'directory values) t)))
       (setf (alist-get 'directory toko-ui--add) (abbreviate-file-name dir)))
     (rary-panel-update (toko-ui--add-spec)))
    ('add
     (let ((name (condition-case err
                     (toko-ui--add-agent values)
                   (user-error (rary-show-panel (toko-ui--add-spec) #'toko-ui--add-callback)
                               (signal (car err) (cdr err))))))
       (setf (plist-get toko-ui--send :options)
             (toko-agent-send-options (toko-ui--send-target))
             (alist-get 'agent (plist-get toko-ui--send :values)) name)
       (toko-ui--agent-choices name)
       (toko-ui--send-show)))
    (_ (toko-ui--send-show))))

(defun toko-ui--add-panel ()
  "Show the panel Add an agent in place of the Send dialog."
  (setq toko-ui--add (list (cons 'kind 'claude)
                           (cons 'directory (abbreviate-file-name (toko-board-directory)))))
  (rary-show-panel (toko-ui--add-spec) #'toko-ui--add-callback))

;;; Welcome and help

(defconst toko-ui--root (file-name-directory (directory-file-name toko--icons))
  "Directory of the files of toko.")

(defun toko-ui--help-spec ()
  "Return the panel spec of the welcome panel.
Its banner is the logo of toko at rest (see toko-logo.el)."
  (list :title "Welcome to toko.el"
        ;; One sentence on each centered line.
        :subtitle (concat "Cards of Org or Markdown text, with tags, on boards.\n"
                          "Send a card to an agent: its answer comes back as a linked card.")
        :banner (list :svg (toko-logo-svg 0 0 0 0 nil (toko-logo-ink)) :height 88)
        ;; Two columns of keys: the panel is wide and low.
        :columns '(360 420)
        :sections
        (cl-flet ((rows (list) (mapcar (lambda (r) (cons (toko--key (car r)) (cdr r))) list)))
          `((:label "Cards"
             :items ((:type keys
                      :rows ,(append
                              (rows `((rary-new-node . "New card (or a double click)")
                                     (rary-activate . "Edit the selected card")
                                     (toko-set-format . "Format: Org or Markdown")
                                     (toko-send-to-agent . "Send to agent")
                                     (toko-remind . "Remind me at a time")
                                     (toko-thread . "View thread")
                                     (toko-archive . ,(format "Archive (%s shows the archived cards)"
                                                              (toko--key 'toko-toggle-archived)))
                                     (toko-help . "This help")))
                              ;; On the selected live node of a herdr-core agent.
                              '(("1 to 9" . "Answer an agent that needs you"))))))
            (:label "Boards and search" :column 2
             :items ((:type keys
                      :rows (,@(rows '((toko-boards-panel . "Boards")
                                       (toko-library . "Library: find a card")
                                       (toko-goto-latest . "Go to the latest card")
                                       (rary-search . "Search the text of the cards")
                                       (toko-board-text . "Board as text: search, spell check, screen reader")
                                       (toko-tags . "Tag list: color, style and order")
                                       (toko-palette . "Command palette")
                                       (toko-tasks . "Tasks: running and planned sends, answers")
                                       (toko-tasks-next . "Open the next answer or reminder")
                                       (toko-stack-collapse . "Collapse chain into a stack")
                                       (toko-tidy-chain . "Tidy chain: answers in a column")))
                             (,(toko-ui--capture-key) . "Capture text from any buffer")))))))
        :buttons '((:key guide :label "Open the guide")
                   (:key agent-guide :label "Agent guide")
                   (:key import :label "Import...")
                   (:key close :label "Close" :hint "RET" :primary t))))

(defun toko-ui--help-callback (action _values)
  "Answer the ACTION of the welcome panel."
  (unless (eq action 'change)
    (toko-set-setting "welcome-seen" t)
    (pcase action
      ('guide (toko-ui--open-guide "docs/manual.md"))
      ('agent-guide (toko-agent-guide))
      ('import (call-interactively #'toko-import)))))

(defun toko-ui--open-guide (file)
  "Show FILE, a file of toko, read only, at its top, in the other window."
  (view-file-other-window (expand-file-name file toko-ui--root))
  (goto-char (point-min)))

;;;###autoload
(defun toko-agent-guide ()
  "Show the guide of the agent features, docs/agents-guide.md, read only."
  (interactive)
  (toko-ui--open-guide "docs/agents-guide.md"))

;;;###autoload
(defun toko-help ()
  "Show the welcome panel: what toko.el is, the first keys, the guide.
Outside a board, show the last board first."
  (interactive)
  (unless toko--board
    (toko))
  (toko-logo-reset)
  (rary-show-panel (toko-ui--help-spec) #'toko-ui--help-callback))

(defun toko-ui-welcome ()
  "Show the welcome panel on a new database: no card and no `welcome-seen'."
  (unless (or (toko-setting "welcome-seen") (toko--select "SELECT 1 FROM cards LIMIT 1"))
    (toko-help)))

;;; Board title, boards panel and empty hint

(defun toko-ui--card-count (archived)
  "Return the number of cards of this board, with the cards that a stack hides.
A new card node has no card before the next save: its node ID counts.
The cards of the list ARCHIVED do not count."
  (length (cl-set-difference
           (delete-dups
            (cl-loop for n in (rary-nodes)
                     for stack = (plist-get (rary-node-data n) :toko-stack)
                     append (cond (stack (toko-stack-members stack))
                                  ((toko--card-node-p n)
                                   (list (or (toko--node-card n) (rary-node-id n)))))))
           archived :test #'equal)))

(defvar-local toko-ui--all-archived nil
  "Non-nil when the empty hint of this board says that all cards are archived.")

(defun toko-ui-update-title ()
  "Show the board name and its card count in the title pill of this board.
The count is the cards that are not archived.  The Show archived button
and the empty hint show the archived cards too."
  (let* ((archived (toko-archived-cards))
         (n (length archived)))
    (rary-set-board-title (toko-board-name toko--board)
                          (toko--count (toko-ui--card-count archived) "card")
                          (toko--icon "board"))
    (rary-update-toolbar-button
     'toko-archived :state (if toko--show-archived 'on 'normal)
     :tip (toko--tip (format "%s %s" (if toko--show-archived "Hide" "Show")
                             (if (zerop n) "archived cards" (toko--count n "archived card")))
                     'toko-toggle-archived))
    (unless (eq toko-ui--all-archived (> n 0))
      (setq toko-ui--all-archived (> n 0))
      (toko-ui--empty-hint))))

(defun toko-ui--empty-hint ()
  "Show the hint of an empty board.
When the board has archived cards, the hint says it, with the key H."
  (if toko-ui--all-archived
      (rary-set-empty-hint "All cards are archived"
                           "The archived cards keep their place on this board."
                           (list (cons (toko--key 'toko-toggle-archived) "Show archived cards")
                                 (cons (toko--key 'rary-new-node) "New card")))
    (rary-set-empty-hint "This board is empty"
                         "Add a card, capture text from any buffer, or import a board."
                         (list (cons (toko--key 'rary-new-node) "New card") (cons (toko-ui--capture-key) "Capture")
                               (cons (toko--key 'toko-help) "Help")))))

(defun toko-ui--changed (op type _id)
  "Show the new card count after a node add or delete (OP and TYPE).
This is in `rary-change-functions' of a board."
  (when (and (eq type 'node) (memq op '(add delete add-many delete-many)))
    (toko-ui-update-title)))

(defun toko-ui--look-theme (dark font)
  "Return the rary theme of the Toko look, DARK or light, with FONT."
  (let ((c (alist-get (if dark 'dark 'light) toko-look-colors)))
    (vconcat (mapcar (lambda (k) (plist-get c k)) '(:paper :surface :border :ink :text :edge :accent))
             (list font))))

(defun toko-ui--theme ()
  "Return the rary theme of a board: its `rary-theme-function'.
It is the Toko look, light or dark as `toko-dark-p'.  With
`toko--emacs-colors', it is `rary-theme' when that has the same state."
  (let ((base (rary-theme))
        (dark (toko-dark-p)))
    (if (not (and toko--emacs-colors (eq (not dark) (not (rary-dark-p base)))))
        (toko-ui--look-theme dark (aref base 7))
      (cl-flet ((rgb (c) (mapcar (lambda (sh) (/ (logand (ash c (- sh)) 255) 255.0)) '(16 8 0))))
        (let* ((theme (copy-sequence base))
               (sel (rgb (aref theme 6))))
          ;; rary takes the accent from the face `region': a gray one
          ;; (modus-operandi) makes a primary button look disabled.
          (when (< (- (apply #'max sel) (apply #'min sel)) 0.12)
            (aset theme 6 (if (color-dark-p (rgb (aref theme 0))) #x60a5fa #x2563eb)))
          theme)))))

(defun toko-ui-setup ()
  "Give the board of this buffer its accent, its title pill and its empty hint."
  (setq-local rary-theme-function #'toko-ui--theme)
  (rary-refresh-theme)
  (toko-ui--empty-hint)
  (toko-ui-update-title)
  (add-hook 'rary-change-functions #'toko-ui--changed nil t)
  (add-hook 'rary-board-title-functions #'toko-ui--title-click nil t))

(defun toko-ui--title-click (_event)
  "Show the boards panel.  This is in `rary-board-title-functions'."
  (toko-boards-panel))

(defvar-local toko-ui--boards-search ""
  "In a board buffer, the text of the search field of the boards panel.")

(defun toko-ui--boards-spec ()
  "Return the panel spec of the boards whose name has `toko-ui--boards-search'.
The selected row is the board of this buffer, or the first match."
  (let* ((search (downcase toko-ui--boards-search))
         (rows (cl-loop for (id name count) in (toko--board-counts)
                        when (string-search search (downcase name))
                        collect (list :value id :title name :icon (toko--icon "board")
                                      :detail (toko--count count "card")
                                      :badge (and (eql id toko--board) "Open")))))
    (list :title "Boards"
          :icon (toko--icon "board")
          :width 520
          :focus 'search
          :sections
          `((:items ((:type field :key search :prompt "Search boards" :value ,toko-ui--boards-search
                      :placeholder "Search boards" :submit t)
                     (:type choice :key board
                      :value ,(cond ((string-empty-p search) toko--board)
                                    (rows (plist-get (car rows) :value))
                                    (t 'custom))
                      :rows ,(append rows (list (list :value 'custom :title "New board..."
                                                      :icon (toko--icon "plus"))))))))
          :buttons '((:key import :label "Import...")
                     (:key export :label "Export...")
                     (:key look :label "Look...")
                     (:key rename :label "Rename...")
                     (:key open :label "Open" :hint "RET" :primary t)))))

(defun toko-ui--boards-callback (action values)
  "Answer the ACTION of the boards panel with its VALUES.
A new search text filters the rows.  \"New board...\" and Rename...
show the panel of a board name.  Export... writes the selected board
to a file, Import... reads a board file (`toko-import')."
  (let ((board (alist-get 'board values))
        (search (alist-get 'search values)))
    (pcase action
      ('change
       (cond ((not (equal search toko-ui--boards-search))
              (setq toko-ui--boards-search search)
              (rary-panel-update (toko-ui--boards-spec)))
             ((eq board 'custom) (toko-ui--name-panel nil search))))
      ('open (cond ((integerp board) (toko-switch-board board))
                   ((eq board 'custom) (toko-ui--name-panel nil search))))
      ('import (call-interactively #'toko-import))
      ('export (unless (integerp board)
                 (user-error "Select a board"))
               (require 'toko-export)
               (toko-export-board board (toko-export--read-file board)))
      ('look (toko-look))
      ('rename (when (integerp board) (toko-ui--name-panel board))))))

(defun toko-boards-panel ()
  "Show the boards panel: search, open, rename, make, import or export a board."
  (interactive)
  (toko--board-check)
  (toko-flush)
  (setq toko-ui--boards-search "")
  (rary-show-panel (toko-ui--boards-spec) #'toko-ui--boards-callback))

(defun toko-ui--name-error (name board)
  "Return why NAME cannot be the name of BOARD (nil: a new board), or nil."
  (let ((name (string-trim name)))
    (cond ((string-empty-p name) "Type a name")
          ((toko--select "SELECT 1 FROM boards WHERE name = ? AND id != ?" (list name (or board 0)))
           (format "A board named %s exists" name)))))

(defun toko-ui--name-spec (board name)
  "Return the panel spec of the name NAME of BOARD.
BOARD nil is a new board."
  (list :title (if board "Rename board" "New board")
        :icon (if board (toko--icon "board") (toko--icon "plus"))
        :width 400
        :sections `((:items ((:type field :key name :label "Name" :value ,name :submit t
                              :error ,(toko-ui--name-error name board)))))
        :buttons `((:key cancel-button :label "Cancel" :hint "Esc")
                   (:key done :label ,(if board "Rename" "Create") :hint "RET" :primary t))))

(defun toko-ui--name-panel (board &optional name again)
  "Show the panel of the name of BOARD, or of a new board when BOARD is nil.
NAME is the text of the field.  Its edit starts at once, except with
AGAIN non-nil (after a refused name).  Cancel shows the boards panel."
  (let ((name (or name (if board (toko-board-name board) ""))))
    (rary-show-panel
     (toko-ui--name-spec board name)
     (lambda (action values)
       (let ((name (alist-get 'name values)))
         (pcase action
           ('change (rary-panel-update (toko-ui--name-spec board name)))
           ('done
            (if-let* ((err (toko-ui--name-error name board)))
                (progn (toko-ui--name-panel board name t)
                       (user-error "%s" err))
              (if (not board)
                  (toko-switch-board (toko-board-create (string-trim name)))
                (toko-rename-board board name)
                (toko-boards-panel))))
           (_ (toko-boards-panel))))))
    (unless again
      (rary-panel-edit 'name))))

;;; Board look

(defvar-local toko-ui--look nil
  "In a board buffer, the look of the board when the look panel opened.
A plist (:appearance A :colors S :color C :pattern P :format F), or
nil.  A is `toko-appearance', S is `toko' or `emacs' (see
`toko--emacs-colors'), F is the format of new cards,
`toko-default-format'.")

(defun toko-ui--look-now ()
  "Return the look of the board of this buffer, a plist of `toko-ui--look'."
  (list :appearance toko-appearance
        :colors (if toko--emacs-colors 'emacs 'toko)
        :color (plist-get (rary-background) :color)
        :pattern (plist-get (rary-background) :pattern)
        :format toko-default-format))

(defun toko-ui--hex (text)
  "Return the color of TEXT, \"#rrggbb\", as an integer #xRRGGBB, or nil."
  (let ((text (string-trim (or text ""))))
    (and (string-match-p "\\`#[[:xdigit:]]\\{6\\}\\'" text)
         (string-to-number (substring text 1) 16))))

(defconst toko-ui--format-samples
  '((org . "- [ ] A *task* with =code=\n- [X] A done task")
    (markdown . "- [ ] A **task** with `code`\n- [x] A done task"))
  "The example text of each format in the look panel: the same card in its markup.")

(defun toko-ui--look-tile (&rest look)
  "Return the node of a tile of the look panel: a small card on a piece of board.
LOOK are the keys :theme, :background and :pattern of the tile (see
`rary-show-panel')."
  ;; A small card: the zoom of the tile is 1, so the pattern shows at its real size.
  (append '(:title "Card" :text "Text" :w 44 :h 28) look))

(defun toko-ui--look-spec (&optional values)
  "Return the panel spec of the board look, with the look of the board.
VALUES are the values of the panel that shows, or nil.  Each choice is
a tile that shows its look."
  (let* ((color (plist-get (rary-background) :color))
         (tint (car (cl-find-if (lambda (e) (memql color (cdr e))) rary-background-colors)))
         (choice (or (alist-get 'color values) (cond ((null color) 'default) (tint) (t 'custom))))
         (text (or (alist-get 'custom-color values) (if color (format "#%06x" color) "")))
         (theme (lambda (emacs) (let ((toko--emacs-colors emacs)) (toko-ui--theme))))
         (font (aref (rary-theme) 7)))
    (list :title "Board look"
          :icon (toko--icon "palette")
          :columns '(280 600)
          :sections
          `((:label "Preview" :column 1
             :items ((:type preview :height 132
                      :node (:title "New card" :format ,toko-default-format :w 230 :h 100
                             :text ,(alist-get toko-default-format toko-ui--format-samples)))))
            (:label "New cards" :column 1
             :items ((:type chips :key format :value ,toko-default-format
                      :options ((:value org :label "Org") (:value markdown :label "Markdown")))
                     (:type text :face code
                      :text ,(alist-get toko-default-format toko-ui--format-samples))))
            (:label "Appearance of Toko" :column 2
             :items ((:type chips :key appearance :value ,toko-appearance
                      :options ,(cl-loop for (value label dark) in `((auto "Auto" ,(toko-look-dark-p))
                                                                     (light "Light" nil) (dark "Dark" t))
                                         collect (list :value value :label label
                                                       :node (toko-ui--look-tile
                                                              :theme (toko-ui--look-theme dark font)))))))
            (:label "Colors" :column 2
             :items ((:type chips :key colors :value ,(if toko--emacs-colors 'emacs 'toko)
                      :options ((:value toko :label "Toko" :node ,(toko-ui--look-tile :theme (funcall theme nil)))
                                (:value emacs :label "Emacs theme"
                                 :node ,(toko-ui--look-tile :theme (funcall theme t)))))))
            (:label "Background" :column 2
             :items ((:type chips :key color :value ,choice
                      :options ,(append `((:value default :label "Default" :node ,(toko-ui--look-tile :background nil)))
                                        (mapcar (lambda (e) (list :value (car e) :label (car e)
                                                                  :node (toko-ui--look-tile :background (nth 1 e))))
                                                rary-background-colors)
                                        `((:value custom :label "Custom..."
                                           :node ,(toko-ui--look-tile :background (and (eq choice 'custom)
                                                                                       (toko-ui--hex text)))))))
                     ,@(and (eq choice 'custom)
                            `((:type field :key custom-color :prompt "Custom color" :value ,text
                               :placeholder "#rrggbb"
                               :error ,(and (not (string-blank-p text)) (not (toko-ui--hex text))
                                            "Use #rrggbb"))))))
            (:label "Pattern" :column 2
             :items ((:type chips :key pattern :value ,(plist-get (rary-background) :pattern)
                      :options ,(mapcar (lambda (p) (list :value p :label (capitalize (symbol-name p))
                                                          :node (toko-ui--look-tile :pattern p)))
                                        '(none dots grid cross lines))))))
          :buttons '((:key default :label "Use for new boards")
                     (:key cancel-button :label "Cancel" :hint "Esc")
                     (:key done :label "Done" :hint "RET" :primary t)))))

(defun toko-ui--look-apply (look)
  "Give the board of this buffer the LOOK, a plist of `toko-ui--look'.
The appearance is the state of all of toko (`toko-set-appearance'),
the colors are the colors of the board (`toko--emacs-colors')."
  (let ((emacs (eq (plist-get look :colors) 'emacs)))
    ;; Toko to Emacs theme, or back: rary sees no new appearance.
    (unless (eq emacs toko--emacs-colors)
      (when (fboundp 'rary-fx-crossfade)
        (rary-fx-crossfade))
      (setq toko--emacs-colors emacs)
      (rary-refresh-theme)
      (run-hooks 'rary-board-changed-hook)))
  (unless (eq (plist-get look :appearance) toko-appearance)
    (toko-set-appearance (plist-get look :appearance)))
  (rary-set-background :color (plist-get look :color) :pattern (plist-get look :pattern))
  (when-let* ((format (plist-get look :format))
              ((not (eq format toko-default-format))))
    (setq toko-default-format format)
    (toko-set-setting "default-format" (symbol-name format))))

(defun toko-ui--look-change (values)
  "Show the VALUES of the look panel on the board at once.
Custom... shows the field Custom color and starts its edit.  A color
of the field that is not \"#rrggbb\" keeps the color of the board."
  (let ((choice (alist-get 'color values)))
    (toko-ui--look-apply
     (list :appearance (alist-get 'appearance values)
           :colors (alist-get 'colors values)
           :color (pcase choice
                    ('default nil)
                    ('custom (or (toko-ui--hex (alist-get 'custom-color values))
                                 (plist-get (rary-background) :color)))
                    (_ (nth (if (toko-dark-p) 2 1) (assoc choice rary-background-colors))))
           :pattern (alist-get 'pattern values)
           :format (alist-get 'format values)))
    (rary-panel-update (toko-ui--look-spec values))
    (when (and (eq choice 'custom) (not (assq 'custom-color values)))
      (rary-panel-edit 'custom-color))))

(defun toko-ui--look-callback (action values)
  "Answer the ACTION of the look panel with its VALUES."
  (pcase action
    ('change (toko-ui--look-change values))
    ('default
     (let ((look (toko-ui--look-now)))
       (toko-set-setting "default-look"
                         (list :appearance (if (eq (plist-get look :colors) 'emacs) "emacs" "auto")
                               :background (or (plist-get look :color) :null)
                               :pattern (symbol-name (plist-get look :pattern))))
       (rary-show-panel (toko-ui--look-spec values) #'toko-ui--look-callback)
       (toko--tell "New boards get this look")))
    ('done (setq toko-ui--look nil))
    (_ (when toko-ui--look
         (toko-ui--look-apply toko-ui--look))
       (setq toko-ui--look nil))))

;;;###autoload
(defun toko-look ()
  "Show the look panel of the current board: appearance, colors and background.
The appearance (Auto, Light or Dark) is the state of all of toko
\(`toko-set-appearance'); the other choices are of this board.
It also has the format of new cards (`toko-default-format').  Each
change shows at once and is saved with the board.  Esc gives the
board its look of before.  \"Use for new boards\" saves the look in the
setting `default-look': the new boards get it."
  (interactive)
  (toko--board-check)
  (setq toko-ui--look (toko-ui--look-now))
  (rary-show-panel (toko-ui--look-spec) #'toko-ui--look-callback))

(provide 'toko-ui)
;;; toko-ui.el ends here
