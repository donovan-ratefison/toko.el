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
;;   panel.  It opens once by itself on a new database.
;; - `toko-boards-panel' (`b', a click on the board title): the boards.
;; - `toko-look' (`B', the palette button of the toolbar, the background
;;   menu, Look... of the boards panel): the appearance, background
;;   color and pattern of the board, and the look of the new boards.
;;
;; A board also gets its title pill ("NAME  N cards") and its empty
;; hint.  rary has no text field: a free text (a custom model, a time,
;; a new agent, a board name) is read in the minibuffer, and the panel
;; stays.  `C-g' there keeps the old value.

;;; Code:

(require 'cl-lib)
(require 'toko)
(require 'toko-agent)
(require 'rary-panel)

(declare-function toko-queue-read-time "toko-queue" ())
(declare-function toko-import "toko-import" (file))
(declare-function toko-stack-members "toko-stack" (id))

(defconst toko-ui--send-icon (expand-file-name "send.svg" toko--icons) "Icon of the Send dialog.")
(defconst toko-ui--help-icon (expand-file-name "help.svg" toko--icons) "Icon of the help.")
(defconst toko-ui--plus-icon (expand-file-name "plus.svg" toko--icons) "Icon of a New row.")
(defconst toko-ui--board-icon (expand-file-name "icons/board.svg" (toko-rary-directory))
  "Icon of a board.")

(defun toko-ui--key (command fallback)
  "Return the key of COMMAND as a string, else FALLBACK."
  (if-let* ((key (where-is-internal command nil t)))
      (key-description key)
    fallback))

(defun toko-ui--capture-key ()
  "Return the key of `toko-capture', else \"M-x toko-capture\"."
  (toko-ui--key #'toko-capture "M-x toko-capture"))

;;; The Send dialog

(defvar-local toko-ui--send nil
  "In a board buffer, the state of the Send dialog that shows, a plist.
:node     The ID of the card node.
:options  The value of `toko-agent-send-options'.
:values   The alist (KEY . VALUE) of the panel: agent (a name or
          `custom'), model (`default', a name or `custom'), one key
          per group of presets (see `toko-ui--group-key') and per
          other preset (see `toko-ui--flag-key') of the agent, clear,
          extra (`none', `set' or `edit'), context and when (`now',
          `hour', `tomorrow', a float time or `pick').
:extra    The extra arguments of the dialog, without the presets.
:models   An alist (AGENT . MODELS) of the custom models of this dialog.
:time     The time of the last \"Pick a time...\", or nil.")

(defvar toko-ui--model-history nil "History of the custom models of an agent.")
(defvar toko-ui--extra-history nil "History of the extra arguments of an agent.")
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

(defun toko-ui--group-default (presets group)
  "Return the label of the default preset of GROUP in PRESETS.
It is the first preset of GROUP without arguments, else the first one."
  (car (or (cl-find-if (lambda (p) (and (equal (nth 4 p) group) (null (nth 1 p)))) presets)
           (cl-find group presets :key (lambda (p) (nth 4 p)) :test #'equal))))

(defun toko-ui--flags (agent values)
  "Return the labels of the presets of AGENT that are on in VALUES."
  (cl-loop for (label _args _detail _danger group)
           in (toko-agent--presets (plist-get (toko-ui--agent agent) :kind))
           when (if group
                    (equal (alist-get (toko-ui--group-key group) values) label)
                  (alist-get (toko-ui--flag-key label) values))
           collect label))

(defun toko-ui--extra (agent values)
  "Return the extra arguments of the dialog for AGENT and VALUES, presets included."
  (toko-agent-join-extra (plist-get (toko-ui--agent agent) :kind) (toko-ui--flags agent values)
                         (plist-get toko-ui--send :extra)))

(defun toko-ui--agent (agent)
  "Return the plist of AGENT in the options of the Send dialog, or nil."
  (cl-find agent (plist-get (plist-get toko-ui--send :options) :agents)
           :key (lambda (a) (plist-get a :name)) :test #'equal))

(defun toko-ui--models (agent)
  "Return the models of AGENT in the Send dialog: its models, then the custom ones."
  (let ((a (toko-ui--agent agent)))
    (unless (eq (plist-get a :kind) 'plain)
      (append (plist-get a :models)
              (alist-get agent (plist-get toko-ui--send :models) nil nil #'equal)))))

(defun toko-ui--tokens (n)
  "Return the token count N in short: \"~640 tokens\" or \"~1.2k tokens\"."
  (if (< n 1000) (format "~%d tokens" n) (format "~%.1fk tokens" (/ n 1000.0))))

(defun toko-ui--tomorrow-9 ()
  "Return the float time of tomorrow at 9:00."
  (let ((d (decode-time)))
    (float-time (encode-time (list 0 0 9 (1+ (decoded-time-day d)) (decoded-time-month d)
                                   (decoded-time-year d) nil -1 nil)))))

(defun toko-ui--time (when)
  "Return the float time of the value WHEN of the dialog, or nil for now."
  (pcase when
    ('hour (+ (float-time) 3600))
    ('tomorrow (toko-ui--tomorrow-9))
    ((pred numberp) when)))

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

(defun toko-ui--send-spec ()
  "Return the panel spec of the Send dialog of `toko-ui--send'."
  (let* ((opts (plist-get toko-ui--send :options))
         (values (plist-get toko-ui--send :values))
         (card (plist-get (plist-get opts :card) :id))
         (agent (alist-get 'agent values))
         (a (toko-ui--agent agent))
         (model (alist-get 'model values))
         (context (alist-get 'context values))
         (clear (alist-get 'clear values))
         (when (alist-get 'when values))
         (time (plist-get toko-ui--send :time))
         (extra (plist-get toko-ui--send :extra))
         (presets (toko-agent--presets (plist-get a :kind)))
         (c (alist-get context (plist-get opts :contexts))))
    (list
     :title (format "Send \"%s\"" (truncate-string-to-width
                                   (plist-get (plist-get opts :card) :title) 48 nil nil "..."))
     :icon toko-ui--send-icon
     :width 800
     :sections
     `((:label "Agent"
        :items ((:type choice :key agent :value ,agent
                 :rows ,(append (mapcar (lambda (a) (toko-ui--agent-row a clear card))
                                        (plist-get opts :agents))
                                (list (list :value 'custom :title "Add an agent..."
                                            :icon toko-ui--plus-icon))))
                ;; The model of the agent, under it: one section label less.
                (:type chips :key model :value ,model
                 :options ,(append '((:value default :label "Default model"))
                                   (mapcar (lambda (m) (list :value m :label m))
                                           (toko-ui--models agent))
                                   (when (memq (plist-get a :kind) '(claude pi))
                                     '((:value custom :label "Custom...")))))))
       ;; A group of presets is one row of choices (for example
       ;; Permissions).  A dangerous choice shows its detail as a caution
       ;; when it is selected; rary has no warning face for a text.
       ,@(cl-loop for group in (toko-ui--groups presets)
                  for key = (toko-ui--group-key group)
                  for selected = (assoc (alist-get key values) presets)
                  collect
                  `(:label ,group
                    :items ((:type chips :key ,key :value ,(car selected)
                             :options ,(cl-loop for (label _args _detail _danger g) in presets
                                                when (equal g group)
                                                collect (list :value label :label label)))
                            ,@(and (nth 3 selected)
                                   `((:type text :face dim
                                      :text ,(concat "Caution: " (nth 2 selected))))))))
       ;; The dialog fits in a 1080p frame: a switch shows no detail (see
       ;; `toko-agent-flag-presets'), but a dangerous one does, and the
       ;; extra arguments and the time have no section of their own.
       (:label "Options"
        :items ,(append
                 (cl-loop for (label _args detail danger group) in presets
                          unless group
                          collect (list :type 'toggle :key (toko-ui--flag-key label) :label label
                                        :detail (and danger (concat "Caution: " detail))
                                        :value (and (alist-get (toko-ui--flag-key label) values) t)))
                 `((:type toggle :key clear :label "Clear context first" :value ,clear)
                   (:type chips :key extra :value ,(if extra 'set 'none)
                    :options ((:value none :label "No extra arguments")
                              ,@(and extra `((:value set :label ,(truncate-string-to-width
                                                                   (combine-and-quote-strings extra)
                                                                   36 nil nil "..."))))
                              (:value edit :label "Edit arguments...")))
                    (:type chips :key when :value ,when
                     :options ,(append '((:value now :label "Send now") (:value hour :label "In 1 hour")
                                         (:value tomorrow :label "Tomorrow 9:00"))
                                       (and time (list (list :value time
                                                             :label (format-time-string "%b %-e, %H:%M"
                                                                                        time))))
                                       '((:value pick :label "Pick a time...")))))))
       ;; The context makes the prompt: its preview and the command line
       ;; come under it.
       (:label ,(format "Context · %d %s · %s"
                        (plist-get c :cards) (if (= (plist-get c :cards) 1) "card" "cards")
                        (toko-ui--tokens (plist-get c :tokens)))
        :items ((:type chips :key context :value ,context
                 :options ,(cl-loop for (key . label) in '((card . "This card")
                                                           (exchange . "Last exchange")
                                                           (chain . "Whole chain"))
                                    collect (list :value key :label label
                                                  :disabled (not (plist-get (alist-get key (plist-get opts :contexts))
                                                                            :available)))))
                (:type text :face code
                 ;; 3 lines with text: the dialog fits in a 1080p frame.
                 :text ,(let ((p (plist-get c :preview)))
                          (if (string-empty-p p) "(empty card)"
                            (string-join (take 3 (split-string p "\n" t "[ \t]*")) "\n"))))
                ;; Not the footer: a footer has one line, and a long
                ;; command loses its end there.
                (:type text :face dim
                 :text ,(or (and (stringp agent)
                                 (ignore-errors
                                   (toko-agent-describe-command agent (and (stringp model) model)
                                                                context clear card
                                                                (toko-ui--extra agent values))))
                            "No agent")))))
     :buttons `((:key cancel-button :label "Cancel" :hint "Esc")
                (:key send :label ,(if (eq when 'now) "Send" "Schedule") :hint "RET" :primary t)))))

(defun toko-ui--agent-choices (agent)
  "Set the choices of the dialog to the last choices of AGENT.
The choices are the model, the options and the context.  A model that
the agent does not have becomes Default.  A context that the card does
not have becomes This card."
  (let* ((last (toko-setting (concat "send:" agent)))
         (values (plist-get toko-ui--send :values))
         (model (plist-get last :model))
         (context (or (and (plist-get last :context) (intern (plist-get last :context)))
                      (alist-get 'context values))))
    (setf (alist-get 'model values) (if (member model (toko-ui--models agent)) model 'default)
          (alist-get 'context values)
          (if (plist-get (alist-get context (plist-get (plist-get toko-ui--send :options) :contexts))
                         :available)
              context 'card))
    (let ((presets (toko-agent--presets (plist-get (toko-ui--agent agent) :kind)))
          (flags (plist-get last :flags)))
      (dolist (group (toko-ui--groups presets))
        (setf (alist-get (toko-ui--group-key group) values) (toko-ui--group-default presets group)))
      (pcase-dolist (`(,label ,_args ,_detail ,_danger ,group) presets)
        (if group
            (when (member label flags)
              (setf (alist-get (toko-ui--group-key group) values) label))
          (setf (alist-get (toko-ui--flag-key label) values) (and (member label flags) t)))))
    (setf (plist-get toko-ui--send :values) values
          (plist-get toko-ui--send :extra) (plist-get last :extra))))

(defun toko-ui--read-agent ()
  "Read a new agent in the minibuffer, add it to the table agents, return its name.
Read the kind, the program of a plain agent, the name, the models and
the directory."
  (let* ((kind (pcase (car (read-multiple-choice
                            "Kind of the new agent"
                            '((?c "claude" "Claude Code in print mode, with conversations")
                              (?p "pi" "pi in print mode, with conversations")
                              (?l "plain" "Any program that reads the prompt on its standard input"))))
                 (?c 'claude) (?p 'pi) (_ 'plain)))
         (program (and (eq kind 'plain)
                       (string-trim (read-string "Program of the agent (on the PATH): "))))
         (base (if (eq kind 'plain) program (symbol-name kind)))
         (default (cl-loop for n from 1
                           for name = (if (= n 1) base (format "%s %d" base n))
                           unless (assoc name (toko-agent-list)) return name))
         (name (string-trim (read-string (format-prompt "Name of the agent" default) nil nil default)))
         (models (and (not (eq kind 'plain))
                      (split-string (read-string "Models (a space between two models, empty for the default): "))))
         (dir (read-directory-name "Directory of the agent: " (toko-board-directory) nil t)))
    (toko-agent-add name kind :program program :models models
                    ;; The board directory: the agent follows the board.
                    :directory (unless (equal (file-name-as-directory (expand-file-name dir))
                                              (file-name-as-directory (expand-file-name (toko-board-directory))))
                                 (abbreviate-file-name (file-name-as-directory dir))))))

(defun toko-ui--read-model (agent)
  "Read a custom model of AGENT in the minibuffer and return it."
  (let* ((toko-ui--model-history (toko-agent--custom-models agent))
         (model (string-trim (read-string (format-prompt "Model for %s" (car toko-ui--model-history) agent)
                                          nil 'toko-ui--model-history (car toko-ui--model-history)))))
    (when (string-empty-p model)
      (signal 'quit nil))
    (toko-agent--check-model model)))

(defun toko-ui--read-extra (agent)
  "Read the extra arguments of AGENT in the minibuffer and return them as a list.
The line is split as a shell does, with quotes, but no shell runs.
The input starts with the current extra arguments.  A bad argument is a
`user-error'."
  (let* ((toko-ui--extra-history (alist-get agent toko-ui--extra-histories nil nil #'equal))
         (line (read-string (format "Extra arguments for %s: " agent)
                            (combine-and-quote-strings (plist-get toko-ui--send :extra))
                            'toko-ui--extra-history))
         (args (condition-case nil
                   (split-string-and-unquote line)
                 (error (user-error "Cannot read the arguments: %s" line)))))
    (setf (alist-get agent toko-ui--extra-histories nil nil #'equal) toko-ui--extra-history)
    (toko-agent--check-extra (plist-get (toko-ui--agent agent) :kind) args)))

(defun toko-ui--send-change (values)
  "Answer a change of the Send dialog to VALUES.
A custom choice reads its value in the minibuffer; \\`C-g' or an error
there keeps the old value.  Then show the new state."
  (let* ((old (plist-get toko-ui--send :values))
         (extra (plist-get toko-ui--send :extra))
         (key (car (cl-find-if-not (lambda (kv) (equal (cdr kv) (alist-get (car kv) old))) values)))
         (value (alist-get key values)))
    (setf (plist-get toko-ui--send :values) values)
    (condition-case err
        (pcase key
          ('agent
           (when (eq value 'custom)
             (setq value (toko-ui--read-agent))
             (setf (plist-get toko-ui--send :options)
                   (toko-agent-send-options (rary-node (plist-get toko-ui--send :node))))
             (setf (alist-get 'agent (plist-get toko-ui--send :values)) value))
           (toko-ui--agent-choices value))
          ('model
           (when (eq value 'custom)
             (let* ((agent (alist-get 'agent values))
                    (model (toko-ui--read-model agent)))
               (unless (member model (toko-ui--models agent))
                 (push model (alist-get agent (plist-get toko-ui--send :models) nil nil #'equal)))
               (setf (alist-get 'model (plist-get toko-ui--send :values)) model))))
          ('extra
           (pcase value
             ('none (setf (plist-get toko-ui--send :extra) nil))
             ('edit (setf (plist-get toko-ui--send :extra)
                          (toko-ui--read-extra (alist-get 'agent values))))))
          ('when
           (when (eq value 'pick)
             (require 'toko-queue)
             (let ((time (toko-queue-read-time)))
               (setf (plist-get toko-ui--send :time) time
                     (alist-get 'when (plist-get toko-ui--send :values)) time)))))
      ((quit user-error)
       (setf (plist-get toko-ui--send :values) old
             (plist-get toko-ui--send :extra) extra)
       (when (eq (car err) 'user-error)
         (message "%s" (error-message-string err)))))
    (rary-panel-update (toko-ui--send-spec))
    ;; The next change compares with the values that show.
    (setf (plist-get toko-ui--send :values) (rary-panel-values))))

(defun toko-ui--send-go (values)
  "Send the card of the dialog with VALUES."
  (let* ((node (rary-node (plist-get toko-ui--send :node)))
         (agent (alist-get 'agent values))
         (model (alist-get 'model values))
         (extra (and (stringp agent) (toko-ui--extra agent values))))
    (setq toko-ui--send nil)
    (unless (stringp agent)
      (user-error "Choose an agent, or add one"))
    (unless node
      (user-error "The card is not on the board"))
    (toko-agent-send node agent :model (and (stringp model) model)
                     :context (alist-get 'context values) :clear (alist-get 'clear values)
                     :when (toko-ui--time (alist-get 'when values)) :extra extra)))

(defun toko-ui--send-callback (action values)
  "Answer the ACTION of the Send dialog with its VALUES."
  (pcase action
    ('change (toko-ui--send-change values))
    ('send (toko-ui--send-go values))
    (_ (setq toko-ui--send nil))))

;;;###autoload
(defun toko-send-dialog (node)
  "Show the Send dialog of the card NODE on its board.
It starts with the last choices: `RET' sends at once."
  (interactive (list (toko--selected-card)))
  (let* ((opts (toko-agent-send-options node))
         (d (plist-get opts :defaults))
         (agents (plist-get opts :agents))
         (agent (plist-get d :agent))
         (agent (if (plist-get (cl-find agent agents :key (lambda (a) (plist-get a :name)) :test #'equal)
                                :program-found)
                    agent
                  (plist-get (cl-find-if (lambda (a) (plist-get a :program-found)) agents) :name))))
    (setq toko-ui--send (list :node (rary-node-id node) :options opts
                              :values (list (cons 'agent agent)
                                            (cons 'model 'default)
                                            (cons 'context (plist-get d :context))
                                            (cons 'clear nil)
                                            (cons 'when 'now))))
    (when agent
      (toko-ui--agent-choices agent))
    ;; The model of the defaults is the last model of the last agent.
    (when (and (equal agent (plist-get d :agent)) (member (plist-get d :model) (toko-ui--models agent)))
      (setf (alist-get 'model (plist-get toko-ui--send :values)) (plist-get d :model)))
    (rary-show-panel (toko-ui--send-spec) #'toko-ui--send-callback)
    (setf (plist-get toko-ui--send :values) (rary-panel-values))))

;;; Welcome and help

(defconst toko-ui--root (file-name-directory (directory-file-name toko--icons))
  "Directory of the files of toko.")

(defun toko-ui--help-spec ()
  "Return the panel spec of the welcome panel."
  (list :title "Welcome to toko.el"
        :icon toko-ui--help-icon
        :width 520
        :sections
        `((:items ((:type text
                    :text ,(concat "toko.el keeps your cards (Org or Markdown text with tags) "
                                   "and shows them on boards. Send a card to a command line agent: "
                                   "its answer comes back as a linked card."))))
          (:label "First steps"
           :items ((:type keys
                    :rows (("n" . "New card (or a double click on the board)")
                           ("RET" . "Edit the selected card")
                           ("a" . "Send the card to an agent")
                           (,(toko-ui--capture-key) . "Capture text from any buffer")
                           ("b" . "Boards")
                           ("/" . "Library: find a card")
                           ("#" . "Tags: colors and styles")
                           ("v" . "Thread of an answer")
                           ("K" . "Collapse a chain into a stack")
                           ("DEL" . "Archive (H shows the archived cards)")
                           ("?" . "This help"))))))
        :buttons '((:key guide :label "Open the guide")
                   (:key import :label "Import from Toko")
                   (:key close :label "Close" :hint "RET" :primary t))))

(defun toko-ui--help-callback (action _values)
  "Answer the ACTION of the welcome panel."
  (unless (eq action 'change)
    (toko-set-setting "welcome-seen" t)
    (pcase action
      ('guide (view-file-other-window (expand-file-name "README.md" toko-ui--root))
              (goto-char (point-min)))
      ('import (call-interactively #'toko-import)))))

;;;###autoload
(defun toko-help ()
  "Show the welcome panel: what toko.el is, the first keys, the guide.
Outside a board, show the last board first."
  (interactive)
  (unless toko--board
    (toko))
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
                                  ((and (toko--persistent-p n) (not (eq (rary-node-kind n) 'frame)))
                                   (list (or (toko--node-card n) (rary-node-id n)))))))
           archived :test #'equal)))

(defun toko-ui--count-text (n)
  "Return \"1 card\" or \"N cards\"."
  (format "%d %s" n (if (= n 1) "card" "cards")))

(defvar-local toko-ui--all-archived nil
  "Non-nil when the empty hint of this board says that all cards are archived.")

(defun toko-ui-update-title ()
  "Show the board name and its card count in the title pill of this board.
The count is the cards that are not archived.  The Show archived button
and the empty hint show the archived cards too."
  (let* ((archived (toko-archived-cards))
         (n (length archived)))
    (rary-set-board-title (toko-board-name toko--board)
                          (toko-ui--count-text (toko-ui--card-count archived))
                          toko-ui--board-icon)
    (rary-update-toolbar-button
     'toko-archived :state (if toko--show-archived 'on 'normal)
     :tip (format "%s %s (H)" (if toko--show-archived "Hide" "Show")
                  (if (zerop n) "archived cards" (format "%d archived %s" n (if (= n 1) "card" "cards")))))
    (unless (eq toko-ui--all-archived (> n 0))
      (setq toko-ui--all-archived (> n 0))
      (toko-ui--empty-hint))))

(defun toko-ui--empty-hint ()
  "Show the hint of an empty board.
When the board has archived cards, the hint says it, with the key H."
  (if toko-ui--all-archived
      (rary-set-empty-hint "All cards are archived"
                           "The archived cards keep their place on this board."
                           (list '("H" . "Show archived cards") '("n" . "New card")))
    (rary-set-empty-hint "This board is empty"
                         "Add a card, capture text from any buffer, or import your Toko library."
                         (list '("n" . "New card") (cons (toko-ui--capture-key) "Capture")
                               '("?" . "Help")))))

(defun toko-ui--changed (op type _id)
  "Show the new card count after a node add or delete (OP and TYPE).
This is in `rary-change-functions' of a board."
  (when (and (eq type 'node) (memq op '(add delete add-many delete-many)))
    (toko-ui-update-title)))

(defun toko-ui--theme ()
  "Return the rary theme of a board: `rary-theme' with a blue accent.
rary takes the accent (the selection, the primary button of a panel)
from the face `region'.  Some themes, for example modus-operandi, give
it a gray: then a primary button looks disabled.  A gray accent becomes
the blue of the Toko app."
  (cl-flet ((rgb (c) (mapcar (lambda (sh) (/ (logand (ash c (- sh)) 255) 255.0)) '(16 8 0))))
    (let* ((theme (copy-sequence (rary-theme)))
           (sel (rgb (aref theme 6))))
      (when (< (- (apply #'max sel) (apply #'min sel)) 0.12)
        (aset theme 6 (if (color-dark-p (rgb (aref theme 0))) #x60a5fa #x2563eb)))
      theme)))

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

(defun toko-ui--boards-spec ()
  "Return the panel spec of the boards, with the board of this buffer selected."
  (list :title "Boards"
        :icon toko-ui--board-icon
        :width 440
        :sections
        `((:items ((:type choice :key board :value ,toko--board
                    :rows ,(append
                            (cl-loop for (id name count)
                                     in (toko--select "SELECT b.id, b.name, count(p.card) FROM boards b
                                                         LEFT JOIN placements p ON p.board = b.id
                                                       GROUP BY b.id ORDER BY b.opened DESC, b.id")
                                     collect (list :value id :title name :icon toko-ui--board-icon
                                                   :detail (toko-ui--count-text count)
                                                   :badge (and (eql id toko--board) "Open")))
                            (list (list :value 'custom :title "New board..."
                                        :icon toko-ui--plus-icon)))))))
        :buttons '((:key look :label "Look...")
                   (:key rename :label "Rename...")
                   (:key open :label "Open" :hint "RET" :primary t))))

(defun toko-ui--boards-callback (action values)
  "Answer the ACTION of the boards panel with its VALUES."
  (let ((board (alist-get 'board values)))
    (pcase action
      ('change
       (when (eq board 'custom)
         (condition-case nil
             (let ((new (toko-read-new-board)))
               (rary-hide-panel)
               (toko-switch-board new))
           (quit (rary-panel-update (toko-ui--boards-spec))))))
      ('open (when (integerp board) (toko-switch-board board)))
      ('look (toko-look))
      ('rename
       (when (integerp board)
         (let ((name (string-trim (read-string "New name of the board: " (toko-board-name board)))))
           (when (or (string-empty-p name)
                     (toko--select "SELECT 1 FROM boards WHERE name = ? AND id != ?" (list name board)))
             (user-error "A board needs a new name that no other board has"))
           (toko-rename-board board name)
           (toko-boards-panel)))))))

(defun toko-boards-panel ()
  "Show the boards panel: open, rename or make a board."
  (interactive)
  (toko--board-check)
  (toko-flush)
  (rary-show-panel (toko-ui--boards-spec) #'toko-ui--boards-callback))

;;; Board look

(defconst toko-ui--palette-icon (expand-file-name "palette.svg" toko--icons)
  "Icon of the board look.")

(defvar-local toko-ui--look nil
  "In a board buffer, the look of the board when the look panel opened.
A plist (:appearance A :color C :pattern P), or nil.")

(defun toko-ui--look-now ()
  "Return the look of the board of this buffer, a plist of `toko-ui--look'."
  (list :appearance (rary-appearance) :color (plist-get (rary-background) :color)
        :pattern (plist-get (rary-background) :pattern)))

(defun toko-ui--look-spec ()
  "Return the panel spec of the board look, with the look of the board."
  (let* ((color (plist-get (rary-background) :color))
         (tint (car (cl-find-if (lambda (e) (memql color (cdr e))) rary-background-colors))))
    (list :title "Board look"
          :subtitle (format "The look of %s. It changes at once." (toko-board-name toko--board))
          :icon toko-ui--palette-icon
          :width 560
          :sections
          `((:label "Appearance"
             :items ((:type chips :key appearance :value ,(rary-appearance)
                      :options ((:value auto :label "Auto") (:value light :label "Light")
                                (:value dark :label "Dark")))))
            (:label "Background"
             :items ((:type chips :key color :value ,(cond ((null color) 'default) (tint) (t color))
                      :options ,(append '((:value default :label "Default"))
                                        (mapcar (lambda (e) (list :value (car e) :label (car e)))
                                                rary-background-colors)
                                        (and color (not tint)
                                             (list (list :value color :label (format "#%06x" color))))
                                        '((:value custom :label "Custom..."))))))
            (:label "Pattern"
             :items ((:type chips :key pattern :value ,(plist-get (rary-background) :pattern)
                      :options ,(mapcar (lambda (p) (list :value p :label (capitalize (symbol-name p))))
                                        '(none dots grid cross lines))))))
          :buttons '((:key default :label "Use for new boards")
                     (:key cancel-button :label "Cancel" :hint "Esc")
                     (:key done :label "Done" :hint "RET" :primary t)))))

(defun toko-ui--read-color ()
  "Read a color in the minibuffer and return it as an integer #xRRGGBB."
  (let ((name (read-color "Background color: ")))
    (if (string-match "\\`#\\([[:xdigit:]]\\{6\\}\\)\\'" name)
        (string-to-number (match-string 1 name) 16)
      (pcase (color-values name)
        (`(,r ,g ,b) (logior (ash (/ r 257) 16) (ash (/ g 257) 8) (/ b 257)))
        (_ (user-error "Unknown color: %s" name))))))

(defun toko-ui--look-apply (look)
  "Give the board of this buffer the LOOK, a plist of `toko-ui--look'."
  (rary-set-appearance (plist-get look :appearance))
  (rary-set-background :color (plist-get look :color) :pattern (plist-get look :pattern)))

(defun toko-ui--look-change (values)
  "Show the VALUES of the look panel on the board at once.
Custom... reads a color in the minibuffer; \\`C-g' there keeps the old color."
  (let* ((choice (alist-get 'color values))
         (color (condition-case err
                    (pcase choice
                      ('default nil)
                      ('custom (toko-ui--read-color))
                      ((pred stringp) (let ((e (assoc choice rary-background-colors)))
                                        (if (toko--dark-p) (nth 2 e) (nth 1 e))))
                      (_ choice))
                  ((quit user-error)
                   (when (eq (car err) 'user-error)
                     (message "%s" (error-message-string err)))
                   (plist-get (rary-background) :color)))))
    (toko-ui--look-apply (list :appearance (alist-get 'appearance values) :color color
                               :pattern (alist-get 'pattern values)))
    (rary-panel-update (toko-ui--look-spec))))

(defun toko-ui--look-callback (action values)
  "Answer the ACTION of the look panel with its VALUES."
  (pcase action
    ('change (toko-ui--look-change values))
    ('default
     (let ((look (toko-ui--look-now)))
       (toko-set-setting "default-look"
                         (list :appearance (symbol-name (plist-get look :appearance))
                               :background (or (plist-get look :color) :null)
                               :pattern (symbol-name (plist-get look :pattern))))
       (rary-show-panel (toko-ui--look-spec) #'toko-ui--look-callback)
       (message "New boards get this look")))
    ('done (setq toko-ui--look nil))
    (_ (when toko-ui--look
         (toko-ui--look-apply toko-ui--look))
       (setq toko-ui--look nil))))

;;;###autoload
(defun toko-look ()
  "Show the look panel of the current board: appearance, background and pattern.
Each change shows at once and is saved with the board.  Esc gives the
board its look of before.  \"Use for new boards\" saves the look in the
setting `default-look': the new boards get it."
  (interactive)
  (toko--board-check)
  (setq toko-ui--look (toko-ui--look-now))
  (rary-show-panel (toko-ui--look-spec) #'toko-ui--look-callback))

(provide 'toko-ui)
;;; toko-ui.el ends here
