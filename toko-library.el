;;; toko-library.el --- The library of the cards of toko  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; `toko-library' shows all cards in the buffer *toko library*, in a
;; side window at the right of the frame: the last updated first.  `s'
;; searches as you type (each word matches the start of a word of the
;; title, the body or the tags), `t' keeps the cards with one tag, RET
;; puts the card on the current board.

;;; Code:

(require 'cl-lib)
(require 'tabulated-list)
(require 'toko)
(require 'toko-stack)

(defcustom toko-library-width 0.4
  "Width of the library side window, a fraction of the frame width."
  :type 'number
  :group 'toko)

(defvar-local toko-library--query ""
  "Search text of the library.")
(defvar-local toko-library--tag nil
  "Tag filter of the library, or nil.")
(defvar-local toko-library--archived nil
  "Non-nil when the library also shows the archived cards.")
(defvar-local toko-library--count 0
  "Number of cards that the library shows.")

(defface toko-library-match '((t :inherit match))
  "Face of the search matches in the Match column of the library."
  :group 'toko)

(defvar-keymap toko-library-mode-map
  :parent tabulated-list-mode-map
  "RET" #'toko-library-place
  "o" #'toko-library-edit
  "a" #'toko-library-archive
  "A" #'toko-library-toggle-archived
  "s" #'toko-library-search
  "/" #'toko-library-search
  "t" #'toko-library-filter-tag
  "c" #'toko-library-clear
  "h" #'toko-history
  "g" #'toko-library-refresh)

(define-derived-mode toko-library-mode tabulated-list-mode "Library"
  "Major mode of the library of the cards of toko.

\\{toko-library-mode-map}"
  (setq tabulated-list-format [("Title" 28 t) ("Tags" 14 t)
                               ("Updated" 9 toko-library--newer :right-align t :pad-right 2)
                               ("Match" 0 nil)]
        tabulated-list-padding 1
        tabulated-list-use-header-line nil
        truncate-lines t)
  (setq header-line-format '(:eval (toko-library--header)))
  (tabulated-list-init-header))

(defun toko-library--header ()
  "Return the header line: the search, the tag filter, the count and the keys."
  (concat " "
          (if (string-empty-p toko-library--query)
              (propertize "All cards" 'face 'bold)
            (concat "Search: " (propertize toko-library--query 'face 'bold)))
          (if toko-library--tag (concat "   Tag: " (propertize toko-library--tag 'face 'bold)) "")
          (if toko-library--archived "   With archived" "")
          (propertize (format "   %d   s search  t tag  c clear  RET place  o edit  a archive"
                              toko-library--count)
                      'face 'shadow)))

(defun toko-library--snippet (s)
  "Return the FTS snippet S with its matches in a face, on one line."
  (when s
    (let ((s (replace-regexp-in-string "[ \t\n]+" " " s)))
      (replace-regexp-in-string "\1\\([^\2]*\\)\2"
                                (lambda (m) (propertize (match-string 1 m) 'face 'toko-library-match))
                                s t t))))

(defun toko-library--date (time)
  "Return TIME in short: the hour today, else the day, else the date."
  (format-time-string (cond ((equal (format-time-string "%F" time) (format-time-string "%F")) "%R")
                            ((equal (format-time-string "%Y" time) (format-time-string "%Y")) "%b %e")
                            (t "%F"))
                      time))

(defun toko-library--newer (a b)
  "Return non-nil when the entry A was updated before the entry B."
  (< (get-text-property 0 'toko-time (aref (cadr a) 2))
     (get-text-property 0 'toko-time (aref (cadr b) 2))))

(defun toko-library--entries ()
  "Return the entries of the library for its search and its tag filter.
A card that a stack hides has \"In stack\" and the name of its board
at the start of the Match column."
  (let ((hidden (toko-stack-hidden-cards)))
    (mapcar (lambda (c)
              (let ((face (and (plist-get c :archived) 'shadow))
                    (board (gethash (plist-get c :id) hidden)))
                (list (plist-get c :id)
                      (vector (propertize (if (string-empty-p (plist-get c :title)) "(no title)"
                                            (plist-get c :title))
                                          'face face)
                              (string-join (toko-tags-list (plist-get c :tags)) " ")
                              (propertize (toko-library--date (plist-get c :updated))
                                          'toko-time (plist-get c :updated))
                              (concat (if board
                                          (concat (propertize "In stack" 'face 'bold) " "
                                                  (propertize board 'face 'shadow) "  ")
                                        "")
                                      (or (toko-library--snippet (plist-get c :snippet)) ""))))))
            (toko-search toko-library--query :tag toko-library--tag
                         :archived toko-library--archived))))

(defun toko-library-refresh ()
  "Read the cards again for the search and the tag filter."
  (interactive)
  (setq tabulated-list-entries (toko-library--entries)
        toko-library--count (length tabulated-list-entries))
  (tabulated-list-print t)
  (force-mode-line-update))

(defun toko-library--refresh-buffer ()
  "Refresh the library buffer when it is live.  In `toko-cards-changed-hook'."
  (when-let* ((buf (get-buffer "*toko library*")))
    (with-current-buffer buf
      (toko-library-refresh))))

