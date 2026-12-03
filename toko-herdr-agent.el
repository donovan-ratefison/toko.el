;;; toko-herdr-agent.el --- Send a card to an agent in a terminal of hc  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; The agent kind herdr-core: claude or pi in a terminal of hc (Herdr
;; core, see toko-herdr.el), on this computer or on another machine.
;; The user runs the session; toko pastes the prompt in it and reads
;; the reply in a file.
;;
;; The agent name of a terminal is its key "herdr-core:ADDRESS", for
;; example "herdr-core:t2g" or "herdr-core:tower/t12".  The key is the
;; name of the queue of the terminal (`toko-agent--queue'), the agent
;; of the answer cards in the table threads (with the session ADDRESS)
;; and the agent of a scheduled send.  `toko-agent-send' and
;; `toko-agent--start' give such a key to this file.
;;
;; A send: the prompt of the card (`toko-agent-context-prompt'), then
;; the reply instructions with the file
;; ~/.cache/toko/herdr/SEND-ID/reply.md on the machine of the terminal
;; (`toko-agent-reply-instructions').  hc reads that file as
;; .cache/toko/herdr/SEND-ID/reply.md: hc starts a relative path at the
;; home folder.  The images of a remote terminal go to its machine first
;; (`toko-herdr-put').  "Clear context first" sends /clear (claude) or
;; /new (pi) and waits until the agent does not work.
;;
;; A run of this kind has no program of its own.  Its :process is a
;; pipe process without a program (`make-pipe-process'): the code of
;; toko-agent.el sees a live process while the send waits for its
;; reply (the clock, the edge state, the Tasks panel, the queue), and a
;; delete of that process (Stop waiting, a delete of the live node, the
;; kill of the board) ends the run: `toko-herdr-agent--sentinel'.
;;
;; The status of the terminals comes from the watcher of toko-herdr.el,
;; which runs while a send runs or waits in a queue.  A terminal is
;; busy while it works, needs you, or has a running send of toko: then
;; a send waits in the queue of the terminal, and the next queued send
;; starts when the terminal is idle again.
;;
;; The reply: toko reads the file when the status becomes idle or done,
;; and every `toko-herdr-agent-poll' seconds.  The file must have the
;; same size in two reads in a row: a file that the agent still writes
;; is not read.  When the terminal is idle for
;; `toko-herdr-agent-fallback' seconds without a file, the reply is the
;; last answer of the session file of a local claude or pi, else the
;; screen text.
;;
;; A blocked agent needs you: its live node turns amber and shows the
;; question of its screen (`toko-herdr-question').  The keys 1 to 9 on
;; the selected live node, and the panel Answer, answer it.
;;
;; The table herdr_sends keeps each send after its prompt went: a send
;; that waits comes back when the database opens again.

;;; Code:

(require 'cl-lib)
(require 'toko)
(require 'toko-agent)
(require 'toko-herdr)
(require 'toko-queue)
(require 'toko-term)

(defcustom toko-herdr-agent-poll 15
  "Seconds between two reads of the reply file of a send that waits.
An agent with background tasks writes the file after its status is idle."
  :type 'number
  :group 'toko-herdr)

(defcustom toko-herdr-agent-fallback 120
  "Seconds of idle after a send without a reply file, before another text.
The other text is the last answer of the session file of a local claude or
pi, else the text of the screen."
  :type 'number
  :group 'toko-herdr)

(defvar toko-herdr-agent-tick 2
  "Seconds between two reads of the screen of the live nodes on a visible board.")

(defvar toko-herdr-agent-stable 2
  "Seconds before the second read of a reply file with a new size.")

(defvar toko-herdr-agent-clear-wait 60
  "Seconds at most that a send waits for the end of /clear or /new.")

(defconst toko-herdr-agent--lines 10 "The number of screen lines of a live node.")

(defconst toko-herdr-agent--question-height 400
  "The height of a live node while its agent asks a question, in world units.")

(defconst toko-herdr-agent--folder ".cache/toko/herdr/"
  "The folder of the reply files, from the home folder of the machine.")

(defvar toko-herdr-agent--list nil
  "The last result of `toko-herdr-list': (:terminals LIST :machines LIST).
It can also be an error plist, or nil before the first list.")

(defvar toko-herdr-agent--listing nil "Non-nil while \"hc ls\" runs.")

(defvar toko-herdr-agent--runs nil
  "The runs of the sends to the terminals of hc, on all boards.
The run plists are also in `toko-agent--runs' of their board.")

(defvar toko-herdr-agent--timer nil
  "The timer of `toko-herdr-agent--tick', or nil.")

;;; Terminals

(defun toko-herdr-agent-installed-p ()
  "Return the file of the program hc, or nil when hc is not installed."
  (executable-find toko-herdr-program))

(defun toko-herdr-agent-key (address)
  "Return the agent name of the terminal ADDRESS: \"herdr-core:ADDRESS\"."
  (concat "herdr-core:" address))

(defun toko-herdr-agent--address (key)
  "Return the address of the agent KEY \"herdr-core:ADDRESS\"."
  (string-remove-prefix "herdr-core:" key))

(defun toko-herdr-agent--machine (address)
  "Return the machine of ADDRESS, or nil on this computer."
  (and (string-match "\\`\\([^/]+\\)/" address) (match-string 1 address)))

(defun toko-herdr-agent-refresh (&optional then)
  "List the terminals of hc in the background into `toko-herdr-agent--list'.
Then call THEN with no argument.  Do nothing without hc, or while a
list runs."
  (when (and (toko-herdr-agent-installed-p) (not toko-herdr-agent--listing))
    (setq toko-herdr-agent--listing t)
    (toko-herdr-list (lambda (result)
                       (setq toko-herdr-agent--listing nil
                             toko-herdr-agent--list result)
                       (when then
                         (funcall then))))))

(defun toko-herdr-agent-terminals ()
  "Return the agent terminals of the last list of hc, or nil without hc."
  (and (toko-herdr-agent-installed-p)
       (not (toko-herdr-error-p toko-herdr-agent--list))
       (cl-remove-if-not (lambda (term) (plist-get term :agent-p))
                         (plist-get toko-herdr-agent--list :terminals))))

(defun toko-herdr-agent--terminal (address)
  "Return the terminal plist of ADDRESS in the last list, or nil."
  (and (not (toko-herdr-error-p toko-herdr-agent--list))
       (cl-find address (plist-get toko-herdr-agent--list :terminals)
                :key (lambda (term) (plist-get term :address)) :test #'equal)))

(defun toko-herdr-agent--status (address)
  "Return the status of the terminal ADDRESS, or nil.
The status comes from the watcher, else from the last list.
The status `error' is `blocked', as in the Toko app."
  (let ((status (or (gethash address toko-herdr--statuses)
                    (plist-get (toko-herdr-agent--terminal address) :status))))
    (if (eq status 'error) 'blocked status)))

(defun toko-herdr-agent--program (agent)
  "Return the short name of the program AGENT: \"claude-code\" is \"claude\"."
  (if (stringp agent) (string-remove-suffix "-code" agent) "agent"))

(defun toko-herdr-agent--where (term)
  "Return the place of the terminal TERM: its label where, else its name."
  (or (plist-get term :where) (plist-get term :name) (plist-get term :address)))

(defun toko-herdr-agent-label (term)
  "Return the label of the terminal TERM: \"claude · rary / Emacs-Toko\"."
  (format "%s · %s" (toko-herdr-agent--program (plist-get term :agent)) (toko-herdr-agent--where term)))

(defun toko-herdr-agent--clear-command (agent)
  "Return the command that clears the context of the program AGENT, or nil."
  (cond ((not (stringp agent)) nil)
        ((string-match-p "claude" agent) "/clear")
        ((member agent '("pi" "codex")) "/new")))

;;; Runs

(defun toko-herdr-agent--run (live)
  "Return the run of the LIVE node of the current board when it is a send to hc."
  (when-let* ((runs toko-agent--runs)
              (run (gethash live runs))
              ((plist-get run :herdr)))
    run))

(defun toko-herdr-agent--live-p (run)
  "Return non-nil while RUN waits for its reply."
  (process-live-p (plist-get run :process)))

(defun toko-herdr-agent--view (run text)
  "Show TEXT in the live node of RUN, when it changed."
  (let ((view (plist-get run :view)))
    (when (and (buffer-live-p view) (not (equal text (plist-get run :shown))))
      (plist-put run :shown text)
      (with-current-buffer view
        (let ((inhibit-read-only t))
          (erase-buffer)
          (insert text))))))

(defun toko-herdr-agent--reply-shown (run)
  "Return the name of the reply file of RUN as the agent got it."
  (let ((file (concat "~/" (plist-get run :reply))))
    (if (plist-get run :machine) file (expand-file-name file))))

(defun toko-herdr-agent--save-state (run state)
  "Save STATE, \"answered\" or \"stopped\", of the send RUN in herdr_sends."
  (when (plist-get run :sent)
    (toko--exec "UPDATE herdr_sends SET state = ? WHERE id = ?" (list state (plist-get run :id)))))

(defun toko-herdr-agent--sentinel (proc _event)
  "Forget the run of PROC when PROC goes: the send ended or stopped.
A stop (Stop waiting, a delete of the live node, the kill of the
board) saves the state stopped."
  (unless (process-live-p proc)
    (let ((run (process-get proc 'toko-herdr)))
      (setq toko-herdr-agent--runs (delq run toko-herdr-agent--runs))
      (when-let* ((item (plist-get run :item)))
        (toko-tasks-ack item))
      (unless (process-get proc 'toko-done)
        (toko-herdr-agent--save-state run "stopped"))
      (toko-herdr-agent--maybe-stop))))

(defun toko-herdr-agent--new-run (question key label &rest props)
  "Add the live node of a send of the node QUESTION to the terminal KEY.
LABEL is the title of the node.  PROPS are more keys of the run, with
:x and :y the place of the node.  Return the run."
  (let* ((address (toko-herdr-agent--address key))
         (view (with-current-buffer (generate-new-buffer (toko-agent--free-name label))
                 (visual-line-mode 1)
                 (current-buffer)))
         (live (toko-agent--live-node question view key (plist-get props :x) (plist-get props :y)))
         (proc (make-pipe-process :name "toko-herdr" :noquery t :sentinel #'toko-herdr-agent--sentinel))
         (run (append (list :herdr t :agent key :kind 'herdr :question question
                            :card (toko--node-card (rary-node question))
                            :process proc :view view :board (current-buffer) :live live
                            :session address :address address
                            :machine (toko-herdr-agent--machine address) :label label)
                      props)))
    (process-put proc 'toko-herdr run)
    (puthash live run (toko-agent--runs))
    (push run toko-herdr-agent--runs)
    (toko-agent--color-edges live)
    (toko-agent--show-time live (plist-get run :time))
    (unless toko-agent--clock
      (setq toko-agent--clock (run-with-timer 1 1 #'toko-agent--tick)))
    (toko-herdr-agent--watch)
    run))

(cl-defun toko-herdr-agent--start (question key &key context clear x y now asked cards idle)
  "Send the card of the node QUESTION to the terminal of hc KEY.
KEY is \"herdr-core:ADDRESS\".  CONTEXT and CARDS make the prompt, as
for the other agents.  CLEAR sends /clear or /new first.  X and Y are
the place of the live node.  A busy terminal (`toko-agent--busy-p', or
blocked) gets the send in its queue, unless NOW.  IDLE, ASKED (a send
of the queue or of a scheduled time) or CLEAR also wait while the
terminal works or has an unknown status.  Return the ID of the live
node."
  (toko-flush)
  (unless (toko-herdr-agent-installed-p)
    (user-error "hc is not installed: install Herdr to send to its terminals"))
  (let* ((address (toko-herdr-agent--address key))
         (node (or (rary-node question) (user-error "The question card is not on the board")))
         (term (toko-herdr-agent--terminal address))
         (label (if term (toko-herdr-agent-label term) (concat "herdr-core · " address)))
         (status (toko-herdr-agent--status address)))
    (unless (cl-every #'toko--card-node cards)
      (user-error "A card of the send is not on the board"))
    (toko-herdr-watch-start)
    (when (and (not now)
               (or (toko-agent--busy-p key) (eq status 'blocked)
                   (and (or idle asked clear) (not (memq status '(idle done))))))
      (cl-return-from toko-herdr-agent--start
        (toko-herdr-agent--enqueue question key label context clear x y cards)))
    (toko-thread-add (toko--node-card node) nil "question")
    (let ((run (toko-herdr-agent--new-run question key label :x x :y y :context context :clear clear
                                          :cards cards :time (float-time) :word "sending"
                                          :id (toko--new-id "h")
                                          :program (plist-get term :agent))))
      (toko-herdr-agent--view run "Sending...")
      (toko-herdr-agent--send run)
      (run-hook-with-args 'toko-agent-start-functions (plist-get run :card) key)
      (unless now
        (toko-agent--queue-changed))
      (plist-get run :live))))

(defun toko-herdr-agent--enqueue (question key label context clear x y cards)
  "Put the send of the node QUESTION to KEY at the end of the queue of KEY.
The queued live node has the title LABEL.  Return the ID of the live node."
  (let* ((live (toko-agent--enqueue question key nil context clear x y nil cards))
         (run (gethash live (toko-agent--runs))))
    (with-current-buffer (plist-get run :view)
      (rename-buffer (toko-agent--free-name label)))
    (plist-put run :label label)
    ;; Show the place again, with the label.
    (plist-put run :place nil)
    (toko-agent--queue-changed)
    live))

(defun toko-herdr-agent--busy (agent)
  "Return non-nil when the terminal AGENT, a key of hc, is not idle.
This is in `toko-agent-busy-functions': a queued send waits until its
terminal is idle or done."
  (and (toko-agent--herdr-p agent)
       (not (memq (toko-herdr-agent--status (toko-herdr-agent--address agent)) '(idle done)))))

(add-hook 'toko-agent-busy-functions #'toko-herdr-agent--busy)

;;; The send

(defun toko-herdr-agent--prompt (run)
  "Return the prompt of RUN: its cards, with the reply instructions."
  (let ((file (toko-agent-reply-file (concat toko-herdr-agent--folder (plist-get run :id) "/reply.md"))))
    (plist-put run :reply file)
    (concat (toko-agent-context-prompt (plist-get run :card) (plist-get run :context) (plist-get run :cards))
            "\n\n" (toko-agent-reply-instructions (toko-herdr-agent--reply-shown run)))))

(defun toko-herdr-agent--images (run text next)
  "Call NEXT with TEXT, with image links that the terminal of RUN can read.
On this computer, the links get absolute names
\(`toko-agent--image-paths').  On another machine, each image goes to
that machine first (`toko-herdr-put'), and its link gets the name of
the copy.  NEXT gets an error plist when a copy fails."
  (if (not (plist-get run :machine))
      (funcall next (toko-agent--image-paths text))
    (let (files)
      (toko-agent--image-paths text (lambda (file)
                                      (when (file-readable-p file)
                                        (cl-pushnew file files :test #'equal))
                                      file))
      (cl-labels ((put (rest copies)
                    (if (null rest)
                        (funcall next (toko-agent--image-paths
                                       text (lambda (file) (or (cdr (assoc file copies)) file))))
                      (toko-herdr-put (plist-get run :address) (car rest)
                                      (toko-herdr--then next
                                                        (lambda (path)
                                                          (put (cdr rest) (cons (cons (car rest) path)
                                                                                copies))))))))
        (put (reverse files) nil)))))

(defun toko-herdr-agent--after-clear (run next start)
  "Call NEXT when the agent of RUN does not work after its clear command.
Wait `toko-herdr-settle' seconds first, and `toko-herdr-agent-clear-wait'
seconds at most since START."
  (run-at-time toko-herdr-settle nil
               (lambda ()
                 (when (toko-herdr-agent--live-p run)
                   (if (and (eq (toko-herdr-agent--status (plist-get run :address)) 'working)
                            (< (- (float-time) start) toko-herdr-agent-clear-wait))
                       (toko-herdr-agent--after-clear run next start)
                     (funcall next))))))

(defun toko-herdr-agent--send (run)
  "Send the prompt of RUN to its terminal, in steps that do not block Emacs.
Read the terminal (`toko-herdr-get'), take the git tree of its folder
on this computer, copy the images, send /clear or /new first when
asked, then the prompt.  A step that fails shows the failure in the
live node.  A stop of the run ends the steps."
  (let ((address (plist-get run :address)))
    (cl-labels
        ((step (fn)
           ;; hc calls back in any buffer: each step runs on the board.
           (lambda (result)
             (when (and (toko-herdr-agent--live-p run) (buffer-live-p (plist-get run :board)))
               (with-current-buffer (plist-get run :board)
                 (if (toko-herdr-error-p result)
                     (toko-herdr-agent--failed run (plist-get result :error))
                   (funcall fn result))))))
         (send (text)
           (toko-herdr-send address text (step (lambda (_) (toko-herdr-agent--sent run)))))
         (clear (text)
           (let ((command (and (plist-get run :clear)
                               (toko-herdr-agent--clear-command (plist-get run :program)))))
             (if (not command)
                 (send text)
               (toko-herdr-agent--view run (format "Sending %s..." command))
               (toko-herdr-send address command
                                (step (lambda (_)
                                        (toko-herdr-agent--after-clear
                                         run (lambda () (send text)) (float-time))))))))
         (prompt (_)
           (condition-case err
               (let ((text (toko-herdr-agent--prompt run)))
                 (plist-put run :text text)
                 (toko-herdr-agent--images run text (step #'clear)))
             (error (toko-herdr-agent--failed run (error-message-string err))))))
      (toko-herdr-get
       address
       (step (lambda (term)
               (plist-put run :program (plist-get term :agent))
               (plist-put run :cwd (plist-get term :cwd))
               ;; :dir is the folder of a local terminal: the git trees of
               ;; Review changes and the session files need it.
               (unless (plist-get run :machine)
                 (plist-put run :dir (plist-get term :cwd)))
               (let ((label (toko-herdr-agent-label term)))
                 (unless (equal label (plist-get run :label))
                   (plist-put run :label label)
                   (with-current-buffer (plist-get run :view)
                     (rename-buffer (toko-agent--free-name label)))))
               ;; The folder before the send (see `toko-review-changes').
               (if (plist-get run :dir)
                   (toko-agent--snapshot (plist-get run :dir)
                                         (lambda (before)
                                           (plist-put run :before before)
                                           (when before
                                             (toko-agent--mark-shared run))
                                           (funcall (step #'prompt) t)))
                 (prompt t))))))))

(defun toko-herdr-agent--sent (run)
  "Save the send RUN, whose prompt went, and start to wait for its reply."
  (let ((node (rary-node (plist-get run :live)))
        (now (float-time)))
    (plist-put run :sent now)
    (plist-put run :polled now)
    (plist-put run :word "working")
    (toko-herdr-agent--view run "Sent. Waiting for the reply...")
    (with-current-buffer (plist-get run :board)
      (when node
        (toko-agent--show-time (plist-get run :live) (plist-get run :time)))
      (toko--exec "INSERT INTO herdr_sends (id, card, board, address, machine, reply, sent, state, x, y, data)
                   VALUES (?, ?, ?, ?, ?, ?, ?, 'waiting', ?, ?, ?)"
                  (list (plist-get run :id) (plist-get run :card) toko--board (plist-get run :address)
                        (plist-get run :machine) (plist-get run :reply) now
                        (and node (rary-node-x node)) (and node (rary-node-y node))
                        (json-serialize
                         (list :label (plist-get run :label) :text (plist-get run :text)
                               :cards (vconcat (plist-get run :cards))
                               :context (symbol-name (or (plist-get run :context) 'card))
                               :clear (if (plist-get run :clear) t :false)
                               :program (or (plist-get run :program) :null)
                               :cwd (or (plist-get run :cwd) :null)
                               :dir (or (plist-get run :dir) :null)
                               :before (if (plist-get run :before) (vconcat (plist-get run :before)) :null)
                               :time (plist-get run :time))))))
    (toko-herdr-agent--watch)))

(defun toko-herdr-agent--failed (run error)
  "Show in the live node of RUN that its prompt did not go, with the text ERROR."
  (let ((proc (plist-get run :process)))
    (process-put proc 'toko-done t)
    (delete-process proc))
  (when (buffer-live-p (plist-get run :board))
    (with-current-buffer (plist-get run :board)
      (when (rary-node (plist-get run :live))
        (toko-agent--fail (plist-get run :live) run nil (concat "The send did not go: " error)))
      (toko-agent--queue-changed))))

;;; Watcher and timer

(defun toko-herdr-agent--queued-p ()
  "Return non-nil when a send to a terminal of hc waits in a queue."
  (cl-some (lambda (entry)
             (toko-agent--herdr-p (plist-get (toko-agent--queued-run (car entry) (cdr entry)) :agent)))
           toko-agent--queue))

(defun toko-herdr-agent--watch ()
  "Start the watcher of hc, and the timer when a send waits for its reply."
  (toko-herdr-watch-start)
  (when (and (not toko-herdr-agent--timer) toko-herdr-agent--runs)
    (setq toko-herdr-agent--timer
          (run-at-time toko-herdr-agent-tick toko-herdr-agent-tick #'toko-herdr-agent--tick))))

(defun toko-herdr-agent--maybe-stop ()
  "Stop the timer and the watcher when no send runs or waits in a queue.
This is in `toko-agent-runs-changed-hook'."
  (unless toko-herdr-agent--runs
    (when toko-herdr-agent--timer
      (cancel-timer toko-herdr-agent--timer)
      (setq toko-herdr-agent--timer nil))
    (when (and toko-herdr--watching (not (toko-herdr-agent--queued-p)))
      (toko-herdr-watch-stop))))

(add-hook 'toko-agent-runs-changed-hook #'toko-herdr-agent--maybe-stop)

(defun toko-herdr-agent--status-changed (address status)
  "Follow the new STATUS of the terminal ADDRESS in its sends.
blocked (or error) shows the question; idle or done reads the reply
file, then the next queued send can start.  This is in
`toko-herdr-status-functions'."
  (let ((status (if (eq status 'error) 'blocked status)))
    (dolist (run (copy-sequence toko-herdr-agent--runs))
      (when (and (equal (plist-get run :address) address) (plist-get run :sent)
                 (toko-herdr-agent--live-p run))
        (toko-herdr-agent--needs-you run (eq status 'blocked))
        (pcase status
          ('working (plist-put run :idle-since nil))
          ((or 'idle 'done)
           (unless (plist-get run :idle-since)
             (plist-put run :idle-since (float-time)))
           (toko-herdr-agent--read-reply run)))))
    (when (and (memq status '(idle done)) toko-agent--queue)
      (toko-agent--queue-changed))))

(add-hook 'toko-herdr-status-functions #'toko-herdr-agent--status-changed)

(defun toko-herdr-agent--tick ()
  "Follow the sends that wait for their reply.
Show the screen of the live nodes on a visible board, read the reply
files each `toko-herdr-agent-poll' seconds, and take another text after
`toko-herdr-agent-fallback' seconds of idle without a reply file."
  (dolist (run (copy-sequence toko-herdr-agent--runs))
    (when (and (plist-get run :sent) (toko-herdr-agent--live-p run))
      (let ((now (float-time))
            (status (toko-herdr-agent--status (plist-get run :address))))
        (when (and (get-buffer-window (plist-get run :board) 'visible)
                   (not (plist-get run :reading-screen)))
          (toko-herdr-agent--read-screen run))
        (when (>= (- now (plist-get run :polled)) toko-herdr-agent-poll)
          (plist-put run :polled now)
          (toko-herdr-agent--read-reply run))
        (when (and (memq status '(idle done)) (not (plist-get run :idle-since)))
          (plist-put run :idle-since now))
        (when (and (plist-get run :idle-since) (not (plist-get run :size)) (not (plist-get run :fallback))
                   (>= (- now (plist-get run :idle-since)) toko-herdr-agent-fallback))
          (toko-herdr-agent--fallback run))))))

(defun toko-herdr-agent--tail (screen n)
  "Return the last N lines of SCREEN, without the blank lines at its end."
  (string-join (last (split-string (string-trim-right screen) "\n") n) "\n"))

(defun toko-herdr-agent--read-screen (run)
  "Show the screen of the terminal of RUN in its live node.
An agent that needs you shows its question."
  (plist-put run :reading-screen t)
  (toko-herdr-read (plist-get run :address) 0
                   (lambda (screen)
                     (plist-put run :reading-screen nil)
                     (when (and (stringp screen) (toko-herdr-agent--live-p run))
                       (if (plist-get run :needs-you)
                           (toko-herdr-agent--show-question run (toko-herdr-question screen))
                         (toko-herdr-agent--view run (toko-herdr-agent--tail screen toko-herdr-agent--lines)))))))

;;; The reply

(defun toko-herdr-agent--read-reply (run)
  "Read the reply file of RUN.  Make the answer card when the file is stable.
The file is stable when it has the same size in two reads in a row.  A
file with a new size is read again after `toko-herdr-agent-stable'
seconds."
  (unless (plist-get run :reading)
    (plist-put run :reading t)
    (toko-herdr-file-read
     (plist-get run :machine) (plist-get run :reply)
     (lambda (text)
       (plist-put run :reading nil)
       (when (toko-herdr-agent--live-p run)
         (cond ((toko-herdr-error-p text) (plist-put run :error (plist-get text :error)))
               ((null text) (plist-put run :size nil))
               ((eql (string-bytes text) (plist-get run :size))
                (toko-herdr-agent--finish run text))
               (t (plist-put run :size (string-bytes text))
                  (run-at-time toko-herdr-agent-stable nil #'toko-herdr-agent--read-reply run))))))))

(defun toko-herdr-agent--finish (run text &optional source)
  "Make the answer card of RUN from TEXT in place of its live node.
SOURCE nil is the reply file; `session' or `screen' is another text
\(`toko-herdr-agent--fallback'): a toast says it, with Details."
  (when (toko-herdr-agent--live-p run)
    (let ((proc (plist-get run :process))
          (board (plist-get run :board)))
      (plist-put run :source source)
      (process-put proc 'toko-done t)
      (delete-process proc)
      (toko-herdr-agent--save-state run "answered")
      (when (buffer-live-p board)
        (with-current-buffer board
          (when (rary-node (plist-get run :live))
            ;; No tokens and no cost: the footer is "claude · WHERE · 4 min 12 s".
            (toko-agent--answer (plist-get run :live) run (list :text text)
                                (list :model (plist-get run :label))))
          (when source
            (rary-show-toast (format "No reply file: used the %s text"
                                     (if (eq source 'session) "session" "screen"))
                             :action "Details"
                             :callback (lambda () (toko-herdr-agent--show-run run))))))
      (toko-agent--queue-changed))))

(defun toko-herdr-agent--session-dir (kind cwd)
  "Return the folder of the session files of KIND (`claude' or `pi') in CWD."
  (pcase-let ((`(,var ,default) (toko-agent--kind kind :sessions)))
    (expand-file-name (if (eq kind 'claude)
                          (concat "projects/" (replace-regexp-in-string "[^A-Za-z0-9]" "-" cwd))
                        (concat "sessions/--" (replace-regexp-in-string
                                               "/" "-" (string-remove-prefix "/" cwd))
                                "--"))
                      (or (getenv var) default))))

(defun toko-herdr-agent--session-text (run)
  "Return the last answer of the session of the local terminal of RUN, or nil.
The session file is the newest one of claude or pi in the folder of the
terminal, changed after the send (`toko-agent--exchanges')."
  (let* ((program (plist-get run :program))
         (kind (cond ((not (stringp program)) nil)
                     ((string-match-p "claude" program) 'claude)
                     ((equal program "pi") 'pi)))
         (cwd (plist-get run :dir)))
    (when (and kind cwd)
      (when-let* ((file (car (sort (directory-files (toko-herdr-agent--session-dir kind cwd) t "\\.jsonl\\'")
                                   #'file-newer-than-file-p)))
                  ((> (float-time (file-attribute-modification-time (file-attributes file)))
                      (plist-get run :sent))))
        (with-temp-buffer
          (let ((coding-system-for-read 'utf-8))
            (insert-file-contents file))
          (cdar (last (toko-agent--exchanges kind (toko-agent--json-lines (buffer-string))))))))))

(defun toko-herdr-agent--use-screen (run)
  "Make the answer card of RUN from the text of its screen."
  (toko-herdr-read (plist-get run :address) 0
                   (lambda (screen)
                     (if (toko-herdr-error-p screen)
                         (message "toko: cannot read the screen: %s" (plist-get screen :error))
                       (toko-herdr-agent--finish run (string-trim screen) 'screen)))))

(defun toko-herdr-agent--fallback (run)
  "Make the answer card of RUN without a reply file.
The text is the last answer of the session file of a local claude or
pi (`toko-herdr-agent--session-text'), else the screen text."
  (plist-put run :fallback t)
  (if-let* ((text (ignore-errors (toko-herdr-agent--session-text run))))
      (toko-herdr-agent--finish run text 'session)
    (toko-herdr-agent--use-screen run)))

;;; Needs you

(defun toko-herdr-agent--question-text (question)
  "Return the text of the live node of an agent that asks QUESTION.
See `toko-herdr-question'."
  (let ((options (plist-get question :options))
        (tabs (plist-get question :tabs)))
    (if (not options)
        (concat (toko-herdr-agent--tail (plist-get question :screen) toko-herdr-agent--lines)
                "\n\nAnswer..., Esc or Open terminal on the action bar.")
      (concat (and tabs (concat (mapconcat (lambda (tab) (format "[%s%s]" (if (plist-get tab :done) "✓ " "")
                                                                 (plist-get tab :label)))
                                           tabs " ")
                                "\n\n"))
              (plist-get question :text) "\n\n"
              (mapconcat (lambda (option) (format "[%s] %s" (plist-get option :key) (plist-get option :label)))
                         options "\n")
              (format "\n\nPress 1 to %d to answer." (length options))))))

(defun toko-herdr-agent--show-question (run question)
  "Keep QUESTION in RUN and show it in the live node of RUN."
  (plist-put run :ask question)
  (toko-herdr-agent--view run (toko-herdr-agent--question-text question)))

(defun toko-herdr-agent--needs-you (run on)
  "Show that the agent of RUN needs you when ON, else that it works again.
ON: the live node turns amber and shows the question, an item goes to
the inbox when the board does not show (`toko-tasks--report'), and a
desktop notification shows (`toko-queue--notify').  Off: the item goes."
  (unless (eq (and on t) (and (plist-get run :needs-you) t))
    (plist-put run :needs-you on)
    (plist-put run :word (if on "needs you" "working"))
    (when-let* ((item (plist-get run :item)))
      (plist-put run :item nil)
      (toko-tasks-ack item))
    (when (buffer-live-p (plist-get run :board))
      (with-current-buffer (plist-get run :board)
        (let ((live (plist-get run :live))
              (rary-inhibit-undo t))
          (when-let* ((node (rary-node live)))
            ;; A question shows from its top, in a taller node; the work
            ;; shows its last lines.
            (when on
              (plist-put run :height (rary-node-h node)))
            (rary-update-node live :color (and on (cdr (assoc "Yellow" rary-colors)))
                              :h (if on
                                     (max (rary-node-h node) toko-herdr-agent--question-height)
                                   (or (plist-get run :height) (rary-node-h node)))
                              :data (plist-put (copy-sequence (rary-node-data node))
                                               :live-view (if on "top" "tail")))
            (toko-agent--show-time live (plist-get run :time)))
          (if (not on)
              (plist-put run :ask nil)
            (toko-herdr-agent--read-screen run)
            (let* ((program (toko-herdr-agent--program (plist-get run :program)))
                   (card (plist-get run :card))
                   (title (toko-queue--title card))
                   (item (toko-tasks--report (list :kind 'needs-you :card card :agent program
                                                   :title title :live live)
                                             (format "%s needs you: %s" program title) "Answer"
                                             (lambda () (toko-herdr-agent-answer live)))))
              (plist-put run :item item)
              (toko-queue--notify (format "%s needs you" program) card card item))))))))

(defun toko-herdr-agent--answer (run answer)
  "Send ANSWER, (:key \"2\") or (:text STRING), to the agent of RUN."
  (when answer
    (toko-herdr-answer (plist-get run :address) answer
                       (lambda (result)
                         (if (toko-herdr-error-p result)
                             (message "toko: %s" (plist-get result :error))
                           (message "Answer sent to %s" (plist-get run :label)))))))

(defun toko-herdr-agent--live-run (live)
  "Return the run of the LIVE node, a send to hc that waits.
Else signal a `user-error'."
  (let ((run (and live (toko-herdr-agent--run live))))
    (unless (and run (toko-herdr-agent--live-p run))
      (user-error "Select the live node of a herdr-core send"))
    run))

(defun toko-herdr-agent-digit ()
  "Answer the agent of the selected live node that needs you with the typed digit.
The digit is the number of an option of its question."
  (interactive)
  (let ((run (toko-herdr-agent--live-run (car (rary-selected-nodes)))))
    (unless (plist-get run :needs-you)
      (user-error "This agent does not wait for an answer"))
    (toko-herdr-agent--answer run (list :key (string last-command-event)))))

(dotimes (i 9)
  (keymap-set toko-board-mode-map (number-to-string (1+ i)) #'toko-herdr-agent-digit))

(defun toko-herdr-agent-answer (live)
  "Show the panel Answer next to the LIVE node of an agent that needs you.
A click on an option, or RET on it, answers with its key.  A text in
the field answers with the text.  Esc sends the key Esc to the agent,
Open terminal attaches to its terminal."
  (interactive (list (car (rary-selected-nodes))))
  (let* ((run (toko-herdr-agent--live-run live))
         (ask (plist-get run :ask))
         (options (plist-get ask :options))
         (text (if options (plist-get ask :text)
                 (and ask (toko-herdr-agent--tail (plist-get ask :screen) 6)))))
    (rary-select (list live))
    (rary-actions-hide t)
    (rary-show-panel
     `(:title ,(format "%s needs you" (toko-herdr-agent--program (plist-get run :program)))
       :subtitle ,(plist-get run :label) :icon ,(toko--icon "reply") :anchor ,live :width 460
       :focus answer
       :sections ((:items (,@(and text (not (string-empty-p text)) `((:type text :text ,text)))
                           ,@(and options
                                  `((:type choice :key option :radio nil :value nil
                                     :rows ,(mapcar (lambda (o)
                                                      (list :value (plist-get o :key) :title (plist-get o :label)
                                                            :detail (and (not (string-empty-p (plist-get o :description)))
                                                                         (plist-get o :description))
                                                            :badge (plist-get o :key)))
                                                    options))))
                           (:type field :key answer :prompt "Answer" :placeholder "Type an answer"
                            :submit t ,@(and options '(:list option))))))
       :buttons ((:key esc :label "Esc")
                 (:key terminal :label "Open terminal")
                 (:key cancel-button :label "Cancel")
                 (:key send :label "Send" :hint "RET" :primary t)))
     (lambda (action values)
       (let ((option (alist-get 'option values))
             (typed (string-trim (or (alist-get 'answer values) ""))))
         (pcase action
           ('change (when (and option (mouse-event-p last-input-event))
                      (rary-hide-panel)
                      (toko-herdr-agent--answer run (list :key option))))
           ('send (toko-herdr-agent--answer run (if (string-empty-p typed)
                                                    (and option (list :key option))
                                                  (list :text typed))))
           ('esc (toko-herdr-agent-interrupt live))
           ('terminal (toko-herdr-agent-attach (plist-get run :address)))))))))

;;; Actions on the live node

(defun toko-herdr-agent-interrupt (live)
  "Press Esc in the terminal of the send of the LIVE node.
The agent stops its task, or closes its question.  The send still waits."
  (interactive (list (car (rary-selected-nodes))))
  (let ((run (toko-herdr-agent--live-run live)))
    (toko-herdr-keys (plist-get run :address) '("esc")
                     (lambda (result)
                       (if (toko-herdr-error-p result)
                           (message "toko: %s" (plist-get result :error))
                         (message "Esc sent to %s" (plist-get run :label)))))))

(defun toko-herdr-agent-use-screen (live)
  "Make the answer card of the send of the LIVE node from the screen text now."
  (interactive (list (car (rary-selected-nodes))))
  (toko-herdr-agent--use-screen (toko-herdr-agent--live-run live)))

(defun toko-herdr-agent-stop-waiting (live)
  "Forget the send of the LIVE node.  The agent in the terminal goes on."
  (interactive (list (car (rary-selected-nodes))))
  (toko-herdr-agent--live-run live)
  (toko-agent-stop live))

(defun toko-herdr-agent-open-terminal (live)
  "Attach to the terminal of the send of the LIVE node."
  (interactive (list (car (rary-selected-nodes))))
  (toko-herdr-agent-attach (plist-get (toko-herdr-agent--live-run live) :address)))

(defun toko-herdr-agent-attach (address)
  "Attach to the terminal ADDRESS of hc in a buffer: \"hc attach ADDRESS\".
The buffer is *toko herdr: WHERE*, in the terminal of
`toko-agent-terminal'.  A terminal of another machine works the same.
\\`C-\\' detaches.  When that buffer runs, show it.  Return the buffer."
  (let* ((term (toko-herdr-agent--terminal address))
         (name (format "*toko herdr: %s*" (if term (toko-herdr-agent--where term) address)))
         (old (get-buffer name)))
    (if (and old (process-live-p (get-buffer-process old)))
        (pop-to-buffer old)
      (when old
        (let ((kill-buffer-query-functions nil))
          (kill-buffer old)))
      (let ((kind (toko-agent--terminal-kind))
            (buffer (generate-new-buffer name)))
        (with-current-buffer buffer
          (setq default-directory (expand-file-name "~/")))
        ;; The terminal takes the size of its window.
        (pop-to-buffer buffer)
        (toko-agent--terminal-start kind buffer (list toko-herdr-program "attach" address))
        buffer))))

(defun toko-herdr-agent--show-run (run)
  "Show the details of the send RUN in a buffer.
They are the terminal, its machine and folder, the reply file, the
state and the sent text."
  (with-current-buffer (get-buffer-create "*toko run details*")
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert (format "Terminal: %s (%s)\nMachine: %s\nFolder: %s\nReply file: %s\nState: %s\n"
                      (plist-get run :address) (plist-get run :label)
                      (or (plist-get run :machine) "this computer")
                      (or (plist-get run :cwd) "unknown")
                      (if (plist-get run :reply) (toko-herdr-agent--reply-shown run) "none yet")
                      (cond ((toko-herdr-agent--live-p run)
                             (format "%s since %s" (plist-get run :word)
                                     (format-time-string "%H:%M" (plist-get run :time))))
                            ((eq (plist-get run :source) 'session) "answered with the session text")
                            ((eq (plist-get run :source) 'screen) "answered with the screen text")
                            (t "ended")))
              (if (plist-get run :error) (format "Last error: %s\n" (plist-get run :error)) "")
              (propertize "\nSent text\n" 'face 'bold)
              (or (plist-get run :text) "")))
    (special-mode)
    (goto-char (point-min))
    (pop-to-buffer (current-buffer))))

(defun toko-herdr-agent-details (live)
  "Show the details of the send to hc of the LIVE node.
See `toko-agent-show-details'."
  (toko-herdr-agent--show-run (gethash live (toko-agent--runs))))

(defun toko-herdr-agent--bar (node buttons)
  "Return the action bar of NODE: the buttons of a send to hc, else BUTTONS.
The buttons are the ones of a send that waits for its reply.
This is in `rary-node-actions-filter-functions'."
  (if-let* ((run (toko-herdr-agent--run (rary-node-id node)))
            ((toko-herdr-agent--live-p run)))
      (cl-flet ((button (key icon tip fn) (list :key key :icon (toko--icon icon) :tip tip :run fn)))
        (delq nil (list (button 'toko-herdr-details "list" "Show details" #'toko-agent-show-details)
                        (and (plist-get run :needs-you)
                             (button 'toko-herdr-answer "reply" "Answer..." #'toko-herdr-agent-answer))
                        (button 'toko-herdr-esc "marks/exclamation"
                                (if (plist-get run :needs-you) "Esc" "Interrupt (Esc)")
                                #'toko-herdr-agent-interrupt)
                        (button 'toko-herdr-screen "copy" "Use screen reply" #'toko-herdr-agent-use-screen)
                        (button 'toko-herdr-terminal "source" "Open terminal" #'toko-herdr-agent-open-terminal)
                        (button 'toko-herdr-stop "delete" "Stop waiting" #'toko-herdr-agent-stop-waiting))))
    buttons))

(add-hook 'rary-node-actions-filter-functions #'toko-herdr-agent--bar 90)

(defun toko-herdr-agent--context-menu (menu hit _x _y)
  "Add the items of the live node HIT of a send to hc to the context MENU."
  (when-let* ((id (and (eq (car hit) 'node) (cadr hit)))
              (run (toko-herdr-agent--run id))
              ((toko-herdr-agent--live-p run)))
    (cl-flet ((item (key label fn)
                (define-key-after menu (vector key) `(menu-item ,label ,(lambda () (interactive) (funcall fn id))))))
      ;; In place of Stop the agent of toko-agent.el.
      (define-key menu [toko-agent-stop] `(menu-item "Stop waiting" ,(lambda () (interactive) (toko-agent-stop id))))
      (when (plist-get run :needs-you)
        (item 'toko-herdr-answer "Answer..." #'toko-herdr-agent-answer))
      (item 'toko-herdr-esc (if (plist-get run :needs-you) "Esc" "Interrupt (Esc)") #'toko-herdr-agent-interrupt)
      (item 'toko-herdr-screen "Use screen reply" #'toko-herdr-agent-use-screen)
      (item 'toko-herdr-terminal "Open terminal" #'toko-herdr-agent-open-terminal)))
  menu)

(add-hook 'rary-context-menu-functions #'toko-herdr-agent--context-menu 97)

;;; Follow-up and send

(defun toko-herdr-agent-parent (card)
  "Return the address of the terminal of the answer that CARD replies to, or nil."
  (let ((row (toko-thread-row (toko-thread-parent card))))
    (and (equal (plist-get row :role) "answer")
         (toko-agent--herdr-p (plist-get row :agent))
         (toko-herdr-agent--address (plist-get row :agent)))))

(cl-defun toko-herdr-agent-send (node key &key context clear when x y)
  "Send the card of NODE to the terminal of hc KEY, \"herdr-core:ADDRESS\".
NODE can also be a list of 2 or more card nodes: one prompt with all
their cards.  WHEN nil sends now, `idle' waits in the queue of the
terminal until it is idle, a float time schedules the send
\(`toko-queue-schedule').  CONTEXT, CLEAR, X and Y are the options of
`toko-agent-send'.  The terminal becomes the default of the next Send
dialog, and the first of its group Recent.  Return the ID of the live
node, or of the scheduled send."
  (let ((cards (and (consp node) (cdr node) (mapcar #'toko--node-card node)))
        (node (if (consp node) (car node) node)))
    (prog1 (if (numberp when)
               (progn (toko--board-check)
                      (toko-queue-schedule (toko--node-card node) key when nil context clear nil cards))
             (toko-herdr-agent--start (rary-node-id node) key :context context :clear clear :x x :y y
                                      :cards cards :idle (eq when 'idle)))
      (let ((address (toko-herdr-agent--address key)))
        (toko-set-setting "herdr-terminal" address)
        (toko-set-setting "herdr-recent"
                          (vconcat (take 8 (cons address (remove address (toko-setting "herdr-recent"))))))))))

;;; Persistence

(defun toko-herdr-agent-restore ()
  "Bring back the sends to hc that wait for their reply.
Not inside the open: the sends open board buffers.  See
`toko-herdr-agent--resume'.  The database calls this function each
time it opens."
  (when (toko--select "SELECT 1 FROM herdr_sends WHERE state = 'waiting' LIMIT 1")
    (run-at-time 0 nil #'toko-herdr-agent--resume (expand-file-name "toko.db" toko-directory))))

(defun toko-herdr-agent--resume (file)
  "Bring back the sends of the table herdr_sends of the database FILE that wait.
Each one gets its live node at its place on its board, and the
watcher, the timer and a read of its reply file start.  A send whose
question card is not on its board stops."
  (when (equal file (expand-file-name "toko.db" toko-directory))
    (let ((n 0))
      (pcase-dolist (`(,id ,card ,board ,address ,reply ,sent ,x ,y ,data)
                     (toko--select "SELECT id, card, board, address, reply, sent, x, y, data
                                      FROM herdr_sends WHERE state = 'waiting' ORDER BY sent"))
        (unless (cl-find id toko-herdr-agent--runs :key (lambda (r) (plist-get r :id)) :test #'equal)
          (let* ((data (toko--json-data data))
                 (buf (and (toko-board-name board) (toko-board-buffer board)))
                 (node (and buf (with-current-buffer buf (toko--card-node card)))))
            (if (not node)
                (toko--exec "UPDATE herdr_sends SET state = 'stopped' WHERE id = ?" (list id))
              (with-current-buffer buf
                (let ((run (toko-herdr-agent--new-run
                            (rary-node-id node) (toko-herdr-agent-key address) (plist-get data :label)
                            :x x :y y :id id :reply reply :sent sent :polled sent :word "working"
                            :text (plist-get data :text) :cards (plist-get data :cards)
                            :context (intern (or (plist-get data :context) "card"))
                            :clear (plist-get data :clear) :program (plist-get data :program)
                            :cwd (plist-get data :cwd) :dir (plist-get data :dir)
                            :before (plist-get data :before)
                            :time (or (plist-get data :time) sent))))
                  (toko-herdr-agent--view run "Waiting for the reply...")
                  (toko-herdr-agent--watch)
                  (toko-herdr-agent--read-reply run)
                  (cl-incf n)))))))
      (when (> n 0)
        (message "toko: %d herdr-core %s resumed" n (if (= n 1) "send" "sends"))))))

(provide 'toko-herdr-agent)
;;; toko-herdr-agent.el ends here
