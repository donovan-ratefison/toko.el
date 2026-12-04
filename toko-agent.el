;;; toko-agent.el --- Send a card to a command line agent  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; `toko-send-to-agent' runs an agent of `toko-agents' with the text of
;; a card on its standard input.  The program runs without a shell: the
;; card text is never part of a command line.  A live node of rary
;; shows the run next to the card, with a `flow' edge.  At the end the
;; answer becomes a new card, linked to the question card, and the live
;; node goes.  On a failure the live node stays with the error, and Run
;; again starts the program again.
;;
;; claude and pi run in their JSON print mode, and a send continues the
;; conversation of the agent, as the direct agents of the Toko app.  The
;; table agent_sessions keeps the current session of each agent, and
;; the table threads keeps each question and answer card with its
;; parent: an answer follows its question, a reply follows an answer.
;;
;; Each agent runs one send at a time.  A send to an agent that runs
;; waits in the queue of the agent, with a queued live node, and starts
;; when the sends before it end, in order.  The table queued keeps the
;; queued sends: they come back when the database opens again (see
;; `toko-queue-resume').
;;
;; A send can have several cards: one prompt with all of them, and one
;; answer with an edge from each card.
;;
;; A send can add extra arguments to the command: the presets of
;; `toko-agent-flag-presets' and free arguments of the Send dialog.
;;
;; The first run of a command in a directory asks first, and shows the
;; command and the directory.  A command with a dangerous preset (for
;; example --dangerously-skip-permissions) asks at each send.  Nothing
;; runs when a board opens: the live nodes of the agents are not saved.

;;; Code:

(require 'cl-lib)
(require 'ansi-color)
(require 'toko)
(require 'toko-tidy)
(require 'rary-live)
(require 'rary-fx)

(declare-function toko-queue-schedule "toko-queue" (card agent time model context clear
                                                         &optional extra cards))
(declare-function toko-send-dialog "toko-ui" (node &optional later))
(declare-function toko-stack-send-from "toko-stack" (cards fn))
(declare-function toko-stack-hiding "toko-stack" (card))
(declare-function toko-stack-follow-up "toko-stack" (card parent title &optional body format))
(declare-function toko-stack--grow "toko-stack" (from new))
(declare-function toko-capture--split "toko-capture" (text))
(autoload 'toko-agent--terminal "toko-term")
(autoload 'toko-herdr-agent-send "toko-herdr-agent")
(autoload 'toko-herdr-agent--start "toko-herdr-agent")
(autoload 'toko-herdr-agent-details "toko-herdr-agent")
(declare-function server-start "server" (&optional leave-dead inhibit-prompt))
(defvar server-process)
(defvar server-name)
(defvar rary-text--syntax)
(declare-function org-link-escape "ol" (link))
(declare-function org-link-unescape "ol" (link))

(defun toko-agent--defaults ()
  "Return the agents of the PATH: claude and pi."
  (delq nil (list (and (executable-find "claude") (list "claude" :kind 'claude))
                  (and (executable-find "pi") (list "pi" :kind 'pi :args '("--thinking" "low"))))))

(defcustom toko-agents (toko-agent--defaults)
  "Agents of `toko-send-to-agent': an alist (NAME . PLIST).
The keys of PLIST:

:kind       `claude', `pi' or `plain'.
:program    The program.  The default is the kind name.  A `plain'
            agent needs it.
:directory  The working directory.  The default is the agent directory
            of the board (`toko-set-board-directory').  A remote name
            (TRAMP) runs the agent on that machine.
