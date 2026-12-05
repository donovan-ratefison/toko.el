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
;; view of the Toko app.  Each card is one message, with its author,
;; its time and the statistics of an answer.  The Markdown and the Org
;; of the cards show formatted, without their markup, in the font of
;; the cards; the code blocks keep the colors of their language.  `r'
;; writes a reply to the last answer in the composer under the thread
;; and sends it to the agent, `f' forks the thread at the message at
;; point, `e' exports the thread to Markdown or Org.  The buffer shows
;; when the agent answers, and it shows the answer when it comes.  `q'
;; kills the thread and its composer and gives the window back.
;; `toko-threads' lists the threads.

;;; Code:

(require 'cl-lib)
(require 'tabulated-list)
(require 'imenu)
(require 'outline)
(require 'pulse)
(declare-function hl-line-highlight "hl-line" ())
(require 'toko)
(require 'toko-agent)
(require 'toko-capture)

(declare-function org-escape-code-in-string "org-src" (s))
(declare-function org-unescape-code-in-string "org-src" (s))
(declare-function org-src-get-lang-mode "org-src" (lang))
(declare-function toko-stack-follow-up "toko-stack" (card parent title &optional body format))
(declare-function toko-stack-send-from "toko-stack" (cards fn))

;;; Faces

(defmacro toko-thread--face-spec (colors &rest attrs)
  "Return a face spec with the COLORS of the Toko look, light and dark.
COLORS is a plist (ATTRIBUTE KEY ...) with the keys of
`toko-look-colors'.  ATTRS are more attributes."
  (cl-flet ((spec (dark) (append (cl-loop for (attr key) on colors by #'cddr
                                          nconc (list attr (toko-look-color key dark)))
                                 attrs)))
    `'((((background dark)) ,@(spec t)) (t ,@(spec nil)))))

(defface toko-thread
  (toko-thread--face-spec (:background :paper :foreground :text) :inherit toko-card)
  "Face of the text of a thread buffer: the card font on the Toko paper."
  :group 'toko)

(defface toko-thread-answer (toko-thread--face-spec (:background :surface) :extend t)
  "Face of the answers in a thread buffer: the card surface of the Toko look."
  :group 'toko)

(defface toko-thread-rule (toko-thread--face-spec (:background :border))
  "Face of the thin rule at the left of your messages in a thread buffer."
  :group 'toko)

(defface toko-thread-name (toko-thread--face-spec (:foreground :ink) :weight bold)
  "Face of the name in the heading line of a message."
  :group 'toko)

(defface toko-thread-meta (toko-thread--face-spec (:foreground :muted) :height 0.9)
  "Face of the time and the statistics in the heading line of a message."
  :group 'toko)

(defface toko-thread-title (toko-thread--face-spec (:foreground :ink) :weight bold)
  "Face of the title of a message and of the title in the header line."
  :group 'toko)

(defface toko-thread-action (toko-thread--face-spec (:foreground :muted))
  "Face of the text actions of the header line of a thread buffer."
  :group 'toko)

(defface toko-thread-code
  (toko-thread--face-spec (:background :tint) :inherit fixed-pitch :extend t)
  "Face of the code blocks of a thread buffer: monospace on a tint."
  :group 'toko)

(defface toko-thread-inline-code (toko-thread--face-spec (:background :tint) :inherit fixed-pitch)
  "Face of the inline code of a thread buffer."
  :group 'toko)

(defface toko-thread-composer
  (toko-thread--face-spec (:background :surface :foreground :muted) :extend t)
  "Face of the reply line at the end of a thread buffer and of the composer."
  :group 'toko)

(defface toko-thread-chip
  (toko-thread--face-spec (:background :tint :foreground :text)
                          :height 0.9 :box (:line-width (8 . 3) :style flat-button))
  "Face of a small flat button in a thread, for example \"2 branches\"."
  :group 'toko)

(defface toko-thread-send
  (toko-thread--face-spec (:background :accent :foreground :surface)
                          :weight bold :box (:line-width (2 . 4) :style flat-button))
  "Face of the Send button of the composer."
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
  (if (equal (plist-get msg :role) "answer")
      (if-let* ((agent (plist-get msg :agent))) (toko-agent-display-name agent) "Agent")
    "You"))

(defun toko-thread--title (msg)
  "Return the title of the message MSG to show, or nil.
The default title \"Answer: ...\" of an answer does not show."
  (let ((title (plist-get msg :title)))
    (unless (or (string-empty-p title)
                (and (equal (plist-get msg :role) "answer") (string-prefix-p "Answer: " title)))
      title)))

(defun toko-thread--words (text)
  "Return the number of words of TEXT, as `count-words' counts them."
  (with-temp-buffer
    (insert text)
    (count-words (point-min) (point-max))))

(defun toko-thread--counts (words &optional chars)
  "Return \"WORDS words\", and with CHARS \"WORDS words · CHARS chars\"."
  (cl-flet ((n (count unit) (format "%d %s%s" count unit (if (= count 1) "" "s"))))
    (concat (n words "word") (if chars (concat " · " (n chars "char")) ""))))

(defun toko-thread--unescape (s)
  "Return S with the entities of Pango markup replaced."
  (replace-regexp-in-string "&\\(amp\\|lt\\|gt\\|quot\\|apos\\);"
                            (lambda (m) (pcase m ("&amp;" "&") ("&lt;" "<") ("&gt;" ">")
                                          ("&quot;" "\"") (_ "'")))
                            s t t))

