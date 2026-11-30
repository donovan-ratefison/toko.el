;;; toko-thread.el --- Agent threads as a chat in a buffer  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; `toko-thread' shows the thread of a card (the questions and the
;; answers of the table threads) as a chat in a buffer, like the Threads
;; view of the Toko app.  Each card is one message.  `r' writes a reply
;; to the last answer and sends it to the agent, `f' forks the thread at
;; the message at point, `e' exports the thread to Markdown or Org.  The
;; buffer shows when the agent answers, and it shows the answer when it
;; comes.  `toko-threads' lists the threads.

;;; Code:

(require 'cl-lib)
(require 'tabulated-list)
(require 'toko)
(require 'toko-agent)
(require 'toko-capture)

(declare-function org-escape-code-in-string "org-src" (s))
(declare-function markdown-mode "markdown-mode" ())

;;; Faces

(defface toko-thread-answer
  '((((class color) (background light)) :background "#f2f4f8" :extend t)
    (((class color) (background dark)) :background "#15191f" :extend t)
    (t :inherit highlight :extend t))
  "Face of the answers in a thread buffer: a subtle background."
  :group 'toko)

(defface toko-thread-bar
  '((((class color) (background light)) :inherit toko-thread-answer :foreground "#3f6fd1")
    (((class color) (background dark)) :inherit toko-thread-answer :foreground "#79a6ff")
    (t :inherit shadow))
  "Face of the left bar of the answers in a thread buffer."
  :group 'toko)

(defface toko-thread-name '((t :inherit bold))
  "Face of the name in the heading line of a message."
  :group 'toko)

(defface toko-thread-title '((t :inherit bold :height 1.3))
  "Face of the title at the top of a thread buffer."
  :group 'toko)

;;; Threads in the database

(defun toko-thread-path (card)
  "Return the cards of the thread of CARD (an ID), the oldest first.
They are `toko-thread-chain' of CARD, then from CARD the newest child
at each step."
  (let ((path (toko-thread-chain card)))
    (while-let ((next (car (last (toko-thread-children (car (last path))))))
                ((not (member next path))))
      (setq path (append path (list next))))
    path))

