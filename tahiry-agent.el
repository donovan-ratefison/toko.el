;;; tahiry-agent.el --- Send a card to a command line agent  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; `tahiry-send-to-agent' runs an agent program of `tahiry-agents' with
;; the text of a card on its standard input.  The program runs without
;; a shell: the card text is never part of a command line.  A live node
;; of rary shows the output next to the card, with a `flow' edge.  At
;; exit 0 the output becomes a new card, linked to the question card,
;; and the live node goes.  On a failure the live node stays with the
;; error, and Run again starts the program again.
;;
;; The first run of a command in a directory asks first, and shows the
;; command and the directory.  Nothing runs when a board opens: the
;; live nodes of the agents are not saved.

;;; Code:

(require 'cl-lib)
(require 'ansi-color)
(require 'tahiry)
(require 'rary-live)

(defun tahiry-agent--defaults ()
  "Return the agents of the PATH: claude and pi in print mode."
  (delq nil (list (and (executable-find "claude") '("claude" "claude" "-p"))
                  (and (executable-find "pi") '("pi" "pi" "-p")))))

(defcustom tahiry-agents (tahiry-agent--defaults)
  "Agents of `tahiry-send-to-agent': an alist (NAME PROGRAM ARG...).
PROGRAM runs with the ARGs, without a shell, in the agent directory
of the board (`tahiry-set-board-directory').  The card text goes to
its standard input.  Its standard output is the answer."
  :type '(alist :key-type string :value-type (repeat string))
  :group 'tahiry)

(defcustom tahiry-agent-answer-format 'markdown
  "Format of the answer cards: `markdown' or `org'."
  :type '(choice (const markdown) (const org))
  :group 'tahiry)

(defcustom tahiry-agent-answer-max-height 480
  "Maximum height in world units of a new answer card."
  :type 'natnum
  :group 'tahiry)

(defvar tahiry-agent--confirmed nil
  "List of (COMMAND . DIRECTORY) that the user accepted in this session.")

(defvar-local tahiry-agent--runs nil
  "Hash table from live node ID to the plist of its run, in a board buffer.
Keys: :agent :question (node ID) :card :process :out :err :start.")

(defun tahiry-agent--runs ()
  "Return the table of the runs of the current board."
  (or tahiry-agent--runs
      (setq tahiry-agent--runs (make-hash-table :test #'equal))))

(defun tahiry-agent-prompt (card)
  "Return the prompt text of the CARD plist: its title, then its body."
  (string-trim (concat (plist-get card :title) "\n\n" (plist-get card :body))))

(defun tahiry-agent--read ()
  "Read the name of an agent.  With one agent, return it."
  (cond ((null tahiry-agents)
         (user-error "No agent: set `tahiry-agents' (claude and pi are not on the PATH)"))
        ((null (cdr tahiry-agents)) (caar tahiry-agents))
        (t (completing-read "Agent: " (mapcar #'car tahiry-agents) nil t nil nil
                            (caar tahiry-agents)))))

(defun tahiry-agent--confirm (command dir)
  "Ask before the first run of COMMAND (a list) in DIR in this session."
  (unless (member (cons command dir) tahiry-agent--confirmed)
    (unless (yes-or-no-p (format "Run `%s' in %s, with the card text as its input? "
                                 (mapconcat #'shell-quote-argument command " ")
                                 (abbreviate-file-name dir)))
      (user-error "The agent did not run"))
    (push (cons command dir) tahiry-agent--confirmed)))

;;;###autoload
(defun tahiry-send-to-agent (node agent)
  "Send the card of NODE to AGENT, a name of `tahiry-agents'.
Interactively, use the selected card and read the agent when there are
several.  Return the ID of the live node of the run."
  (interactive (let ((node (tahiry--selected-card)))
                 (list node (tahiry-agent--read))))
  (tahiry-agent--start (rary-node-id node) agent))

(defun tahiry-agent--start (question agent &optional x y)
  "Run AGENT on the card of the node QUESTION.  Show the live node at X, Y.
Return the ID of the live node."
  (tahiry-flush)
  (let* ((command (or (cdr (assoc agent tahiry-agents)) (user-error "Unknown agent: %s" agent)))
         (dir (file-name-as-directory (expand-file-name (tahiry-board-directory))))
         (node (or (rary-node question) (user-error "The question card is not on the board")))
         (card (tahiry--node-card node))
         (prompt (tahiry-agent-prompt (tahiry-card card))))
    (unless (file-directory-p dir)
      (user-error "The agent directory %s does not exist" dir))
    (unless (executable-find (car command))
      (user-error "The program %s is not on the PATH" (car command)))
    (tahiry-agent--confirm command dir)
    (let* ((out (generate-new-buffer agent))
           (err (generate-new-buffer (format " *tahiry %s stderr*" agent)))
           (board (current-buffer))
           (proc (let ((default-directory dir))
                   (make-process :name (format "tahiry-%s" agent) :buffer out :stderr err
                                 :command command :connection-type 'pipe :noquery t
                                 :coding 'utf-8 :sentinel #'tahiry-agent--sentinel)))
           (spot (if x (list x y)
                   (tahiry-free-spot (+ (rary-node-x node) (rary-node-w node) 120)
                                     (rary-node-y node) 440 240)))
           (live (let ((rary-inhibit-undo t))
                   (rary-live-add-buffer out (car spot) (cadr spot)))))
      (rary-live-set-status live "running")
      (with-current-buffer out
        (insert (propertize (format "%s in %s\nWaiting for the answer...\n"
                                    (mapconcat #'identity command " ")
                                    (abbreviate-file-name dir))
                            'face 'shadow))
        (set-marker (process-mark proc) (point-max)))
      (let ((rary-inhibit-undo t))
        (rary-update-node live :w 440 :h 240
                          :data (append (list :live-view "tail" :tahiry-run t)
                                        (rary-node-data (rary-node live))))
        (rary-add-edge question live :kind 'flow :label agent))
      (rary-reveal-node live)
      (puthash live (list :agent agent :question question :card card :process proc
                          :out out :err err :start (marker-position (process-mark proc)))
               (tahiry-agent--runs))
      (process-put proc 'tahiry-board board)
      (process-put proc 'tahiry-live live)
      (process-send-string proc prompt)
      (process-send-eof proc)
      live)))

(defun tahiry-agent--sentinel (proc _event)
  "End the run of PROC when it exits."
  (unless (process-live-p proc)
    (let ((board (process-get proc 'tahiry-board))
          (live (process-get proc 'tahiry-live)))
      (when (buffer-live-p board)
        (with-current-buffer board
          (when-let* ((run (gethash live (tahiry-agent--runs)))
                      ((eq (plist-get run :process) proc)))
            (if (and (eq (process-status proc) 'exit) (zerop (process-exit-status proc)))
                (tahiry-agent--answer live run)
              (tahiry-agent--fail live run (process-exit-status proc)))))))))

(defun tahiry-agent--kill (run)
  "Kill the process and the buffers of RUN."
  (let ((proc (plist-get run :process)))
    (when (process-live-p proc)
      (delete-process proc)))
  (dolist (buf (list (plist-get run :out) (plist-get run :err)))
    (when (buffer-live-p buf)
      (let ((kill-buffer-query-functions nil))
        (kill-buffer buf)))))

(defun tahiry-agent--answer (live run)
  "Make the answer card of RUN in place of the LIVE node.  Return its node ID."
  (let* ((text (with-current-buffer (plist-get run :out)
                 (string-trim (ansi-color-filter-apply
                               (buffer-substring-no-properties (plist-get run :start)
                                                               (point-max))))))
         (lnode (rary-node live))
         (question (plist-get run :question))
         (qcard (tahiry-card (plist-get run :card)))
         (card (tahiry-card-create :title (format "Answer: %s" (plist-get qcard :title))
                                   :body text :format tahiry-agent-answer-format))
         (rary-inhibit-undo t)
         id)
    (remhash live (tahiry-agent--runs))
    (setq id (rary-add-node :x (rary-node-x lnode) :y (rary-node-y lnode) :w 360
                            :title (format "Answer: %s" (plist-get qcard :title))
                            :text text :format tahiry-agent-answer-format
                            :data (list :card card :tags "")))
    (rary-node-fit-height id)
    (when (> (rary-node-h (rary-node id)) tahiry-agent-answer-max-height)
      (rary-update-node id :h tahiry-agent-answer-max-height))
    (let ((n (rary-node id)))
      (apply #'rary-move-node id (tahiry-free-spot (rary-node-x n) (rary-node-y n)
                                                   (rary-node-w n) (rary-node-h n) live)))
    (rary-delete-node live)
    (when (rary-node question)
      (rary-add-edge question id :label (plist-get run :agent)))
    (tahiry-agent--kill run)
    (tahiry-flush)
    (when (get-buffer-window (current-buffer))
      (rary-reveal-node id))
    (run-hooks 'tahiry-cards-changed-hook)
    (message "The answer of %s is on the board" (plist-get run :agent))
    id))

(defun tahiry-agent--fail (live run code)
  "Show the failure of RUN with the exit CODE in the LIVE node."
  (let* ((out (plist-get run :out))
         (err (plist-get run :err))
         (errproc (get-buffer-process err)))
    (when (process-live-p errproc)
      (accept-process-output errproc 0.1))
    (when (buffer-live-p out)
      (with-current-buffer out
        (goto-char (point-max))
        (when (buffer-live-p err)
          (insert (with-current-buffer err (buffer-string))))
        (insert (propertize (format "\n[failed, exit %s] Right click > Run again.\n" code)
                            'face 'error))))
    (when (rary-node live)
      (rary-live-set-status live (format "failed, exit %s" code))
      (dolist (edge (rary-node-edges live))
        (let ((rary-inhibit-undo t))
          (rary-update-edge (rary-edge-id edge) :kind 'dashed))))
    (message "%s failed with exit %s" (plist-get run :agent) code)))

(defun tahiry-agent-run-again (live)
  "Run the agent of the LIVE node again, at the same place."
  (interactive (list (car (rary-selected-nodes))))
  (let ((run (or (gethash live (tahiry-agent--runs)) (user-error "Not an agent run")))
        (node (rary-node live)))
    (unless (rary-node (plist-get run :question))
      (user-error "The question card is not on the board"))
    (let ((x (rary-node-x node)) (y (rary-node-y node)))
      (tahiry-agent--forget live)
      (tahiry-agent--start (plist-get run :question) (plist-get run :agent) x y))))

(defun tahiry-agent-stop (live)
  "Stop the run of the LIVE node and remove the node."
  (interactive (list (car (rary-selected-nodes))))
  (unless (gethash live (tahiry-agent--runs))
    (user-error "Not an agent run"))
  (tahiry-agent--forget live))

(defun tahiry-agent--forget (live)
  "Remove the LIVE node and its run."
  (let ((run (gethash live (tahiry-agent--runs)))
        (rary-inhibit-undo t))
    (remhash live (tahiry-agent--runs))
    (tahiry-agent--kill run)
    (when (rary-node live)
      (rary-delete-node live))))

(defun tahiry-agent--deleted (type id)
  "Stop the run of node ID when the user deletes it.
This is in `rary-delete-functions'."
  (when-let* (((eq type 'node))
              (tahiry-agent--runs)
              (run (gethash id tahiry-agent--runs)))
    (remhash id tahiry-agent--runs)
    (tahiry-agent--kill run)))

(add-hook 'rary-delete-functions #'tahiry-agent--deleted)

(defun tahiry-agent--context-menu (menu hit _x _y)
  "Add Run again and Stop to the context MENU of an agent live node HIT.
This is in `rary-context-menu-functions'."
  (when-let* ((id (and (eq (car hit) 'node) (cadr hit)))
              (tahiry-agent--runs)
              (run (gethash id tahiry-agent--runs)))
    (if (process-live-p (plist-get run :process))
        (define-key menu [tahiry-agent-stop]
          `(menu-item "Stop the agent" ,(lambda () (interactive) (tahiry-agent-stop id))))
      (define-key menu [tahiry-agent-again]
        `(menu-item "Run again" ,(lambda () (interactive) (tahiry-agent-run-again id))))))
  menu)

(add-hook 'rary-context-menu-functions #'tahiry-agent--context-menu 96)

(defconst tahiry-agent--restart-icon
  (expand-file-name "icons/restart.svg" (tahiry-rary-directory))
  "Icon of the Run again button.")

(defun tahiry-agent--buttons (node)
  "Return the Run again button for a failed agent live NODE.
This is in `rary-node-actions-functions'."
  (when-let* ((tahiry-agent--runs)
              (run (gethash (rary-node-id node) tahiry-agent--runs))
              ((not (process-live-p (plist-get run :process)))))
    (list (list :key 'tahiry-again :icon tahiry-agent--restart-icon :tip "Run again"
                :run #'tahiry-agent-run-again))))

(add-hook 'rary-node-actions-functions #'tahiry-agent--buttons)

(provide 'tahiry-agent)
;;; tahiry-agent.el ends here