:args       A list of extra arguments, after the arguments of toko.
:models     The models that a send can choose (\"--model MODEL\").
            The default for claude is opus, sonnet and haiku.

The agents that you add in toko (`toko-agent-add') come after these
agents: see `toko-agent-list'.

claude runs as \"claude -p --output-format stream-json\" and pi as
\"pi -p --mode json\": a send continues the conversation of the agent,
and the live node shows the answer as it comes.  A
`plain' program reads the card on its standard input, and its standard
output is the answer, without a conversation.  No program runs in a
shell."
  :type '(alist :key-type (string :tag "Name")
                :value-type (plist :options
                                   ((:kind (choice (const claude) (const pi) (const plain)))
                                    (:program string)
                                    (:directory directory)
                                    (:args (repeat string))
                                    (:models (repeat string)))))
  :group 'toko)

(defcustom toko-agent-answer-format 'markdown
  "Format of the answer cards: `markdown' or `org'."
  :type '(choice (const markdown) (const org))
  :group 'toko)

(defcustom toko-agent-board-access t
  "Non-nil means that an agent run on this computer can add cards to the board.
The run gets the variables of `toko-agent--board-environment': the
script toko-card of the skill toko-board calls `toko-api' through
emacsclient.  When this Emacs has no server, the first such run starts
one, with the name toko-PID.  nil: no server, and the run gets only
TOKO_DB."
  :type 'boolean
  :group 'toko)

(define-obsolete-variable-alias 'toko-agent-choices-hint 'toko-agent-reply-hint "0.3.0")

(defcustom toko-agent-reply-hint
  "Start your answer with this front matter:
---
title: TITLE
status: done
---
TITLE has 6 words or less. Use status: needs-input when you need an answer from the user before you continue, and status: failed when you cannot do the task. When the user must choose, add the line \"choices:\" before the last \"---\" line, then 2 to 5 short choices, each on its own line after \"  - \". Write your answer under the front matter."
  "Text that toko adds at the end of the prompt of a send to claude or pi.
It tells the agent how to write its reply: see `toko-agent-read-reply'.
nil adds nothing.  A `plain' agent never gets it."
  :type '(choice (string :tag "Text") (const :tag "None" nil))
  :group 'toko)

(defcustom toko-reply-format 'markdown
  "Format of the reply file of an agent: `markdown' or `json'.
See `toko-agent-reply-instructions' and `toko-agent-reply-file'."
  :type '(choice (const markdown) (const json))
  :group 'toko)

(defcustom toko-agent-status-colors t
  "Non-nil means that the edge of a send shows the state of the send.
The edge from a question to its live node or to its answer gets the
color of its state: see `toko-agent--status-looks'.  nil: these edges
have the edge color of the board.  An edge color that you set stays."
  :type 'boolean
  :group 'toko)

(defcustom toko-agent-answer-max-height 480
  "Maximum height in world units of a new answer card."
  :type 'natnum
  :group 'toko)

(defcustom toko-agent-flag-presets
  '((claude
     ("Ask" ()
      "The agent uses the permission settings of its folder." nil "Permissions")
     ("Plan" ("--permission-mode" "plan")
      "The agent makes a plan and does not change files." nil "Permissions")
     ("Accept edits" ("--permission-mode" "acceptEdits")
      "The agent changes files without asking. Other tools still need a permission."
      nil "Permissions")
     ("Skip all" ("--dangerously-skip-permissions")
      "The agent runs every tool without asking. Use it only in a folder you trust."
      t "Permissions")
     ("High effort" ("--effort" "high")
      "The model thinks more before it answers."))
    (pi
     ("Read-only tools" ("--tools" "read,grep,find,ls")
      "The agent can read the files but cannot change them.")
     ("Trust project files" ("--approve")
      "pi trusts the project-local files for this run.")
     ("No context files" ("--no-context-files")
      "pi does not load AGENTS.md and CLAUDE.md.")))
  "The options of the Send dialog for each agent kind.
An alist from a kind (`claude' or `pi') to a list of presets
\(LABEL ARGS DETAIL &optional DANGER GROUP).  LABEL is the name of the
preset, ARGS the list of the arguments that it adds, DETAIL a text
about it.  DANGER non-nil means that the agent can run any command
without asking: a send with this preset asks first, each time, and the
dialog shows DETAIL as a caution.  GROUP non-nil is the name of a group
of presets that exclude each other: the dialog shows them as one row
of choices, and the first preset of the group without ARGS is the
default.  A preset without GROUP is a switch.  A `plain' agent has no
presets."
  :type '(alist :key-type (choice (const claude) (const pi))
                :value-type (repeat (list (string :tag "Label") (repeat :tag "Arguments" string)
                                          (string :tag "Detail")
                                          (choice :tag "Danger" (const nil) (const t))
                                          (choice :tag "Group" (const nil) string))))
  :group 'toko)

(defvar toko-agent--confirmed nil
  "List of (COMMAND . DIRECTORY) that the user accepted in this session.")

(defvar-local toko-agent--runs nil
  "Hash table from live node ID to the plist of its run, in a board buffer.
A run has :agent :kind :question (node ID) :card :process :view (the
buffer of the live node) :out :err (the output buffers) :session :fork
:command :dir :before (see `toko-agent--snapshot') :shared :model
:context :clear :extra :cards and :time.  A queued send has no process
and has :queued t, :place and :row (its ID in the table queued).  A
send that did not start (`toko-agent--start-failed') is a queued send
with :queued nil.")

(defvar toko-agent--queue nil
  "The queued sends of all agents and boards, the oldest first.
Each one is (BOARD . LIVE): the board buffer and the ID of the live node.")

(defvar toko-agent-runs-changed-hook nil
  "Normal hook run after a run starts or ends, and after the queue changes.")

(defvar toko-agent-busy-functions nil
  "Abnormal hook run with an AGENT name before a queued send of AGENT starts.
A function that returns non-nil keeps the send in the queue: AGENT is
busy outside toko.  See `toko-agent--queue-changed'.")

(defun toko-agent--herdr-p (agent)
  "Return non-nil when AGENT is a terminal of hc: \"herdr-core:ADDRESS\".
See toko-herdr-agent.el."
  (and (stringp agent) (string-prefix-p "herdr-core:" agent)))

(defun toko-agent--runs ()
  "Return the table of the runs of the current board."
  (or toko-agent--runs
      (setq toko-agent--runs (make-hash-table :test #'equal))))

(defun toko-agent-prompt (card)
  "Return the prompt text of the CARD plist: its title, then its body."
  (string-trim (concat (plist-get card :title) "\n\n" (plist-get card :body))))

(defun toko-agent--image-paths (text &optional fn)
  "Return TEXT with an absolute file name in each relative image link.
A relative image name is relative to `toko-directory'.  An agent runs
in another directory: it needs the absolute name to read the image.
FN non-nil gets the absolute name of the file of each image link,
relative or not, and returns the file name to put in the link: an
agent on another machine gets the name of a copy there."
  (require 'ol)
  (dolist (format '(org markdown) text)
    (setq text
          (replace-regexp-in-string
           (alist-get format rary-image--link-res)
           (lambda (link)
             (let ((target (match-string 1 link)))
               (save-match-data
                 (let* ((rary-text--syntax format)
                        (plain (if (eq format 'org) (org-link-unescape target) target))
                        (file (and (or (eq format 'markdown) (rary-text--image-link-p plain))
                                   (rary-text--image-file plain))))
                   (cond
                    ((or (null file) (and (file-name-absolute-p file) (not fn))) target)
                    ((eq format 'org)
                     (concat "file:" (org-link-escape (funcall (or fn #'identity)
                                                               (expand-file-name file toko-directory)))))
                    (t (replace-regexp-in-string
                        "[][ ()%<>]" (lambda (c) (format "%%%02X" (string-to-char c)))
                        (funcall (or fn #'identity) (expand-file-name file toko-directory)) t t)))))))
           text t t 1))))

;;; Agent definitions, command line and output

(declare-function toko-herdr-agent--terminal "toko-herdr-agent" (address))
(declare-function toko-herdr-agent-label "toko-herdr-agent" (term))

(defun toko-agent-display-name (agent &optional run)
  "Return the name of AGENT that the board and the lists show.
A herdr-core agent \"herdr-core:ADDRESS\" shows the label of RUN, else
of its terminal when hc listed it, for example \"claude · rary /
Emacs-Toko\", else \"herdr-core ADDRESS\".  Another agent shows its name."
  (if (not (and (stringp agent) (string-prefix-p "herdr-core:" agent)))
      agent
    (let ((address (string-remove-prefix "herdr-core:" agent)))
      (or (plist-get run :label)
          (and (fboundp 'toko-herdr-agent--terminal)
               (when-let* ((term (toko-herdr-agent--terminal address)))
                 (toko-herdr-agent-label term)))
          (concat "herdr-core " address)))))

(defun toko-agent-list ()
  "Return the agents: an alist (NAME . PLIST) as `toko-agents'.
First the agents of `toko-agents', then the agents of the table agents
\(`toko-agent-add').  A name of the table that is also in `toko-agents'
does not come: the option wins."
  (append toko-agents
          (cl-loop for (name kind program directory args models)
                   in (toko--select "SELECT name, kind, program, directory, args, models
                                       FROM agents ORDER BY created, name")
                   unless (assoc name toko-agents)
                   collect (list name :kind (intern kind) :program program :directory directory
                                 :args (json-parse-string args :array-type 'list)
                                 :models (json-parse-string models :array-type 'list)))))

(defun toko-agent--def (agent)
  "Return the plist of AGENT, a name of `toko-agent-list', with its defaults.
The keys are :kind :program :directory :args and :models."
  (let* ((plist (or (cdr (assoc agent (toko-agent-list))) (user-error "Unknown agent: %s" agent)))
         (kind (plist-get plist :kind)))
    (unless (memq kind '(claude pi plain))
      (user-error "The :kind of the agent %s is not claude, pi or plain" agent))
    (list :kind kind
          :program (or (plist-get plist :program)
                       (if (eq kind 'plain)
                           (user-error "The plain agent %s has no :program" agent)
                         (symbol-name kind)))
          :directory (or (plist-get plist :directory) (toko-board-directory))
          :args (plist-get plist :args)
          :models (or (plist-get plist :models) (toko-agent--kind kind :models)))))

(defconst toko-agent--model-regexp "\\`[A-Za-z0-9][A-Za-z0-9._:/@-]\\{0,127\\}\\'"
  "A valid model name.  It is never an option and has no space.")

(defun toko-agent--check-model (model)
  "Return MODEL when it is nil or a valid model name, else signal a `user-error'."
  (unless (or (null model) (and (stringp model) (string-match-p toko-agent--model-regexp model)))
    (user-error "Not a valid model name: %S" model))
  model)

(defconst toko-agent--kinds
  '((claude :print ("--output-format" "stream-json" "--verbose" "--include-partial-messages")
            :resume ("--resume" "%s") :fork ("--resume" "%s" "--fork-session")
            :models ("opus" "sonnet" "haiku")
            :sessions ("CLAUDE_CONFIG_DIR" "~/.claude" "projects/*/%s.jsonl"))
    (pi :print ("--mode" "json") :resume ("--session-id" "%s") :fork ("--fork" "%s")
        :sessions ("PI_CODING_AGENT_DIR" "~/.pi/agent" "sessions/*/*_%s.jsonl")))
  "The command lines of claude and pi: an alist (KIND . PLIST).
:print is the JSON print mode after -p.  :resume and :fork continue the
session %s or a copy of it.  :models are the default models.
:sessions is (VARIABLE DEFAULT GLOB): the session files are GLOB in the
folder of the environment VARIABLE, else in DEFAULT.")

(defun toko-agent--kind (kind key &optional session)
  "Return KEY of KIND in `toko-agent--kinds', with SESSION in place of %s."
  (mapcar (lambda (a) (if session (format a session) a))
          (plist-get (alist-get kind toko-agent--kinds) key)))

(defconst toko-agent--own-flags
  '("-p" "--print" "--output-format" "--resume" "-r" "--session-id" "--mode" "--fork"
    "--fork-session" "--model")
  "The options that toko sets itself on claude and pi.")

(defun toko-agent--check-extra (kind extra)
  "Return EXTRA when it is a good list of extra arguments for KIND.
Else signal a `user-error'.  For claude and pi, an option of
`toko-agent--own-flags' (also as OPTION=VALUE) is refused."
  (unless (proper-list-p extra)
    (user-error "The extra arguments are a list of strings"))
  (dolist (arg extra extra)
    (let ((flag (and (stringp arg) (car (split-string arg "=")))))
      (cond ((not (stringp arg)) (user-error "An extra argument is not a string: %S" arg))
            ((string-empty-p arg) (user-error "An extra argument is empty"))
            ((string-search "\n" arg) (user-error "An extra argument contains a newline"))
            ((and (memq kind '(claude pi)) (equal flag "--model"))
             (user-error "toko sets --model itself: use the Model choice"))
            ((and (memq kind '(claude pi)) (member flag toko-agent--own-flags))
             (user-error "toko sets %s itself" flag))))))

(defun toko-agent--presets (kind)
  "Return the presets of KIND in `toko-agent-flag-presets'."
  (alist-get kind toko-agent-flag-presets))

(defun toko-agent-join-extra (kind flags extra)
  "Return the extra arguments of the preset labels FLAGS of KIND, then EXTRA.
The presets come in the order of `toko-agent-flag-presets'.  A label
that KIND does not have adds nothing."
  (append (cl-loop for (label args) in (toko-agent--presets kind)
                   when (member label flags) append args)
          extra))

(defun toko-agent--find-args (args list)
  "Return the position of ARGS, a list of strings, as a part of LIST, or nil."
  (cl-loop for tail on list for i from 0
           when (equal (take (length args) tail) args) return i))

(defun toko-agent-split-extra (kind extra)
  "Return (FLAGS . REST) for the extra arguments EXTRA of KIND.
FLAGS are the labels of the presets of KIND whose arguments are in
EXTRA, REST the other arguments.  This is the reverse of
`toko-agent-join-extra'."
  (let (flags)
    (pcase-dolist (`(,label ,args) (toko-agent--presets kind))
      (when-let* ((i (and args (toko-agent--find-args args extra))))
        (push label flags)
        (setq extra (append (take i extra) (nthcdr (+ i (length args)) extra)))))
    (cons (nreverse flags) extra)))

(defun toko-agent--danger (kind extra)
  "Return the arguments of the first DANGER preset of KIND in EXTRA, or nil."
  (cl-loop for (_label args _detail danger) in (toko-agent--presets kind)
           when (and danger args (toko-agent--find-args args extra)) return args))

(defun toko-agent-command (agent session &optional fork model extra)
  "Return the arguments of a run of AGENT, after the program.
AGENT is a plist of `toko-agents' with the keys :kind and :args.
SESSION is the conversation to continue, or nil for a new one.  FORK
non-nil continues a copy of SESSION in a new session: the original
session does not change.  MODEL non-nil is the model of the run; an
invalid model name is a `user-error'.  EXTRA is a list of extra
arguments (see `toko-agent--check-extra'), presets included.
claude and pi: -p, then the arguments of `toko-agent--kinds', then
[--model MODEL] EXTRA... ARGS....  plain: EXTRA... ARGS....
The prompt is never an argument: it goes to the standard input."
  (toko-agent--check-model model)
  (let ((kind (plist-get agent :kind))
        (args (plist-get agent :args)))
    (toko-agent--check-extra kind extra)
    (if (eq kind 'plain)
        (append extra args)
      (append (cons "-p" (toko-agent--kind kind :print))
              (and session (toko-agent--kind kind (if fork :fork :resume) session))
              (and model (list "--model" model))
              extra args))))

(defun toko-agent--session-id (value)
  "Return VALUE when it is a valid session ID, else nil.
A valid ID is a letter or a digit, then at most 127 letters, digits,
\".\", \"_\" or \"-\".  So an ID is never an option."
  (and (stringp value)
       (string-match-p "\\`[A-Za-z0-9][A-Za-z0-9._-]\\{0,127\\}\\'" value)
       value))

(defun toko-agent--json-lines (stdout)
  "Return the JSON objects of the lines of STDOUT, as alists.
A line that is not a JSON object is skipped."
  (cl-loop for line in (split-string stdout "\n")
           for obj = (and (string-prefix-p "{" (string-trim line))
                          (condition-case nil
                              (json-parse-string line :object-type 'alist :array-type 'list
                                                 :null-object nil :false-object :false)
                            (error nil)))
           when (consp obj) collect obj))

(defun toko-agent--type (type objects)
  "Return the OBJECTS (alists) that have the \"type\" TYPE."
  (cl-remove-if-not (lambda (o) (equal (alist-get 'type o) type)) objects))

(defun toko-agent-parse (kind output)
  "Return the answer of a run of an agent of KIND, from its OUTPUT.
OUTPUT is the standard output, or its JSON objects for claude and pi
\(`toko-agent--events').
The value is a plist: :text is the answer (\"\" when there is none),
:session a valid session ID or nil, and :error the error text or nil.
KIND `claude' reads the last {\"type\":\"result\"} object.  KIND `pi'
reads the ID of the {\"type\":\"session\"} event and the text parts of
the last `message_end' of the assistant; its stopReason \"error\" or
\"aborted\" is an error, and `toko-agent--answer-text' adds the text of
the messages before it when it has no body.  A line
that is not JSON is skipped.  KIND `plain' returns OUTPUT as the text."
  (let ((lines (if (stringp output) (toko-agent--json-lines output) output)))
    (pcase kind
      ('plain (list :text output :session nil :error nil))
      ('claude
       (let* ((result (car (last (toko-agent--type "result" lines))))
              (reply (let ((r (alist-get 'result result))) (if (stringp r) r "")))
              (subtype (alist-get 'subtype result))
              (failed (or (eq (alist-get 'is_error result) t)
                          (and (stringp subtype) (not (equal subtype "success"))))))
         (list :text (if failed "" reply)
               :session (toko-agent--session-id (alist-get 'session_id result))
               :error (and failed (cond ((not (string-blank-p reply)) (string-trim reply))
                                        ((stringp subtype) subtype)
                                        (t "claude failed"))))))
      (_
       (let* ((messages (reverse (toko-agent--pi-messages lines)))
              (msg (car messages))
              (reply (toko-agent--answer-text
                      (mapcar (lambda (m)
                                (let ((content (alist-get 'content m)))
                                  (string-join
                                   (cl-loop for part in (and (listp content) content)
                                            when (and (consp part) (equal (alist-get 'type part) "text")
                                                      (stringp (alist-get 'text part)))
                                            collect (alist-get 'text part))
                                   "\n\n")))
                              messages)))
              (stop (alist-get 'stopReason msg))
              (error (and (member stop '("error" "aborted"))
                          (let ((m (alist-get 'errorMessage msg)))
                            (if (stringp m) m (format "pi stopped: %s" stop))))))
         (list :text (if error "" reply)
               :session (toko-agent--session-id (alist-get 'id (car (toko-agent--type "session" lines))))
               :error error))))))

(defun toko-agent--pi-messages (objects)
  "Return the assistant messages of the `message_end' events of pi in OBJECTS."
  (cl-remove-if-not (lambda (m) (and (consp m) (equal (alist-get 'role m) "assistant")))
                    (mapcar (lambda (o) (alist-get 'message o))
                            (toko-agent--type "message_end" objects))))

(defun toko-agent--sum (&rest values)
  "Return the sum of the numbers in VALUES, or nil when there is no number."
  (when-let* ((numbers (cl-remove-if-not #'numberp values)))
    (apply #'+ numbers)))

(defun toko-agent--stats (kind output)
  "Return the statistics of a run of KIND from OUTPUT, as `toko-agent-parse'.
The value is a plist :model :duration-ms :input-tokens :output-tokens
:cache-tokens :cost-usd; a value that the agent does not give is nil."
  (let ((lines (if (stringp output) (toko-agent--json-lines output) output)))
    (pcase kind
      ('claude
       (let* ((result (car (last (toko-agent--type "result" lines))))
              (usage (alist-get 'usage result)))
         (list :model (alist-get 'model (car (toko-agent--type "system" lines)))
               :duration-ms (toko-agent--sum (alist-get 'duration_ms result))
               :input-tokens (toko-agent--sum (alist-get 'input_tokens usage))
               :output-tokens (toko-agent--sum (alist-get 'output_tokens usage))
               :cache-tokens (toko-agent--sum (alist-get 'cache_creation_input_tokens usage)
                                              (alist-get 'cache_read_input_tokens usage))
               :cost-usd (toko-agent--sum (alist-get 'total_cost_usd result)))))
      ('pi
       (let* ((messages (toko-agent--pi-messages lines))
              (usages (mapcar (lambda (m) (alist-get 'usage m)) messages))
              (sum (lambda (get) (apply #'toko-agent--sum (mapcar get usages)))))
         (list :model (alist-get 'model (car (last messages)))
               :duration-ms nil
               :input-tokens (funcall sum (lambda (u) (alist-get 'input u)))
               :output-tokens (funcall sum (lambda (u) (alist-get 'output u)))
               :cache-tokens (funcall sum (lambda (u) (toko-agent--sum (alist-get 'cacheRead u)
                                                                       (alist-get 'cacheWrite u))))
               :cost-usd (funcall sum (lambda (u) (alist-get 'total (alist-get 'cost u)))))))
      (_ nil))))

(defun toko-agent--count (n)
  "Return the token count N as a short text: \"850\", \"1.2k\" or \"12k\"."
  (cond ((< n 1000) (number-to-string n))
        ((< n 9950) (concat (string-remove-suffix ".0" (format "%.1f" (/ n 1000.0))) "k"))
        (t (format "%dk" (round n 1000)))))

(defun toko-agent-stats-label (stats)
  "Return the short text of STATS, a plist of `toko-agent-answer-stats'.
For example \"opus · 38 s · 12k tokens · $0.04\".  The tokens are the
input and the output tokens.  A part without a value is left out."
  (let ((ms (plist-get stats :duration-ms))
        (tokens (toko-agent--sum (plist-get stats :input-tokens) (plist-get stats :output-tokens)))
        (cost (plist-get stats :cost-usd)))
    (string-join
     (delq nil (list (plist-get stats :model)
                     (and ms (let ((s (round ms 1000)))
                               (if (< s 60) (format "%d s" s) (format "%d min %d s" (/ s 60) (% s 60)))))
                     (and tokens (concat (toko-agent--count tokens) " tokens"))
                     (and cost (cond ((zerop cost) "$0.00")
                                     ((< cost 0.01) "<$0.01")
                                     (t (format "$%.2f" cost))))))
     " · ")))

(defun toko-agent-choices (text)
  "Return (CHOICES . REST) of the answer TEXT.
CHOICES are the choices of a fenced code block with the language
toko-choices at the end of TEXT (blank lines can follow it): one
choice on each line after \"- \", trimmed, the first 5 that are not
empty.  REST is TEXT without the block.  A block at another place is
normal text: then the value is (nil . TEXT)."
  (if-let* (((string-match "\\(?:\\`\\|\n\\)```toko-choices[ \t]*\n\\(\\(?:\\(?:[^`\n].*\\)?\n\\)*\\)```[ \t\n]*\\'"
                           text))
            (start (match-beginning 0))
            (choices (take 5 (cl-loop for line in (split-string (match-string 1 text) "\n")
                                      for choice = (and (string-prefix-p "- " line)
                                                        (string-trim (substring line 2)))
                                      when (and choice (not (string-empty-p choice)))
                                      collect choice))))
      (cons choices (string-trim-right (substring text 0 start)))
    (cons nil text)))

(defun toko-agent--unquote (s)
  "Return S trimmed, without one pair of quotes around it."
  (let ((s (string-trim s)))
    (if (string-match "\\`\\([\"']\\)\\(.*\\)\\1\\'" s) (string-trim (match-string 2 s)) s)))

(defun toko-agent--reply (title status choices body)
  "Return the plist of `toko-agent-read-reply' of the raw values.
TITLE, STATUS and BODY are strings or other values, CHOICES a list."
  (list :title (and (stringp title)
                    (let ((title (toko-agent--unquote title)))
                      (and (not (string-empty-p title)) title)))
        :status (if (member status '("needs-input" "failed")) (intern status) 'done)
        :choices (take 5 (delete "" (mapcar #'toko-agent--unquote
                                            (cl-remove-if-not #'stringp (and (listp choices) choices)))))
        :body (string-trim body)))

(defun toko-agent--front-matter (text)
  "Return the reply plist of TEXT when it starts with a front matter, else nil.
The front matter starts with a line \"---\" (blank lines can come
before it) and ends with the next line \"---\", in the 30 lines after
the first one.  Its lines \"KEY: VALUE\" give title and status, and
the lines \"- CHOICE\" under the line \"choices:\" give the choices.
Other keys do not count.  The body is the text after the front matter."
  (let ((lines (split-string text "\n"))
        (bar (lambda (line) (equal (string-trim-right line) "---"))))
    (while (and lines (string-blank-p (car lines)))
      (pop lines))
    (when-let* (((and lines (funcall bar (car lines))))
                (end (cl-position-if bar (take 30 (cdr lines)))))
      (let (fields key choices)
        (dolist (line (take end (cdr lines)))
          (cond ((string-match "\\`\\([[:alpha:]][[:alnum:]_-]*\\):[ \t]*\\(.*\\)\\'" line)
                 (setq key (match-string 1 line))
                 (push (cons key (match-string 2 line)) fields))
                ((and (equal key "choices") (string-match "\\`[ \t]*-\\(?:[ \t]+\\(.*\\)\\)?\\'" line))
                 (push (or (match-string 1 line) "") choices))))
        (toko-agent--reply (cdr (assoc "title" fields)) (cdr (assoc "status" fields)) (nreverse choices)
                           (string-join (nthcdr (1+ end) (cdr lines)) "\n"))))))

(defun toko-agent-read-reply (text)
  "Return the reply of an agent in TEXT as a plist.
The keys are :title (a string or nil), :status (`done', `needs-input'
or `failed'), :choices (a list of 5 strings at most) and :body.
TEXT can start with a front matter (`toko-agent--front-matter'):
---
title: Toast fixed, tests green
status: done
choices:
  - Push now
  - Add a test first
---
Body in Markdown...
A status that is not `needs-input' or `failed' is `done'.  Without a
front matter, a first line \"# TITLE\" gives the title, and the choices
come from a toko-choices block at the end (`toko-agent-choices').  The
block leaves the body also after a front matter, but the choices of the
front matter win.  A JSON object with a string \"body\" gives its keys
title, status, choices (an array of strings) and body.  Else all TEXT
is the body."
  (let ((json (and (string-prefix-p "{" (string-trim-left text))
                   (ignore-errors (json-parse-string text :object-type 'plist :array-type 'list
                                                     :null-object nil :false-object nil)))))
    (if (stringp (plist-get json :body))
        (toko-agent--reply (plist-get json :title) (plist-get json :status) (plist-get json :choices)
                           (plist-get json :body))
      (let* ((front (toko-agent--front-matter text))
             (title (and (not front)
                         (string-match "\\`\\(?:[ \t]*\n\\)*#[ \t]+\\(.*[^ \t\n].*\\)\\(?:\n\\|\\'\\)" text)
                         (prog1 (match-string 1 text)
                           (setq text (substring text (match-end 0))))))
             (block (toko-agent-choices (if front (plist-get front :body) text))))
        (if front
            (plist-put front :body (string-trim (cdr block)))
          (toko-agent--reply title nil (car block) (cdr block)))))))

(defun toko-agent--answer-text (texts)
  "Return the answer from TEXTS, the texts of an agent turn, the last first.
The answer is the last text.  When it has no body (blank, only a
toko-choices block or only a front matter, see `toko-agent-read-reply'),
the texts before it are added, back to the last text with other
content: some models send the answer, use a tool, then send the block
alone.  A last text with a title goes first, so its front matter stays
at the start."
  (let (out)
    (cl-loop for text in texts
             unless (string-blank-p text) do (push text out)
             until (not (string-blank-p (plist-get (toko-agent-read-reply text) :body))))
    (let ((last (car (last out))))
      (when (and (cdr out) (plist-get (toko-agent-read-reply last) :title))
        (setq out (cons last (butlast out)))))
    (string-join out "\n\n")))

(defun toko-agent-reply-file (file)
  "Return FILE with the extension of `toko-reply-format': .md or .json."
  (concat (file-name-sans-extension file) (if (eq toko-reply-format 'json) ".json" ".md")))

(defun toko-agent-reply-instructions (&optional file)
  "Return the text that tells an agent how to write its reply, or nil.
Without FILE, it is `toko-agent-reply-hint', for an agent that gives
its reply on its output.  With FILE, the text also asks the agent to
write its final answer to `toko-agent-reply-file' of FILE, without a
log of its tools, after all its background agents and tasks end.  With
`toko-reply-format' `json', the text describes the keys of the JSON
object, else it ends with `toko-agent-reply-hint'."
  (if (not file)
      toko-agent-reply-hint
    (concat (format "When you finish, write your final answer to the file %s. Write only the answer: no log of your tools. Write the file only after all your background agents and tasks end."
                    (toko-agent-reply-file file))
            (if (eq toko-reply-format 'json)
                " Write one JSON object with these keys: \"title\" (6 words or less), \"status\" (\"done\", or \"needs-input\" when you need an answer from the user, or \"failed\" when you cannot do the task), \"choices\" (only when the user must choose: an array of 2 to 5 short strings) and \"body\" (your answer in Markdown)."
              (and toko-agent-reply-hint (concat "\n\n" toko-agent-reply-hint))))))

(defun toko-agent--choices-list (choices format)
  "Return the list of CHOICES that ends the body of an answer in FORMAT."
  (concat (if (eq format 'org) "*Choose:*" "**Choose:**") "\n\n"
          (mapconcat (lambda (c) (concat "- " c)) choices "\n")))

(defun toko-agent-card-choices (card)
  "Return the choices of the answer CARD (an ID), or nil.
See `toko-agent-read-reply'."
  (when-let* ((json (caar (toko--select "SELECT choices FROM threads WHERE card = ?" (list card)))))
    (json-parse-string json :array-type 'list)))

(defun toko-agent-card-status (card)
  "Return the status of the answer CARD (an ID): `done', `needs-input' or `failed'.
See `toko-agent-read-reply'.  A card without a status is `done'."
  (let ((status (caar (toko--select "SELECT status FROM threads WHERE card = ?" (list card)))))
    (if status (intern status) 'done)))

(defun toko-agent-answer-stats (card)
  "Return the statistics of the answer CARD (an ID), or nil.
The value is a plist with the keys :model :duration-ms :input-tokens
:output-tokens :cache-tokens and :cost-usd, and :shared t when another
send ran in the same git work tree during the run.  A key without a
value is not there."
  (when-let* ((json (caar (toko--select "SELECT stats FROM threads WHERE card = ?" (list card)))))
    (json-parse-string json :object-type 'plist)))

(defun toko-agent-card-footer (card)
  "Return the footer of the node of CARD (an ID), or nil.
The footer of an answer card is the `toko-agent-stats-label' of its
statistics, then \"N files changed\" when its run changed files (see
`toko-agent-card-changes').  Other cards have no footer."
  (let* ((files (plist-get (toko-agent-card-changes card) :files))
         (parts (delete "" (list (toko-agent-stats-label (toko-agent-answer-stats card))
                                 (if files (format "%d %s changed" files (if (= files 1) "file" "files"))
                                   "")))))
    (and parts (string-join parts " · "))))

;;; The changes of a run in its folder

(defun toko-agent--git (&rest args)
  "Run git with ARGS in `default-directory'.  Return its trimmed output, or nil.
nil when git fails.  The error output goes."
  (with-temp-buffer
    (and (zerop (apply #'call-process "git" nil '(t nil) nil args))
         (string-trim (buffer-string)))))

(defconst toko-agent--snapshot-script
  "exec 2>/dev/null
top=$(git rev-parse --show-toplevel) && cd \"$top\" && index=$(git rev-parse --git-path index) || exit 1
# The copy keeps the stat data of the index: git reads only the files that changed.
if [ -f \"$index\" ]; then cp -p \"$index\" \"$1\" || exit 1; else rm -f \"$1\"; fi
export GIT_INDEX_FILE=\"$1\"
git add -A && tree=$(git write-tree) || exit 1
echo \"$top\"; echo \"$tree\"
[ -z \"$2\" ] || git diff --name-only \"$2\" \"$tree\" | wc -l"
  "The sh script of `toko-agent--snapshot'.
Its arguments are the copy of the index and the tree BEFORE, or \"\".")

(defun toko-agent--snapshot (dir callback &optional before)
  "Take the git tree of the work tree of DIR, then call CALLBACK with it.
CALLBACK gets (TOP TREE), or (TOP TREE FILES) with the tree BEFORE:
FILES changed from BEFORE to TREE.  It gets nil for a remote DIR or out
of a git work tree.  Git runs in a process and adds the files to a copy
of the index: the index and the work tree do not change."
  (if (not (and dir (not (file-remote-p dir)) (file-directory-p dir)))
      (funcall callback nil)
    (let ((default-directory (file-name-as-directory dir))
          (copy (make-temp-file "toko-index-")))
      (condition-case nil
          (make-process
           :name "toko-git" :buffer (generate-new-buffer " *toko git*") :noquery t
           :connection-type 'pipe
           :command (list "sh" "-c" toko-agent--snapshot-script "sh" copy (or before ""))
           :sentinel (lambda (proc _event)
                       (unless (process-live-p proc)
                         (let ((lines (with-current-buffer (process-buffer proc)
                                        (split-string (buffer-string) "\n" t "[ \t]+"))))
                           (kill-buffer (process-buffer proc))
                           (when (file-exists-p copy)
                             (delete-file copy))
                           (funcall callback
                                    (and (eq (process-status proc) 'exit)
                                         (zerop (process-exit-status proc))
                                         (list (nth 0 lines) (nth 1 lines)
                                               (and (nth 2 lines) (string-to-number (nth 2 lines))))))))))
        ;; No sh: no snapshot.
        (error (delete-file copy)
               (funcall callback nil))))))

(defun toko-agent--mark-shared (run)
  "Mark RUN and each other running send in its git work tree with :shared t.
Then the diff of the run can have the changes of the other send: see
`toko-review-changes'."
  (let ((top (car (plist-get run :before))))
    (dolist (board (toko--boards))
      (when-let* ((runs (buffer-local-value 'toko-agent--runs board)))
        (maphash (lambda (_live other)
                   (when (and (not (eq other run)) (process-live-p (plist-get other :process))
                              (equal (car (plist-get other :before)) top))
                     (plist-put other :shared t)
                     (plist-put run :shared t)))
                 runs)))))

(defun toko-agent--save-changes (card run)
  "Save the changes of RUN in its folder for its answer CARD, when there are some.
At the end of the snapshot, the node of CARD gets its new footer."
  (when-let* ((before (plist-get run :before)))
    (let ((board (current-buffer)))
      (toko-agent--snapshot
       (plist-get run :dir)
       (lambda (after)
         ;; The user can delete the card before the end of git.
         (when (and after (> (or (nth 2 after) 0) 0) (toko-card card))
           (toko--exec "INSERT OR REPLACE INTO changes (card, dir, before, after, files) VALUES (?, ?, ?, ?, ?)"
                       (list card (car before) (cadr before) (cadr after) (nth 2 after)))
           (when-let* (((buffer-live-p board))
                       (node (with-current-buffer board (toko--card-node card))))
             (with-current-buffer board
               (let ((rary-inhibit-undo t))
                 (rary-update-node (rary-node-id node) :footer (toko-agent-card-footer card)))))))
       (cadr before)))))

(defun toko-agent-card-changes (card)
  "Return the changes of the run of the answer CARD (an ID), or nil.
The value is a plist: :dir the top folder of the git work tree, :before
and :after the git trees at the start and at the end of the run, and
:files the number of the changed files."
  (when-let* ((row (car (toko--select "SELECT dir, before, after, files FROM changes WHERE card = ?"
                                      (list card)))))
    (cl-mapcan #'list '(:dir :before :after :files) row)))

;;; The stream of a run in its live node

(defconst toko-agent--tools
  '(("read" "Read" file_path path) ("edit" "Edited" file_path path) ("multiedit" "Edited" file_path)
    ("write" "Wrote" file_path path) ("notebookedit" "Edited" notebook_path)
    ("bash" "Ran" command) ("grep" "Searched" pattern) ("glob" "Listed" pattern)
    ("find" "Listed" pattern) ("ls" "Listed" path) ("webfetch" "Fetched" url)
    ("websearch" "Searched the web for" query) ("task" "Started an agent:" description)
    ("agent" "Started an agent:" description) ("todowrite" "Updated the plan"))
  "The tool lines of a live node: a list (TOOL VERB KEY...).
TOOL is a tool name of claude or pi in lower case.  The line is VERB
and the value of the first KEY of the tool input that is a string.  The
verbs Read, Edited and Wrote show a file name without its directory.")

(defun toko-agent-tool-line (name input)
  "Return the live node line of a use of the tool NAME with INPUT, an alist.
For example \"› Read toko-agent.el\".  A tool that is not in
`toko-agent--tools' shows its name only."
  (let* ((spec (assoc (downcase name) toko-agent--tools))
         (verb (if spec (cadr spec) name))
         (arg (cl-loop for key in (cddr spec)
                       for value = (and (listp input) (alist-get key input))
                       when (and (stringp value) (not (string-blank-p value))) return value)))
    (when (and arg (member verb '("Read" "Edited" "Wrote")))
      (setq arg (file-name-nondirectory arg)))
    (concat "› " verb
            (and arg (concat " " (truncate-string-to-width (car (split-string (string-trim arg) "\n"))
                                                           60 nil nil "..."))))))

(defun toko-agent--view-text (view text)
  "Add the answer TEXT to the buffer VIEW of a live node.
TEXT nil starts a new text block: a blank line after the text before."
  (with-current-buffer view
    (goto-char (point-max))
    (cond ((stringp text) (insert text))
          ((and (null text) (not (bolp))) (insert "\n\n")))))

(defun toko-agent--view-tool (view name input)
  "Add the line of a use of the tool NAME with INPUT to the buffer VIEW."
  (when (stringp name)
    (with-current-buffer view
      (goto-char (point-max))
      (unless (bolp) (insert "\n"))
      (insert (propertize (concat (toko-agent-tool-line name input) "\n") 'face 'shadow)))))

(defun toko-agent--show-event (view kind obj)
  "Show the event OBJ (an alist) of a run of KIND in the buffer VIEW.
Only the text and the tool uses show."
  (let* ((event (alist-get (if (eq kind 'pi) 'assistantMessageEvent 'event) obj))
         (delta (alist-get 'delta event)))
    (pcase (list kind (alist-get 'type obj) (alist-get 'type event))
      ('(claude "stream_event" "content_block_start")
       (when (equal (alist-get 'type (alist-get 'content_block event)) "text")
         (toko-agent--view-text view nil)))
      ('(claude "stream_event" "content_block_delta")
       (when (equal (alist-get 'type delta) "text_delta")
         (toko-agent--view-text view (alist-get 'text delta))))
      (`(claude "assistant" ,_)
       (let ((content (alist-get 'content (alist-get 'message obj))))
         (dolist (part (and (listp content) content))
           (when (and (consp part) (equal (alist-get 'type part) "tool_use"))
             (toko-agent--view-tool view (alist-get 'name part) (alist-get 'input part))))))
      ('(pi "message_update" "text_start") (toko-agent--view-text view nil))
      ('(pi "message_update" "text_delta") (toko-agent--view-text view delta))
      (`(pi "tool_execution_start" ,_)
       (toko-agent--view-tool view (alist-get 'toolName obj) (alist-get 'args obj))))))

(defun toko-agent--filter (proc string)
  "Add STRING to the output buffer of PROC, then read its new complete lines.
Their JSON objects go to the property `toko-events' of PROC, the last
first, and show in the live node buffer `toko-view'."
  (when (buffer-live-p (process-buffer proc))
    (with-current-buffer (process-buffer proc)
      (save-excursion
        (goto-char (process-mark proc))
        (insert string)
        (set-marker (process-mark proc) (point))
        (let ((from (or (process-get proc 'toko-parsed) (point-min)))
              (view (process-get proc 'toko-view)))
          (goto-char from)
          (while (search-forward "\n" nil t)
            (dolist (obj (toko-agent--json-lines (buffer-substring-no-properties from (point))))
              (process-put proc 'toko-events (cons obj (process-get proc 'toko-events)))
              (when (buffer-live-p view)
                (with-demoted-errors "toko: a stream event: %S"
                  (toko-agent--show-event view (process-get proc 'toko-kind) obj))))
            (setq from (point)))
          (process-put proc 'toko-parsed from))))))

(defun toko-agent--events (proc)
  "Return the JSON objects of the output of PROC, in their order.
The filter read the complete lines: only the last line, when it has no
newline at its end, is read now."
  (with-current-buffer (process-buffer proc)
    (nconc (reverse (process-get proc 'toko-events))
           (toko-agent--json-lines (buffer-substring-no-properties
                                    (or (process-get proc 'toko-parsed) (point-min)) (point-max))))))

;;; Threads and sessions in the database

(defun toko-thread-row (card)
  "Return the thread row of CARD (an ID) as a plist, or nil.
The keys are :card, :parent (the card that CARD follows, or nil),
:role (\"question\" or \"answer\"), :agent and :session (the agent
name and the session of an answer) and :created (a float time)."
  (when-let* ((row (car (toko--select "SELECT card, parent, role, agent, session, created
                                         FROM threads WHERE card = ?" (list card)))))
    (cl-mapcan #'list '(:card :parent :role :agent :session :created) row)))

(defun toko-thread-parent (card)
  "Return the card that CARD follows in its thread, or nil.
The parent of an answer is its question.  The parent of a follow-up
question is the answer that it replies to."
  (caar (toko--select "SELECT parent FROM threads WHERE card = ?" (list card))))

(defun toko-thread-children (card)
  "Return the cards that follow CARD in its thread, the oldest first."
  (mapcar #'car (toko--select "SELECT card FROM threads WHERE parent = ?
                                 ORDER BY created, rowid" (list card))))

(defun toko-thread-chain (card)
  "Return the cards of the thread from its root to CARD, the oldest first.
A card without a parent is a chain of one card."
  (let (chain)
    (while (and card (not (member card chain)))
      (push card chain)
      (setq card (toko-thread-parent card)))
    chain))

(defun toko-thread-add (card parent role &optional agent session)
  "Add the thread row of CARD: it follows PARENT (a card or nil) in ROLE.
ROLE is \"question\" or \"answer\".  AGENT and SESSION are the agent
name and the session of an answer.  A card that has a row keeps it."
  (toko--exec "INSERT OR IGNORE INTO threads (card, parent, role, agent, session, created)
               VALUES (?, ?, ?, ?, ?, ?)"
              (list card parent role agent session (float-time))))

(defun toko-agent-session (agent)
  "Return the current session of AGENT (a name), or nil.
nil means that the next send to AGENT starts a new conversation."
  (caar (toko--select "SELECT session FROM agent_sessions WHERE agent = ?" (list agent))))

(defun toko-agent-set-session (agent session)
  "Make SESSION the current session of AGENT (a name).
SESSION nil means that the next send to AGENT starts a new conversation."
  (toko--exec "INSERT INTO agent_sessions (agent, session, updated) VALUES (?, ?, ?)
               ON CONFLICT (agent) DO UPDATE SET session = excluded.session,
                 updated = excluded.updated"
              (list agent session (float-time))))

(defun toko-agent--resume (agent card clear)
  "Return the session that a send of CARD to AGENT continues, or nil.
CLEAR non-nil starts a new conversation.  A reply to an answer of AGENT
continues its session, else the send continues the current session."
  (unless clear
    (let* ((parent (toko-thread-parent card))
           (row (and parent (toko-thread-row parent))))
      (if (and (equal (plist-get row :role) "answer")
               (equal (plist-get row :agent) agent)
               (plist-get row :session))
          (plist-get row :session)
        (toko-agent-session agent)))))

(defun toko-agent--fork-p (agent card)
  "Return non-nil when a send of CARD to AGENT forks the session of its parent.
The parent is an answer of AGENT with a session, and an older follow-up
continues that session."
  ;; ponytail: the copy is of the whole session, so it also has the turns
  ;; of the older follow-up.  A fork at a turn needs the agents to support it.
  (when-let* ((parent (toko-thread-parent card))
              (row (toko-thread-row parent))
              ((equal (plist-get row :role) "answer"))
              ((equal (plist-get row :agent) agent))
              ((plist-get row :session)))
    (not (equal (car (toko-thread-children parent)) card))))

(defun toko-agent-answer-p (node)
  "Return non-nil when NODE shows the answer card of an agent."
  (when-let* ((card (toko--node-card node)))
    (equal (plist-get (toko-thread-row card) :role) "answer")))

;;; Prompt and options

(defun toko-agent--context-cards (card context)
  "Return the cards of the prompt of a send of CARD with CONTEXT.
See `toko-agent-context-prompt'.  The last card is CARD."
  (let ((before (butlast (toko-thread-chain card))))
    (append (pcase context
              ((or 'exchange 'last) (last before 2))
              ;; An archived card is out of the chain.
              ('chain (cl-remove-if (lambda (c) (plist-get (toko-card c) :archived)) before)))
            (list card))))

(defun toko-agent-context-prompt (card context &optional cards)
  "Return the prompt of a send of CARD (an ID) with CONTEXT.
CONTEXT is `card' (the card only), `exchange' (the previous question
and its answer in the thread, then the card) or `chain' (the cards
of `toko-thread-chain' that are not archived, then the card).  `last'
is an old name of `exchange'.  With `exchange' or `chain', each earlier
card comes under the heading \"## Question\" or \"## Answer \(AGENT)\",
and CARD under \"## Follow-up\".
CARDS non-nil is the list of the cards of a send of several cards, CARD
first: the prompt has these cards in this order, each under the heading
\"## Question\" or \"## Answer \(AGENT)\", and CONTEXT does nothing."
  (let ((list (or cards (toko-agent--context-cards card context))))
    (if (null (cdr list))
        (toko-agent-prompt (toko-card card))
      (mapconcat
       (lambda (id)
         (let ((row (toko-thread-row id)))
           (concat (cond ((and (not cards) (equal id card)) "## Follow-up")
                         ((equal (plist-get row :role) "answer")
                          (format "## Answer (%s)" (plist-get row :agent)))
                         (t "## Question"))
                   "\n\n" (toko-agent-prompt (toko-card id)))))
       list
       "\n\n"))))

(defun toko-agent-card-agent-tag (card)
  "Return the first tag agent-NAME of CARD (an ID), or nil."
  (cl-find-if (lambda (tag) (string-prefix-p "agent-" tag))
              (toko-tags-list (plist-get (toko-card card) :tags))))

(defun toko-send-each (nodes)
  "Send each card of NODES to the agent of its tag agent-NAME.
NAME is the name of an agent of `toko-agent-list', as a tag
\(`toko-tag-normalize').  Ask one time for the agent of the cards
without an agent tag.  A tag agent-NAME that names no agent is an
error, and nothing goes.  Ask first, then send each card with
`toko-send-to-agent', in the order of NODES.  Interactively, NODES are
the selected cards in reading order (`toko-agent-selected-cards').
Return the list of the values of the sends."
  (interactive (list (or (toko-agent-selected-cards) (user-error "Select one or more cards"))))
  (let* ((names (mapcar #'car (toko-agent-list)))
         (pairs (mapcar (lambda (node)
                          (let* ((card (toko--node-card node))
                                 (tag (toko-agent-card-agent-tag card)))
                            (cons node
                                  (and tag
                                       (or (cl-find (substring tag 6) names
                                                    :key #'toko-tag-normalize :test #'equal)
                                           (user-error "The card \"%s\" has the tag %s, but no agent has this name"
                                                       (plist-get (toko-card card) :title) tag))))))
                        nodes)))
    (when-let* ((free (cl-remove-if #'cdr pairs)))
      (let ((agent (completing-read
                    (format "Agent of the %d %s without an agent tag: " (length free)
                            (if (cdr free) "cards" "card"))
                    (toko-agent--table names) nil t nil nil
                    (plist-get (toko-agent-send-defaults (toko--node-card (caar free))) :agent))))
        (setq pairs (mapcar (lambda (p) (cons (car p) (or (cdr p) agent))) pairs))))
    (when (y-or-n-p (format "Send %d %s: %s? " (length pairs) (if (cdr pairs) "cards" "card")
                            (mapconcat (lambda (a) (format "%d to %s" (cl-count a pairs :key #'cdr :test #'equal) a))
                                       (delete-dups (mapcar #'cdr pairs)) ", ")))
      (mapcar (lambda (p) (toko-send-to-agent (car p) (cdr p))) pairs))))

(defun toko-agent-selected-cards ()
  "Return the nodes of the selected cards of the board, in reading order.
The reading order is top to bottom, then left to right.  The other
selected nodes (groups, live nodes) do not count."
  (toko--board-check)
  (sort (cl-loop for id in (rary-selected-nodes)
                 for node = (rary-node id)
                 when (and (toko--persistent-p node) (not (eq (rary-node-kind node) 'frame))
                           (toko--node-card node))
                 collect node)
        (lambda (a b) (or (< (rary-node-y a) (rary-node-y b))
                          (and (= (rary-node-y a) (rary-node-y b)) (< (rary-node-x a) (rary-node-x b)))))))

(defun toko-agent--selection ()
  "Return the node of the selected card, or the nodes of 2 or more selected cards.
The nodes come in reading order (`toko-agent-selected-cards').  Signal
a `user-error' when no card is selected."
  (let ((nodes (toko-agent-selected-cards)))
    (if (not nodes)
        (toko--selected-card)
      (toko-flush)
      (if (cdr nodes) nodes (car nodes)))))

(defun toko-agent-send-button (id)
  "Show the Send dialog from the Send button of the action bar of node ID.
When node ID is one of 2 or more selected cards, the dialog sends the
selection.  Else node ID becomes the selection."
  (unless (and (cdr (toko-agent-selected-cards)) (member id (rary-selected-nodes)))
    (rary-select (list id)))
  (call-interactively #'toko-send-to-agent))

(defun toko-agent--json (list)
  "Return LIST, a list of strings, as a JSON array, or nil when LIST is nil."
  (and list (json-serialize (vconcat list))))

(defun toko-agent--unjson (json)
  "Return the list of the JSON array JSON, or nil when JSON is nil."
  (and json (json-parse-string json :array-type 'list)))

(defun toko-agent--annotation (agent)
  "Return the completion annotation of AGENT: \"  KIND · MODEL · DIRECTORY\".
MODEL is the last model of a send to AGENT; without it, it does not show.
A bad definition of AGENT gives nil."
  (when-let* ((def (ignore-errors (toko-agent--def agent))))
    (propertize (concat "  " (string-join (delq nil (list (symbol-name (plist-get def :kind))
                                                         (plist-get (toko-setting (concat "send:" agent)) :model)
                                                         (abbreviate-file-name (plist-get def :directory))))
                                         " · "))
                'face 'completions-annotations)))

(defun toko-agent--table (names)
  "Return a completion table of the agent NAMES, with the category `toko-agent'.
The annotations come from `toko-agent--annotation', in the current
buffer: the default directory is the one of the current board."
  (let ((notes (mapcar (lambda (name) (cons name (toko-agent--annotation name))) names)))
    (completion-table-with-metadata
     names `((category . toko-agent)
             (annotation-function . ,(lambda (name) (cdr (assoc name notes))))))))

(defun toko-agent--read ()
  "Read the name of an agent of `toko-agent-list'.  With one agent, return it."
  (let ((agents (toko-agent-list)))
    (cond ((null agents)
           (user-error "No agent: set `toko-agents' (claude and pi are not on the PATH)"))
          ((null (cdr agents)) (caar agents))
          (t (completing-read "Agent: " (toko-agent--table (mapcar #'car agents)) nil t nil nil (caar agents))))))

(defun toko-agent--confirm (command dir &optional danger)
  "Ask before the first run of COMMAND (a list) in DIR in this session.
DANGER non-nil is the list of the arguments of a dangerous preset in
COMMAND: then ask each time."
  (cond
   (danger
    (unless (yes-or-no-p (format "Run %s with %s in %s? The agent can run any command without asking. "
                                 (car command) (string-join danger " ")
                                 (abbreviate-file-name dir)))
      (user-error "The agent did not run")))
   ((not (member (cons command dir) toko-agent--confirmed))
    (unless (yes-or-no-p (format "Run `%s' in %s, with the card text as its input? "
                                 (mapconcat #'shell-quote-argument command " ")
                                 (abbreviate-file-name dir)))
      (user-error "The agent did not run"))
    (push (cons command dir) toko-agent--confirmed))))

(defun toko-agent--find-program (program dir)
  "Return the file of PROGRAM on the PATH of the machine of DIR, or nil.
DIR nil or local: the PATH of Emacs.  DIR remote (TRAMP): the PATH of
that machine."
  (let ((default-directory (if dir (file-name-as-directory (expand-file-name dir)) default-directory)))
    (executable-find program t)))

(defun toko-agent--remote-command (command prompt)
  "Return COMMAND for a run on the machine of `default-directory', a remote name.
The program reads PROMPT from a temporary file of that machine: TRAMP
cannot close the input of a remote process."
  (let ((file (with-file-modes #o600 (make-nearby-temp-file "toko-prompt-"))))
    (let ((coding-system-for-write 'utf-8))
      (write-region prompt nil file nil 'silent))
    (append (list "sh" "-c" "exec <\"$1\" && rm -f \"$1\" && shift && exec \"$@\"" "sh"
                  (file-local-name file))
            command)))

(defun toko-agent--environment (dir card agent)
  "Return the `process-environment' of a run of AGENT on CARD in DIR.
A local run also gets TOKO_DB and `toko-agent--board-environment'."
  (if (file-remote-p dir)
      process-environment
    (append (list (concat "TOKO_DB=" (expand-file-name "toko.db" toko-directory)))
            (toko-agent--board-environment card agent)
            process-environment)))

(defun toko-agent--board-environment (card agent)
  "Return the variables of a run of AGENT on CARD for the skill toko-board.
They are TOKO_CARD, TOKO_AGENT, TOKO_AGENTS (the agent names joined with
\",\"), EMACS_SOCKET_NAME or EMACS_SERVER_FILE, and TOKO_EMACSCLIENT.
Start a server toko-PID when there is none.  nil when
`toko-agent-board-access' is nil or the server does not start."
  (when toko-agent-board-access
    (require 'server)
    (unless (process-live-p server-process)
      (let ((server-name (format "toko-%d" (emacs-pid))))
        (with-demoted-errors "toko: no server for the agents: %S"
          (server-start nil t))))
    (when-let* (((process-live-p server-process))
                (file (process-get server-process :server-file)))
      (let ((client (expand-file-name "emacsclient" invocation-directory)))
        (append (list (concat "TOKO_CARD=" card)
                      (concat "TOKO_AGENT=" agent)
                      (concat "TOKO_AGENTS=" (mapconcat #'car (toko-agent-list) ","))
                      (concat (if (eq (process-contact server-process :family) 'local)
                                  "EMACS_SOCKET_NAME=" "EMACS_SERVER_FILE=")
                              file))
                (and (file-executable-p client)
                     (list (concat "TOKO_EMACSCLIENT=" client))))))))

(defun toko-agent--check (def &optional extra asked)
  "Check that the agent DEF (of `toko-agent--def') can run, and ask first.
EXTRA are the extra arguments.  ASKED non-nil: the user accepted this
send before.  Return the directory of DEF."
  (let ((program (plist-get def :program))
        (dir (file-name-as-directory (expand-file-name (plist-get def :directory)))))
    (unless (file-directory-p dir)
      (user-error "The agent directory %s does not exist" dir))
    (unless (toko-agent--find-program program dir)
      (user-error "The program %s is not on the PATH%s" program
                  (if (file-remote-p dir) (concat " of " (file-remote-p dir)) "")))
    ;; The session and the model change from run to run: the question is
    ;; about the command without them.  The extra arguments make a new
    ;; command.
    (let ((command (cons program (toko-agent-command def nil nil nil extra))))
      (unless asked
        (toko-agent--confirm command dir (toko-agent--danger (plist-get def :kind) extra))))
    dir))

;;; Runs

;;;###autoload
(defun toko-send-to-agent (node agent &optional context clear time model extra)
  "Send the card of NODE to AGENT, a name of `toko-agent-list'.
NODE can also be a list of 2 or more card nodes: see `toko-agent-send'.
CONTEXT is `card' (the default), `exchange' or `chain': see
`toko-agent-context-prompt'.  CLEAR non-nil starts a new conversation.
TIME non-nil (a float time) sends the card later: see `toko-send-later'.
MODEL nil is the default model of the agent.  EXTRA is the list of the
extra arguments.  AGENT nil shows the Send dialog of NODE
\(`toko-send-dialog') in place of a send.
Interactively, use the selected card, or the selected cards in reading
order (`toko-agent-selected-cards'), and show the Send dialog.  With a
prefix argument, send at once with the last choices
\(`toko-agent-send-defaults'); several cards go in one send.  Return
the value of `toko-agent-send'."
  (interactive (let ((node (toko-agent--selection)))
                 (if (not current-prefix-arg)
                     (list node nil)
                   (let* ((d (toko-agent-send-defaults (toko--node-card (if (consp node) (car node) node))))
                          (agent (or (plist-get d :agent)
                                     (user-error "No agent: set `toko-agents' or add an agent in the Send dialog"))))
                     (list node agent (plist-get d :context) nil nil (plist-get d :model)
                           (toko-agent-last-extra agent))))))
  (if agent
      (toko-agent-send node agent :model model :context context :clear clear :when time
                       :extra extra)
    (toko-send-dialog node)))

(cl-defun toko-agent-send (node agent &key model context clear when x y extra)
  "Send the card of NODE to AGENT, a name of `toko-agent-list'.
This is the one entry point of a send: the commands, Send later and
Run again call it.
NODE can also be a list of 2 or more card nodes, in reading order: then
one send has all their cards (see `toko-agent-context-prompt'), the
first card is the question of the thread, and the answer has an edge
from each card.  CONTEXT does nothing then.
MODEL nil is the default model of the agent, else a model name.
CONTEXT is `card' (the default), `exchange' or `chain': see
`toko-agent-context-prompt'.  CLEAR non-nil starts a new conversation.
WHEN nil sends now, else it is a float time: the send waits in the
table scheduled until then (see `toko-send-later').  X and Y are the
place of the live node (Run again), by default a free place right of
the card.  EXTRA is the list of the extra arguments, presets included
\(see `toko-agent-join-extra').
The first run of a command in a directory asks first, and a dangerous
preset asks each time.  When AGENT runs,
the send waits in its queue.  Then the choices become the defaults of
the next send: see `toko-agent-send-defaults'.  Return the ID of the
live node, or the ID of the scheduled send.
An AGENT \"herdr-core:ADDRESS\" is a terminal of hc: see
`toko-herdr-agent-send'.  WHEN can also be `idle' for it."
  (when (toko-agent--herdr-p agent)
    (cl-return-from toko-agent-send
      (toko-herdr-agent-send node agent :context context :clear clear :when when :x x :y y)))
  (toko-agent--check-model model)
  (let ((cards (and (consp node) (cdr node) (mapcar #'toko--node-card node)))
        (node (if (consp node) (car node) node)))
    (prog1 (if when
               (progn
                 (toko--board-check)
                 ;; Ask now: at WHEN the user can be away.
                 (toko-agent--check (toko-agent--def agent) extra)
                 (require 'toko-queue)
                 (toko-queue-schedule (toko--node-card node) agent when model context clear extra
                                      cards))
             (toko-agent--start (rary-node-id node) agent
                                :model model :context context :clear clear :x x :y y :extra extra
                                :cards cards))
      (toko-agent--remember agent model context clear extra))))

;;; Remembered choices and the data of a send dialog

(defun toko-agent--custom-models (agent)
  "Return the custom models of AGENT that the sends used, the newest first."
  (toko-setting (concat "models:" agent)))

(defun toko-agent--remember (agent model context clear &optional extra)
  "Save AGENT, MODEL, CONTEXT, CLEAR and EXTRA as the last choices of a send.
A MODEL that is not in the :models of AGENT goes first in its custom
models, which keep the last 10."
  (toko-set-setting "last-agent" agent)
  (pcase-let ((`(,flags . ,rest) (toko-agent-split-extra (plist-get (toko-agent--def agent) :kind)
                                                         extra)))
    (toko-set-setting (concat "send:" agent)
                      (append (list :model (or model :null)
                                    :context (symbol-name (if (eq context 'last) 'exchange
                                                            (or context 'card)))
                                    :clear (if clear t :false))
                              (and flags (list :flags (vconcat flags)))
                              (and rest (list :extra (vconcat rest))))))
  (when (and model (not (member model (plist-get (toko-agent--def agent) :models))))
    (toko-set-setting (concat "models:" agent)
                      (vconcat (take 10 (cons model (delete model (toko-agent--custom-models agent))))))))

(defun toko-agent-last-extra (agent)
  "Return the extra arguments of the last send to AGENT, presets included."
  (let ((last (toko-setting (concat "send:" agent))))
    (toko-agent-join-extra (plist-get (toko-agent--def agent) :kind)
                           (plist-get last :flags) (plist-get last :extra))))

(defun toko-agent-send-defaults (card)
  "Return the defaults of a send dialog on CARD (an ID).
The value is a plist: :agent (the agent of the answer that CARD
follows, else the last agent of a send, else the first agent of
`toko-agent-list', or nil without agent), :model (its last model, or
nil), :context (its last context, but `card' when CARD has no thread
parent), :clear nil and :when nil."
  (let* ((names (mapcar #'car (toko-agent-list)))
         (parent (toko-thread-parent card))
         (row (and parent (toko-thread-row parent)))
         ;; A reply goes to the agent of its answer: the send continues its conversation.
         (agent (or (and (equal (plist-get row :role) "answer") (car (member (plist-get row :agent) names)))
                    (car (member (toko-setting "last-agent") names))
                    (car names)))
         (last (and agent (toko-setting (concat "send:" agent)))))
    (list :agent agent
          :model (plist-get last :model)
          :context (if (and (plist-get last :context) (toko-thread-parent card))
                       (intern (plist-get last :context))
                     'card)
          :clear nil
          :when nil)))

(defun toko-agent--state (agent runs)
  "Return the state of AGENT in RUNS of `toko-agent-runs'.
The state is `idle', `running' or (queued N): N sends wait."
  (let ((queued (cl-count-if (lambda (r) (and (equal (plist-get r :agent) agent)
                                              (plist-get r :queued)))
                             runs)))
    (cond ((> queued 0) (list 'queued queued))
          ((cl-find agent runs :key (lambda (r) (plist-get r :agent)) :test #'equal) 'running)
          (t 'idle))))

(defun toko-agent--prompt-data (prompt)
  "Return the size and the preview of PROMPT, a plist.
The keys are :chars, :tokens (chars / 4) and :preview (the first 6
lines of PROMPT)."
  (list :chars (length prompt)
        :tokens (round (length prompt) 4.0)
        :preview (string-join (take 6 (split-string prompt "\n")) "\n")))

(defun toko-agent-send-options (node)
  "Return the data of a send dialog on the card of NODE, in the board buffer.
NODE can also be a list of 2 or more card nodes, in reading order.
The value is a plist:
:card            (:id ID :title TITLE) of NODE, or of the first node.
:cards           nil, or the card IDs of the list of nodes.
:together        nil, or the prompt of the cards of the list in one
                 send: (:cards N :chars :tokens :preview), as in
                 :contexts.
:board-directory The agent directory of the board.
:agents          One plist per agent of `toko-agent-list': :name :kind
                 :program-found (the file of the program, or nil)
                 :directory :models (the :models of the agent, then its
                 custom models) :session (the session that a send of
                 the card continues, or nil) :state (see
                 `toko-agent--state') and :source (`custom' for
                 `toko-agents', `table' for `toko-agent-add').
:contexts        An alist (CONTEXT . PLIST) for `card', `exchange' and
                 `chain'.  PLIST: :available (nil for `exchange' and
                 `chain' when the card has no thread parent) :cards (the
                 number of cards of the prompt) :chars :tokens (chars / 4)
                 and :preview (the first 6 lines of the prompt).
:defaults        The value of `toko-agent-send-defaults'."
  (let* ((cards (and (consp node) (cdr node) (mapcar #'toko--node-card node)))
         (node (if (consp node) (car node) node))
         (card (toko--node-card node))
         (parent (toko-thread-parent card))
         (runs (toko-agent-runs)))
    (list
     :card (list :id card :title (plist-get (toko-card card) :title))
     :cards cards
     :together (and cards (cons :cards (cons (length cards)
                                             (toko-agent--prompt-data
                                              (toko-agent-context-prompt card nil cards)))))
     :board-directory (toko-board-directory)
     :agents
     (cl-loop for (name . _) in (toko-agent-list)
              for def = (toko-agent--def name)
              collect (list :name name :kind (plist-get def :kind)
                            ;; A remote agent: no connection each time the dialog shows.
                            ;; The send checks its program (`toko-agent--check').
                            :program-found (if (file-remote-p (plist-get def :directory))
                                               (plist-get def :program)
                                             (executable-find (plist-get def :program)))
                            :directory (plist-get def :directory)
                            :models (append (plist-get def :models)
                                            (cl-remove-if (lambda (m) (member m (plist-get def :models)))
                                                          (toko-agent--custom-models name)))
                            :session (and (not (eq (plist-get def :kind) 'plain))
                                          (toko-agent--resume name card nil))
                            :state (toko-agent--state name runs)
                            :source (if (assoc name toko-agents) 'custom 'table)))
     :contexts
     (cl-loop for context in '(card exchange chain)
              for prompt = (toko-agent-context-prompt card context)
              collect (append (list context
                                    :available (or (eq context 'card) (and parent t))
                                    :cards (length (toko-agent--context-cards card context)))
                              (toko-agent--prompt-data prompt)))
     :defaults (toko-agent-send-defaults card))))

(defun toko-agent-describe-command (agent model _context clear &optional card extra)
  "Return the command line of a send to AGENT, as a string.
For example \"claude -p --output-format stream-json --verbose
--include-partial-messages --resume c3039ab9 --model opus\".  MODEL,
CLEAR and EXTRA are the options of `toko-agent-send'.  The context
does not change the command line: the prompt goes to the standard
input.  CARD (an ID) gives the session of a follow-up; without
CARD, the send continues the current session of AGENT."
  (let* ((def (toko-agent--def agent))
         (session (and (not (eq (plist-get def :kind) 'plain))
                       (toko-agent--resume agent card clear))))
    (mapconcat #'shell-quote-argument
               (cons (plist-get def :program)
                     (toko-agent-command def session
                                         (and session card (toko-agent--fork-p agent card))
                                         model extra))
               " ")))

;;; Agents added in toko

(cl-defun toko-agent-add (name kind &key program directory args models)
  "Add the agent NAME of KIND to the table agents.  Return NAME.
KIND is `claude', `pi' or `plain'.  PROGRAM is the program (the
default is the kind name; a `plain' agent needs it).  It must be on the
PATH of the machine of DIRECTORY.  DIRECTORY is the working directory;
when given, it must exist.  A remote DIRECTORY (TRAMP) runs the agent
on that machine.
ARGS and MODELS are lists of strings, as in `toko-agents'.  A name of
`toko-agent-list' is refused.  The init file does not change."
  (when (or (not (stringp name)) (string-blank-p name))
    (user-error "Give a name to the agent"))
  (when (assoc name (toko-agent-list))
    (user-error "The agent %s exists" name))
  (unless (memq kind '(claude pi plain))
    (user-error "The kind of an agent is claude, pi or plain"))
  (when (and (eq kind 'plain) (not program))
    (user-error "A plain agent needs a program"))
  (when (and directory (not (file-directory-p (expand-file-name directory))))
    (user-error "The directory %s does not exist" directory))
  (let ((file (or program (symbol-name kind))))
    (unless (toko-agent--find-program file directory)
      (user-error "The program %s is not on the PATH" file)))
  (unless (cl-every #'stringp args)
    (user-error "The arguments of an agent are strings"))
  (mapc #'toko-agent--check-model models)
  (toko--exec "INSERT INTO agents (name, kind, program, directory, args, models, created)
               VALUES (?, ?, ?, ?, ?, ?, ?)"
              (list name (symbol-name kind) program directory
                    (json-serialize (vconcat args)) (json-serialize (vconcat models))
                    (float-time)))
  name)

(defun toko-agent-remove (name)
  "Remove the agent NAME that `toko-agent-add' added.
Interactively, read the agent and ask first."
  (interactive (list (completing-read "Remove the agent: "
                                      (toko-agent--table (mapcar #'car (toko--select "SELECT name FROM agents")))
                                      nil t)))
  (unless (toko--select "SELECT 1 FROM agents WHERE name = ?" (list name))
    (user-error "The agent %s is not an agent added in toko" name))
  (when (or (not (called-interactively-p 'any))
            (yes-or-no-p (format "Remove the agent %s? " name)))
    (toko--exec "DELETE FROM agents WHERE name = ?" (list name))))

(defun toko-send-now ()
  "Send the selected card at once with the last choices, without the dialog.
This is \\`C-u a' on a board."
  (interactive)
  (let ((current-prefix-arg '(4)))
    (call-interactively #'toko-send-to-agent)))

(defun toko-agent-clear-context (agent)
  "Make the next send to AGENT start a new conversation.
Interactively, read the agent when there are several."
  (interactive (list (toko-agent--read)))
  (toko-agent-set-session agent nil)
  (message "The next send to %s starts a new conversation" agent))

(defvar toko-agent-start-functions nil
  "Abnormal hook run when a run starts, with (QUESTION AGENT).
QUESTION is the card ID of the question and AGENT the agent name.")

(defvar toko-agent-answer-functions nil
  "Abnormal hook run after an answer card exists, with (QUESTION ANSWER).
QUESTION and ANSWER are card IDs.")

(defvar toko-agent-fail-functions nil
  "Abnormal hook run when a run fails or stops, with (QUESTION AGENT ERROR).
QUESTION is a card ID, AGENT the agent name and ERROR the error text.")

(defvar toko-agent-follow-up-functions nil
  "Abnormal hook run after a follow-up card exists, with (FROM NEW).
FROM is the card of the node that the edge of the follow-up comes
from, and NEW is the new card.  The hook runs in the board buffer.")

(cl-defun toko-agent--start (question agent &key model context clear x y now extra asked cards)
  "Run AGENT on the card of the node QUESTION.  Show the live node at X, Y.
The options are the ones of `toko-agent-send'.  CARDS are the cards of
a send of several cards.  When AGENT is busy, the send waits in its
queue, unless NOW.  ASKED non-nil: the user accepted this send before.
An AGENT \"herdr-core:ADDRESS\" is a terminal of hc: see
`toko-herdr-agent--start'.  Return the ID of the live node."
  (when (toko-agent--herdr-p agent)
    (cl-return-from toko-agent--start
      (toko-herdr-agent--start question agent :context context :clear clear :x x :y y :now now
                               :asked asked :cards cards)))
  (toko-flush)
  (let* ((def (toko-agent--def agent))
         (kind (plist-get def :kind))
         (program (plist-get def :program))
         (node (or (rary-node question) (user-error "The question card is not on the board")))
         (card (toko--node-card node))
         (session (and (not (eq kind 'plain)) (toko-agent--resume agent card clear)))
         ;; Two programs on one session at the same time can break it.
         (_ (when-let* ((term (toko-agent--terminal session)))
              (user-error "The conversation is open in a terminal (%s). Close it first"
                          (buffer-name (process-buffer term)))))
         (dir (toko-agent--check def extra asked))
         (fork (and session (toko-agent--fork-p agent card)))
         (command (cons program (toko-agent-command def session fork model extra)))
         (prompt (progn (unless (cl-every #'toko--card-node cards)
                          (user-error "A card of the send is not on the board"))
                        ;; The images of the cards are in `toko-directory'.  A
                        ;; remote agent cannot read them: its links stay.
                        (concat (let ((text (toko-agent-context-prompt card context cards)))
                                  (if (file-remote-p dir) text (toko-agent--image-paths text)))
                                (when-let* (((not (eq kind 'plain)))
                                            (hint (toko-agent-reply-instructions)))
                                  (concat "\n\n" hint))))))
    (when (and (not now) (toko-agent--busy-p agent))
      (cl-return-from toko-agent--start
        (toko-agent--enqueue question agent model context clear x y extra cards)))
    (toko-thread-add card nil "question")
    ;; The live node shows VIEW.  A plain agent writes its answer there.
    ;; The JSON output of claude and pi goes to a hidden buffer, and the
    ;; filter shows the text and the tool uses of its events in VIEW.
    ;; The error output goes to a hidden buffer: see `toko-agent-show-details'.
    (let* ((view (toko-agent--view-buffer agent model))
           (plain (eq kind 'plain))
           (out (if plain view (generate-new-buffer (format " *toko %s stdout*" agent))))
           (err (generate-new-buffer (format " *toko %s stderr*" agent)))
           (board (current-buffer))
           (proc (progn
                   (unless plain
                     (with-current-buffer view
                       (insert (propertize (cond (fork "Forks the conversation\n")
                                                 (session "Continues the conversation\n")
                                                 (t "New conversation\n"))
                                           'face 'shadow))))
                   ;; The skill toko-recall reads the cards in this database,
                   ;; and the skill toko-board adds cards to the board.
                   ;; An agent on another machine (a remote DIR) cannot do it.
                   (let ((default-directory dir)
                         (process-environment (toko-agent--environment dir card agent)))
                     ;; With a remote DIR, TRAMP runs the program on that machine.
                     (make-process :name (format "toko-%s" agent) :buffer out :stderr err
                                   :command (if (file-remote-p dir)
                                                (toko-agent--remote-command command prompt)
                                              command)
                                   :connection-type 'pipe :noquery t
                                   :coding 'utf-8 :sentinel #'toko-agent--sentinel
                                   :filter (and (not plain) #'toko-agent--filter)
                                   :file-handler t))))
           (live (toko-agent--live-node question view agent x y))
           (run (list :agent agent :kind kind :question question :card card :process proc
                      :view view :out out :err err :session session :fork fork
                      :command command :dir dir :before nil
                      :model model :context context :clear clear :extra extra :cards cards
                      :time (float-time))))
      ;; The default sentinel of the stderr pipe writes "Process ... finished".
      (set-process-sentinel (get-buffer-process err) #'ignore)
      (puthash live run (toko-agent--runs))
      (toko-agent--color-edges live)
      (toko-agent--show-time live (float-time))
      (unless toko-agent--clock
        (setq toko-agent--clock (run-with-timer 1 1 #'toko-agent--tick)))
      (process-put proc 'toko-board board)
      (process-put proc 'toko-live live)
      (process-put proc 'toko-view view)
      (process-put proc 'toko-kind kind)
      ;; The folder before the run (see `toko-review-changes'), then the
      ;; prompt: the agent cannot change a file before the snapshot.
      ;; A remote agent has its prompt in its command.
      (toko-agent--snapshot dir (lambda (before)
                                  (when (process-live-p proc)
                                    (plist-put run :before before)
                                    (when before
                                      (toko-agent--mark-shared run))
                                    (unless (file-remote-p dir)
                                      (process-send-string proc prompt)
                                      (process-send-eof proc)))))
      (run-hook-with-args 'toko-agent-start-functions card agent)
      (unless now
        (toko-agent--queue-changed))
      live)))

(defun toko-agent--free-name (name)
  "Return NAME, with spaces at its end when a buffer has this name.
The name of the buffer of a live node is its title: the spaces do not
show, a \"<2>\" does."
  (while (get-buffer name)
    (setq name (concat name " ")))
  name)

(defun toko-agent--view-buffer (agent model)
  "Return a new buffer for the live node of a send to AGENT with MODEL.
The buffer name is the title of the node: \"AGENT · MODEL\", or
\"AGENT · Default model\" when MODEL is nil.  Long lines wrap."
  (with-current-buffer (generate-new-buffer
                        (toko-agent--free-name (format "%s · %s" agent (or model "Default model"))))
    (visual-line-mode 1)
    (current-buffer)))

(defvar toko-agent--clock nil
  "The timer that shows the run time in the live nodes, or nil.")

(defun toko-agent--show-time (live start)
  "Show the time since START in the status of the running LIVE node.
The word before the time is :word of the run, else \"running\".  A soft
ring pulses on the node when the effects of rary are on."
  (rary-live-set-status live (format-seconds (concat (or (plist-get (gethash live (toko-agent--runs)) :word)
                                                         "running")
                                                     " %m:%02s")
                                             (- (float-time) start)))
  (when (and rary-fx (get-buffer-window (current-buffer) 'visible))
    (rary-fx-tween (cl-list* 'node live 'ring) 0.0 0.9 'out 0.7)))

(defun toko-agent--tick ()
  "Show the run time in the live nodes of the runs on the visible boards.
Stop `toko-agent--clock' when no send runs."
  (let ((runs (cl-remove-if (lambda (r) (plist-get r :queued)) (toko-agent-runs))))
    (if (not runs)
        (setq toko-agent--clock (cancel-timer toko-agent--clock))
      (dolist (r runs)
        (when (get-buffer-window (plist-get r :board) 'visible)
          (with-current-buffer (plist-get r :board)
            (when (rary-node (plist-get r :live))
              (toko-agent--show-time (plist-get r :live) (plist-get r :time)))))))))

(defun toko-agent--live-node (question view agent x y)
  "Add the live node of a send of the node QUESTION to AGENT.  Return its ID.
The node shows the buffer VIEW at X, Y, or at the place of the answer
\(see `toko-agent--answer-spot'), with a flow edge from QUESTION."
  (let* ((spot (if x (list x y) (toko-agent--answer-spot question 440 240)))
         (rary-inhibit-undo t)
         (live (rary-live-add-buffer view (car spot) (cadr spot))))
    (rary-update-node live :w 440 :h 240
                      :data (append (list :live-view "tail" :toko-run t)
                                    (rary-node-data (rary-node live))))
    (rary-add-edge question live :kind 'flow :label (toko-agent-display-name agent))
    ;; A board without a window has no size: a scheduled send can start there.
    (when (get-buffer-window (current-buffer))
      (rary-reveal-node live))
    live))

;;; The state of a send on its edge

(defconst toko-agent--status-looks
  '((running flow :accent) (queued dashed :muted) (answered nil "emerald")
    (choose nil "amber") (failed dashed "rose"))
  "The look of the edge of a send in each state: (STATE KIND COLOR).
STATE is `running', `queued', `answered', `choose' (an answer with
choices or the status needs-input, and without a reply) or `failed' (a
failed run, or an answer with the status failed).  KIND is the edge kind, or
nil to keep it.  COLOR is a key of `toko-look-colors' or a name of
`toko-tag-palette': the light or the dark color of the Toko look.")

(defun toko-agent--status-color (color dark)
  "Return the integer of COLOR of `toko-agent--status-looks', DARK or light."
  (if (keywordp color)
      (plist-get (alist-get (if dark 'dark 'light) toko-look-colors) color)
    (string-to-number (substring (nth (if dark 2 1) (assoc color toko-tag-palette)) 1) 16)))

(defun toko-agent--edge-state (edge)
  "Return the state of the send that EDGE shows, or nil.
The edge from a question to its answer is `failed' when the answer has
the status failed, and `choose' when it has choices or the status
needs-input, and no reply.  See `toko-agent--status-looks'."
  (let ((to (rary-edge-to edge)))
    (if-let* ((run (and toko-agent--runs (gethash to toko-agent--runs))))
        (cond ((plist-get run :queued) 'queued)
              ((process-live-p (plist-get run :process)) 'running)
              (t 'failed))
      (when-let* ((card (toko--node-card (rary-node to)))
                  (row (toko-thread-row card))
                  ((equal (plist-get row :role) "answer"))
                  ((equal (toko--node-card (rary-node (rary-edge-from edge))) (plist-get row :parent))))
        (let ((status (toko-agent-card-status card)))
          (cond ((eq status 'failed) 'failed)
                ((and (or (eq status 'needs-input) (toko-agent-card-choices card))
                      (not (toko-thread-children card)))
                 'choose)
                (t 'answered)))))))

(defun toko-agent--color-edges (&optional node-id)
  "Give the edges of the node NODE-ID, or of the board, the look of their state.
An edge with a color of the user keeps it: :toko-color in the edge data
is the color that toko gave it."
  (let ((rary-inhibit-undo t)
        (dark (toko-dark-p)))
    (dolist (edge (if node-id (rary-node-edges node-id) (rary-edges)))
      (when-let* ((state (toko-agent--edge-state edge)))
        (pcase-let* ((`(,kind ,color) (alist-get state toko-agent--status-looks))
                     (data (rary-edge-data edge))
                     (old (rary-edge-color edge))
                     (new (and toko-agent-status-colors (toko-agent--status-color color dark)))
                     (change (append (and kind (not (eq kind (rary-edge-kind edge))) (list :kind kind))
                                     ;; Not mine: a color of the user.
                                     (and (eql old (plist-get data :toko-color)) (not (eql old new))
                                          (list :color new
                                                :data (plist-put (copy-sequence data) :toko-color new))))))
          (when change
            (apply #'rary-update-edge (rary-edge-id edge) change)))))))

(defun toko-agent--color-boards ()
  "Give the edges of the sends of all boards the look of their state.
This is in `toko-look-changed-hook': the colors are light or dark."
  (dolist (buf (toko--boards))
    (with-current-buffer buf
      (toko-agent--color-edges))))

(add-hook 'toko-look-changed-hook #'toko-agent--color-boards)

;;; Queue

(defun toko-agent--queued-run (board live)
  "Return the run plist of the queued send LIVE of BOARD, or nil."
  (and (buffer-live-p board)
       (when-let* ((runs (buffer-local-value 'toko-agent--runs board))
                   (run (gethash live runs))
                   ((plist-get run :queued)))
         run)))

(defun toko-agent-runs ()
  "Return the running and the queued sends of all boards, the running first.
Each one is a plist: :board (the board buffer), :live (the ID of its
live node), :agent, :card (the question card), :extra (the extra
arguments), :time (the start time, or the queue time), :queued (nil
when it runs, else its place N in the queue of its agent, from 1) and
:session (the session that the send continues, or nil)."
  (append
   (cl-loop for board in (toko--boards)
            for runs = (buffer-local-value 'toko-agent--runs board)
            when runs
            nconc (cl-loop for live being the hash-keys of runs using (hash-values run)
                           when (process-live-p (plist-get run :process))
                           collect (list :board board :live live :agent (plist-get run :agent)
                                         :card (plist-get run :card) :extra (plist-get run :extra)
                                         :time (plist-get run :time) :queued nil
                                         :session (plist-get run :session))))
   (let ((places (make-hash-table :test #'equal)))
     (cl-loop for (board . live) in toko-agent--queue
              for run = (toko-agent--queued-run board live)
              when run
              collect (list :board board :live live :agent (plist-get run :agent)
                            :card (plist-get run :card) :extra (plist-get run :extra)
                            :time (plist-get run :time)
                            :queued (cl-incf (gethash (plist-get run :agent) places 0))
                            :session (toko-agent--resume (plist-get run :agent) (plist-get run :card)
                                                         (plist-get run :clear)))))))

(defun toko-agent--busy-p (agent)
  "Return non-nil when AGENT has a running or a queued send."
  (cl-find agent (toko-agent-runs) :key (lambda (r) (plist-get r :agent)) :test #'equal))

(defun toko-agent--enqueue (question agent model context clear x y &optional extra cards)
  "Put a send of the node QUESTION to AGENT at the end of its queue.
The send shows as a queued live node at X, Y, and the table queued
keeps it.  Return the ID of the live node."
  (let* ((card (toko--node-card (rary-node question)))
         (view (toko-agent--view-buffer agent model))
         (live (toko-agent--live-node question view agent x y)))
    (toko--exec "INSERT INTO queued (card, board, agent, model, context, clear, extra, cards, created, place)
                 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, (SELECT COALESCE(MAX(place), 0) + 1 FROM queued))"
                (list card toko--board agent model (symbol-name (or context 'card)) (if clear 1 0)
                      (toko-agent--json extra) (toko-agent--json cards) (float-time)))
    (puthash live (list :agent agent :question question :card card
                        :view view :model model :context context :clear clear :extra extra
                        :cards cards :time (float-time) :queued t
                        :row (caar (toko--select "SELECT last_insert_rowid()")))
             (toko-agent--runs))
    (toko-agent--color-edges live)
    (setq toko-agent--queue (append toko-agent--queue (list (cons (current-buffer) live))))
    (toko-agent--queue-changed)
    live))

(defun toko-agent--queue-save ()
  "Save the order of `toko-agent--queue' in the column place of the table queued."
  (cl-loop for (board . live) in toko-agent--queue
           for i from 1
           for row = (plist-get (toko-agent--queued-run board live) :row)
           when row do (toko--exec "UPDATE queued SET place = ? WHERE id = ?" (list i row))))

(defun toko-agent-queue-move (board live n)
  "Move the queued send LIVE of BOARD to the place N in the queue of its agent.
N 1 is the head: the send starts next, or at once when its agent does
not run.  An N after the end is the end.  The table queued keeps the
new order, and the live nodes show their new places."
  (let* ((agent (plist-get (or (toko-agent--queued-run board live)
                               (user-error "This send does not wait in the queue"))
                           :agent))
         (entry (cl-find-if (lambda (e) (and (eq (car e) board) (equal (cdr e) live))) toko-agent--queue))
         (rest (remq entry toko-agent--queue))
         (next (nth (1- (max n 1))
                    (cl-remove-if-not (lambda (e) (equal (plist-get (toko-agent--queued-run (car e) (cdr e))
                                                                    :agent)
                                                         agent))
                                      rest)))
         (i (if next (cl-position next rest) (length rest))))
    (setq toko-agent--queue (append (take i rest) (list entry) (nthcdr i rest)))
    (toko-agent--queue-save)
    (toko-agent--queue-changed)))

(defun toko-agent--show-place (live n)
  "Show the place N in the queue of the queued live node LIVE."
  (let ((run (gethash live toko-agent--runs)))
    (unless (eql (plist-get run :place) n)
      (setq run (plist-put run :place n))
      (with-current-buffer (plist-get run :view)
        (erase-buffer)
        ;; Two lines: the live node does not wrap a long line.
        (insert (propertize (format "Waiting for %s:\n%d %s before this one.\n"
                                    (or (plist-get run :label) (plist-get run :agent))
                                    n (if (= n 1) "send" "sends"))
                            'face 'shadow)))
      ;; The status also draws the node again, with the new text.
      (rary-live-set-status live (format "queued %d" n)))))

(defun toko-agent--resend (run &rest options)
  "Start the send RUN again from its cards, with OPTIONS for `toko-agent--start'.
A stack can hide a card since the first send: the send goes from it."
  (toko-stack-send-from (or (plist-get run :cards) (plist-get run :card))
                        (lambda (nodes)
                          (apply #'toko-agent--start (car (ensure-list nodes)) (plist-get run :agent)
                                 :model (plist-get run :model) :context (plist-get run :context)
                                 :clear (plist-get run :clear) :extra (plist-get run :extra)
                                 :cards (plist-get run :cards) options))))

(defun toko-agent--start-queued (board live)
  "Start the queued send LIVE of BOARD in place of its live node.
Return non-nil when the send runs.  Else it becomes a failed run."
  (with-current-buffer board
    (let* ((run (gethash live toko-agent--runs))
           (node (rary-node live))
           (x (and node (rary-node-x node)))
           (y (and node (rary-node-y node))))
      ;; The new live node gets the name of the buffer: it is its title.
      (with-current-buffer (plist-get run :view)
        (rename-buffer " *toko queued*" t))
      (condition-case err
          (progn (toko-agent--resend run :x x :y y :now t :asked t)
                 (toko-agent--forget live)
                 t)
        (error (toko-agent--start-failed run (error-message-string err) live)
               nil)))))

(defun toko-agent--start-failed (run error &optional live)
  "Show the send RUN that did not start as a failed run, with the text ERROR.
LIVE is the live node of a queued send; without it, a new live node
shows RUN.  The send leaves the table queued.  Run again starts it."
  (unless live
    (setq run (plist-put run :view (toko-agent--view-buffer (plist-get run :agent) (plist-get run :model)))
          live (toko-agent--live-node (plist-get run :question) (plist-get run :view)
                                      (plist-get run :agent) nil nil)))
  (when-let* ((row (plist-get run :row)))
    (toko--exec "DELETE FROM queued WHERE id = ?" (list row)))
  (setq run (cl-list* :queued nil :row nil run))
  (puthash live run (toko-agent--runs))
  (toko-agent--fail live run nil error))

(defun toko-agent--queue-changed ()
  "Start the next queued send of each agent that does not run, in order.
Then show the places in the queues and run `toko-agent-runs-changed-hook'."
  (setq toko-agent--queue (cl-remove-if-not (lambda (e) (toko-agent--queued-run (car e) (cdr e)))
                                            toko-agent--queue))
  (let ((running (cl-loop for r in (toko-agent-runs)
                          unless (plist-get r :queued) collect (plist-get r :agent))))
    (dolist (entry (copy-sequence toko-agent--queue))
      (when-let* ((run (toko-agent--queued-run (car entry) (cdr entry)))
                  (agent (plist-get run :agent))
                  ((not (member agent running)))
                  ((not (run-hook-with-args-until-success 'toko-agent-busy-functions agent))))
        (setq toko-agent--queue (delete entry toko-agent--queue))
        (when (toko-agent--start-queued (car entry) (cdr entry))
          (push agent running)))))
  (dolist (r (toko-agent-runs))
    (when (plist-get r :queued)
      (with-current-buffer (plist-get r :board)
        (toko-agent--show-place (plist-get r :live) (plist-get r :queued)))))
  (run-hooks 'toko-agent-runs-changed-hook))

(defun toko-agent--sentinel (proc _event)
  "End the run of PROC when it exits.  Then start the next queued send.
A stop or a delete of the live node forgets the run first: then the
caller starts the next send."
  (unless (process-live-p proc)
    (let ((board (process-get proc 'toko-board))
          (live (process-get proc 'toko-live)))
      (if (not (buffer-live-p board))
          (toko-agent--queue-changed)
        (with-current-buffer board
          (when-let* ((run (gethash live (toko-agent--runs)))
                      ((eq (plist-get run :process) proc)))
            (unwind-protect
                (let* ((code (process-exit-status proc))
                       (kind (plist-get run :kind))
                       ;; A plain agent has no filter: its output is the text.
                       (output (if (eq kind 'plain)
                                   (with-current-buffer (plist-get run :out)
                                     (buffer-substring-no-properties (point-min) (point-max)))
                                 (toko-agent--events proc)))
                       (parsed (toko-agent-parse kind output)))
                  (if (and (eq (process-status proc) 'exit) (zerop code)
                           (not (plist-get parsed :error)))
                      (toko-agent--answer live run parsed (toko-agent--stats kind output))
                    (toko-agent--fail live run code (plist-get parsed :error))))
              (toko-agent--queue-changed))))))))

(defun toko-agent--kill (run)
  "Kill the process and the buffers of RUN.
A queued send also leaves the table queued.  A running send runs
`toko-agent-fail-functions' first."
  (when (process-live-p (plist-get run :process))
    (run-hook-with-args 'toko-agent-fail-functions (plist-get run :card) (plist-get run :agent)
                        "the run was stopped"))
  (when-let* ((row (plist-get run :row)))
    (toko--exec "DELETE FROM queued WHERE id = ?" (list row)))
  (let ((proc (plist-get run :process)))
    (when (process-live-p proc)
      (delete-process proc)))
  (dolist (buf (delete-dups (list (plist-get run :view) (plist-get run :out) (plist-get run :err))))
    (when (buffer-live-p buf)
      (let ((kill-buffer-query-functions nil))
        (kill-buffer buf)))))

(defun toko-agent--enter (node edges)
  "Show the new NODE and EDGES with the enter effects of rary.
The node pops in (`rary-node-enter-functions'), else it fades in, and
each edge draws itself from its source when `rary-fx' is on."
  (unless (run-hook-with-args-until-success 'rary-node-enter-functions (list node))
    (rary-fade-node node 0.0 1.0))
  (when rary-fx
    (dolist (edge edges)
      (rary-fx-tween (cl-list* 'edge edge 'length) 1.0 (alist-get 'draw-edge rary-fx-durations)
                     'out 0.0))))

(defun toko-agent--save-stats (card run stats)
  "Save STATS of RUN, a plist of `toko-agent--stats', for the answer CARD.
The model of the send wins.  The default duration is the time of RUN."
  (setq stats (plist-put (plist-put (plist-put (copy-sequence stats)
                                               :model (or (plist-get run :model) (plist-get stats :model)))
                                    :duration-ms (or (plist-get stats :duration-ms)
                                                     (round (* 1000 (- (float-time) (plist-get run :time))))))
                         :shared (plist-get run :shared)))
  (toko--exec "UPDATE threads SET stats = ? WHERE card = ?"
              (list (json-serialize (cl-loop for (key value) on stats by #'cddr
                                             when value append (list key value)))
                    card)))

(defun toko-agent--answer-node (card x y &optional ignore)
  "Add the node of the answer CARD at X, Y, or lower.  Return its node ID.
The node fits its text, at most `toko-agent-answer-max-height', and
goes down until it overlaps no node but the node IGNORE (an ID)."
  (let* ((row (toko-card card))
         (id (rary-add-node :x x :y y :w 360 :title (plist-get row :title)
                            :text (plist-get row :body) :format toko-agent-answer-format
                            :style (toko-tag-style-resolve '("answer") (toko-dark-p))
                            :footer (toko-agent-card-footer card)
                            :data (list :card card :tags ":answer:"))))
    (rary-node-fit-height id)
    (when (> (rary-node-h (rary-node id)) toko-agent-answer-max-height)
      (rary-update-node id :h toko-agent-answer-max-height))
    (let ((n (rary-node id)))
      (rary-move-node id x (toko-agent--free-below x y (rary-node-w n) (rary-node-h n) (list ignore id))))
    id))

(defun toko-agent--answer-card (reply question agent session)
  "Make the answer card of REPLY, a plist of `toko-agent-read-reply'.
The card follows the card QUESTION in its thread, with AGENT and
SESSION.  Its title is the title of REPLY, else \"Answer: \" and the
title of QUESTION.  The choices show at the end of the body as a list.
The table threads keeps the choices and a status that is not `done'.
Return the ID of the card."
  (let* ((choices (plist-get reply :choices))
         (status (plist-get reply :status))
         (card (toko-card-create
                :title (or (plist-get reply :title) (format "Answer: %s" (plist-get (toko-card question) :title)))
                :body (if choices
                          (string-trim (concat (plist-get reply :body) "\n\n"
                                               (toko-agent--choices-list choices toko-agent-answer-format)))
                        (plist-get reply :body))
                :format toko-agent-answer-format :tags '("answer"))))
    (toko-thread-add card question "answer" agent session)
    (toko--exec "UPDATE threads SET choices = ?, status = ? WHERE card = ?"
                (list (and choices (json-serialize (vconcat choices)))
                      (and (not (eq status 'done)) (symbol-name status))
                      card))
    card))

(defun toko-agent--answer (live run parsed &optional stats)
  "Make the answer card of RUN in place of the LIVE node.  Return its node ID.
PARSED and STATS are the values of `toko-agent-parse' and
`toko-agent--stats'.  A new session becomes the current session of the
agent.  On an error, the run goes, and the card too when it has no node."
  (let* ((reply (toko-agent-read-reply (string-trim (ansi-color-filter-apply (plist-get parsed :text)))))
         (agent (plist-get run :agent))
         (session (or (plist-get parsed :session) (plist-get run :session)))
         (lnode (rary-node live))
         (question (plist-get run :question))
         (rary-inhibit-undo t)
         card id)
    (unwind-protect
        (progn
          (setq card (toko-agent--answer-card reply (plist-get run :card) agent session))
          (toko-agent--save-stats card run stats)
          (when (plist-get parsed :session)
            (toko-agent-set-session agent (plist-get parsed :session)))
          ;; The place of the live node, lower when the answer is taller.
          (setq id (toko-agent--answer-node card (rary-node-x lnode) (rary-node-y lnode) live)))
      ;; The cascade deletes the rows of the card.
      (when (and card (not id) (not (toko--card-node card)))
        (toko--exec "DELETE FROM cards WHERE id = ?" (list card)))
      (toko-agent--forget live))
    (toko-agent--save-changes card run)
    (let ((edges (and (rary-node question) (list (rary-add-edge question id :label (toko-agent-display-name agent))))))
      ;; A send of several cards: an edge from each other card.  A card
      ;; that a stack hides gets it too: the stack shows it.
      (when-let* ((others (cl-remove-if-not (lambda (c) (or (toko--card-node c) (toko-stack-hiding c)))
                                            (cdr (plist-get run :cards)))))
        (toko-stack-send-from others (lambda (nodes)
                                       (dolist (n nodes)
                                         (push (rary-add-edge n id) edges)))))
      (toko-agent--color-edges id)
      (toko-agent--enter id edges))
    (toko-flush)
    (when (get-buffer-window (current-buffer))
      (rary-reveal-node id))
    (run-hooks 'toko-cards-changed-hook)
    ;; toko-queue.el tells the user (`toko-queue--answered').
    (run-hook-with-args 'toko-agent-answer-functions (plist-get run :card) card)
    id))

(defun toko-agent--fail (live run code error)
  "Show the failure of RUN in the LIVE node.
CODE is the exit code.  ERROR is the error text of the output, or nil:
then the node shows CODE and the last line of the error output."
  (let* ((view (plist-get run :view))
         (err (plist-get run :err))
         (errproc (get-buffer-process err))
         (agent (plist-get run :agent))
         (title (format "%s could not answer" agent))
         (line (progn
                 (when (process-live-p errproc)
                   (accept-process-output errproc 0.1))
                 (and (buffer-live-p err)
                      (car (last (split-string (with-current-buffer err (buffer-string)) "\n" t
                                               "[ \t\r]+"))))))
         (sentence (or error (concat (format "The agent stopped with exit %s" code)
                                     (if line (concat ": " line) ".")))))
    (when (buffer-live-p view)
      (with-current-buffer view
        (erase-buffer)
        (insert sentence "\n")
        (rename-buffer (toko-agent--free-name title))))
    (when (rary-node live)
      (let ((rary-inhibit-undo t))
        (rary-update-node live :color (cdr (assoc "Red" rary-colors)))
        (rary-live-set-status live nil)
        (toko-agent--color-edges live)))
    ;; toko-queue.el tells the user (`toko-queue--failed').
    (run-hook-with-args 'toko-agent-fail-functions (plist-get run :card) agent
                        (or error (format "exit %s" code)))))

(cl-defun toko-agent-show-details (live)
  "Show the details of the run of the LIVE node in a buffer.
The buffer has the command, the directory, the conversation, the error
output and the output of the agent (the JSON lines of claude and pi).
A send to a terminal of hc shows `toko-herdr-agent-details'."
  (interactive (list (car (rary-selected-nodes))))
  (let ((run (or (gethash live (toko-agent--runs)) (user-error "Not an agent run")))
        (text (lambda (buf) (if (buffer-live-p buf) (with-current-buffer buf (buffer-string)) ""))))
    (when (plist-get run :queued)
      (user-error "The send waits in the queue: it has no details yet"))
    (when (plist-get run :herdr)
      (cl-return-from toko-agent-show-details (toko-herdr-agent-details live)))
    (with-current-buffer (get-buffer-create "*toko run details*")
      (let ((inhibit-read-only t)
            (session (plist-get run :session)))
        (erase-buffer)
        (insert (format "Command: %s\nDirectory: %s\nConversation: %s\nStatus: %s\n\n"
                        (mapconcat #'shell-quote-argument (plist-get run :command) " ")
                        (abbreviate-file-name (or (plist-get run :dir) ""))
                        (cond ((eq (plist-get run :kind) 'plain) "none")
                              ((plist-get run :fork) (format "forks %s" session))
                              (session (format "continues %s" session))
                              (t "new"))
                        (let ((proc (plist-get run :process)))
                          (cond ((process-live-p proc) "running")
                                (proc (format "%s %s" (process-status proc) (process-exit-status proc)))
                                (t "not started"))))
                (propertize "Error output\n" 'face 'bold)
                (funcall text (plist-get run :err))
                (propertize "\nOutput\n" 'face 'bold)
                (funcall text (plist-get run :out))))
      (special-mode)
      (goto-char (point-min))
      (pop-to-buffer (current-buffer)))))

(defun toko-agent-run-again (live)
  "Run the agent of the LIVE node again, at the same place, with the same options."
  (interactive (list (car (rary-selected-nodes))))
  (let* ((run (or (gethash live (toko-agent--runs)) (user-error "Not an agent run")))
         (node (rary-node live))
         (x (rary-node-x node)) (y (rary-node-y node)))
    ;; A stack can hide a card since the send: it sends from the stack.
    (toko-stack-send-from
     (or (plist-get run :cards) (plist-get run :card))
     (lambda (nodes)
       (toko-agent--forget live)
       (toko-agent-send (if (consp nodes) (mapcar #'rary-node nodes) (rary-node nodes))
                        (plist-get run :agent)
                        :model (plist-get run :model) :context (plist-get run :context)
                        :clear (plist-get run :clear) :extra (plist-get run :extra) :x x :y y)))))

(defun toko-agent-stop (live)
  "Stop the run of the LIVE node and remove the node.
On a queued send, remove the send from the queue."
  (interactive (list (car (rary-selected-nodes))))
  (unless (gethash live (toko-agent--runs))
    (user-error "Not an agent run"))
  (toko-agent--forget live)
  (toko-agent--queue-changed))

(defun toko-agent--forget (live)
  "Remove the LIVE node and its run."
  (let ((run (gethash live (toko-agent--runs)))
        (rary-inhibit-undo t))
    (remhash live (toko-agent--runs))
    (toko-agent--kill run)
    (when (rary-node live)
      (rary-delete-node live))))

;;; Reply

(defun toko-agent-reply (answer)
  "Add a reply card under the node ANSWER, the answer card of an agent.
The new card follows the answer in its thread, has the tag reply and an
edge from the answer.  A send of the new card continues the
conversation of the answer.  Open the editor of the new card and return
its node ID.  A save and close of the editor shows the Send dialog of
the new card (see `toko--send-on-close')."
  (interactive (list (rary-node-id (toko--selected-card))))
  (let ((node (rary-node answer)))
    (unless (and node (toko-agent-answer-p node))
      (user-error "Select the answer card of an agent"))
    (let ((id (toko-agent-follow-up answer (toko--node-card node) toko--new-title)))
      (rary-select (list id))
      (when-let* ((editor (rary-text-edit id)))
        (with-current-buffer editor
          (setq toko--send-on-close t)))
      id)))

(defun toko-agent-choose-card (card n)
  "Reply to the answer CARD (an ID) with its choice N, from 1, and send the reply.
The board of CARD is the current buffer.  The reply is a follow-up
card of CARD (see `toko-stack-follow-up'): its title is the choice, cut
at 60 characters, and its body is the full choice when the title is
shorter.  The send goes to the agent of CARD and continues its
conversation.  Return the new card."
  (let* ((choice (or (nth (1- n) (toko-agent-card-choices card))
                     (user-error "This answer has no choice %s" n)))
         (title (substring choice 0 (min 60 (length choice))))
         (agent (plist-get (toko-thread-row card) :agent))
         (new (toko-stack-follow-up card card title (and (< (length title) (length choice)) choice))))
    (toko-stack-send-from new (lambda (node) (toko-send-to-agent (rary-node node) agent)))
    new))

(defun toko-agent-choose (answer n)
  "Reply to the answer node ANSWER with its choice N, from 1, and send the reply.
See `toko-agent-choose-card'.  Return the node ID of the reply, or nil
when a stack hides it."
  (when-let* ((node (toko--card-node (toko-agent-choose-card (toko--node-card (rary-node answer)) n))))
    (rary-node-id node)))

(defun toko-agent-choices-panel (answer)
  "Show the choices of the answer node ANSWER in a panel next to it.
A click on a choice, its key 1 to 5, or `RET' on the selected choice
sends it (`toko-agent-choose').  Write a reply runs `toko-agent-reply'."
  (interactive (list (rary-node-id (toko--selected-card))))
  (let* ((card (toko--node-card (rary-node answer)))
         (choices (or (toko-agent-card-choices card) (user-error "This card has no choices")))
         (go (lambda (n) (rary-hide-panel) (toko-agent-choose answer n))))
    (rary-select (list answer))
    (rary-actions-hide t)
    (rary-show-panel
     `(:title "Choose" :subtitle ,(plist-get (toko-thread-row card) :agent) :icon ,(toko--icon "list")
              :anchor ,answer :width 420
              :sections ((:items ((:type choice :key choice :value nil :radio nil
                                         :rows ,(cl-loop for c in choices for i from 1
                                                         collect (list :value i :title c
                                                                       :badge (number-to-string i)))))))
              :buttons ((:key cancel-button :label "Cancel" :hint "Esc")
                        (:key reply :label "Write a reply" :hint "r")
                        (:key choose :label "Choose" :hint "RET" :primary t)))
     (lambda (action values)
       (let ((n (alist-get 'choice values)))
         (pcase action
           ;; The arrows select a choice; a click or its digit sends it.
           ('change (when (and n (or (mouse-event-p last-input-event)
                                     (memq last-command-event '(?1 ?2 ?3 ?4 ?5))))
                      (funcall go n)))
           ('choose (when n (toko-agent-choose answer n)))
           ('reply (toko-agent-reply answer))))))))

(defun toko-agent-follow-up (node parent title &optional body format)
  "Add a follow-up card under NODE on the current board.  Return its node ID.
The card has TITLE, BODY, FORMAT (default `toko-default-format') and the
tag reply.  It follows PARENT (a card ID or nil) in its thread.  When
PARENT is non-nil, an edge goes from NODE to the new card."
  (let* ((node-id node)
         (node (rary-node node))
         (card (toko-card-create :title title :body body :format format :tags '("reply")))
         (row (toko-card card))
         ;; Under NODE, in the column of the answers.
         (spot (list (rary-node-x node)
                     (toko-agent--free-below (rary-node-x node)
                                             (+ (rary-node-y node) (rary-node-h node) toko-agent--row-gap)
                                             (rary-node-w node) 120)))
         (id (apply #'rary-add-node :x (car spot) :y (cadr spot) :w (rary-node-w node) :h 120
                    :data (list :card card :tags (plist-get row :tags))
                    (toko--node-plist row))))
    (unless (string-empty-p (or body ""))
      (rary-node-fit-height id))
    (toko-thread-add card parent "question")
    (when parent
      (rary-add-edge node-id id)
      ;; An answer with choices and a reply is no longer amber.
      (toko-agent--color-edges node-id))
    (toko-flush)
    (when parent
      (run-hook-with-args 'toko-agent-follow-up-functions (toko--node-card node) card))
    id))

(defun toko-agent--deleted (type id)
  "Stop the run of node ID when the user deletes it.
This is in `rary-delete-functions'."
  (when-let* (((eq type 'node))
              (toko-agent--runs)
              (run (gethash id toko-agent--runs)))
    (remhash id toko-agent--runs)
    (toko-agent--kill run)
    ;; Not inside the delete of rary: the next send adds a node.
    (run-at-time 0 nil #'toko-agent--queue-changed)))

(add-hook 'rary-delete-functions #'toko-agent--deleted)

(defun toko-agent--board-killed ()
  "Stop the running and the queued sends of a board buffer that goes.
Then the next queued sends of the other boards start.  This is in
`kill-buffer-hook'."
  (when-let* ((toko--board)
              (runs toko-agent--runs))
    (setq toko-agent--runs nil)
    (maphash (lambda (_live run) (toko-agent--kill run)) runs)
    (toko-agent--queue-changed)))

(add-hook 'kill-buffer-hook #'toko-agent--board-killed)

(defun toko-agent--context-menu (menu hit _x _y)
  "Add the items of an agent live node HIT to the context MENU.
On the background, add Clear agent context and the lists of the sends."
  (when-let* ((id (and (eq (car hit) 'node) (cadr hit)))
              (toko-agent--runs)
              (run (gethash id toko-agent--runs)))
    (unless (plist-get run :queued)
      (define-key menu [toko-agent-details]
        `(menu-item "Show details" ,(lambda () (interactive) (toko-agent-show-details id)))))
    (pcase-let ((`(,key ,label ,fn)
                 (cond ((plist-get run :queued) '(toko-agent-stop "Remove from the queue" toko-agent-stop))
                       ((process-live-p (plist-get run :process))
                        '(toko-agent-stop "Stop the agent" toko-agent-stop))
                       (t '(toko-agent-again "Run again" toko-agent-run-again)))))
      (define-key menu (vector key) `(menu-item ,label ,(lambda () (interactive) (funcall fn id))))))
  (when (and (null hit) toko--board)
    (define-key-after menu [toko-clear-context]
      '(menu-item "Clear agent context..." toko-agent-clear-context))
    (define-key-after menu [toko-runs] '(menu-item "Running sends" toko-runs :keys "R"))
    (define-key-after menu [toko-scheduled] '(menu-item "Scheduled sends" toko-scheduled :keys "S")))
  menu)

(add-hook 'rary-context-menu-functions #'toko-agent--context-menu 96)

(defconst toko-agent--restart-icon
  (expand-file-name "icons/restart.svg" (toko-rary-directory))
  "Icon of the Run again button.")

(defun toko-agent--buttons (node)
  "Return the buttons of an agent live NODE that does not wait in the queue.
A failed run gets Run again and Show details, a running one Show
details.  This is in `rary-node-actions-functions'."
  (when-let* ((toko-agent--runs)
              (run (gethash (rary-node-id node) toko-agent--runs))
              ((not (plist-get run :queued))))
    (append (unless (process-live-p (plist-get run :process))
              (list (list :key 'toko-again :icon toko-agent--restart-icon :tip "Run again"
                          :run #'toko-agent-run-again)))
            (list (list :key 'toko-details :icon (toko--icon "list") :tip "Show details"
                        :run #'toko-agent-show-details)))))

(add-hook 'rary-node-actions-functions #'toko-agent--buttons)

(provide 'toko-agent)
;;; toko-agent.el ends here