(defun toko-thread--tag-face (tag attrs)
  "Return the face of the Pango markup TAG with the attribute text ATTRS."
  (pcase tag
    ("b" 'bold)
    ("i" 'italic)
    ("u" 'underline)
    ("s" '(:strike-through t))
    ("tt" 'toko-thread-inline-code)
    ("span"
     (cond ((string-match-p "size=\"x-large\"" attrs) '(:height 1.3))
           ((string-match-p "size=\"large\"" attrs) '(:height 1.15))
           ((string-match-p "underline=" attrs) 'link)
           ((string-match-p "background=" attrs) 'toko-thread-code)
           ((string-match "foreground=\"\\([^\"]+\\)\"" attrs)
            (list :foreground (match-string 1 attrs)))))))

(defun toko-thread--pango (markup links)
  "Return the Pango MARKUP of rary-text as text with faces.
LINKS are the (START END TARGET) of `rary-text-links': the links of
MARKUP get their targets in order.  An image shows when the display
can show it and its file is readable, else its alternative text shows.
The text of an image is its alternative text, also under the image."
  (let ((stack nil) (out nil) (start 0))
    (cl-flet ((put (text)
                (unless (string-empty-p text)
                  (push (if stack (propertize text 'font-lock-face stack) text) out))))
      (while (string-match "<\\(/?\\)\\([a-z]+\\)\\([^>]*?\\)\\(/?\\)>" markup start)
        (let ((close (equal (match-string 1 markup) "/"))
              (tag (match-string 2 markup))
              (attrs (match-string 3 markup))
              (empty (equal (match-string 4 markup) "/")))
          (put (toko-thread--unescape (substring markup start (match-beginning 0))))
          (setq start (match-end 0))
          (cond ((equal tag "img")
                 (let* ((src (and (string-match "src=\"\\([^\"]*\\)\"" attrs)
                                  (toko-thread--unescape (match-string 1 attrs))))
                        (image (and src (display-images-p) (file-readable-p src)
                                    (ignore-errors
                                      (create-image src nil nil :max-width 480 :max-height 360)))))
                   (put (apply #'propertize (if (string-match "alt=\"\\([^\"]*\\)\"" attrs)
                                                (toko-thread--unescape (match-string 1 attrs))
                                              "image")
                               'font-lock-face 'shadow (and image (list 'display image))))))
                (close (pop stack))
                (empty nil)
                (t (let ((face (toko-thread--tag-face tag attrs)))
                     (when (eq face 'link)
                       (let ((target (nth 2 (pop links))))
                         (when (and target (eql (string-match "\\([^<]*\\)</span>" markup start)
                                                start))
                           (push (toko-thread--link (toko-thread--unescape (match-string 1 markup))
                                                    target)
                                 out)
                           (setq start (match-end 0) face nil))))
                     (when face
                       (push face stack)))))))
      (put (toko-thread--unescape (substring markup start))))
    (apply #'concat (nreverse out))))

(defun toko-thread--link (text target)
  "Return TEXT as a button that opens the link TARGET.
The link follows the rules of the links in the cards: see
`toko-thread--follow'."
  (propertize text 'font-lock-face 'link 'mouse-face 'highlight 'help-echo target
              'follow-link t 'button t 'category 'default-button
              'action (lambda (pos) (toko-thread--follow target pos))))

(defun toko-thread--follow (target pos)
  "Open the link TARGET of the message at POS as a card opens it.
Web and mail links open in the browser, a toko: link opens its card, a
file link opens the file relative to the folder of the run of the
message.  Other link types give an error: see `rary-text-follow'."
  (let* ((card (toko-thread--card-at pos))
         (default-directory (or (toko-thread--folder card) default-directory)))
    ;; A node with the format of the card: a relative Markdown link is a file.
    (rary-text-follow target (make-rary-node :format (if (eq (plist-get (toko-card card) :format) 'org)
                                                         'org 'markdown)))))

(defun toko-thread--folder (card)
  "Return the folder where the agent of CARD (an ID) ran, or nil.
For an answer, it is the directory of its agent, else the folder of its
changes, else the agent directory of the board of CARD.  For a
question, use its newest answer."
  (let* ((answer (if (toko-thread--answer-p card) card
                   (car (last (cl-remove-if-not #'toko-thread--answer-p (toko-thread-children card))))))
         (agent (and answer (plist-get (toko-thread-row answer) :agent)))
         (toko--board (car (toko-card-boards card)))
         (dir (or (and agent (assoc agent (toko-agent-list))
                       (ignore-error user-error (plist-get (toko-agent--def agent) :directory)))
                  (and answer (plist-get (toko-agent-card-changes answer) :dir))
                  (toko-board-directory))))
    (and dir (file-name-as-directory (expand-file-name dir)))))

(defconst toko-thread--file-re
  (concat "\\(?1:\\(?:[[:alnum:]_.~@+-]*/\\)+[[:alnum:]_.@+-]*[[:alnum:]_@+-]"
          "\\|[[:alnum:]_@+-][[:alnum:]_.@+-]*\\.[[:alpha:]][[:alnum:]]*\\)"
          "\\(?::\\(?2:[0-9]+\\)\\(?::\\(?3:[0-9]+\\)\\)?\\)?")
  "The regexp of a file reference in the text of a message.
Group 1 is a file name with a slash or an extension, group 2 the line
and group 3 the column, for example \"src/main.py:12:5\".")

(defun toko-thread--file-buttons (start end card)
  "Make a button of each file reference from START to END in the message of CARD.
A reference is a button only when its file exists, relative to the
folder of the run (`toko-thread--folder') or absolute.  A reference in a
URL or in a link is not a button."
  (save-excursion
    (goto-char start)
    (let ((folder 'unknown))
      (while (re-search-forward toko-thread--file-re end t)
        (let ((beg (match-beginning 0))
              (stop (match-end 0))
              (file (match-string-no-properties 1))
              (line (and (match-beginning 2) (string-to-number (match-string 2))))
              (column (and (match-beginning 3) (string-to-number (match-string 3)))))
          (when (eq folder 'unknown)
            ;; ponytail: no file buttons for a remote folder, a render makes
            ;; no network call.  Check the files at the click to add them.
            (setq folder (let ((f (toko-thread--folder card))) (and f (not (file-remote-p f)) f))))
          (unless folder
            (goto-char end))
          (let ((path (and folder (expand-file-name file folder))))
            (when (and path
                       (not (and (char-before beg)
                                 (string-match-p "[[:alnum:]:/._~@+-]" (string (char-before beg)))))
                       (not (text-property-not-all beg stop 'button nil))
                       (file-exists-p path))
              (font-lock-prepend-text-property beg stop 'font-lock-face 'link)
              (add-text-properties
               beg stop
               (list 'button t 'category 'default-button 'follow-link t 'mouse-face 'highlight
                     'help-echo (format "mouse-1: open %s%s" (abbreviate-file-name path)
                                        (if line (format " at line %d" line) ""))
                     'action (lambda (_) (toko-thread--open-file path line column)))))))))))

(defun toko-thread--open-file (file &optional line column)
  "Open FILE in another window, at LINE and COLUMN when they are non-nil.
LINE and COLUMN count from 1."
  (find-file-other-window file)
  (when line
    (goto-char (point-min))
    (forward-line (1- line))
    (when column
      (move-to-column (1- column))))
  ;; Show the line: `hl-line-mode' moves only after a command.
  (when (bound-and-true-p hl-line-mode)
    (hl-line-highlight))
  (pulse-momentary-highlight-one-line))

(defun toko-thread--code (code lang)
  "Return CODE as a code block: monospace on a tint, one line of space around.
The code gets the faces of the major mode of LANG, as in Org source
blocks.  The top line shows LANG."
  (require 'org-src)
  (let* ((mode (and lang (org-src-get-lang-mode lang)))
         (text (with-temp-buffer
                 (insert code)
                 (when (fboundp mode)
                   (let ((inhibit-message t)
                         (message-log-max nil))
                     (ignore-errors
                       (delay-mode-hooks (funcall mode))
                       (font-lock-ensure))))
                 (let ((s (buffer-string)))
                   (let ((pos 0))
                     (while (< pos (length s))
                       (let ((next (or (next-single-property-change pos 'face s) (length s)))
                             (face (get-text-property pos 'face s)))
                         (put-text-property pos next 'font-lock-face
                                            (append (ensure-list face) '(toko-thread-code))
                                            s)
                         (setq pos next))))
                   (remove-text-properties 0 (length s) '(face nil) s)
                   s))))
    (concat (propertize (concat "  " (or lang "") "\n")
                        'font-lock-face '((:height 0.8) toko-thread-meta toko-thread-code))
            (mapconcat (lambda (line)
                         (concat (propertize "  " 'font-lock-face 'toko-thread-code)
                                 line
                                 (propertize "\n" 'font-lock-face 'toko-thread-code)))
                       (split-string text "\n")
                       "")
            (propertize "\n" 'font-lock-face '((:height 0.5) toko-thread-code)))))

(defconst toko-thread--block-re
  '((markdown "^[ \t]*\\(?1:```+\\|~~~+\\)[ \t]*\\(?2:[^ \t\n`]*\\).*\n"
              . (lambda (open) (concat "^[ \t]*" (regexp-quote open) "[`~]*[ \t]*$")))
    (org "^[ \t]*#\\+begin_src\\(?:[ \t]+\\(?2:[^ \t\n]+\\)\\)?.*\n"
         . (lambda (_) "^[ \t]*#\\+end_src[ \t]*$")))
  "Per format: the regexp of the first line of a code block and a function.
Group 2 of the regexp is the language.  The function gets group 1 and
returns the regexp of the last line.")

(defun toko-thread--prose (text format)
  "Return TEXT in FORMAT without its code blocks as text with faces.
The conversion is the one of the cards (rary-text): the markup
characters do not show.  The names of the images are relative to
`toko-directory', as on the boards."
  (if (string-blank-p text) ""
    (let ((default-directory (file-name-as-directory toko-directory)))
      (toko-thread--pango (if (eq format 'org) (rary-text-org-to-markup text)
                            (rary-text-markdown-to-markup text))
                          (rary-text-links text format)))))

(defun toko-thread--render-body (text format)
  "Return the TEXT of a card in FORMAT (`org' or `markdown') as text with faces.
The markup characters do not show.  A code block gets the faces of its
language.  The text ends with a newline only after a code block."
  (require 'org-src)
  (let* ((format (if (eq format 'org) 'org 'markdown))
         (rule (alist-get format toko-thread--block-re))
         (parts nil) (start 0))
    (cl-flet ((prose (from to)
                (let ((p (string-trim-right (toko-thread--prose (substring text from to) format)
                                            "\n+")))
                  (unless (string-empty-p p)
                    (push p parts)))))
      (while (string-match (car rule) text start)
        (let* ((beg (match-beginning 0))
               (lang (match-string 2 text))
               (body-start (match-end 0))
               (close (funcall (cdr rule) (match-string 1 text)))
               (end (and (string-match close text body-start) (match-beginning 0)))
               (next (if end (min (length text) (1+ (match-end 0))) (length text)))
               (code (substring text body-start (or end (length text)))))
          (prose start beg)
          (push (toko-thread--code (string-trim-right
                                    (if (eq format 'org) (org-unescape-code-in-string code) code)
                                    "\n")
                                   (and lang (not (string-empty-p lang)) lang))
                parts)
          (setq start next)))
      (prose start nil))
    ;; A code block ends with its newline: a prose part after it gets one more.
    (let ((out "") )
      (dolist (p (nreverse parts) out)
        (setq out (cond ((string-empty-p out) p)
                        ((string-suffix-p "\n" out) (concat out "\n" p))
                        (t (concat out "\n\n" p))))))))

;;; Thread buffer

(defvar-local toko-thread--root nil "The first card of the thread of this buffer.")
(defvar-local toko-thread--anchor nil
  "The card that selects the branch of the thread: see `toko-thread-path'.")
(defvar-local toko-thread--positions nil
  "Alist (CARD . POSITION) of the heading lines of the messages, in order.")
(defvar-local toko-thread--pending nil
  "(QUESTION . AGENT) of the run of this thread, or nil.")
(defvar-local toko-thread--failed nil "The error line of the last run, or nil.")
(defvar-local toko-thread--choices nil
  "(CARD . CHOICES) when the thread ends with the answer CARD with CHOICES, else nil.")
(defvar-local toko-thread--end nil
  "The position after the last message: the start of the reply line, or nil.")
(defvar-local toko-thread--tail nil
  "The position after the messages, or nil.
The choices, the reply line or the run start there.")

(defvar-keymap toko-thread-heading-map
  :doc "Keymap of the heading line of a message."
  "<mouse-1>" #'toko-thread-show-card-at-mouse)

(defun toko-thread-fold-all ()
  "Fold all the messages, or show them all when all are folded.
A folded message shows its heading line only."
  (interactive)
  (if (cl-every (lambda (pos) (save-excursion (goto-char pos) (outline-invisible-p (pos-eol))))
                (mapcar #'cdr toko-thread--positions))
      (outline-show-all)
    (outline-hide-body)))

(defvar-keymap toko-thread-mode-map
  :parent special-mode-map
  "RET" #'toko-thread-show-card
  "n" #'toko-thread-next
  "p" #'toko-thread-previous
  "r" #'toko-thread-reply
  "f" #'toko-thread-fork
  "t" #'toko-thread-terminal
  "e" #'toko-thread-export
  "g" #'toko-thread-refresh
  "o" #'toko-thread-edit-card
  ;; S-TAB on a heading line: fold all, or show all.
  "<remap> <outline-cycle-buffer>" #'toko-thread-fold-all
  "1" #'toko-thread-choose "2" #'toko-thread-choose "3" #'toko-thread-choose
  "4" #'toko-thread-choose "5" #'toko-thread-choose
  "q" #'toko-thread-close)

(defconst toko-thread--actions
  '(("Reply" toko-thread-reply "Reply to the last answer (r)")
    ("Fork" toko-thread-fork "Fork the thread at the message at point (f)")
    ("Open in terminal" toko-thread-terminal "Continue the conversation in a terminal (t)")
    ("Export" toko-thread-export "Export the thread to Markdown or Org (e)")
    ("Show on board" toko-thread-show-card "Show the message at point on its board (RET)")
    ("Edit" toko-thread-edit-card "Edit the message at point on its board (o)")
    ("Refresh" toko-thread-refresh "Read the thread again (g)")
    ("Close" toko-thread-close "Close the thread and its composer (q)"))
  "The text actions of the header line of a thread buffer: (LABEL COMMAND HELP).")

(defun toko-thread--action (label command help &optional face)
  "Return LABEL as a flat header line action that runs COMMAND on a click.
HELP is the tooltip.  FACE is the face of LABEL, by default
`toko-thread-action'."
  (propertize label 'face (or face 'toko-thread-action)
              'mouse-face 'highlight 'help-echo help 'keymap (toko-capture--click-map command)
              'pointer 'hand))

(defun toko-thread--space (pixels &optional face)
  "Return a space of PIXELS pixels with FACE."
  (propertize " " 'display `(space :width (,pixels)) 'face face))

(defun toko-thread--header-line (title agent &optional actions)
  "Return the header line of a thread: TITLE, AGENT, then the text actions.
ACTIONS is a list as `toko-thread--actions', the default.  In a narrow
window, the last actions that do not fit go."
  (let ((left (concat (propertize " " 'display '(space :align-to (+ left (21))))
                      (propertize title 'face '(toko-thread-title toko-thread))
                      (if agent
                          (concat (toko-thread--space 12)
                                  (propertize (toko-agent-display-name agent) 'face (list (toko-thread--agent-face agent)
                                                                'toko-thread)))
                        ""))))
    `(:eval (toko-thread--header-fit
             ,left ,(+ 21 (string-pixel-width left (current-buffer)))
             ',(mapcar (lambda (a)
                         (let ((s (apply #'toko-thread--action a)))
                           (cons s (string-pixel-width s (current-buffer)))))
                       (or actions toko-thread--actions))))))

(defun toko-thread--header-fit (left width actions)
  "Return LEFT, then the ACTIONS that fit in the selected window, at its right.
WIDTH is the width of LEFT in pixels.  ACTIONS is a list of (STRING .
WIDTH), in their order.  LEFT starts and the actions end at the edges
of the text area: the window margins of a thread are not room."
  (let* ((room (- (window-text-width nil t) width 40))
         (shown (cl-loop for (s . w) in actions
                         sum (+ w 18) into used
                         while (<= used room) collect s))
         (text (concat (mapconcat #'identity shown (toko-thread--space 18)) (toko-thread--space 20))))
    (concat left
            (propertize " " 'display
                        `(space :align-to (- right (,(string-pixel-width text (current-buffer))))))
            text)))

(defconst toko-thread--agent-colors '("orange" "violet" "teal" "blue" "emerald")
  "The colors of `toko-tag-palette' that the agents get.")

(defun toko-thread--agent-color (agent)
  "Return the color of AGENT: a color of `toko-thread--agent-colors' for its name."
  (let ((e (assoc (nth (mod (sxhash-equal agent) (length toko-thread--agent-colors))
                       toko-thread--agent-colors)
                  toko-tag-palette)))
    (if (toko-dark-p) (nth 2 e) (nth 1 e))))

(defun toko-thread--agent-face (agent)
  "Return the face of the name AGENT: bold in the color of the agent."
  (list :foreground (toko-thread--agent-color agent) :weight 'bold))

(defun toko-thread--look-changed ()
  "Show each thread again in the light or dark state of toko.
The agent colors are in the text of a thread.  This is in
`toko-look-changed-hook'."
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      ;; A thread of another database (a new `toko-directory') stays.
      (when (and (derived-mode-p 'toko-thread-mode) (toko-card toko-thread--root))
        (toko-thread--render)))))

(add-hook 'toko-look-changed-hook #'toko-thread--look-changed)

(defun toko-thread--fit (&optional window)
  "Give WINDOW margins that center the thread in a column of 96 characters at most.
This is in the window change functions of a thread and of the composer."
  (let* ((win (or window (selected-window)))
         (margin (max 2 (/ (- (window-total-width win) 96) 2))))
    ;; The hook also runs for a window that now shows another buffer.
    (unless (or (not (with-current-buffer (window-buffer win)
                       (or (derived-mode-p 'toko-thread-mode)
                           (bound-and-true-p toko-thread-compose-mode)
                           ;; Another buffer in the look of a thread (the history).
                           (memq #'toko-thread--fit window-buffer-change-functions))))
                (equal (window-margins win) (cons margin margin)))
      (set-window-margins win margin margin))))

(defun toko-thread--flat-header (&optional faces)
  "Give the header line of this buffer, or FACES, the flat look of a thread.
No box line, no underline, the paper of the thread."
  (dolist (face (or faces '(header-line header-line-inactive)))
    (when (facep face)
      (face-remap-add-relative face '(:box (:line-width (1 . 10) :style flat-button)
                                      :underline nil :overline nil :inherit toko-thread)))))

(define-derived-mode toko-thread-mode special-mode "Thread"
  "Major mode of the thread of an agent: the cards as a chat.
Each card is one message.  The answers have a tint and a rule in the
color of their agent.  The text is Markdown or Org without its markup,
in the font of the cards.  The header line has the actions, the buffer
has no mode line.

\\`TAB' on the heading line of a message folds or shows that message.
\\`S-TAB' on a heading line folds or shows all the messages.
\\`M-g i' (`imenu') goes to a message by its name and title.
A click on a URL or on a file reference, for example
\"src/main.py:12\", opens it.  A file reference opens at its line, in
the folder where the agent ran.

\\{toko-thread-mode-map}"
  (setq-local revert-buffer-function (lambda (&rest _) (toko-thread--render))
              mode-line-format nil
              left-fringe-width 0
              right-fringe-width 0
              line-spacing 0.2
              cursor-type 'bar
              ;; No second cursor in the thread while the composer has the focus.
              cursor-in-non-selected-windows nil
              ;; The faces come from the text: no font-lock keywords.
              font-lock-defaults '(nil t)
              imenu-create-index-function #'toko-thread--imenu-index
              ;; "claude: Fix it", not "claude:.Fix.it".
              imenu-space-replacement nil
              ;; The headings of the outline are the heading lines of the messages.
              outline-search-function #'toko-thread--outline-search
              outline-level (lambda () 1)
              outline-minor-mode-cycle t
              outline-minor-mode-cycle-filter #'toko-thread--heading-p
              outline-minor-mode-highlight nil)
  (face-remap-add-relative 'default 'toko-thread)
  ;; A newer Emacs draws the window margins in the face `margin'.
  (when (facep 'margin)
    (face-remap-add-relative 'margin 'toko-thread))
  (toko-thread--flat-header)
  (add-hook 'window-size-change-functions #'toko-thread--fit nil t)
  (add-hook 'window-buffer-change-functions #'toko-thread--fit nil t)
  (visual-line-mode 1)
  (outline-minor-mode 1)
  (goto-address-mode 1)
  ;; After `goto-address-mode': a URL that is a link already gets no second button.
  (add-hook 'jit-lock-functions #'toko-thread--drop-url-buttons 90 t))

(defun toko-thread--drop-url-buttons (start end)
  "Delete the URL buttons of `goto-address-mode' on a link, from START to END.
The links of the text are buttons already.  This is in
`jit-lock-functions', after the function of `goto-address-mode'."
  (dolist (ov (overlays-in (save-excursion (goto-char start) (pos-bol))
                           (save-excursion (goto-char end) (pos-eol))))
    (when (and (overlay-get ov 'goto-address) (get-text-property (overlay-start ov) 'button))
      (delete-overlay ov))))

(defun toko-thread--imenu-index ()
  "Return the imenu index of the thread: one entry per message.
The name of an entry is \"NAME: TITLE\": the name of the heading line,
then the title of the message, else the first line of its body."
  (cl-mapcar (lambda (msg pos)
               (cons (concat (toko-thread--name msg) ": "
                             (truncate-string-to-width
                              (or (toko-thread--title msg)
                                  (car (split-string (plist-get msg :body) "\n" t "[ \t]+"))
                                  "")
                              60 nil nil "..."))
                     pos))
             (toko-thread-messages (mapcar #'car toko-thread--positions))
             (mapcar #'cdr toko-thread--positions)))

(defun toko-thread--headings ()
  "Return the positions of the outline headings of the thread, in order.
They are the heading line of each message, then each line after the
messages.  So a fold of the last message does not hide the choices, the
reply line or the run."
  (nconc (mapcar #'cdr toko-thread--positions)
         (and toko-thread--tail
              (save-excursion
                (goto-char toko-thread--tail)
                (cl-loop until (eobp) collect (point) do (forward-line 1))))))

(defun toko-thread--heading-p ()
  "Return non-nil when point is on the heading line of a message."
  (rassq (pos-bol) toko-thread--positions))

(defun toko-thread--outline-search (&optional bound move backward looking-at)
  "Find a heading of the thread: the function of `outline-search-function'.
BOUND, MOVE, BACKWARD and LOOKING-AT are as in that variable.  The
headings come from `toko-thread--headings', not from the text: the
text of a message can look like anything."
  (let* ((here (point))
         (heads (toko-thread--headings))
         (pos (cond (looking-at (car (memq here heads)))
                    (backward (cl-find-if (lambda (p) (and (< p here) (or (null bound) (>= p bound))))
                                          heads :from-end t))
                    (t (cl-find-if (lambda (p) (and (>= p here) (or (null bound) (< p bound))))
                                   heads)))))
    (if (not pos)
        (progn (when move
                 (goto-char (or bound (if backward (point-min) (point-max)))))
               nil)
      (let ((eol (save-excursion (goto-char pos) (pos-eol))))
        (set-match-data (list pos eol))
        (unless looking-at
          (goto-char (if backward pos eol)))
        t))))

(defun toko-thread--buffer (root)
  "Return the thread buffer of the first card ROOT, or nil."
  (cl-find-if (lambda (b) (with-current-buffer b
                            (and (derived-mode-p 'toko-thread-mode) (equal toko-thread--root root))))
              (buffer-list)))

(defun toko-thread--add-face (start end face &optional object)
  "Append FACE to the `font-lock-face' of the text from START to END.
FACE has the lowest priority there.  OBJECT is a string or nil for the
current buffer."
  (let ((pos start))
    (while (< pos end)
      (let ((next (next-single-property-change pos 'font-lock-face object end))
            (old (get-text-property pos 'font-lock-face object)))
        (put-text-property pos next 'font-lock-face
                           (append (if (and (consp old) (not (keywordp (car old)))) old
                                     (and old (list old)))
                                   (list face))
                           object)
        (setq pos next)))))

(defun toko-thread--time (time)
  "Return TIME for the heading line of a message.
It is \"HH:MM\" today, else the date and the time."
  (format-time-string (if (equal (format-time-string "%F" time) (format-time-string "%F"))
                          "%H:%M" "%b %-d, %H:%M")
                      time))

(defun toko-thread--insert-message (msg)
  "Insert the message MSG: its heading line, its title and its body.
Return the position of the heading line."
  (let* ((answer (equal (plist-get msg :role) "answer"))
         (name (toko-thread--name msg))
         (session (plist-get msg :session))
         (stats (and answer (toko-agent-answer-stats (plist-get msg :id))))
         (title (toko-thread--title msg))
         (body (string-trim-right (plist-get msg :body)))
         (prefix (concat (toko-thread--space 3 (if answer `(:background ,(toko-thread--agent-color name))
                                                 'toko-thread-rule))
                         (toko-thread--space 18 (and answer 'toko-thread-answer))))
         (start (point))
         heading)
    (when answer
      (insert (propertize "\n" 'font-lock-face '(:height 0.5))))
    (setq heading (point))
    (insert (propertize (concat (propertize name 'font-lock-face (if answer (toko-thread--agent-face name)
                                                                    'toko-thread-name))
                                (propertize (concat "   "
                                                    (string-join
                                                     (delq nil (list (toko-thread--time (plist-get msg :created))
                                                                     (and stats (toko-agent-stats-label stats))
                                                                     (and answer (toko-thread--counts
                                                                                  (toko-thread--words body)))
                                                                     (and answer session
                                                                          (substring session 0 (min 8 (length session))))))
                                                     " · "))
                                            'font-lock-face 'toko-thread-meta))
                        'keymap toko-thread-heading-map 'mouse-face 'highlight
                        'help-echo "mouse-1: show the card on its board")
            "\n"
            (propertize "\n" 'font-lock-face '(:height 0.3)))
    (when title
      (insert (propertize title 'font-lock-face 'toko-thread-title) "\n"))
    (unless (string-empty-p body)
      (let ((text (toko-thread--render-body body (plist-get msg :format)))
            (from (point)))
        (insert text)
        (toko-thread--file-buttons from (point) (plist-get msg :id))
        (unless (string-suffix-p "\n" text)
          (insert "\n"))))
    (when-let* ((answer)
                (id (plist-get msg :id))
                (files (plist-get (toko-agent-card-changes id) :files)))
      (insert (propertize "\n" 'font-lock-face '(:height 0.4)))
      (insert-text-button "[Review changes]" 'type 'toko-thread-chip
                          'action (lambda (_) (toko-review-changes id))
                          'help-echo "mouse-1: show the files that this run changed")
      (insert (propertize (format "   %d %s changed\n" files (if (= files 1) "file" "files"))
                          'font-lock-face 'toko-thread-meta)))
    (when answer
      (insert (propertize "\n" 'font-lock-face '(:height 0.5))))
    (add-text-properties start (point) (list 'line-prefix prefix 'wrap-prefix prefix))
    (when answer
      (toko-thread--add-face start (point) 'toko-thread-answer))
    heading))

;; Font-lock removes the face property of a text button: its face
;; comes from the button type.
(define-button-type 'toko-thread-chip
  'face 'toko-thread-chip 'mouse-face 'highlight 'follow-link t)

(defun toko-thread--insert-branches (children shown)
  "Insert the line of a fork point with the CHILDREN cards.
SHOWN is the child that the buffer shows.  The count is a flat chip
that shows another branch on a click."
  (let ((start (point)))
    (insert (propertize "\n" 'font-lock-face '(:height 0.4)))
    (insert-text-button (format "%d branches" (length children))
                        'type 'toko-thread-chip
                        'action (lambda (_) (toko-thread-switch-branch children))
                        'help-echo "mouse-1: show another branch")
    (when-let* ((i (cl-position shown children :test #'equal)))
      (insert (propertize (format "   branch %d is shown" (1+ i)) 'font-lock-face 'toko-thread-meta)))
    (insert "\n")
    (let ((prefix (toko-thread--space 21)))
      (add-text-properties start (point) (list 'line-prefix prefix 'wrap-prefix prefix)))))

(defun toko-thread--insert-choices (choices)
  "Insert the line of the CHOICES of the last answer: a flat chip for each.
A click on a chip, or its key 1 to 5, sends it (`toko-thread-choose')."
  (let ((start (point)))
    (insert (propertize "\n" 'font-lock-face '(:height 0.4)))
    (cl-loop for c in choices for i from 1
             do (let ((n i))
                  (unless (= n 1)
                    (insert "   "))
                  (insert-text-button (format "[%d] %s" n c)
                                      'type 'toko-thread-chip
                                      'action (lambda (_) (toko-thread-choose n))
                                      'help-echo (format "mouse-1: send this choice (%d)" n))))
    (insert "\n")
    (let ((prefix (toko-thread--space 21)))
      (add-text-properties start (point) (list 'line-prefix prefix 'wrap-prefix prefix)))))

(defun toko-thread-terminal ()
  "Continue the conversation of this thread in a terminal.
Use the message at point, else the last message of the thread: see
`toko-agent-open-terminal'."
  (interactive)
  (toko-agent-open-terminal (or (toko-thread--card-at)
                                (car (last (toko-thread-path toko-thread--anchor))))))

(defun toko-thread--insert-terminal (answer)
  "Insert the chip [Open in terminal] of the last ANSWER when it has a session.
See `toko-agent-open-terminal'."
  (when (plist-get (toko-thread-row answer) :session)
    (let ((start (point)))
      (insert-text-button "[Open in terminal]" 'type 'toko-thread-chip
                          'action (lambda (_) (toko-agent-open-terminal answer))
                          'help-echo "mouse-1: continue this conversation in a terminal")
      (insert "\n")
      (add-text-properties start (point) (list 'line-prefix (toko-thread--space 21)
                                               'wrap-prefix (toko-thread--space 21)))
      (insert "\n"))))

(defvar-keymap toko-thread-composer-map
  :doc "Keymap of the reply line at the end of a thread buffer."
  "<mouse-1>" #'toko-thread-reply
  "RET" #'toko-thread-reply)

(defun toko-thread--insert-composer (agent)
  "Insert the reply line at the end of the thread: a click writes a reply to AGENT.
It is a field on the column of the messages.  Return the position of
its text."
  (let ((prefix (toko-thread--space 21 'toko-thread-composer))
        start text)
    (insert (propertize "\n" 'font-lock-face '(:height 0.6)))
    (setq start (point))
    (insert (propertize "\n" 'font-lock-face '((:height 0.5) toko-thread-composer)))
    (setq text (point))
    (insert (propertize (format "Reply to %s..." (toko-agent-display-name agent)) 'font-lock-face 'toko-thread-composer)
            (propertize "    r" 'font-lock-face '(toko-thread-meta toko-thread-composer))
            (propertize "\n" 'font-lock-face 'toko-thread-composer)
            (propertize "\n" 'font-lock-face '((:height 0.5) toko-thread-composer)))
    (add-text-properties start (point) (list 'line-prefix prefix 'wrap-prefix prefix
                                             'keymap toko-thread-composer-map 'mouse-face 'highlight
                                             'help-echo "mouse-1: write a reply (r)"))
    text))

(defun toko-thread--insert-run (text color)
  "Insert the card of the run at the end of the thread: TEXT with a rule in COLOR.
The card has the look of an answer: the surface of the cards and a
thin rule at its left."
  (let ((start (point))
        (prefix (concat (toko-thread--space 3 `(:background ,color))
                        (toko-thread--space 18 'toko-thread-answer))))
    (insert (propertize "\n" 'font-lock-face '(:height 0.5))
            text "\n"
            (propertize "\n" 'font-lock-face '(:height 0.5)))
    (add-text-properties start (point) (list 'line-prefix prefix 'wrap-prefix prefix))
    (toko-thread--add-face start (point) 'toko-thread-answer)))

(defun toko-thread--point ()
  "Return the point of the window of the current buffer, else its point."
  (if-let* ((win (get-buffer-window nil t))) (window-point win) (point)))

(defun toko-thread--at-end-p (&optional pos)
  "Return non-nil when POS (default the point of the thread) is after the messages.
That is on the reply line, or on the line of a run."
  (>= (or pos (toko-thread--point)) (or toko-thread--end (point-max))))

(defun toko-thread--render (&optional goto)
  "Insert the thread of the current buffer again.
Point goes to the message of the card GOTO when it is non-nil.  Else
point stays on its message, or at the end when it was at the end."
  (let* ((pos (toko-thread--point))
         (at-end (toko-thread--at-end-p pos))
         (here (and toko-thread--positions (toko-thread--card-at pos)))
         (offset (and here (- pos (cdr (assoc here toko-thread--positions)))))
         (msgs (toko-thread-messages (toko-thread-path toko-thread--anchor)))
         (agent (plist-get (cl-find "answer" msgs :key (lambda (m) (plist-get m :role))
                                    :test #'equal :from-end t)
                           :agent))
         (inhibit-read-only t))
    (remove-overlays)
    (erase-buffer)
    (setq toko-thread--positions nil
          header-line-format (toko-thread--header-line (plist-get (car msgs) :title) agent))
    (insert "\n")
    (cl-loop for (msg next) on msgs
             for children = (toko-thread-children (plist-get msg :id))
             do (push (cons (plist-get msg :id) (toko-thread--insert-message msg))
                      toko-thread--positions)
             (when (cdr children)
               (toko-thread--insert-branches children (plist-get next :id)))
             (insert "\n"))
    (setq toko-thread--tail (point))
    ;; The last message is an answer with choices: they have no reply yet.
    (let ((last (plist-get (car (last msgs)) :id)))
      (setq toko-thread--choices (and (equal (plist-get (car (last msgs)) :role) "answer")
                                      (when-let* ((choices (toko-agent-card-choices last)))
                                        (cons last choices))))
      (when toko-thread--choices
        (toko-thread--insert-choices (cdr toko-thread--choices))
        (insert "\n"))
      (when (equal (plist-get (car (last msgs)) :role) "answer")
        (toko-thread--insert-terminal last)))
    (setq toko-thread--positions (nreverse toko-thread--positions)
          toko-thread--end (point))
    (cond (toko-thread--pending
           (let ((agent (cdr toko-thread--pending)))
             (toko-thread--insert-run (concat (propertize (toko-agent-display-name agent) 'font-lock-face
                                                          (toko-thread--agent-face agent))
                                              (propertize " is answering..."
                                                          'font-lock-face 'toko-thread-meta))
                                      (toko-thread--agent-color agent))))
          (toko-thread--failed
           (toko-thread--insert-run (propertize toko-thread--failed 'font-lock-face 'error)
                                    (face-foreground 'error nil t)))
          ;; The composer is open: it is the only input, under the thread.
          ((toko-thread--reply-of (current-buffer)))
          (t (setq toko-thread--end (toko-thread--insert-composer (or agent "the agent")))))
    (let ((new (cond ((and goto (cdr (assoc goto toko-thread--positions))))
                     (at-end toko-thread--end)
                     ((and here (assoc here toko-thread--positions))
                      (min (point-max) (+ (cdr (assoc here toko-thread--positions)) offset)))
                     (t (point-min)))))
      ;; imenu reads the new messages.
      (setq imenu--index-alist nil)
      (goto-char new)
      (dolist (win (get-buffer-window-list nil nil t))
        (toko-thread--fit win)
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

(defun toko-thread-choose (n)
  "Send the choice N, from 1, of the last answer of the thread.
The reply goes on the board of the answer and to its agent: see
`toko-agent-choose-card'.  Interactively, N is the digit key."
  (interactive (list (- last-command-event ?0)))
  (pcase-let ((`(,card . ,choices) (or toko-thread--choices
                                        (user-error "The last answer has no choices"))))
    (unless (<= 1 n (length choices))
      (user-error "The last answer has no choice %d" n))
    (with-current-buffer (toko-board-buffer (toko-thread--board card))
      (toko-agent-choose-card card n))))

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
  "In the composer: (NODE-CARD PARENT AGENT CLEAR) of the new card.")
(defvar-local toko-thread--thread nil
  "In the composer: the thread buffer that it writes in, or nil.")
(defvar-local toko-thread--label nil
  "In the composer: what the new card is, for example \"Reply to pi\".")

(defvar-keymap toko-thread-compose-mode-map
  "C-c C-c" #'toko-thread-send
  "C-c C-k" #'toko-thread-cancel
  "C-y" #'toko-thread-yank
  "C-c C-x i" #'toko-thread-insert-image)

(define-minor-mode toko-thread-compose-mode
  "Minor mode of the composer of a thread, the buffer *toko reply*.
The first line is the title of the new card, the rest is its body.
A first line with only an image gives no title.  C-y pastes the image
of the clipboard as a link, as in a card.

\\{toko-thread-compose-mode-map}"
  :lighter " Reply")

(defun toko-thread--insert-images (clip)
  "Insert at point a link to each image of CLIP, each on its own line.
CLIP is (png . DATA) or (files . FILES), as `rary-image--clipboard'
returns.  The images go to assets/ of `toko-directory' and the links
are the links of an image in a card."
  (let* ((rary-image-assets-directory (expand-file-name "assets" toko-directory))
         (files (if (eq (car clip) 'png)
                    (list (rary-image--paste-data (cdr clip)))
                  (mapcar #'rary-image-import (cdr clip)))))
    (rary-image--insert-links files (toko-capture--format) toko-directory
                              (mapcar #'file-name-base (if (eq (car clip) 'png) files (cdr clip))))))

(defun toko-thread-yank ()
  "In the composer, insert a link to the image of the clipboard, or yank.
An image of another program (PNG data, an image file name or a file:
URI) goes to assets/ of `toko-directory', and a link to it goes at
point.  Else run the command of C-y of the major mode: the text paste
does not change."
  (interactive "*")
  (if-let* ((clip (rary-image--clipboard)))
      (toko-thread--insert-images clip)
    (let ((cmd (let ((toko-thread-compose-mode nil)) (key-binding (kbd "C-y")))))
      (setq this-command (if (memq cmd '(nil toko-thread-yank)) #'yank cmd))
      (call-interactively this-command))))

(defun toko-thread-insert-image (file)
  "In the composer, insert a link to the image FILE at point.
FILE goes to assets/ of `toko-directory' as `rary-image-import' does."
  (interactive (list (let ((use-dialog-box nil)) (rary-image--read-file "Insert image: "))))
  (toko-thread--insert-images (list 'files file)))

(defun toko-thread--yank-media (_type data)
  "Insert a link to the image DATA at point: the handler of `yank-media'.
DATA must be PNG data."
  (toko-thread--insert-images (cons 'png data)))

(defun toko-thread--agent (cards)
  "Return the agent of the last answer of CARDS, or read an agent.
Read one also when that agent is not in `toko-agents' and is not a
terminal of hc (\"herdr-core:ADDRESS\")."
  (let ((agent (cl-loop for c in (reverse cards)
                        for row = (toko-thread-row c)
                        when (equal (plist-get row :role) "answer") return (plist-get row :agent))))
    (if (or (toko-agent--herdr-p agent) (assoc agent (toko-agent-list))) agent (toko-agent--read))))

(defun toko-thread--reply-of (thread)
  "Return the live composer that writes in the THREAD buffer, or nil."
  (when-let* ((buf (get-buffer "*toko reply*")))
    (and (eq (buffer-local-value 'toko-thread--thread buf) thread) buf)))

(defun toko-thread--card-line (&rest parts)
  "Return PARTS as a header or mode line on the surface of the composer.
The margins have the paper of the thread: the header line, the text and
the mode line make one card."
  (let ((surface (lambda (s) (let ((s (copy-sequence s)))
                               (add-face-text-property 0 (length s) 'toko-thread-answer t s)
                               s))))
    (concat (propertize " " 'display '(space :align-to left))
            (mapconcat surface parts)
            (funcall surface (propertize " " 'display '(space :align-to right))))))

(defun toko-thread--compose-header ()
  "Return the header line of the composer: its label, the title rule, the counts.
The counts are the words and the characters of the text, as the user
types."
  (toko-thread--card-line
   (propertize " " 'display '(space :align-to (+ left (21))))
   (propertize toko-thread--label 'face 'toko-thread-title)
   (toko-thread--space 14)
   (propertize (concat "The first line is the title.   "
                       (toko-thread--counts (count-words (point-min) (point-max)) (buffer-size)))
               'face 'toko-thread-meta)))

(defun toko-thread--compose-footer (agent)
  "Return the mode line of the composer: Image, Cancel and Send to AGENT.
The buttons are at the right."
  (let ((buttons (concat (toko-thread--action "Image" #'toko-thread-insert-image
                                              "Insert an image file (C-c C-x i); C-y pastes an image of the clipboard")
                         (toko-thread--space 16)
                         (toko-thread--action "Cancel  C-c C-k" #'toko-thread-cancel
                                              "Close without a card")
                         (toko-thread--space 16)
                         (toko-thread--action "  Send  C-c C-c  " #'toko-thread-send
                                              (format "Send to %s" (toko-agent-display-name agent)) 'toko-thread-send)
                         (toko-thread--space 12))))
    (toko-thread--card-line
     (propertize " " 'display
                 `(space :align-to (- right (,(string-pixel-width buttons (current-buffer))))))
     buttons)))

(defun toko-thread--placeholder ()
  "Show the placeholder of the composer when it has no text.
This is in `after-change-functions' of the composer."
  (dolist (ov (overlays-in (point-min) (point-min)))
    (when (overlay-get ov 'toko-placeholder)
      (overlay-put ov 'before-string
                   (and (zerop (buffer-size))
                        (propertize (format "%s..." toko-thread--label)
                                    'face 'toko-thread-meta 'cursor t))))))

(defun toko-thread--reply-killed ()
  "Show the reply line of the thread of this composer again.
This is in `kill-buffer-hook' of the composer."
  (when-let* ((thread toko-thread--thread)
              ((buffer-live-p thread)))
    ;; The composer is not dead yet: its thread must not see it.
    (setq toko-thread--thread nil)
    (with-current-buffer thread
      (toko-thread--render))))

(defun toko-thread--compose-setup ()
  "Give the current buffer the look of the composer: one card on the thread column.
The header line has the label and the counts, the text has the surface
of the cards, the mode line has Cancel and Send."
  (toko-format-mode toko-default-format)
  ;; The image handler of Org or Markdown writes outside of the assets.
  (yank-media-handler "image/.*" #'toko-thread--yank-media)
  (toko-thread-compose-mode 1)
  (face-remap-add-relative 'default 'toko-thread-answer 'toko-thread)
  (when (facep 'margin)
    (face-remap-add-relative 'margin 'toko-thread))
  (toko-thread--flat-header '(header-line header-line-inactive mode-line mode-line-active mode-line-inactive))
  ;; The text starts at the column of the text of the messages.
  (setq-local line-prefix (toko-thread--space 21)
              wrap-prefix (toko-thread--space 21)
              left-fringe-width 0
              right-fringe-width 0
              line-spacing 0.2
              header-line-format '(:eval (toko-thread--compose-header)))
  (overlay-put (make-overlay (point-min) (point-min)) 'toko-placeholder t)
  (add-hook 'after-change-functions (lambda (&rest _) (toko-thread--placeholder)) nil t)
  (add-hook 'kill-buffer-hook #'toko-thread--reply-killed nil t)
  (add-hook 'window-size-change-functions #'toko-thread--fit nil t)
  (visual-line-mode 1))

(defun toko-thread--compose (node-card parent agent clear label)
  "Open the composer under the thread window.
The new card goes under the card NODE-CARD and follows PARENT; its send
goes to AGENT, with CLEAR as \"Clear context first\".  LABEL says what the
card is.  The reply line of the thread goes while the composer is open."
  (let* ((buf (get-buffer-create "*toko reply*"))
         (thread (and (derived-mode-p 'toko-thread-mode) (current-buffer)))
         (thread-win (and thread (get-buffer-window thread)))
         (old (buffer-local-value 'toko-thread--thread buf)))
    (with-current-buffer buf
      (unless toko-thread-compose-mode
        (toko-thread--compose-setup))
      (setq toko-thread--target (list node-card parent agent clear)
            toko-thread--thread thread
            toko-thread--label label
            mode-line-format (toko-thread--compose-footer agent))
      (toko-thread--placeholder))
    ;; A composer that wrote in another thread gives it its reply line back.
    (dolist (b (delete-dups (list old thread)))
      (when (buffer-live-p b)
        (with-current-buffer b (toko-thread--render))))
    (let ((win (display-buffer buf (if thread-win
                                       `((display-buffer-in-direction)
                                         (direction . below) (window . ,thread-win)
                                         (window-height . 10))
                                     '((display-buffer-below-selected) (window-height . 10))))))
      (when win
        (toko-thread--fit win)
        (when (window-live-p thread-win)
          ;; The last message sits on the composer, without an empty band.
          (with-selected-window thread-win
            (goto-char (point-max))
            (recenter -1)))
        (select-window win)))
    buf))

(defun toko-thread-reply ()
  "Write a follow-up of the last answer of the thread, then send it.
The follow-up goes to the agent of that answer and continues its
session.  When the thread has no answer, read the agent."
  (interactive)
  (let* ((path (toko-thread-path toko-thread--anchor))
         (last (or (cl-find-if #'toko-thread--answer-p path :from-end t) (car (last path))))
         (agent (toko-thread--agent path)))
    (toko-thread--compose last last agent nil (format "Reply to %s" (toko-agent-display-name agent)))))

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
                          (format "Fork of \"%s\" to %s" (plist-get (toko-card card) :title)
                                  (toko-agent-display-name agent)))))

(defun toko-thread--split (text format)
  "Return (TITLE . BODY) of the TEXT of the composer in FORMAT, or nil.
See `toko-capture--split'.  When the first line has only an image,
TITLE is empty and BODY is all the text: the card shows its default
title."
  (when-let* ((split (toko-capture--split text)))
    (if (string-match-p "\\`[ \t\n]*<img[^>]*/>[ \t]*\\(?:\n\\|\\'\\)"
                        (if (eq format 'org) (rary-text-org-to-markup text)
                          (rary-text-markdown-to-markup text)))
        (cons "" (toko-capture--trim text))
      split)))

(defun toko-thread-send ()
  "Make the card of the reply buffer, close the buffer and send the card.
The card goes on the board of the card it follows, with an edge (see
`toko-stack-follow-up'), and the thread buffer shows it."
  (interactive)
  (pcase-let* ((`(,node-card ,parent ,agent ,clear) toko-thread--target)
               (format (toko-capture--format))
               (split (toko-thread--split (buffer-substring-no-properties (point-min) (point-max))
                                          format))
               (board (toko-board-buffer (toko-thread--board node-card))))
    (unless split
      (user-error "Write the text first: the first line is the title"))
    (toko-capture--close)
    ;; A stack that hides the card stays collapsed: the new card joins it.
    (let ((card (with-current-buffer board
                  (toko-stack-follow-up node-card parent (car split) (cdr split) format))))
      (with-current-buffer (toko-thread card)
        (goto-char (point-max)))
      (with-current-buffer board
        (toko-stack-send-from card (lambda (node)
                                     (toko-send-to-agent (rary-node node) agent nil clear)))))))

(defun toko-thread-cancel ()
  "Close the composer without a card.  Ask first when it has text."
  (interactive)
  (when (or (string-blank-p (buffer-string))
            (yes-or-no-p "Discard the text of the reply? "))
    (let ((thread (and (buffer-live-p toko-thread--thread) toko-thread--thread)))
      (toko-capture--close)
      (when-let* ((win (and thread (get-buffer-window thread))))
        (select-window win)))))

(defun toko-thread-close ()
  "Kill the thread or the list of this window, and give the window back.
A thread kills its composer too: ask first when it has text.  The
window shows its buffer of before again, or goes when the thread made
it (see `quit-window')."
  (interactive)
  (let ((win (selected-window))
        (buf (current-buffer)))
    (when-let* ((reply (toko-thread--reply-of buf)))
      (with-current-buffer reply
        (unless (or (string-blank-p (buffer-string))
                    (yes-or-no-p "Discard the text of the reply? "))
          (user-error "The thread stays open"))
        (toko-capture--close)))
    (if (eq (window-buffer win) buf)
        (quit-window t win)
      (kill-buffer buf))))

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
                       (toko-thread--render (and (toko-thread--at-end-p) answer)))))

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
                    (file (toko-read-path "Export to: " dir nil nil nil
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
        (toko-format-mode format)
        (goto-char (point-min))
        (pop-to-buffer (current-buffer))))))

;;; List of the threads

(defvar-keymap toko-threads-mode-map
  :parent tabulated-list-mode-map
  "RET" #'toko-threads-open
  "g" #'toko-threads-refresh
  "q" #'toko-thread-close)

(define-derived-mode toko-threads-mode tabulated-list-mode "Threads"
  "Major mode of the list of the threads of the agents.

\\{toko-threads-mode-map}"
  (setq tabulated-list-format [("Title" 44 nil) ("Agent" 12 nil)
                               ("Messages" 8 nil :right-align t :pad-right 2) ("Last" 16 nil)]
        tabulated-list-padding 2
        tabulated-list-use-header-line nil
        header-line-format
        (toko-thread--header-line "Threads" nil
                                  '(("Open" toko-threads-open "Open the thread at point (RET)")
                                    ("Refresh" toko-threads-refresh "Read the threads again (g)")
                                    ("Close" toko-thread-close "Close the list (q)"))))
  (setq-local mode-line-format nil)
  (face-remap-add-relative 'default 'toko-thread)
  (toko-thread--flat-header)
  ;; The column names: dim, without the lines of a fake header line.
  (when (facep 'tabulated-list-fake-header)
    (face-remap-set-base 'tabulated-list-fake-header 'toko-thread-meta))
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
                                       'face 'toko-thread-title
                                       'action (lambda (_) (toko-thread root))
                                       'follow-link t 'help-echo "Open the thread")
                                 (if-let* ((agent (plist-get answer :agent))) (toko-agent-display-name agent) "")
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

;; The faces of this file follow the state of toko, not the Emacs theme.
(toko--look-faces)

(provide 'toko-thread)
;;; toko-thread.el ends here
