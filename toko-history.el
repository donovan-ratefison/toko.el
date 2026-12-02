;;; toko-history.el --- The history of a card: view, compare, restore  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; `toko-history' lists the versions of the body of a card, the newest
;; first, like the revision history of the Toko app.  The list, the
;; preview of a version and the diff have the look of a thread: the
;; card font on the Toko paper, a flat header line with text actions,
;; no mode line, a centered column.  `v' shows a version, `=' shows its
;; diff against the current text, `e' starts an ediff session, `m'
;; marks a version to compare it with another one, and `r' restores a
;; version.  A restore keeps the current text in the history, so
;; nothing is lost.  `q' kills the history buffers of the card and
;; gives the window back.

;;; Code:

(require 'cl-lib)
(require 'diff)
(require 'diff-mode)
(require 'hl-line)
(require 'toko)
(require 'toko-thread)

(declare-function markdown-mode "markdown-mode" ())
(declare-function toko-agent-card-changes "toko-agent" (card))
(declare-function toko-agent-answer-stats "toko-agent" (card))
(declare-function toko-agent--git "toko-agent" (&rest args))
(declare-function ediff-setup-windows-plain "ediff-wind" (a b c control))
(defvar ediff-window-setup-function)

;;; Faces

(defun toko-history--tint (color alpha dark)
  "Return the tag color COLOR of `toko-tag-palette' at ALPHA over the Toko paper.
DARK non-nil uses the dark colors.  The value is \"#rrggbb\"."
  (let ((c (color-values-from-color-spec (nth (if dark 2 1) (assoc color toko-tag-palette))))
        (p (color-values-from-color-spec (toko-look-color :paper dark))))
    (apply #'format "#%02x%02x%02x"
           (cl-mapcar (lambda (c p) (round (/ (+ (* alpha c) (* (- 1 alpha) p)) 257.0))) c p))))

(defun toko-history--tint-spec (color alpha)
  "Return a face spec with a background of COLOR at ALPHA, light and dark.
See `toko-history--tint'."
  `((((background dark)) :background ,(toko-history--tint color alpha t) :extend t)
    (t :background ,(toko-history--tint color alpha nil) :extend t)))

(defface toko-history-added (toko-history--tint-spec "emerald" 0.12)
  "Face of the added lines of a diff of the history: a soft green tint."
  :group 'toko)

(defface toko-history-removed (toko-history--tint-spec "rose" 0.10)
  "Face of the removed lines of a diff of the history: a soft red tint."
  :group 'toko)

(defface toko-history-refine-added (toko-history--tint-spec "emerald" 0.30)
  "Face of the added words in a changed line of a diff of the history."
  :group 'toko)

(defface toko-history-refine-removed (toko-history--tint-spec "rose" 0.26)
  "Face of the removed words in a changed line of a diff of the history."
  :group 'toko)

(defface toko-history-sign-added
  (let ((c (assoc "emerald" toko-tag-palette)))
    `((((background dark)) :foreground ,(nth 2 c) :weight bold) (t :foreground ,(nth 1 c) :weight bold)))
  "Face of the + sign of an added line of a diff of the history."
  :group 'toko)

(defface toko-history-sign-removed
  (let ((c (assoc "rose" toko-tag-palette)))
    `((((background dark)) :foreground ,(nth 2 c) :weight bold) (t :foreground ,(nth 1 c) :weight bold)))
  "Face of the - sign of a removed line of a diff of the history."
  :group 'toko)

(defface toko-history-badge (toko-thread--face-spec (:foreground :accent) :weight bold :height 0.85)
  "Face of the badges Current and Marked in the list of the versions."
  :group 'toko)

(defface toko-history-selected (toko-thread--face-spec (:background :tint) :extend t)
  "Face of the selected row of the list of the versions."
  :group 'toko)

;;; Versions

(defvar-local toko-history--card nil
  "ID of the card of this history buffer: the list, a preview or a diff.")
(defvar-local toko-history--versions nil
  "Versions of the card of this buffer, the newest first.
A version is a plist (:body BODY :time TIME :date DATE).  TIME is the
time of its save (a float), or nil when the history lost it.")
(defvar-local toko-history--mark nil "The marked version, or nil.")

(defun toko-history--date (time)
  "Return TIME as \"YYYY-MM-DD HH:MM\"."
  (format-time-string "%Y-%m-%d %H:%M" time))

(defun toko-history--when (time)
  "Return TIME in words: \"Today 14:02\", \"Yesterday 14:02\", \"Nov 28, 14:02\".
A time of another year has its year: \"Nov 28 2025, 14:02\"."
  (let ((day (format-time-string "%F" time))
        ;; The names of the months in English, as the rest of the UI.
        (system-time-locale "C"))
    ;; ponytail: a day is 86400 s here; a change of the clock hour can
    ;; give a wrong Yesterday for one hour.
    (format-time-string (cond ((equal day (format-time-string "%F")) "Today %H:%M")
                              ((equal day (format-time-string "%F" (time-subtract nil 86400)))
                               "Yesterday %H:%M")
                              ((equal (format-time-string "%Y" time) (format-time-string "%Y"))
                               "%b %-d, %H:%M")
                              (t "%b %-d %Y, %H:%M"))
                        time)))

(defun toko-history-versions (card)
  "Return the versions of CARD (an ID), the newest first.
The first version is the current body.  The time of a version is the
time of the save that made it: the time when the history got the
version before it, or the creation of the card for the oldest one.
When the history is full, the save time of the oldest version is lost.
Two equal neighbors show as one version, with the older time."
  (let* ((row (or (toko-card card) (error "Unknown card: %s" card)))
         (old (toko-card-history card))
         (times (append (mapcar #'cadr old)
                        (list (and (< (length old) toko--history-limit)
                                   (plist-get row :created)))))
         versions)
    (cl-loop for body in (cons (plist-get row :body) (mapcar #'car old))
             for time in times
             for date = (if time (toko-history--date time)
                          (concat "before " (toko-history--date (cadr (car (last old))))))
             do (if (and versions (equal body (plist-get (car versions) :body)))
                    (setcar versions (list :body body :time time :date date))
                  (push (list :body body :time time :date date) versions))
             finally return (nreverse versions))))

(defun toko-history--lines (text)
  "Return the lines of TEXT.  An empty TEXT has no line."
  (and (not (string-empty-p text)) (string-lines text)))

(defun toko-history-changes (old new)
  "Return (ADDED REMOVED FIRST) for the change from the text OLD to NEW.
ADDED and REMOVED are counts of lines.  FIRST is the first line that
changed: the line of OLD, or of NEW when OLD has no line there."
  ;; ponytail: an LCS in O(n * m) on the lines between the common start
  ;; and end; use the diff program if cards get very long changes.
  (let ((a (toko-history--lines old))
        (b (toko-history--lines new)))
    (while (and a b (equal (car a) (car b)))
      (pop a) (pop b))
    (setq a (reverse a)
          b (reverse b))
    (while (and a b (equal (car a) (car b)))
      (pop a) (pop b))
    (let ((row (make-vector (1+ (length b)) 0)))
      (dolist (x a)
        (let ((prev 0))
          (cl-loop for y in b for j from 1
                   do (let ((up (aref row j)))
                        (aset row j (if (equal x y) (1+ prev) (max up (aref row (1- j)))))
                        (setq prev up)))))
      (let ((same (aref row (length b))))
        ;; A and B are reversed: their first lines are at the end.
        (list (- (length b) same) (- (length a) same) (car (last (or a b))))))))

(defun toko-history--words (n)
  "Return \"N words\", or \"1 word\"."
  (format "%d word%s" n (if (= (abs n) 1) "" "s")))

(defun toko-history--rows (versions)
  "Return the rows of the list of VERSIONS (the newest first).
A row is (VERSION WHEN KIND SIZE TEXT).  WHEN is the time of the save
in words.  KIND is the change that the save made: \"Added\",
\"Removed\", \"Edited\", or \"Created\" for the first version.  SIZE is
the change of the word count, \"+12 words\".  TEXT is the first line
that the save changed, as plain text."
  (cl-loop
   for (v older) on versions
   for body = (plist-get v :body)
   for words = (toko-thread--words body)
   ;; From this version to the older one: ADDED are the lines that the
   ;; save removed, REMOVED the lines that it added.
   for (gone new first) = (and older (toko-history-changes body (plist-get older :body)))
   for delta = (and older (- words (toko-thread--words (plist-get older :body))))
   collect (list v
                 (if-let* ((time (plist-get v :time))) (toko-history--when time) "Earlier")
                 (cond ((not older) (if (plist-get v :time) "Created" "Oldest kept"))
                       ((and (zerop gone) (> new 0)) "Added")
                       ((and (zerop new) (> gone 0)) "Removed")
                       (t "Edited"))
                 (cond ((not older) (toko-history--words words))
                       ((zerop delta) "Same size")
                       (t (concat (if (> delta 0) "+" "-") (toko-history--words (abs delta)))))
                 (toko-excerpt (list :body (or first (cl-find-if-not #'string-blank-p
                                                                       (toko-history--lines body))
                                               ""))
                               80))))

;;; The look

(defun toko-history--look ()
  "Give the current buffer the look of a thread.
The card font on the Toko paper, a flat header line, no mode line, no
fringes, and the centered column of `toko-thread--fit'."
  (setq-local mode-line-format nil
              left-fringe-width 0
              right-fringe-width 0
              cursor-type 'bar
              line-prefix (toko-thread--space 21)
              wrap-prefix (toko-thread--space 21))
  (face-remap-add-relative 'default 'toko-thread)
  (when (facep 'margin)
    (face-remap-add-relative 'margin 'toko-thread))
  (toko-thread--flat-header)
  (add-hook 'window-size-change-functions #'toko-thread--fit nil t)
  (add-hook 'window-buffer-change-functions #'toko-thread--fit nil t))

(defun toko-history--header-line (title detail actions)
  "Return a flat header line: TITLE, the dim DETAIL, then the text ACTIONS.
ACTIONS is a list of (LABEL COMMAND HELP), at the right side of the
window.  The value is a form of `header-line-format': in a narrow
window, the last actions that do not fit go."
  (let ((left (concat (propertize " " 'display '(space :align-to (+ left (21))))
                      (propertize title 'face '(toko-thread-title toko-thread))
                      (toko-thread--space 14)
                      (propertize detail 'face '(toko-thread-meta toko-thread)))))
    `(:eval (toko-thread--header-fit
             ,left ,(+ 21 (string-pixel-width left (current-buffer)))
             ',(mapcar (lambda (a)
                         (let ((s (apply #'toko-thread--action a)))
                           (cons s (string-pixel-width s (current-buffer)))))
                       actions)))))

(defconst toko-history--actions
  '(("View  v" toko-history-view "View the version at point (RET, v)")
    ("Diff  =" toko-history-diff "Diff against the current text or the mark (=)")
    ("Ediff  e" toko-history-ediff "Ediff against the current text or the mark (e)")
    ("Mark  m" toko-history-mark "Mark the version at point to compare it (m)")
    ("Restore  r" toko-history-restore "Restore the version at point (r)")
    ("Refresh  g" toko-history-refresh "Read the history again (g)")
    ("Close  q" toko-history-close "Close the history, its previews and its diffs (q)"))
  "The text actions of the header line of the list of the versions.")

(defconst toko-history--close
  '(("Close  q" toko-history-close "Close this buffer (q)"))
  "The text action of the header line of a preview and of a diff.")

;;; The list of the versions

(defvar-keymap toko-history-mode-map
  :parent special-mode-map
  "RET" #'toko-history-view
  "v" #'toko-history-view
  "=" #'toko-history-diff
  "e" #'toko-history-ediff
  "m" #'toko-history-mark
  "r" #'toko-history-restore
  "g" #'toko-history-refresh
  "n" #'next-line
  "p" #'previous-line
  "q" #'toko-history-close)

(define-derived-mode toko-history-mode special-mode "History"
  "Major mode of the history of a card of toko.
One row per version, the newest first.  The selected row has a tint.
The header line has the actions, the buffer has no mode line.

\\{toko-history-mode-map}"
  (toko-history--look)
  (setq-local line-prefix nil
              wrap-prefix nil
              truncate-lines t
              cursor-type nil
              hl-line-face 'toko-history-selected)
  (hl-line-mode 1))

(defun toko-history--at (column)
  "Return a space that ends at COLUMN, a column of the frame font."
  (propertize " " 'display `(space :align-to ,column)))

(defconst toko-history--columns '(2 22 40 54)
  "The start columns of the list: the time, the change, the size, the text.")

(defun toko-history--line (cells)
  "Return the CELLS (four strings) at the columns of the list, as one row.
The row is high, with its text at the middle."
  (concat (cl-loop for c in cells for col in toko-history--columns
                   concat (concat (toko-history--at col) c))
          (propertize "\n" 'line-height 1.7 'line-spacing 0.6)))

(defun toko-history--title ()
  "Return the title of the card of this buffer."
  (let ((title (plist-get (toko-card toko-history--card) :title)))
    (if (string-empty-p title) "(no title)" title)))

(defun toko-history--badge (label)
  "Return LABEL as a small badge after a space."
  (concat (toko-thread--space 10) (propertize label 'face 'toko-history-badge)))

(defun toko-history--render ()
  "Insert the rows of the versions of this buffer."
  (let ((inhibit-read-only t))
    (erase-buffer)
    (insert (propertize "\n" 'face '(:height 0.4))
            (propertize (toko-history--line '("Saved" "Change" "Size" "Text"))
                        'face 'toko-thread-meta))
    (pcase-dolist (`(,v ,when ,kind ,size ,text) (toko-history--rows toko-history--versions))
      (insert (propertize
               (toko-history--line
                (list (propertize when 'face 'toko-thread-name)
                      (concat kind
                              (if (eq v (car toko-history--versions)) (toko-history--badge "Current") "")
                              (if (equal v toko-history--mark) (toko-history--badge "Marked") ""))
                      (propertize size 'face 'toko-thread-meta)
                      text))
               'toko-history-version v)))))

(defun toko-history--goto (version)
  "Go to the row of VERSION, else to the first row."
  (let ((pos (point-min)) first found)
    (while (and (not found) (setq pos (next-single-property-change pos 'toko-history-version)))
      (when-let* ((v (get-text-property pos 'toko-history-version)))
        (setq first (or first pos)
              found (and (equal v version) pos))))
    (goto-char (or found first (point-min)))))

(defun toko-history-refresh ()
  "Read the versions of the card of this buffer again."
  (interactive)
  (let ((at (get-text-property (toko-thread--point) 'toko-history-version))
        (n (length (setq toko-history--versions (toko-history-versions toko-history--card)))))
    ;; The mark is the equal version of the new list, or nil.
    (setq toko-history--mark (car (member toko-history--mark toko-history--versions))
          header-line-format (toko-history--header-line
                              (toko-history--title) (format "%d version%s" n (if (= n 1) "" "s"))
                              toko-history--actions))
    (toko-history--render)
    (toko-history--goto at)
    (hl-line-highlight)
    (dolist (win (get-buffer-window-list nil nil t))
      (set-window-point win (point)))))

(defun toko-history--refresh-all ()
  "Refresh the live history buffers.  In `toko-cards-changed-hook'."
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (and (derived-mode-p 'toko-history-mode) (toko-card toko-history--card))
        (toko-history-refresh)))))

(add-hook 'toko-cards-changed-hook #'toko-history--refresh-all)

;;;###autoload
(defun toko-history (card)
  "Show the versions of the body of CARD, the newest first, and return the buffer.
CARD is a card ID or the node of a card.  Interactively, use the
selected card of the board.  The History button of the library panel
shows the versions of its selected card."
  (interactive (list (toko--selected-card)))
  (let* ((card (if (stringp card) card (toko--node-card card)))
         (_ (unless (toko-card card) (error "Unknown card: %s" card)))
         (buf (or (cl-find-if (lambda (b) (with-current-buffer b
                                            (and (derived-mode-p 'toko-history-mode)
                                                 (equal toko-history--card card))))
                              (buffer-list))
                  (generate-new-buffer (format "*toko history: %s*"
                                               (plist-get (toko-card card) :title))))))
    (with-current-buffer buf
      (unless (derived-mode-p 'toko-history-mode)
        (toko-history-mode)
        (setq toko-history--card card))
      (toko-history-refresh))
    (pop-to-buffer buf)
    buf))

(defun toko-history--version ()
  "Return the version at point, or signal a `user-error'."
  (or (get-text-property (point) 'toko-history-version)
      (user-error "No version on this line")))

(defun toko-history--name (version)
  "Return \"TITLE, DATE\" for VERSION, or \"TITLE, current\"."
  (format "%s, %s" (toko-history--title)
          (if (equal version (car toko-history--versions)) "current" (plist-get version :date))))

(defun toko-history--when-of (version)
  "Return \"Current\" for the current VERSION, else its time in words."
  (cond ((equal version (car toko-history--versions)) "Current")
        ((plist-get version :time) (toko-history--when (plist-get version :time)))
        (t "Earlier")))

(defun toko-history--pair ()
  "Return (OLD NEW): the version at point and the mark, the older first.
Without a mark, NEW is the current text."
  (let* ((at (toko-history--version))
         (other (or toko-history--mark (car toko-history--versions))))
    (when (equal at other)
      (user-error (if toko-history--mark "This is the marked version: go to another one"
                    "This is the current text: go to an old version, or mark one")))
    (if (> (cl-position at toko-history--versions :test #'equal)
           (cl-position other toko-history--versions :test #'equal))
        (list at other)
      (list other at))))

(defun toko-history--text-buffer (name body)
  "Return a new buffer NAME with BODY, in the mode of the card format."
  (let ((format (plist-get (toko-card toko-history--card) :format)))
    (with-current-buffer (generate-new-buffer name)
      (insert body)
      (cond ((eq format 'org) (org-mode))
            ((and (eq format 'markdown) (fboundp 'markdown-mode)) (markdown-mode))
            (t (text-mode)))
      (set-buffer-modified-p nil)
      (goto-char (point-min))
      (current-buffer))))

;;; Close

(defun toko-history--quit (buffers)
  "Kill BUFFERS.  Each window of BUFFERS shows its buffer of before, or goes."
  (dolist (buf buffers)
    (dolist (win (get-buffer-window-list buf nil t))
      ;; A window that showed two of BUFFERS goes back twice.
      (when (and (window-live-p win) (eq (window-buffer win) buf))
        (quit-window t win)))
    (when (buffer-live-p buf)
      (kill-buffer buf))))

(defun toko-history-close ()
  "Kill this history buffer and give its window back.
In the list of the versions, kill the previews and the diffs of the
card too.  A window shows its buffer of before again (the board), or
goes when the history made it (see `quit-window')."
  (interactive)
  (toko-history--quit
   (if (derived-mode-p 'toko-history-mode)
       (let ((card toko-history--card))
         (seq-filter (lambda (b) (equal (buffer-local-value 'toko-history--card b) card))
                     (buffer-list)))
     (list (current-buffer)))))

;;; Commands

(defun toko-history-view ()
  "Show the version at point in a read-only buffer.  `q' kills it."
  (interactive)
  (let* ((v (toko-history--version))
         (card toko-history--card)
         (title (toko-history--title))
         (when (toko-history--when-of v))
         (buf (toko-history--text-buffer (format "*toko %s*" (toko-history--name v))
                                         (plist-get v :body))))
    (with-current-buffer buf
      (toko-history--look)
      (setq-local toko-history--card card
                  line-spacing 0.2
                  header-line-format (toko-history--header-line title when toko-history--close))
      (visual-line-mode 1))
    (pop-to-buffer buf)
    (view-mode-enter nil #'kill-buffer)
    buf))

(defun toko-history-mark ()
  "Mark the version at point, or remove the mark when it is there.
Then `=' and `e' compare the marked version with the version at point."
  (interactive)
  (let ((v (toko-history--version)))
    (setq toko-history--mark (unless (equal v toko-history--mark) v))
    (toko-history-refresh)
    (message (if toko-history--mark "Marked. = or e compares it with the version at point."
               "No mark."))))

(defvar-keymap toko-history-diff-mode-map
  :doc "Keymap of the diff of two versions of a card."
  "q" #'toko-history-close)

(define-derived-mode toko-history-diff-mode diff-mode "Diff"
  "Major mode of the diff of two versions of a card: `diff-mode' in the Toko look.
The prose has the card font.  The added text has a soft green tint,
the removed text a soft red tint, with a stronger tint on the words
that changed in a line.

\\{toko-history-diff-mode-map}"
  (toko-history--look)
  (setq-local diff-font-lock-syntax nil
              line-spacing 0.3)
  (pcase-dolist (`(,faces . ,to)
                 '(((diff-added diff-indicator-added) . toko-history-added)
                   ((diff-removed diff-indicator-removed) . toko-history-removed)
                   ((diff-refine-added diff-refine-changed) . toko-history-refine-added)
                   ((diff-refine-removed) . toko-history-refine-removed)
                   ((diff-header diff-file-header diff-hunk-header diff-index diff-function
                                 diff-nonexistent)
                    . toko-thread-meta)
                   ((diff-context) . toko-thread)))
    (dolist (face faces)
      (face-remap-set-base face to))))

(defun toko-history--tidy-diff ()
  "Show the unified diff of this buffer as prose, with overlays.
The text does not change.  The lines --- and +++ go: the header line
names the versions.  A hunk line @@ shows as \"Line N\".  The + or -
of a line gets a gap after it, so that the text of all lines starts at
the same place.  Overlays, because font-lock of `diff-mode' manages
the `display' property of the text."
  (remove-overlays)
  (save-excursion
    (goto-char (point-min))
    (let (hunk)
      (cl-flet ((show (end display &optional before)
                  (let ((ov (make-overlay (point) end)))
                    (overlay-put ov 'display display)
                    (overlay-put ov 'before-string before))))
        (while (not (eobp))
          (cond ((and (not hunk) (looking-at "\\(?:---\\|\\+\\+\\+\\) .*\n"))
                 (show (match-end 0) ""))
                ((looking-at "@@ -[0-9,]+ \\+\\([0-9]+\\).*")
                 (setq hunk t)
                 (show (match-end 0) (propertize (format "Line %s" (match-string 1))
                                                 'face 'toko-thread-meta)))
                ((and hunk (looking-at "[-+ ]"))
                 (show (1+ (point)) '(space :align-to (44))
                       (pcase (match-string 0)
                         ("+" (propertize "+" 'face '(toko-history-sign-added toko-history-added)))
                         ("-" (propertize "-" 'face '(toko-history-sign-removed toko-history-removed)))
                         (s s)))))
          (forward-line 1))))))

(defun toko-history-diff ()
  "Show the diff of the version at point against the current text.
With a mark, compare the marked version and the version at point.
Return the diff buffer."
  (interactive)
  (pcase-let* ((`(,old ,new) (toko-history--pair))
               (card toko-history--card)
               (title (toko-history--title))
               (detail (format "%s  →  %s" (toko-history--when-of old) (toko-history--when-of new)))
               (labels (list (toko-history--name old) (toko-history--name new)))
               (buf (get-buffer-create (format "*toko diff: %s*" title)))
               (files (with-file-modes #o600
                        (let ((coding-system-for-write 'utf-8))
                          ;; A final newline: diff compares lines, not the end of the text.
                          (mapcar (lambda (v)
                                    (let ((body (plist-get v :body))
                                          (file (make-temp-file "toko-history-")))
                                      (write-region (if (or (string-empty-p body)
                                                            (string-suffix-p "\n" body))
                                                        body
                                                      (concat body "\n"))
                                                    nil file nil 'silent)
                                      file))
                                  (list old new))))))
    (unwind-protect
        (with-current-buffer buf
          (let ((inhibit-read-only t)
                (coding-system-for-read 'utf-8))
            (erase-buffer)
            ;; No shell: the labels have the title of the card.
            (apply #'call-process diff-command nil t nil "-u"
                   "--label" (car labels) "--label" (cadr labels) files)
            (when (= (buffer-size) 0)
              (insert "No difference.\n")))
          (toko-history--tidy-diff)
          (toko-history-diff-mode)
          (setq-local toko-history--card card
                      header-line-format (toko-history--header-line title detail toko-history--close))
          (setq buffer-read-only t)
          (goto-char (point-min)))
      (mapc #'delete-file files))
    (pop-to-buffer buf)
    buf))

(defun toko-history-ediff ()
  "Start an ediff session on the version at point and the current text.
With a mark, compare the marked version and the version at point.  The
control panel is in the same frame.  The end of the session kills the
two buffers of the versions."
  (interactive)
  (require 'ediff)
  (pcase-let* ((`(,old ,new) (toko-history--pair))
               (a (toko-history--text-buffer (format "*toko %s*" (toko-history--name old))
                                             (plist-get old :body)))
               (b (toko-history--text-buffer (format "*toko %s*" (toko-history--name new))
                                             (plist-get new :body)))
               (ediff-window-setup-function #'ediff-setup-windows-plain))
    (ediff-buffers a b (list (lambda ()
                               ;; Later window setups of this session stay in the frame.
                               (setq-local ediff-window-setup-function
                                           #'ediff-setup-windows-plain)
                               (add-hook 'ediff-quit-hook
                                         (lambda ()
                                           (dolist (x (list a b))
                                             (when (buffer-live-p x)
                                               (kill-buffer x))))
                                         90 t))))))

(defun toko-history-restore (version &optional confirm)
  "Make the body of VERSION the current body of the card.
The current body goes to the history.  The boards and the history
buffer show the new body.  With CONFIRM non-nil (always for an
interactive call), ask first."
  (interactive (list (toko-history--version) t))
  (when (equal version (car toko-history--versions))
    (user-error "This is the current text"))
  (when (or (not confirm)
            (yes-or-no-p (format "Restore the version of %s? The current text goes to the history. "
                                 (plist-get version :date))))
    ;; A board change that is not written yet must not come after the restore.
    (dolist (b (toko--boards))
      (with-current-buffer b
        (toko-flush)))
    (toko-card-update toko-history--card :body (plist-get version :body))
    (toko--show-card toko-history--card)
    ;; The hook also refreshes the history buffers.
    (run-hooks 'toko-cards-changed-hook)
    (message "Restored the version of %s." (plist-get version :date))))

;;; The changes of an agent run

;; `toko-review-changes' shows the files that the run of an answer
;; changed: the git diff of the two snapshots of its folder (see
;; `toko-agent--snapshot').  The buffer is a diff in the look of the
;; history, with the code in a fixed font.  `C-u C-c C-a' undoes the
;; hunk at point in its file.

(defun toko-changes-undo-hunk ()
  "Undo the hunk at point in its file: `diff-apply-hunk' in reverse.
The buffer of the file changes; save it to write the file."
  (interactive)
  (diff-apply-hunk t))

(defconst toko-changes--actions
  '(("Undo a hunk  C-u C-c C-a" toko-changes-undo-hunk "Undo the hunk at point in its file (C-u C-c C-a)")
    ("Close  q" toko-history-close "Close this buffer (q)"))
  "The text actions of the header line of the changes of a run.")

(define-derived-mode toko-changes-mode toko-history-diff-mode "Changes"
  "Major mode of the changes of an agent run: a git diff with the history look.
The code has a fixed font.  \\[universal-argument] \\[diff-apply-hunk] undoes the hunk at point
in its file.

\\{toko-changes-mode-map}"
  ;; The parent shows the context lines (and so the lines of the stat)
  ;; in the card font.
  (face-remap-add-relative 'default 'fixed-pitch)
  (face-remap-add-relative 'diff-context 'fixed-pitch))

;;;###autoload
(defun toko-review-changes (card)
  "Show the files that the run of the answer CARD changed, as a diff.
The buffer *toko changes: TITLE* has `git diff --stat', then `git diff'
of the snapshots of the folder at the start and at the end of the run.
A line before says when another send ran in the same work tree during
the run: the diff can have its changes too.
Its folder is the top folder of the git work tree, so that
\\[universal-argument] \\[diff-apply-hunk] undoes a hunk in its file.  Interactively, use the
selected card.  Return the buffer."
  (interactive (list (toko--node-card (toko--selected-card))))
  (require 'toko-agent)
  (let* ((changes (or (toko-agent-card-changes card) (user-error "This card has no changes")))
         (dir (file-name-as-directory (plist-get changes :dir)))
         (before (plist-get changes :before))
         (after (plist-get changes :after))
         (files (plist-get changes :files))
         (title (let ((title (plist-get (toko-card card) :title)))
                  (if (string-empty-p title) "(no title)" title))))
    (unless (file-directory-p dir)
      (user-error "The folder %s is not there any more" dir))
    (let ((default-directory dir))
      (unless (and (toko-agent--git "cat-file" "-e" (concat before "^{tree}"))
                   (toko-agent--git "cat-file" "-e" (concat after "^{tree}")))
        (user-error "Git does not have the snapshots of this run any more")))
    (with-current-buffer (get-buffer-create (format "*toko changes: %s*" title))
      (let ((inhibit-read-only t)
            (coding-system-for-read 'utf-8))
        (erase-buffer)
        (setq default-directory dir)
        (when (plist-get (toko-agent-answer-stats card) :shared)
          (insert "Another send ran in this project at the same time: the diff can include its changes.\n\n"))
        (call-process "git" nil t nil "diff" "--no-color" "--stat" before after)
        (insert "\n")
        (call-process "git" nil t nil "diff" "--no-color" before after))
      (toko-changes-mode)
      (setq-local toko-history--card card
                  header-line-format (toko-history--header-line
                                      title (format "%d %s" files (if (= files 1) "file" "files"))
                                      toko-changes--actions))
      (setq buffer-read-only t)
      (goto-char (point-min))
      (pop-to-buffer (current-buffer))
      (current-buffer))))

;; The faces of this file follow the state of toko, not the Emacs theme.
(toko--look-faces)

(provide 'toko-history)
;;; toko-history.el ends here