(defun toko-thread-messages (cards)
  "Return the messages of CARDS (IDs) as plists.
A message is the plist of `toko-card' with :role, :agent and :session
of its thread row."
  (mapcar (lambda (id)
            (let ((row (toko-thread-row id)))
              (append (toko-card id)
                      (list :role (or (plist-get row :role) "question")
                            :agent (plist-get row :agent) :session (plist-get row :session)))))
          cards))

(defun toko-thread--answer-p (card)
  "Return non-nil when CARD (an ID) is the answer of an agent."
  (equal (plist-get (toko-thread-row card) :role) "answer"))

(defun toko-thread-roots ()
  "Return the first questions of the threads that have an answer, as card IDs."
  (mapcar #'car (toko--select "SELECT q.card FROM threads q
                                 WHERE q.parent IS NULL AND q.role = 'question'
                                   AND EXISTS (SELECT 1 FROM threads a
                                                WHERE a.parent = q.card AND a.role = 'answer')")))

;;; Text of the messages

(defun toko-thread--date (time)
  "Return TIME as \"YYYY-MM-DD HH:MM\"."
  (format-time-string "%Y-%m-%d %H:%M" time))

(defun toko-thread--name (msg)
  "Return the name of the author of the message MSG: \"You\" or the agent."
  (if (equal (plist-get msg :role) "answer") (or (plist-get msg :agent) "Agent") "You"))

(defun toko-thread--title (msg)
  "Return the title of the message MSG to show, or nil.
The default title \"Answer: ...\" of an answer does not show."
  (let ((title (plist-get msg :title)))
    (unless (or (string-empty-p title)
                (and (equal (plist-get msg :role) "answer") (string-prefix-p "Answer: " title)))
      title)))

(defvar markdown-hide-markup)
(defvar org-hide-emphasis-markers)

(defun toko-thread--fontify (text format)
  "Return TEXT with the faces of the mode of FORMAT, as `font-lock-face'.
FORMAT `org' uses `org-mode', `markdown' uses `markdown-mode' when it is
installed.  Else the text is plain.  The markup that the mode hides
\(emphasis marks, link targets) has the property `invisible'."
  (with-temp-buffer
    ;; The empty first line: markdown-mode reads a first line "key:
    ;; value" as metadata.
    (insert "\n" text)
    (let ((org-hide-emphasis-markers t)
          (markdown-hide-markup t))
      (delay-mode-hooks
        (pcase format
          ('org (org-mode))
          ('markdown (when (fboundp 'markdown-mode) (markdown-mode)))))
      (font-lock-ensure))
    (let ((s (buffer-substring-no-properties 2 (point-max))))
      (dolist (prop '(face invisible))
        (let ((pos 2))
          (while (< pos (point-max))
            (let ((next (next-single-char-property-change pos prop nil (point-max))))
              (when-let* ((value (get-char-property pos prop)))
                (put-text-property (- pos 2) (- next 2) (if (eq prop 'face) 'font-lock-face prop)
                                   (if (eq prop 'face) value t) s))
              (setq pos next)))))
      s)))

;;; Thread buffer

(defvar-local toko-thread--root nil "The first card of the thread of this buffer.")
(defvar-local toko-thread--anchor nil
  "The card that selects the branch of the thread: see `toko-thread-path'.")
(defvar-local toko-thread--positions nil
  "Alist (CARD . POSITION) of the heading lines of the messages, in order.")
(defvar-local toko-thread--pending nil
  "(QUESTION . AGENT) of the run of this thread, or nil.")
(defvar-local toko-thread--failed nil "The error line of the last run, or nil.")

(defvar-keymap toko-thread-heading-map
  :doc "Keymap of the heading line of a message."
  "<mouse-1>" #'toko-thread-show-card-at-mouse)

(defvar-keymap toko-thread-mode-map
  :parent special-mode-map
  "RET" #'toko-thread-show-card
  "n" #'toko-thread-next
  "p" #'toko-thread-previous
  "r" #'toko-thread-reply
  "f" #'toko-thread-fork
  "e" #'toko-thread-export
  "g" #'toko-thread-refresh
  "o" #'toko-thread-edit-card)

(defun toko-thread--header ()
  "Return the header line of a thread buffer: a button for each action."
  (mapconcat (lambda (b) (apply #'toko-capture--button b))
             '(("Reply" toko-thread-reply "Reply to the last answer (r)")
               ("Fork" toko-thread-fork "Fork the thread at the message at point (f)")
               ("Export" toko-thread-export "Export the thread to Markdown or Org (e)")
               ("Show on board" toko-thread-show-card "Show the message at point on its board (RET)")
               ("Edit" toko-thread-edit-card "Edit the message at point on its board (o)")
               ("Refresh" toko-thread-refresh "Read the thread again (g)")
               ("Quit" quit-window "Quit the window (q)"))
             " "))

(define-derived-mode toko-thread-mode special-mode "Thread"
  "Major mode of the thread of an agent: the cards as a chat.
Each card is one message.  Answers have a bar at the left.

\\{toko-thread-mode-map}"
  (setq-local revert-buffer-function (lambda (&rest _) (toko-thread--render)))
  (setq header-line-format (toko-thread--header))
  (visual-line-mode 1))

(defun toko-thread--buffer (root)
  "Return the thread buffer of the first card ROOT, or nil."
  (cl-find-if (lambda (b) (with-current-buffer b
                            (and (derived-mode-p 'toko-thread-mode) (equal toko-thread--root root))))
              (buffer-list)))

(defun toko-thread--insert-message (msg)
  "Insert the message MSG: its heading line, its title and its body.
Return the position of the heading line."
  (let* ((answer (equal (plist-get msg :role) "answer"))
         (session (plist-get msg :session))
         (title (toko-thread--title msg))
         (body (string-trim-right (plist-get msg :body)))
         (prefix (if answer (propertize "▎ " 'face 'toko-thread-bar) "  "))
         (start (point))
         heading)
    (when answer
      (insert "\n"))
    (setq heading (point))
    (insert (propertize (concat (propertize (toko-thread--name msg) 'font-lock-face 'toko-thread-name)
                                "  "
                                (propertize (toko-thread--date (plist-get msg :created))
                                            'font-lock-face 'shadow)
                                (if (and answer session)
                                    (propertize (concat "  " (substring session 0 (min 8 (length session))))
                                                'font-lock-face 'shadow)
                                  ""))
                        'keymap toko-thread-heading-map 'mouse-face 'highlight
                        'help-echo "mouse-1: show the card on its board")
            "\n")
    (when title
      (insert (propertize title 'font-lock-face 'bold) "\n"))
    (unless (string-empty-p body)
      (insert (toko-thread--fontify body (plist-get msg :format)) "\n"))
    (when answer
      (insert "\n"))
    (add-text-properties start (point) (list 'line-prefix prefix 'wrap-prefix prefix))
    (when answer
      (overlay-put (make-overlay start (point)) 'face 'toko-thread-answer))
    heading))

(defun toko-thread--insert-branches (children shown)
  "Insert the line of a fork point with the CHILDREN cards.
SHOWN is the child that the buffer shows."
  (insert "  ")
  (insert-text-button (format "%d branches" (length children))
                      'action (lambda (_) (toko-thread-switch-branch children))
                      'follow-link t 'help-echo "Show another branch")
  (when-let* ((i (cl-position shown children :test #'equal)))
    (insert (propertize (format "  branch %d is shown" (1+ i)) 'font-lock-face 'shadow)))
  (insert "\n"))

(defun toko-thread--point ()
  "Return the point of the window of the current buffer, else its point."
  (if-let* ((win (get-buffer-window nil t))) (window-point win) (point)))

(defun toko-thread--render (&optional goto)
  "Insert the thread of the current buffer again.
Point goes to the message of the card GOTO when it is non-nil.  Else
point stays on its message, or at the end when it was at the end."
  (let* ((pos (toko-thread--point))
         (at-end (= pos (point-max)))
         (here (and toko-thread--positions (toko-thread--card-at pos)))
         (offset (and here (- pos (cdr (assoc here toko-thread--positions)))))
         (msgs (toko-thread-messages (toko-thread-path toko-thread--anchor)))
         (inhibit-read-only t))
    (remove-overlays)
    (erase-buffer)
    (setq toko-thread--positions nil)
    (insert "\n" (propertize (plist-get (car msgs) :title) 'font-lock-face 'toko-thread-title) "\n"
            (propertize (format "%d messages" (length msgs)) 'font-lock-face 'shadow) "\n\n")
    (cl-loop for (msg next) on msgs
             for children = (toko-thread-children (plist-get msg :id))
             do (push (cons (plist-get msg :id) (toko-thread--insert-message msg))
                      toko-thread--positions)
             (when (cdr children)
               (toko-thread--insert-branches children (plist-get next :id)))
             (insert "\n"))
    (setq toko-thread--positions (nreverse toko-thread--positions))
    (cond (toko-thread--pending
           (insert (propertize (format "  %s is answering..." (cdr toko-thread--pending))
                               'font-lock-face 'shadow)
                   "\n"))
          (toko-thread--failed
           (insert (propertize (concat "  " toko-thread--failed) 'font-lock-face 'error) "\n")))
    (let ((new (cond ((and goto (cdr (assoc goto toko-thread--positions))))
                     (at-end (point-max))
                     ((and here (assoc here toko-thread--positions))
                      (min (point-max) (+ (cdr (assoc here toko-thread--positions)) offset)))
                     (t (point-min)))))
      (goto-char new)
      (dolist (win (get-buffer-window-list nil nil t))
        (set-window-point win new)))))

(defun toko-thread--card-at (&optional pos)
  "Return the card of the message at POS (default point).
Before the first message, return the first card."
  (let ((pos (or pos (point))) card)
    (pcase-dolist (`(,c . ,p) toko-thread--positions)
      (when (<= p pos)
        (setq card c)))
    (or card (caar toko-thread--positions) (user-error "No message here"))))

;;;###autoload
(defun toko-thread (card)
  "Show the thread of CARD (an ID) as a chat and return its buffer.
The thread is `toko-thread-path' of CARD: the cards from the first
question to CARD, then the newest follow-ups.  A thread has one buffer:
a second call shows the same buffer.  Interactively, use the selected
card of the board."
  (interactive (list (toko--node-card (toko--selected-card))))
  (unless (toko-thread-row card)
    (user-error "This card has no thread: send it to an agent first"))
  (let* ((root (car (toko-thread-chain card)))
         (buf (or (toko-thread--buffer root)
                  (generate-new-buffer (format "*toko thread: %s*"
                                               (plist-get (toko-card root) :title))))))
    (with-current-buffer buf
      (unless (derived-mode-p 'toko-thread-mode)
        (toko-thread-mode)
        (setq toko-thread--root root))
      (setq toko-thread--anchor card)
      (toko-thread--render card))
    (pop-to-buffer buf)
    buf))

(defun toko-thread-refresh ()
  "Read the thread of this buffer again."
  (interactive)
  (toko-thread--render))

(defun toko-thread-next ()
  "Go to the next message."
  (interactive)
  (goto-char (or (cl-find-if (lambda (p) (> p (point))) (mapcar #'cdr toko-thread--positions))
                 (user-error "No next message"))))

(defun toko-thread-previous ()
  "Go to the previous message."
  (interactive)
  (goto-char (or (cl-find-if (lambda (p) (< p (point))) (reverse (mapcar #'cdr toko-thread--positions)))
                 (user-error "No previous message"))))

(defun toko-thread-switch-branch (children)
  "Read one of the CHILDREN cards of a fork point and show its branch."
  (let* ((choices (cl-loop for c in children for i from 1
                           collect (cons (format "%d. %s" i (car (split-string (toko-agent-prompt (toko-card c))
                                                                                 "\n")))
                                         c)))
         (choice (completing-read "Branch: " choices nil t)))
    (toko-thread-show-branch (cdr (assoc choice choices)))))

(defun toko-thread-show-branch (card)
  "Show the branch of the thread that goes through CARD."
  (setq toko-thread--anchor card)
  (toko-thread--render card))

;;; The cards on their boards

(defun toko-thread--board (card)
  "Return the board ID of CARD: its first board, else the current one, else Inbox."
  (or (car (toko-card-boards card))
      (and (toko--current-board) (buffer-local-value 'toko--board (toko--current-board)))
      (car (rassoc '("Inbox") (toko-boards)))
      (toko-board-create "Inbox")))

(defun toko-thread-show-card (card)
  "Show CARD on its board in another window: reveal and select its node.
Put the card on the board first when it is not there.  Return the node ID."
  (interactive (list (toko-thread--card-at)))
  (select-window (display-buffer (toko-board-buffer (toko-thread--board card))
                                 '((display-buffer-reuse-window display-buffer-use-some-window)
                                   (inhibit-same-window . t))))
  (toko-place-card card))

(defun toko-thread-show-card-at-mouse (event)
  "Show the card of the message at the mouse EVENT on its board."
  (interactive "e")
  (mouse-set-point event)
  (call-interactively #'toko-thread-show-card))

(defun toko-thread-edit-card (card)
  "Open CARD in the card editor of its board."
  (interactive (list (toko-thread--card-at)))
  (rary-text-edit (toko-thread-show-card card)))

;;; Reply and fork

(defvar-local toko-thread--target nil
  "In the reply buffer: (NODE-CARD PARENT AGENT CLEAR) of the new card.")

(defvar-keymap toko-thread-compose-mode-map
  "C-c C-c" #'toko-thread-send
  "C-c C-k" #'toko-thread-cancel)

(define-minor-mode toko-thread-compose-mode
  "Minor mode of the reply buffer of a thread.
The first line is the title of the new card, the rest is its body.

\\{toko-thread-compose-mode-map}"
  :lighter " Reply")

(defun toko-thread--agent (cards)
  "Return the agent of the last answer of CARDS, or read an agent.
Read one also when that agent is not in `toko-agents'."
  (let ((agent (cl-loop for c in (reverse cards)
                        for row = (toko-thread-row c)
                        when (equal (plist-get row :role) "answer") return (plist-get row :agent))))
    (if (assoc agent (toko-agent-list)) agent (toko-agent--read))))

(defun toko-thread--compose (node-card parent agent clear label)
  "Open the reply buffer below the selected window.
The new card goes under the card NODE-CARD on its board and follows
PARENT; its send goes to AGENT, with CLEAR as \"Clear context first\".
LABEL says what the card is, in the header line."
  (let ((buf (get-buffer-create "*toko reply*")))
    (with-current-buffer buf
      (unless toko-thread-compose-mode
        (cond ((eq toko-default-format 'org) (org-mode))
              ((fboundp 'markdown-mode) (markdown-mode))
              (t (text-mode)))
        (toko-thread-compose-mode 1))
      (setq toko-thread--target (list node-card parent agent clear)
            header-line-format
            (concat " " (toko-capture--button "Send C-c C-c" #'toko-thread-send
                                              (format "Send to %s" agent))
                    " " (toko-capture--button "Cancel C-c C-k" #'toko-thread-cancel
                                              "Close without a card")
                    "   " label (propertize "   The first line is the title." 'face 'shadow))))
    (select-window (display-buffer buf '((display-buffer-below-selected) (window-height . 10))))
    buf))

(defun toko-thread-reply ()
  "Write a follow-up of the last answer of the thread, then send it.
The follow-up goes to the agent of that answer and continues its
session.  When the thread has no answer, read the agent."
  (interactive)
  (let* ((path (toko-thread-path toko-thread--anchor))
         (last (or (cl-find-if #'toko-thread--answer-p path :from-end t) (car (last path))))
         (agent (toko-thread--agent path)))
    (toko-thread--compose last last agent nil (format "Reply to %s" agent))))

(defun toko-thread-fork (card)
  "Write a new question that forks the thread at CARD, then send it.
Interactively, CARD is the message at point.  The rule:
- CARD is an answer: the new question follows CARD.  Its send continues
  the session of CARD.  When CARD already has a follow-up, the send
  continues a copy of that session (see `toko-agent--fork-p'): claude
  gets --fork-session, pi gets --fork SESSION.
- CARD is a question with a parent: the new question follows that parent,
  with the same rule.
- CARD is a question without a parent: the new question starts a new
  thread, and its send uses \"Clear context first\"."
  (interactive (list (toko-thread--card-at)))
  (let* ((parent (if (toko-thread--answer-p card) card (toko-thread-parent card)))
         (agent (toko-thread--agent (if parent (toko-thread-chain parent) (toko-thread-path card)))))
    (toko-thread--compose (or parent card) parent agent (null parent)
                          (format "Fork of \"%s\" to %s" (plist-get (toko-card card) :title) agent))))

(defun toko-thread-send ()
  "Make the card of the reply buffer, close the buffer and send the card.
The card goes on the board of the card it follows, with an edge (see
`toko-agent-follow-up'), and the thread buffer shows it."
  (interactive)
  (pcase-let* ((`(,node-card ,parent ,agent ,clear) toko-thread--target)
               (split (toko-capture--split (buffer-substring-no-properties (point-min) (point-max))))
               (format (toko-capture--format))
               (board (toko-board-buffer (toko-thread--board node-card))))
    (unless split
      (user-error "Write the text first: the first line is the title"))
    (toko-capture--close)
    (let* ((id (with-current-buffer board
                 (toko-agent-follow-up (rary-node-id (or (toko--card-node node-card)
                                                         (rary-node (toko-place-card node-card t))))
                                       parent (car split) (cdr split) format)))
           (card (with-current-buffer board (toko--node-card (rary-node id)))))
      (with-current-buffer (toko-thread card)
        (goto-char (point-max)))
      (with-current-buffer board
        (toko-send-to-agent (rary-node id) agent nil clear)))))

(defun toko-thread-cancel ()
  "Close the reply buffer without a card.  Ask first when it has text."
  (interactive)
  (when (or (string-blank-p (buffer-string))
            (yes-or-no-p "Discard the text of the reply? "))
    (toko-capture--close)))

;;; Runs of the agents

(defun toko-thread--each (question fn)
  "Call FN in each thread buffer that shows the card QUESTION."
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (and (derived-mode-p 'toko-thread-mode)
                 (member question (toko-thread-path toko-thread--anchor)))
        (funcall fn)))))

(defun toko-thread--started (question agent)
  "Show that AGENT answers QUESTION.  This is in `toko-agent-start-functions'."
  (toko-thread--each question
                     (lambda ()
                       (setq toko-thread--pending (cons question agent)
                             toko-thread--failed nil)
                       (toko-thread--render))))

(defun toko-thread--answered (question answer)
  "Show the ANSWER of QUESTION.  This is in `toko-agent-answer-functions'.
Point goes to the answer when it was at the end."
  (toko-thread--each question
                     (lambda ()
                       (when (equal (car toko-thread--pending) question)
                         (setq toko-thread--pending nil))
                       (toko-thread--render (and (= (toko-thread--point) (point-max)) answer)))))

(defun toko-thread--run-failed (question agent error)
  "Show the ERROR of the run of AGENT on QUESTION.
This is in `toko-agent-fail-functions'."
  (toko-thread--each question
                     (lambda ()
                       (when (equal (car toko-thread--pending) question)
                         (setq toko-thread--pending nil
                               toko-thread--failed
                               (format "%s failed: %s. Run again from the board." agent error))
                         (toko-thread--render)))))

(add-hook 'toko-agent-start-functions #'toko-thread--started)
(add-hook 'toko-agent-answer-functions #'toko-thread--answered)
(add-hook 'toko-agent-fail-functions #'toko-thread--run-failed)

;;; Export

(defun toko-thread--fence (text)
  "Return a Markdown code fence that is longer than all backtick runs of TEXT."
  (let ((n 2) (start 0))
    (while (string-match "`+" text start)
      (setq n (max n (- (match-end 0) (match-beginning 0)))
            start (match-end 0)))
    (make-string (1+ n) ?`)))

(defun toko-thread-export-text (cards format)
  "Return the thread CARDS as a text in FORMAT, `markdown' or `org'.
CARDS are messages of `toko-thread-messages'.  The text has a top
heading with the title of the first card, then one heading per message
\(\"You, DATE\" or \"AGENT, DATE\"), its title in bold when it shows, and
its body.  A body in the other format goes in a block, without a
conversion: a Markdown body in an Org text goes in a #+begin_src markdown
block, an Org body in a Markdown text in a fenced org block."
  (let ((org (eq format 'org)))
    (require 'org-src)
    (concat
     (mapconcat
      #'identity
      (cons (concat (if org "* " "# ") (plist-get (car cards) :title))
            (cl-loop for msg in cards
                     for first = t then nil
                     for title = (and (not first) (toko-thread--title msg))
                     for body = (string-trim-right (plist-get msg :body))
                     collect
                     (string-join
                      (delq nil
                            (list (concat (if org "** " "## ") (toko-thread--name msg) ", "
                                          (toko-thread--date (plist-get msg :created)))
                                  (and title (if org (concat "*" title "*") (concat "**" title "**")))
                                  (cond ((string-empty-p body) nil)
                                        ((eq (plist-get msg :format) format) body)
                                        (org (concat "#+begin_src markdown\n"
                                                     (org-escape-code-in-string body)
                                                     "\n#+end_src"))
                                        (t (let ((fence (toko-thread--fence body)))
                                             (concat fence "org\n" body "\n" fence))))))
                      "\n\n")))
      "\n\n")
     "\n")))

(defun toko-thread--file-name (format)
  "Return the default export file name of this thread in FORMAT."
  (concat (replace-regexp-in-string "[/\\:*?\"<>|]+" "-"
                                    (let ((title (plist-get (toko-card toko-thread--root) :title)))
                                      (if (string-empty-p title) "thread" title)))
          (if (eq format 'org) ".org" ".md")))

(defun toko-thread-export (format &optional file)
  "Write the thread of this buffer in FORMAT (`markdown' or `org') to FILE.
FILE nil puts the text in a new buffer.  Interactively, read the format
and the file, and ask before an overwrite.  With a prefix argument, use
a new buffer."
  (interactive
   (let ((format (if (eq (car (read-multiple-choice "Export as"
                                                    '((?m "Markdown" "A Markdown file")
                                                      (?o "Org" "An Org file"))))
                         ?o)
                     'org 'markdown)))
     (list format
           (unless current-prefix-arg
             (let* ((dir (if (file-in-directory-p default-directory toko-directory)
                             "~/" default-directory))
                    (file (read-file-name "Export to: " dir nil nil
                                          (toko-thread--file-name format))))
               (when (and (file-exists-p file)
                          (not (yes-or-no-p (format "Overwrite %s? " file))))
                 (user-error "The thread was not exported"))
               file)))))
  (let ((text (toko-thread-export-text (toko-thread-messages (toko-thread-path toko-thread--anchor))
                                       format))
        (name (toko-thread--file-name format)))
    (if file
        (let ((coding-system-for-write 'utf-8))
          (write-region text nil file)
          (message "The thread is in %s" file))
      (with-current-buffer (generate-new-buffer name)
        (insert text)
        (cond ((eq format 'org) (org-mode))
              ((fboundp 'markdown-mode) (markdown-mode))
              (t (text-mode)))
        (goto-char (point-min))
        (pop-to-buffer (current-buffer))))))

;;; List of the threads

(defvar-keymap toko-threads-mode-map
  :parent tabulated-list-mode-map
  "RET" #'toko-threads-open
  "g" #'toko-threads-refresh)

(define-derived-mode toko-threads-mode tabulated-list-mode "Threads"
  "Major mode of the list of the threads of the agents.

\\{toko-threads-mode-map}"
  (setq tabulated-list-format [("Title" 44 nil) ("Agent" 12 nil)
                               ("Messages" 8 nil :right-align t :pad-right 2) ("Last" 16 nil)]
        tabulated-list-padding 1
        tabulated-list-use-header-line nil
        header-line-format
        (concat " " (propertize "Threads" 'face 'bold) "  "
                (toko-capture--button "Open" #'toko-threads-open "Open the thread at point (RET)")
                " " (toko-capture--button "Refresh" #'toko-threads-refresh "Read the threads again (g)")
                " " (toko-capture--button "Quit" #'quit-window "Quit the window (q)")))
  (tabulated-list-init-header))

(defun toko-threads--entries ()
  "Return the entries of the list of the threads, the newest first."
  (let ((rows (mapcar
               (lambda (root)
                 (let* ((path (toko-thread-path root))
                        (rows (mapcar #'toko-thread-row path))
                        (answer (cl-find "answer" rows :key (lambda (r) (plist-get r :role))
                                         :test #'equal :from-end t))
                        (last (apply #'max (mapcar (lambda (r) (plist-get r :created)) rows))))
                   (list last root
                         (vector (list (plist-get (toko-card root) :title)
                                       'action (lambda (_) (toko-thread root))
                                       'follow-link t 'help-echo "Open the thread")
                                 (or (plist-get answer :agent) "")
                                 (number-to-string (length path))
                                 (toko-thread--date last)))))
               (toko-thread-roots))))
    (mapcar #'cdr (sort rows :key #'car :reverse t))))

(defun toko-threads-refresh ()
  "Read the threads again."
  (interactive)
  (setq tabulated-list-entries (toko-threads--entries))
  (tabulated-list-print t))

(defun toko-threads-open ()
  "Open the thread at point."
  (interactive)
  (toko-thread (or (tabulated-list-get-id) (user-error "No thread on this line"))))

;;;###autoload
(defun toko-threads ()
  "Show the list of the threads of the agents and return its buffer."
  (interactive)
  (let ((buf (get-buffer-create "*toko threads*")))
    (with-current-buffer buf
      (unless (derived-mode-p 'toko-threads-mode)
        (toko-threads-mode))
      (toko-threads-refresh))
    (pop-to-buffer buf)
    buf))

;;; Action bar

(defconst toko-thread--icon (expand-file-name "thread.svg" toko--icons)
  "Icon of the View thread button.")

(defun toko-thread--bar-buttons (node buttons)
  "Return the action bar BUTTONS of NODE with View thread on a thread card.
The button comes after Reply or Send.  A bar has 6 buttons at most:
it takes the place of the image button, else of the color button.
This is in `rary-node-actions-filter-functions', after toko-agent.el."
  (if-let* ((toko--board)
            (card (toko--node-card node))
            ((toko-thread-row card)))
      (let* ((keys (mapcar (lambda (b) (plist-get b :key)) buttons))
             (own (cl-remove (if (memq 'image keys) 'image 'color) buttons
                             :key (lambda (b) (plist-get b :key))))
             (at (1+ (or (cl-position 'toko-reply own :key (lambda (b) (plist-get b :key)))
                         (cl-position 'toko-send own :key (lambda (b) (plist-get b :key)))
                         0))))
        (append (take at own)
                (list (list :key 'toko-thread :icon toko-thread--icon :tip "View thread (v)"
                            :run (lambda (id) (toko-thread (toko--node-card (rary-node id))))))
                (nthcdr at own)))
    buttons))

(add-hook 'rary-node-actions-filter-functions #'toko-thread--bar-buttons 92)

(provide 'toko-thread)
;;; toko-thread.el ends here