(add-hook 'toko-cards-changed-hook #'toko-library--refresh-buffer)

;;;###autoload
(defun toko-library ()
  "Show the library of the cards in a side window and start a search."
  (interactive)
  (let ((buf (get-buffer-create "*toko library*")))
    (with-current-buffer buf
      (unless (derived-mode-p 'toko-library-mode)
        (toko-library-mode))
      (toko-library-refresh))
    (select-window (display-buffer-in-side-window
                    buf `((side . right) (slot . 0) (window-width . ,toko-library-width)
                          (preserve-size . (t . nil)))))
    buf))

(defun toko-library-search (text)
  "Show the cards that match TEXT.  Interactively, the list follows each key."
  (interactive
   (let ((lib (current-buffer)))
     (list (minibuffer-with-setup-hook
               (lambda ()
                 (add-hook 'after-change-functions
                           (lambda (&rest _)
                             (let ((text (minibuffer-contents-no-properties)))
                               (with-current-buffer lib
                                 (setq toko-library--query text)
                                 (toko-library-refresh))))
                           nil t))
             (read-string "Search cards: " toko-library--query)))))
  (setq toko-library--query (string-trim text))
  (toko-library-refresh))

(defun toko-library-filter-tag (tag)
  "Show only the cards with TAG.  An empty TAG shows all cards."
  (interactive (list (completing-read "Tag (empty for all): " (toko-tag-completions) nil t)))
  (setq toko-library--tag (and (not (string-empty-p tag)) tag))
  (toko-library-refresh))

(defun toko-library-clear ()
  "Clear the search and the tag filter."
  (interactive)
  (setq toko-library--query ""
        toko-library--tag nil)
  (toko-library-refresh))

(defun toko-library-toggle-archived ()
  "Show or hide the archived cards."
  (interactive)
  (setq toko-library--archived (not toko-library--archived))
  (toko-library-refresh))

(defun toko-library--card ()
  "Return the card ID at point, or signal a `user-error'."
  (or (tabulated-list-get-id) (user-error "No card on this line")))

(defun toko-library-archive (card)
  "Archive CARD, or bring it back when it is archived.
The open boards hide or show its node, at its place."
  (interactive (list (toko-library--card)))
  (let ((archived (not (plist-get (toko-card card) :archived)))
        ;; The boards show the change; it is not an undo step of a board.
        (rary-inhibit-undo t))
    (if archived (toko-stack--archive (list card)) (toko-stack--unarchive (list card)))
    (message (if archived "Archived. A shows the archived cards." "Back from the archive."))
    (unless (and archived toko-library--archived)
      (forward-line 1))
    (toko-library-refresh)))

(defun toko-library--board-window ()
  "Return a window that shows the current board.  Show the board when necessary."
  (let ((board (or (toko--current-board)
                   (save-window-excursion (toko)))))
    (or (get-buffer-window board)
        (display-buffer board '((display-buffer-reuse-window display-buffer-use-some-window)
                                (inhibit-same-window . t))))))

(defun toko-library--select-board (card)
  "Select a window that shows the board of CARD and return it.
The board is the board of the stack that hides CARD, else the current
board."
  (let ((win (toko-library--board-window))
        (board (toko-stack-hidden-board card)))
    (select-window win)
    (when board
      (switch-to-buffer (toko-board-buffer board)))
    win))

(defun toko-library-place (card)
  "Put CARD at the center of the current board, or show it there.
A card that a stack hides shows on the board of the stack: the board
centers on the stack and the editor of the card opens."
  (interactive (list (toko-library--card)))
  (save-selected-window
    (toko-library--select-board card)
    (toko-place-card card)))

(defun toko-library-edit (card)
  "Open the editor of CARD on the current board.
Put the card on the board first when it is not there."
  (interactive (list (toko-library--card)))
  (toko-library--select-board card)
  ;; A stack hides the card: `toko-place-card' opens its editor in
  ;; another buffer.  So ask the board first.
  (let* ((hidden (toko-stack-hiding card))
         (id (toko-place-card card)))
    (unless hidden
      (rary-text-edit id))))

(provide 'toko-library)
;;; toko-library.el ends here
