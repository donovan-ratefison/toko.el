;;; toko-herdr.el --- Talk to hc, the core of Herdr  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; The transport of the agent kind `herdr'.  hc (Herdr core) runs
;; coding agents (claude, pi...) in terminals that stay alive, on this
;; computer and on other machines.  The address of a terminal is "t7"
;; on this computer and "tower/t7" on the machine "tower".  This file
;; does not use the board.
;;
;; Each command runs hc in a process and does not block Emacs.  The
;; CALLBACK gets the result, or (:error MESSAGE :kind KIND) when hc
;; fails, is missing or runs longer than `toko-herdr-timeout'.  KIND is
;; the error kind of hc ("not_found", "unavailable"...) or nil.  Use
;; `toko-herdr-error-p' to tell an error from a result.
;;
;; `toko-herdr-list'       (CALLBACK): (:terminals LIST :machines LIST).
;; `toko-herdr-get'        (ADDRESS CALLBACK): one terminal.
;; `toko-herdr-send'       (ADDRESS TEXT CALLBACK &optional FORCE): t.
;; `toko-herdr-keys'       (ADDRESS KEYS CALLBACK): t.
;; `toko-herdr-read'       (ADDRESS LINES CALLBACK): the screen text.
;; `toko-herdr-file-read'  (MACHINE PATH CALLBACK): the text, or nil.
;; `toko-herdr-put'        (ADDRESS FILE CALLBACK): the remote path.
;; `toko-herdr-start'      (NAME DIR ARGV MACHINE CALLBACK): the address.
;; `toko-herdr-answer'     (ADDRESS ANSWER CALLBACK): t.
;; `toko-herdr-machine-add' (TARGET NAME CALLBACK): the machine name.
;;
;; A terminal is the plist (:address :machine :agent :name :status
;; :where :cwd :state :agent-p).  :machine is nil on this computer.
;; :cwd is the folder of the program of the terminal now.
;; :status is the symbol idle, working, blocked, done (or another word
;; of hc), or nil for a program without a status.  :agent-p is nil for
;; a shell.  A machine is the plist (:name :state :why).
;;
;; The watcher: `toko-herdr-watch-start' runs one "hc events --json"
;; process.  Its first line is a snapshot of all the terminals, then
;; each change is one JSON line, with the type "status" for a status
;; change.  So the watcher does not poll: a timer would run "hc ls"
;; every few seconds, and still miss a short "working".  The watcher
;; keeps the last status of each terminal and calls the hook
;; `toko-herdr-status-functions' only when it changes (a status event
;; also comes for a new message of a working agent).  When the process
;; stops, a timer starts it again after `toko-herdr-watch-delay'
;; seconds, never faster.  A new snapshot then gives the changes that
;; the watcher missed.
;;
;; The question of a blocked agent: `toko-herdr-question' reads the
;; numbered menu on its screen (a permission of claude, a question of
;; AskUserQuestion with tabs, an approval of codex).  It is a port of
;; src/domain/agent-question.ts of the Toko app.  `toko-herdr-answer'
;; sends the answer with the same keys and text as Toko.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(defgroup toko-herdr nil
  "Agents in the terminals of hc (Herdr core)."
  :group 'toko)

(defcustom toko-herdr-program "hc"
  "The hc program of Herdr core."
  :type 'string)

(defcustom toko-herdr-timeout 20
  "Seconds before toko kills an hc command that has not ended."
  :type 'number)

(defcustom toko-herdr-long-timeout 120
  "Seconds before toko kills \"hc put\" or \"hc run\".
These commands copy a file or start a program, maybe on another machine."
  :type 'number)

(defcustom toko-herdr-watch-delay 5
  "Seconds before the watcher starts \"hc events\" again after it stops."
  :type 'number)

(defvar toko-herdr-settle 1.5
  "Seconds between the key of an option and the text of an answer.
The agent needs this time to open its text field.  Toko uses the same
time (COMMAND_SETTLE_MS).")

(defvar toko-herdr-shells '("bash" "sh" "zsh" "fish" "nu" "dash")
  "The programs that are a shell, not an agent.")

(defvar toko-herdr-status-functions nil
  "Functions called with (ADDRESS STATUS) when the status of a terminal changes.
STATUS is a symbol (idle, working, blocked, done...) or nil when the
terminal has no status, or has finished.  See `toko-herdr-watch-start'.")

;;;; Run hc

(defun toko-herdr-error-p (result)
  "Return non-nil when RESULT is (:error MESSAGE ...)."
  (eq (car-safe result) :error))

(defun toko-herdr--json (string)
  "Parse the JSON STRING: objects become plists, arrays lists, null and false nil."
  (json-parse-string string :object-type 'plist :array-type 'list
                     :null-object nil :false-object nil))

(defun toko-herdr--failure (code stderr)
  "Return the error plist of an hc run that exits with CODE and writes STDERR.
hc writes {\"error\":{\"kind\":...,\"message\":...}} on stderr."
  (let* ((lines (split-string stderr "\n" t "[ \t\r]+"))
         (error (cl-some (lambda (line)
                           (and (string-prefix-p "{" line)
                                (plist-get (ignore-errors (toko-herdr--json line)) :error)))
                         lines)))
    (list :error (or (plist-get error :message) (car lines)
                     (format "%s failed with code %s" toko-herdr-program code))
          :kind (plist-get error :kind))))

(defun toko-herdr--run (args callback &optional parse timeout)
  "Run hc with ARGS, then call CALLBACK with the result.
The result is PARSE called with the standard output, or t when PARSE
is nil.  An exit code other than 0, an output that PARSE cannot read, a
missing hc or a run longer than TIMEOUT seconds (default
`toko-herdr-timeout') gives (:error MESSAGE :kind KIND)."
  (let* ((out (generate-new-buffer " *toko-herdr*"))
         (err (generate-new-buffer " *toko-herdr err*"))
         (default-directory (expand-file-name "~/"))
         (done nil) (timer nil) (proc nil) (errproc nil))
    (cl-labels
        ((finish (result)
           (unless done
             (setq done t)
             (when timer (cancel-timer timer))
             (dolist (p (list proc errproc))
               (when p (delete-process p)))
             (kill-buffer out)
             (kill-buffer err)
             (funcall callback result)))
         (sentinel (_process _event)
           ;; Wait for the end of stderr too: it has the error.  The
           ;; event of the other process can come after the end.
           (unless (or done (process-live-p proc) (process-live-p errproc))
             (let ((code (process-exit-status proc))
                   (stdout (with-current-buffer out (buffer-string))))
               (finish
                (if (and (eq (process-status proc) 'exit) (zerop code))
                    (condition-case nil
                        (if parse (funcall parse stdout) t)
                      (error (list :error (format "Unexpected output of %s %s."
                                                  toko-herdr-program (car args))
                                   :kind nil)))
                  (toko-herdr--failure code (with-current-buffer err (buffer-string)))))))))
      (condition-case failure
          (progn
            (setq proc (make-process :name "toko-herdr" :buffer out :stderr err
                                     :command (cons toko-herdr-program args)
                                     :connection-type 'pipe :noquery t :coding 'utf-8
                                     :sentinel #'sentinel)
                  errproc (get-buffer-process err))
            (set-process-query-on-exit-flag errproc nil)
            (set-process-sentinel errproc #'sentinel)
            (setq timer (run-at-time (or timeout toko-herdr-timeout) nil
                                     (lambda ()
                                       (finish (list :error (format "%s %s took more than %s seconds."
                                                                    toko-herdr-program (car args)
                                                                    (or timeout toko-herdr-timeout))
                                                     :kind "timeout"))))))
        ;; No hc: the callback runs later, as for a real run.
        (error (run-at-time 0 nil #'finish
                            (list :error (format "Can't run %s: %s." toko-herdr-program
                                                 (error-message-string failure))
                                  :kind "missing")))))))

(defun toko-herdr--then (callback next)
  "Return a callback that gives an error to CALLBACK, else the result to NEXT."
  (lambda (result)
    (if (toko-herdr-error-p result)
        (funcall callback result)
      (funcall next result))))

;;;; Terminals

(defun toko-herdr--terminal (json)
  "Return the terminal plist of JSON, a terminal of \"hc ls\" or \"hc get\".
In \"hc ls\", :status is a word and :agent and :where are fields.  In
\"hc get\" and \"hc events\", :status is (:app APP :state STATE) and
:where is a label."
  (let* ((address (plist-get json :address))
         (status (plist-get json :status))
         (state (if (consp status) (plist-get status :state) status))
         (agent (or (plist-get json :agent)
                    (and (consp status) (plist-get status :app))
                    (plist-get (plist-get json :foreground) :name))))
    (list :address address
          :machine (and (string-match "\\`\\([^/]+\\)/" address) (match-string 1 address))
          :agent agent
          :name (plist-get json :name)
          :status (and state (intern state))
          :where (or (plist-get json :where) (plist-get (plist-get json :labels) :where))
          ;; :cwd of hc is the folder where the terminal started; the
          ;; program can be in another folder now.
          :cwd (or (plist-get (plist-get json :foreground) :cwd) (plist-get json :cwd))
          :state (plist-get json :state)
          :agent-p (and state (not (member agent toko-herdr-shells)) t))))

(defun toko-herdr--list (stdout)
  "Return the list plist of STDOUT, the output of \"hc ls --json\"."
  (let ((json (toko-herdr--json stdout)))
    (list :terminals (mapcar #'toko-herdr--terminal (plist-get json :terminals))
          :machines (mapcar (lambda (machine)
                              (list :name (plist-get machine :name)
                                    :state (plist-get machine :state)
                                    :why (plist-get machine :why)))
                            (plist-get json :machines)))))

(defun toko-herdr-list (callback)
  "Call CALLBACK with the live terminals and the machines of hc.
The result is (:terminals LIST :machines LIST).  \"hc ls\" gives the
start folder of a terminal only: the :cwd of each agent terminal comes
from \"hc get\", the folder of its program now."
  (toko-herdr--run
   '("ls" "--json")
   (toko-herdr--then
    callback
    (lambda (list)
      (let* ((agents (cl-remove-if-not (lambda (term) (plist-get term :agent-p))
                                       (plist-get list :terminals)))
             (left (length agents)))
        (if (zerop left)
            (funcall callback list)
          (dolist (term agents)
            (toko-herdr-get (plist-get term :address)
                            (lambda (live)
                              (unless (toko-herdr-error-p live)
                                (plist-put term :cwd (plist-get live :cwd)))
                              (when (zerop (cl-decf left))
                                (funcall callback list)))))))))
   #'toko-herdr--list))

(defun toko-herdr-get (address callback)
  "Call CALLBACK with the terminal plist of ADDRESS."
  (toko-herdr--run (list "get" "--json" "--" address) callback
                   (lambda (stdout) (toko-herdr--terminal (toko-herdr--json stdout)))))

;;;; Commands

;; A "--" comes before the address and the text: a text that starts
;; with "-" is not an option.

(defun toko-herdr-send (address text callback &optional force)
  "Paste TEXT in the terminal ADDRESS and press Enter, then call CALLBACK with t.
With FORCE, type even when the agent is blocked: the text can answer
its dialog."
  (toko-herdr--run `("send" ,@(and force '("--force")) "--" ,address ,text) callback))

(defun toko-herdr-keys (address keys callback)
  "Press KEYS in the terminal ADDRESS, then call CALLBACK with t.
KEYS is a list of key names of hc: \"enter\", \"esc\", \"up\", \"1\"..."
  (toko-herdr--run `("keys" "--" ,address ,@keys) callback))

(defun toko-herdr-read (address lines callback)
  "Call CALLBACK with the screen text of ADDRESS and LINES lines of history."
  (toko-herdr--run (list "read" "--lines" (number-to-string lines) "--" address)
                   callback #'identity))

(defun toko-herdr-file-read (machine path callback)
  "Call CALLBACK with the text of the file PATH on MACHINE.
MACHINE nil is this computer.  CALLBACK gets nil when the file does not
exist, and an error plist for another failure."
  (toko-herdr--run `("file" "read" ,@(and machine (list "--on" machine)) "--" ,path)
                   (lambda (result)
                     (funcall callback (unless (and (toko-herdr-error-p result)
                                                    (equal (plist-get result :kind) "not_found"))
                                         result)))
                   #'identity))

(defun toko-herdr-put (address file callback)
  "Copy the local FILE beside the terminal ADDRESS, on its machine.
CALLBACK gets the path of the copy, as that machine sees it."
  (toko-herdr--run (list "put" "--json" "--" address (expand-file-name file)) callback
                   (lambda (stdout) (or (plist-get (toko-herdr--json stdout) :path)
                                        (error "No path")))
                   toko-herdr-long-timeout))

(defun toko-herdr-start (name dir argv machine callback)
  "Run ARGV in a new terminal NAME in the folder DIR on MACHINE.
MACHINE nil is this computer.  DIR nil is the home folder.  CALLBACK
gets the address of the new terminal.  hc does not expand \"~\": on a
machine, a folder without a leading \"/\" starts at its home folder."
  (let ((cwd (and dir (if machine
                          (replace-regexp-in-string "\\`~\\(?:/\\|\\'\\)" "" dir)
                        (expand-file-name dir)))))
    (toko-herdr--run `("run" "--bg" "--no-parent" "--json" "--name" ,name
                       ,@(and cwd (not (string-empty-p cwd)) (list "--cwd" cwd))
                       ,@(and machine (list "--on" machine))
                       "--" ,@argv)
                     callback
                     (lambda (stdout) (or (plist-get (toko-herdr--json stdout) :address)
                                          (error "No address")))
                     toko-herdr-long-timeout)))

(defun toko-herdr-machine-add (target name callback)
  "Add the machine that ssh reaches with TARGET to hc, then call CALLBACK.
TARGET is a Host of ~/.ssh/config, \"user@10.0.0.7\" or
\"user@host:2222\".  NAME nil is the host name of the machine.  hc
copies itself to the machine when it has no hc.  CALLBACK gets the
name of the machine."
  (toko-herdr--run `("machine" "add" "--install" "--json" ,@(and name (list "--name" name)) "--" ,target)
                   callback
                   (lambda (stdout) (or (plist-get (toko-herdr--json stdout) :name)
                                        (error "No name")))
                   toko-herdr-long-timeout))

;;;; Watcher

(defvar toko-herdr--watch nil
  "The process of \"hc events\", or nil.")

(defvar toko-herdr--watch-timer nil
  "The timer that starts \"hc events\" again, or nil.")

(defvar toko-herdr--watching nil
  "Non-nil between `toko-herdr-watch-start' and `toko-herdr-watch-stop'.")

(defvar toko-herdr--statuses (make-hash-table :test #'equal)
  "The last status of each terminal that has one, by address.")

(defun toko-herdr--set-status (address status)
  "Keep STATUS for ADDRESS.  Run the hook when it changes."
  (unless (eq status (gethash address toko-herdr--statuses))
    (if status
        (puthash address status toko-herdr--statuses)
      (remhash address toko-herdr--statuses))
    (run-hook-with-args 'toko-herdr-status-functions address status)))

(defun toko-herdr--watch-line (line)
  "Read one LINE of \"hc events --json\".
A snapshot has :terminals.  An event has the method \"event\" and
(:type TYPE :terminal ADDRESS :data DATA) in its params."
  (when-let* ((json (ignore-errors (toko-herdr--json line)))
              ((listp json)))
    (let ((params (plist-get json :params)))
      (dolist (terminal (or (plist-get json :terminals) (plist-get params :terminals)))
        (let ((plist (toko-herdr--terminal terminal)))
          (toko-herdr--set-status (plist-get plist :address) (plist-get plist :status))))
      (when (equal (plist-get json :method) "event")
        (let ((address (plist-get params :terminal)))
          (pcase (plist-get params :type)
            ("status"
             (let ((state (plist-get (plist-get (plist-get params :data) :status) :state)))
               (toko-herdr--set-status address (and state (intern state)))))
            ((or "finished" "removed")
             (toko-herdr--set-status address nil))))))))

(defun toko-herdr--watch-filter (process output)
  "Give each complete line of OUTPUT of PROCESS to `toko-herdr--watch-line'."
  (let ((lines (split-string (concat (process-get process 'rest) output) "\n")))
    (process-put process 'rest (car (last lines)))
    (mapc #'toko-herdr--watch-line (butlast lines))))

(defun toko-herdr--watch-run ()
  "Start \"hc events --json\".  When it stops, start it again later."
  (setq toko-herdr--watch-timer nil)
  (when toko-herdr--watching
    (setq toko-herdr--watch
          (ignore-errors
            (let ((default-directory (expand-file-name "~/")))
              (make-process :name "toko-herdr-events"
                            :command (list toko-herdr-program "events" "--json")
                            :connection-type 'pipe :noquery t :coding 'utf-8
                            :filter #'toko-herdr--watch-filter
                            :sentinel #'toko-herdr--watch-sentinel))))
    (unless toko-herdr--watch
      (toko-herdr--watch-later))))

(defun toko-herdr--watch-later ()
  "Start \"hc events\" again in `toko-herdr-watch-delay' seconds."
  (setq toko-herdr--watch-timer
        (run-at-time toko-herdr-watch-delay nil #'toko-herdr--watch-run)))

(defun toko-herdr--watch-sentinel (process _event)
  "Start \"hc events\" again later when PROCESS, the watcher, stops."
  (when (and toko-herdr--watching (eq process toko-herdr--watch)
             (not (process-live-p process)) (not toko-herdr--watch-timer))
    (toko-herdr--watch-later)))

(defun toko-herdr-watch-start ()
  "Watch the status of the terminals of hc: see `toko-herdr-status-functions'.
The hook gets the status of each terminal first, then each change."
  (setq toko-herdr--watching t)
  (unless (or (process-live-p toko-herdr--watch) toko-herdr--watch-timer)
    (toko-herdr--watch-run)))

(defun toko-herdr-watch-stop ()
  "Stop the watcher and forget the statuses."
  (setq toko-herdr--watching nil)
  (when toko-herdr--watch-timer
    (cancel-timer toko-herdr--watch-timer)
    (setq toko-herdr--watch-timer nil))
  ;; Forget the process first: `delete-process' runs the sentinels of
  ;; the other processes, and one of them can start a new watcher.
  (when-let* ((process toko-herdr--watch))
    (setq toko-herdr--watch nil)
    (delete-process process))
  (clrhash toko-herdr--statuses))

;;;; The question of a blocked agent

(defconst toko-herdr--question-lines 60
  "The question is in the last lines of the screen.")

(defconst toko-herdr--option-re
  "\\`[[:blank:]]*\\(?:[❯›>][[:blank:]]*\\)?\\([1-9]\\)\\.[[:blank:]]+\\(.+?\\)[[:blank:]]*\\'"
  "An option line: an optional cursor, a digit, a dot and the label.")

(defconst toko-herdr--rule-re "\\`[[:blank:]]*[╭╰├]?─+[╮╯┤]?[[:blank:]]*\\'"
  "A full rule line, also the top or bottom border of a box.")

(defconst toko-herdr--stop-re "\\`\\(?:press \\)?\\(?:enter\\|esc\\) to\\_>"
  "The key help under a menu: not text, not a description.")

(defun toko-herdr--trim (string)
  "Return STRING without white space at its start and end."
  (string-trim string "[[:blank:]\r\n]+" "[[:blank:]\r\n]+"))

(defun toko-herdr--stop-p (text)
  "Return non-nil when TEXT is the key help of a menu."
  (let ((case-fold-search t))
    (string-match-p toko-herdr--stop-re text)))

(defun toko-herdr--tabs (line)
  "Return the tab plists of LINE, a tab line of AskUserQuestion.
The screen text has no colors, so the active tab is a guess: the first
tab without an answer, else the last one."
  (let ((tabs nil) (start 0))
    (while (string-match "\\([☐☒✔■□]\\)\\([^☐☒✔■□→]*\\)" line start)
      (let ((box (match-string 1 line))
            (label (match-string 2 line)))
        (setq start (match-end 0))
        (push (list :label (toko-herdr--trim label)
                    :done (and (member box '("✔" "☒" "■")) t)
                    :active nil)
              tabs)))
    (setq tabs (nreverse tabs))
    (when-let* ((active (or (cl-find-if-not (lambda (tab) (plist-get tab :done)) tabs)
                            (car (last tabs)))))
      (plist-put active :active t))
    tabs))

(defun toko-herdr-question (screen)
  "Return the question of a blocked agent from SCREEN, the text of its screen.
The result is (:tabs LIST :text STRING :options LIST :type-key KEY
:screen STRING).  An option is (:key \"1\" :label STRING :description
STRING :selected BOOL).  A tab is (:label STRING :done BOOL :active
BOOL).  :options is nil when the screen shows no numbered menu.
:type-key is the key of the option that opens a text field (\"Type
something.\"), or nil.  :screen is the last lines of SCREEN."
  (let* ((shown (last (reverse (seq-drop-while #'string-blank-p
                                               (reverse (split-string screen "\n"))))
                      toko-herdr--question-lines))
         ;; The options of a box: no side border.
         (lines (vconcat (mapcar (lambda (line)
                                   (replace-regexp-in-string
                                    "│[[:blank:]]*\\'" ""
                                    (replace-regexp-in-string "\\`[[:blank:]]*│" "" line)))
                                 shown)))
         (options nil) (first (length lines)) (open nil) (digit-at 0)
         (tab-at -1) (text nil))
    ;; The last block of options numbered 1, 2, 3...  A text line not
    ;; more indented than the digit ends the block.
    (dotimes (at (length lines))
      (let ((line (aref lines at)))
        (if (string-match toko-herdr--option-re line)
            (let* ((key (match-string 1 line))
                   (option (list :key key :label (match-string 2 line) :description ""
                                 :selected (and (string-match-p "\\`[[:blank:]]*[❯›>]" line) t))))
              (setq open (or (equal key "1")
                             (and open (= (string-to-number key) (1+ (length options))))))
              (when open
                (if (equal key "1")
                    (setq options (list option) first at)
                  (setq options (append options (list option))))
                (setq digit-at (string-search key line))))
          (let ((trimmed (toko-herdr--trim line)))
            (unless (or (not open) (string-empty-p trimmed)
                        (string-match-p toko-herdr--rule-re line)
                        (toko-herdr--stop-p trimmed))
              (if (<= (progn (string-match "\\`[[:blank:]]*" line) (match-end 0)) digit-at)
                  (setq open nil)
                (let ((last (car (last options))))
                  (plist-put last :description
                             (if (string-empty-p (plist-get last :description))
                                 trimmed
                               (concat (plist-get last :description) " " trimmed))))))))))
    (cl-loop for at downfrom (1- first) to 0
             for line = (aref lines at)
             when (and (string-search "←" line) (string-search "→" line)
                       (string-match-p "[☐☒✔■□]" line))
             return (setq tab-at at))
    (when options
      (cl-loop for at downfrom (1- first) above tab-at
               while (< (length text) 12)
               for line = (toko-herdr--trim (aref lines at))
               until (or (string-match-p toko-herdr--rule-re line)
                         (string-prefix-p "⏺" line) (string-prefix-p "●" line))
               ;; A dashed rule (╌) frames the command: skip it.
               unless (or (string-empty-p line) (toko-herdr--stop-p line)
                          (string-match-p "\\`╌+\\'" line))
               do (push line text)))
    (list :tabs (and (>= tab-at 0) (toko-herdr--tabs (aref lines tab-at)))
          :text (string-join text "\n")
          :options options
          :type-key (plist-get (cl-find-if (lambda (option)
                                             (let ((case-fold-search t))
                                               (string-match-p "\\`\\(?:type something\\|other\\)\\_>"
                                                               (plist-get option :label))))
                                           options)
                               :key)
          :screen (string-join shown "\n"))))

(defun toko-herdr-answer (address answer callback)
  "Answer the question of the blocked agent at ADDRESS, then call CALLBACK with t.
ANSWER is (:key \"2\") for an option or (:text STRING) for a custom
answer.  This is the sequence of Toko: read the screen again; a key
that is not an option there is an error.  A text goes in the field of
the \"Type something\" option: its key, a pause of `toko-herdr-settle'
seconds, then the text with \"send --force\".  Without that option, Esc
closes the question, and after the pause the text is a new prompt
\(forced when the agent is still blocked)."
  (let ((key (plist-get answer :key))
        (text (toko-herdr--trim (or (plist-get answer :text) ""))))
    (if (and (not key) (string-empty-p text))
        (run-at-time 0 nil callback '(:error "The answer is empty." :kind nil))
      (toko-herdr-read
       address 0
       (toko-herdr--then
        callback
        (lambda (screen)
          (let ((question (toko-herdr-question screen))
                (later (lambda (fn) (run-at-time toko-herdr-settle nil fn))))
            (cond
             (key
              (if (and (string-match-p "\\`[1-9]\\'" key)
                       (cl-find key (plist-get question :options)
                                :key (lambda (option) (plist-get option :key)) :test #'equal))
                  (toko-herdr-keys address (list key) callback)
                (funcall callback '(:error "The question changed. Read it again." :kind nil))))
             ((plist-get question :type-key)
              (toko-herdr-keys
               address (list (plist-get question :type-key))
               (toko-herdr--then
                callback
                (lambda (_)
                  (funcall later (lambda () (toko-herdr-send address text callback t)))))))
             (t
              (toko-herdr-keys
               address '("esc")
               (toko-herdr--then
                callback
                (lambda (_)
                  (funcall later
                           (lambda ()
                             (toko-herdr-get
                              address
                              (toko-herdr--then
                               callback
                               (lambda (terminal)
                                 (toko-herdr-send address text callback
                                                  (eq (plist-get terminal :status) 'blocked)))))))))))))))))))

(provide 'toko-herdr)
;;; toko-herdr.el ends here
