;;; toko-history.el --- The history of a card: view, compare, restore  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; `toko-history' lists the versions of the body of a card, the newest
;; first, like the revision history of the Toko app.  `v' shows a
;; version, `=' shows its diff against the current text, `e' starts an
;; ediff session, `m' marks a version to compare it with another one,
;; and `r' restores a version.  A restore keeps the current text in the
;; history, so nothing is lost.

;;; Code:

(require 'cl-lib)
(require 'tabulated-list)
(require 'diff)
(require 'toko)
(require 'toko-capture)

(declare-function markdown-mode "markdown-mode" ())
(declare-function toko-library--card "toko-library" ())
(declare-function ediff-setup-windows-plain "ediff-wind" (a b c control))
(defvar ediff-window-setup-function)

(defvar-local toko-history--card nil "ID of the card of this history buffer.")
(defvar-local toko-history--versions nil
  "Versions of the card of this buffer, the newest first.
A version is a plist (:body BODY :time TIME :date DATE).  TIME is the
time of its save (a float), or nil when the history lost it.")
(defvar-local toko-history--mark nil "The marked version, or nil.")

(defvar-keymap toko-history-mode-map
  :parent tabulated-list-mode-map
  "RET" #'toko-history-view
  "v" #'toko-history-view
  "=" #'toko-history-diff
  "e" #'toko-history-ediff
  "m" #'toko-history-mark
  "r" #'toko-history-restore
  "g" #'toko-history-refresh)

(define-derived-mode toko-history-mode tabulated-list-mode "History"
  "Major mode of the history of a card of toko.

\\{toko-history-mode-map}"
  (setq tabulated-list-format [("Version" 8 nil) ("Saved" 17 nil)
                               ("Size" 6 nil :right-align t :pad-right 2)
                               ("Change" 10 nil) ("First line" 0 nil)]
        tabulated-list-padding 2
        tabulated-list-use-header-line nil
        truncate-lines t)
  (tabulated-list-init-header))

;;; Versions

(defun toko-history--date (time)
  "Return TIME as \"YYYY-MM-DD HH:MM\"."
  (format-time-string "%Y-%m-%d %H:%M" time))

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

(defun toko-history--label (n)
  "Return the label of the version at position N: \"current\", \"-1\"..."
  (if (= n 0) "current" (format "-%d" n)))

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
        (b (toko-history--lines new))
        first)
    (while (and a b (equal (car a) (car b)))
      (pop a) (pop b))
    (setq first (or (car a) (car b))
          a (reverse a)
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
        (list (- (length b) same) (- (length a) same) first)))))

(defun toko-history--entries ()
  "Return the `tabulated-list-entries' of the versions of this buffer."
  (cl-loop for v in toko-history--versions
           for n from 0
           for newer = nil then (plist-get (nth (1- n) toko-history--versions) :body)
           for change = (and newer (toko-history-changes (plist-get v :body) newer))
           for line = (or (if change (nth 2 change)
                            (cl-find-if-not #'string-blank-p
                                            (toko-history--lines (plist-get v :body))))
                          "")
           collect (list v (vector (toko-history--label n)
                                   (plist-get v :date)
                                   (number-to-string (length (plist-get v :body)))
                                   (if change (format "+%d -%d" (car change) (cadr change)) "")
                                   (truncate-string-to-width (string-trim line) 60 nil nil t)))))

;;; The buffer

(defun toko-history--title ()
  "Return the title of the card of this buffer."
  (let ((title (plist-get (toko-card toko-history--card) :title)))
    (if (string-empty-p title) "(no title)" title)))

(defun toko-history--header ()
  "Return the header line: the title of the card and the buttons."
  (concat " " (propertize (toko-history--title) 'face 'bold) "   "
          (mapconcat (lambda (b) (apply #'toko-capture--button b))
                     '(("View" toko-history-view "View the version at point (RET, v)")
                       ("Diff" toko-history-diff "Diff against the current text or the mark (=)")
                       ("Ediff" toko-history-ediff "Ediff against the current text or the mark (e)")
                       ("Mark" toko-history-mark "Mark the version at point to compare it (m)")
                       ("Restore" toko-history-restore "Restore the version at point (r)")
                       ("Refresh" toko-history-refresh "Read the history again (g)")
                       ("Quit" quit-window "Quit the window (q)"))
                     " ")))

(defun toko-history-refresh ()
  "Read the versions of the card of this buffer again."
  (interactive)
  (setq toko-history--versions (toko-history-versions toko-history--card)
        tabulated-list-entries (toko-history--entries)
        header-line-format (toko-history--header))
  ;; The mark is the equal version of the new list, or nil.
  (setq toko-history--mark (car (member toko-history--mark toko-history--versions)))
  (tabulated-list-print t)
  (when toko-history--mark
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when (equal (tabulated-list-get-id) toko-history--mark)
          (tabulated-list-put-tag "*"))
        (forward-line 1)))))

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
CARD is a card ID or the node of a card.  Interactively, use the card at
point in the library, else the selected card of the board."
  (interactive (list (if (derived-mode-p 'toko-library-mode)
                         (toko-library--card)
                       (toko--selected-card))))
  (let* ((card (if (stringp card) card (toko--node-card card)))
         (_ (unless (toko-card card) (error "Unknown card: %s" card)))
         (buf (or (cl-find-if (lambda (b) (equal (buffer-local-value 'toko-history--card b) card))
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
  (or (tabulated-list-get-id) (user-error "No version on this line")))

(defun toko-history--name (version)
  "Return \"TITLE, DATE\" for VERSION, or \"TITLE, current\"."
  (format "%s, %s" (toko-history--title)
          (if (equal version (car toko-history--versions)) "current" (plist-get version :date))))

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

;;; Commands

(defun toko-history-view ()
  "Show the version at point in a read-only buffer.  `q' kills it."
  (interactive)
  (let* ((v (toko-history--version))
         (buf (toko-history--text-buffer (format "*toko %s*" (toko-history--name v))
                                         (plist-get v :body))))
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

(defun toko-history-diff ()
  "Show the diff of the version at point against the current text.
With a mark, compare the marked version and the version at point.
Return the diff buffer."
  (interactive)
  (pcase-let* ((`(,old ,new) (toko-history--pair))
               (labels (list (toko-history--name old) (toko-history--name new)))
               (buf (get-buffer-create (format "*toko diff: %s*" (toko-history--title))))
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
          (diff-mode)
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

(provide 'toko-history)
;;; toko-history.el ends here
