;;; toko-term.el --- Open the conversation of an answer in a terminal  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; `toko-agent-open-terminal' opens the conversation of an answer in
;; the interactive mode of claude or pi, in a terminal buffer: the same
;; session, so the next send of toko continues what you did there.
;; While that terminal runs, a send that continues its session stops.
;; When the terminal closes, the exchanges of the terminal become cards
;; of the thread: `toko-agent--terminal-import'.

;;; Code:

(require 'cl-lib)
(require 'toko-agent)

(declare-function toko-stack-send-from "toko-stack" (cards fn))
(declare-function toko-stack-follow-up "toko-stack" (card parent title &optional body format))
(declare-function toko-stack--grow "toko-stack" (from new))
(declare-function toko-capture--split "toko-capture" (text))

(defcustom toko-agent-terminal 'auto
  "The terminal of `toko-agent-open-terminal'.
`auto': eat, else vterm, else the terminal of Emacs (term).  When eat
and vterm are not there, toko asks one time in a session to install
eat.  `eat', `vterm' or `term': only that terminal."
  :type '(choice (const auto) (const eat) (const vterm) (const term))
  :group 'toko)

(declare-function eat-mode "ext:eat" ())
(declare-function eat-exec "ext:eat" (buffer name command startfile switches))
(declare-function vterm-mode "ext:vterm" ())
(defvar vterm-shell)
(defvar vterm-tramp-shells)
(declare-function term-mode "term" ())
(declare-function term-exec "term" (buffer name command startfile switches))
(declare-function term-char-mode "term" ())
(declare-function term-set-escape-char "term" (key))
(defvar term-escape-char)
(declare-function package-read-all-archive-contents "package" ())
(defvar package-archive-contents)

(defvar toko-agent--eat-asked nil
  "Non-nil when toko asked in this session to install eat.")

(defun toko-agent--session-row (card)
  "Return the thread row of the answer with a session nearest to CARD, or nil.
That is CARD, else its newest answer, else the nearest answer before
CARD in its thread."
  (cl-loop for c in (append (list card) (reverse (toko-thread-children card))
                            (cdr (reverse (toko-thread-chain card))))
           for row = (toko-thread-row c)
           when (and (equal (plist-get row :role) "answer") (plist-get row :session))
           return row))

(defun toko-agent-terminal-p (node)
  "Return non-nil when NODE shows an answer with a session (claude or pi)."
  (when-let* ((card (toko--node-card node)))
    (plist-get (toko-thread-row card) :session)))

(defun toko-agent-terminal-command (def session &optional model)
  "Return the command (PROGRAM ARGS...) of the interactive run of DEF on SESSION.
DEF is a plist of `toko-agent--def'.  claude: PROGRAM --resume SESSION
[--model MODEL] ARGS...; pi: PROGRAM --session-id SESSION [--model
MODEL] ARGS....  ARGS are the :args of DEF without the options of the
print mode: -p, --print, --verbose, --include-partial-messages, and
--output-format and --mode with their value.  An invalid MODEL is a
`user-error'.  A `plain' agent has no session: a `user-error'."
  (let ((kind (plist-get def :kind))
        (args (plist-get def :args))
        out)
    (when (eq kind 'plain)
      (user-error "A plain agent has no conversation to open in a terminal"))
    (while args
      (let ((arg (pop args)))
        (cond ((member arg '("-p" "--print" "--verbose" "--include-partial-messages")))
              ((member arg '("--output-format" "--mode")) (pop args))
              ((string-match-p "\\`--\\(?:output-format\\|mode\\)=" arg))
              (t (push arg out)))))
    (append (list (plist-get def :program) (if (eq kind 'claude) "--resume" "--session-id") session)
            (and (toko-agent--check-model model) (list "--model" model))
            (nreverse out))))

(defun toko-agent--terminal (session)
  "Return the live process of a terminal of toko on SESSION, or nil."
  (and session
       (cl-find-if (lambda (p) (and (equal (process-get p 'toko-session) session)
                                    (process-live-p p)))
                   (process-list))))

(defun toko-agent--offer-eat ()
  "Ask one time in this session to install eat.  Return `eat' when it loads."
  (unless toko-agent--eat-asked
    (setq toko-agent--eat-asked t)
    (when (y-or-n-p "Install the package eat (NonGNU ELPA)? ")
      (require 'package)
      (package-read-all-archive-contents)
      (unless (assq 'eat package-archive-contents)
        (package-refresh-contents))
      (package-install 'eat)
      (and (require 'eat nil t) 'eat))))

(defun toko-agent--terminal-kind ()
  "Return the terminal to use, `eat', `vterm' or `term': see `toko-agent-terminal'.
A package of Emacs -Q is installed but not active: activate the
packages first."
  (let* ((kinds (pcase toko-agent-terminal ('auto '(eat vterm)) ('term nil) (k (list k))))
         (find (lambda () (cl-find-if (lambda (k) (require k nil t)) kinds))))
    (or (funcall find)
        (and kinds (progn (package-activate-all) (funcall find)))
        (and (eq toko-agent-terminal 'auto) (toko-agent--offer-eat))
        (if (memq toko-agent-terminal '(auto term))
            'term
          (user-error "The package %s is not installed" toko-agent-terminal)))))

(defun toko-agent--terminal-start (kind buffer command)
  "Run COMMAND (PROGRAM ARGS...) in the new BUFFER with the terminal KIND.
The directory of BUFFER is the directory of the run: eat and vterm run
on the machine of a remote directory.  Return the process."
  (with-current-buffer buffer
    (pcase kind
      ('eat (eat-mode)
            (eat-exec buffer (buffer-name) (car command) nil (cdr command)))
      ;; vterm runs a shell command line; on a remote directory, the
      ;; shell of `vterm-tramp-shells'.
      ('vterm (let* ((line (mapconcat (lambda (a) (shell-quote-argument a t)) command " "))
                     (vterm-shell line)
                     (vterm-tramp-shells `((t ,line))))
                (vterm-mode)))
      ('term (require 'term)
             (term-mode)
             (term-exec buffer (buffer-name) (car command) nil (cdr command))
             (term-char-mode)
             ;; As `ansi-term': C-x is the escape key.
             (let (term-escape-char)
               (term-set-escape-char ?\C-x))))
    (get-buffer-process buffer)))

(defun toko-agent--session-file (kind session)
  "Return the session file of SESSION of a local agent of KIND, or nil.
claude: $CLAUDE_CONFIG_DIR/projects/FOLDER/SESSION.jsonl (default
~/.claude).  pi: $PI_CODING_AGENT_DIR/sessions/FOLDER/TIME_SESSION.jsonl
\(default ~/.pi/agent).  FOLDER is the directory of the run with \"-\"
in place of some signs; a session ID is unique, so any FOLDER matches."
  (car (file-expand-wildcards
        (if (eq kind 'claude)
            (expand-file-name (format "projects/*/%s.jsonl" session)
                              (or (getenv "CLAUDE_CONFIG_DIR") "~/.claude"))
          (expand-file-name (format "sessions/*/*_%s.jsonl" session)
                            (or (getenv "PI_CODING_AGENT_DIR") "~/.pi/agent"))))))

(defconst toko-agent--command-regexp
  "\\`\\(?:<[a-z-]+>\\|\\[Request interrupted\\|/[[:alnum:]_:-]+\\(?:[ \t].*\\)?\\'\\)"
  "A user message of a session file that the user did not write as a prompt.
A tag of claude (a command such as /clear, its output, a
notification), an interrupt of claude, or a command of one line such
as /exit.")

(defun toko-agent--exchanges (kind objects)
  "Return the exchanges in OBJECTS, the entries of a session file of KIND.
The value is a list of (PROMPT . ANSWER), the oldest first.  PROMPT is
a message that the user wrote.  ANSWER is the text of the agent after
its last tool use in that turn.  An entry of claude is {\"type\":
\"user\" or \"assistant\", \"message\": {\"content\": ...}}; a meta,
sidechain or summary entry, or a tool result, is not a message.  An
entry of pi is {\"type\": \"message\", \"message\": {\"role\": ...}}.
A command (`toko-agent--command-regexp') ends the turn and is not a
prompt.  A turn without answer text is not an exchange."
  (let (out prompt texts)
    (cl-flet ((done ()
                (when (and prompt texts)
                  (push (cons prompt (string-join (reverse texts) "\n\n")) out))
                (setq prompt nil texts nil)))
      (dolist (o objects)
        (let* ((msg (alist-get 'message o))
               (role (and (consp msg)
                          (if (eq kind 'claude)
                              (and (not (memq t (list (alist-get 'isMeta o) (alist-get 'isSidechain o)
                                                      (alist-get 'isCompactSummary o))))
                                   (not (alist-get 'toolUseResult o))
                                   (alist-get 'type o))
                            (and (equal (alist-get 'type o) "message") (alist-get 'role msg)))))
               (content (alist-get 'content msg))
               (parts (cl-remove-if-not #'consp (if (stringp content)
                                                     (list (list (cons 'type "text") (cons 'text content)))
                                                   (and (listp content) content))))
               (text (string-trim
                      (mapconcat (lambda (p) (let ((x (alist-get 'text p)))
                                               (if (and (equal (alist-get 'type p) "text") (stringp x)) x "")))
                                 parts "\n\n"))))
          (pcase role
            ("user" (unless (string-empty-p text)
                      (done)
                      (unless (string-match-p toko-agent--command-regexp text)
                        (setq prompt text))))
            ("assistant" (cond ((cl-some (lambda (p) (member (alist-get 'type p) '("tool_use" "toolCall")))
                                         parts)
                                (setq texts nil))
                               ((not (string-empty-p text)) (push text texts)))))))
      (done))
    (nreverse out)))

(defun toko-agent--terminal-import (state)
  "Add the new exchanges of the session of a closed terminal to the board.
STATE is the plist of `toko-agent-open-terminal': :agent, :kind,
:session, :remote, :file (the session file, or nil) and :size (the
bytes of the file at the open).  Each exchange of the new lines of the
file (`toko-agent--exchanges') becomes a reply card with the tags reply
and terminal (`toko-capture--split' of the prompt), then an answer card
of the agent and the session.  They
follow the newest answer of the session in its thread, on its board, in
the column of the answers.  Return the message for the user."
  (let* ((agent (plist-get state :agent))
         (session (plist-get state :session))
         (file (plist-get state :file))
         (exchanges (and file (condition-case nil
                                  (with-temp-buffer
                                    (let ((coding-system-for-read 'utf-8))
                                      (insert-file-contents file nil (plist-get state :size)))
                                    (toko-agent--exchanges (plist-get state :kind)
                                                           (toko-agent--json-lines (buffer-string))))
                                (file-error (setq file nil)))))
         (from (caar (toko--select "SELECT card FROM threads WHERE session = ? AND role = 'answer'
                                      ORDER BY created DESC, rowid DESC LIMIT 1" (list session))))
         (board (and from (car (toko-card-boards from)))))
    (cond ((plist-get state :remote) "The exchanges of a remote terminal stay in the terminal")
          ((not file) "toko cannot read the session file: the exchanges of the terminal stay in the terminal")
          ((not exchanges) "The conversation continues from the board: the next send resumes it")
          ((not board) "The conversation is on no board: the exchanges of the terminal stay in the terminal")
          (t
           (with-current-buffer (toko-board-buffer board)
             (let ((rary-inhibit-undo t))
               (pcase-dolist (`(,prompt . ,text) exchanges)
                 (let* ((split (toko-capture--split prompt))
                        (title (car split))
                        (reply (toko-stack-follow-up from from title (cdr split)))
                        (card (toko-card-create :title (format "Answer: %s" title) :body text
                                                :format toko-agent-answer-format :tags '("answer"))))
                   (toko-card-update reply :tags '("reply" "terminal"))
                   (toko--show-card reply)
                   (toko-thread-add card reply "answer" agent session)
                   (toko-stack-send-from reply (lambda (node)
                                                 (let ((id (apply #'toko-agent--answer-node card
                                                                  (toko-agent--answer-spot node 360 120))))
                                                   (rary-add-edge node id :label agent)
                                                   (toko-agent--color-edges id))))
                   (toko-stack--grow reply card)
                   (setq from card))))
             (toko-agent-set-session agent session)
             (toko-flush)
             (run-hooks 'toko-cards-changed-hook))
           (format "%d exchange%s of the terminal added to the board"
                   (length exchanges) (if (cdr exchanges) "s" ""))))))

(defun toko-agent--terminal-closed (proc _event)
  "Add the exchanges of the terminal PROC to the board when it ends.
See `toko-agent--terminal-import'."
  (unless (or (process-live-p proc) (process-get proc 'toko-closed))
    (process-put proc 'toko-closed t)
    (message "%s" (condition-case err
                      (toko-agent--terminal-import (process-get proc 'toko-terminal))
                    (error (format "toko could not add the exchanges of the terminal: %s"
                                   (error-message-string err)))))))

;;;###autoload
(defun toko-agent-open-terminal (card)
  "Open the conversation of CARD in its agent, in a terminal buffer.
The agent runs in its interactive mode.  CARD is an answer of claude or
pi, or a card of a thread with an answer: see
`toko-agent--session-row'.  The command is
`toko-agent-terminal-command' with the model of the answer, in the
directory of the agent, in the buffer *toko term: AGENT TITLE*.  A
local agent gets the variables of a send (`toko-agent--environment').
The terminal is `toko-agent-terminal'.  When a terminal of toko runs
on this session, show it.  While it runs, a send that continues the
session stops.  When it ends, its exchanges become cards of the thread
\(`toko-agent--terminal-import').  Interactively, use the selected
card.  Return the buffer."
  (interactive (list (toko--node-card (toko--selected-card))))
  (let* ((row (or (toko-agent--session-row card)
                  (user-error "This card has no conversation of claude or pi")))
         (session (plist-get row :session))
         (agent (plist-get row :agent)))
    (if-let* ((proc (toko-agent--terminal session)))
        (pop-to-buffer (process-buffer proc))
      (let* ((def (toko-agent--def agent))
             (model (plist-get (toko-agent-answer-stats (plist-get row :card)) :model))
             (command (toko-agent-terminal-command
                       def session (and (stringp model) (string-match-p toko-agent--model-regexp model)
                                        model)))
             (dir (toko-agent--check def nil t))
             (title (plist-get (toko-card card) :title))
             (name (format "*toko term: %s %s*" agent
                           (truncate-string-to-width (if (string-empty-p title) "(no title)" title)
                                                     40 nil nil "...")))
             (old (get-buffer name)))
        (when (cl-find session (toko-agent-runs) :key (lambda (r) (plist-get r :session))
                       :test #'equal)
          (user-error "A send of toko continues this conversation now: wait for its answer"))
        (let ((kind (toko-agent--terminal-kind)))
          (when (and (file-remote-p dir) (eq kind 'term))
            (user-error "Open in terminal works only for a local agent"))
          (when (and old (not (process-live-p (get-buffer-process old))))
            (let ((kill-buffer-query-functions nil))
              (kill-buffer old)))
          (let ((buffer (generate-new-buffer name)))
            (with-current-buffer buffer
              (setq default-directory dir))
            ;; The terminal takes the size of its window.
            (pop-to-buffer buffer)
            (let* ((file (and (not (file-remote-p dir))
                              (toko-agent--session-file (plist-get def :kind) session)))
                   (proc (let ((process-environment
                                (toko-agent--environment dir (plist-get row :card) agent)))
                           (toko-agent--terminal-start kind buffer command))))
              (process-put proc 'toko-session session)
              ;; Where the session file is now: see `toko-agent--terminal-import'.
              (process-put proc 'toko-terminal
                           (list :agent agent :kind (plist-get def :kind) :session session
                                 :remote (file-remote-p dir) :file file
                                 :size (and file (file-attribute-size (file-attributes file)))))
              (add-function :after (process-sentinel proc) #'toko-agent--terminal-closed))
            buffer))))))

(provide 'toko-term)
;;; toko-term.el ends here
