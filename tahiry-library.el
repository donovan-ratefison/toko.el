;;; tahiry-library.el --- The library of the cards of tahiry  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; `tahiry-library' shows all cards in the buffer *tahiry library*, in a
;; side window at the right of the frame: the last updated first.  `s'
;; searches as you type (each word matches the start of a word of the
;; title, the body or the tags), `t' keeps the cards with one tag, RET
;; puts the card on the current board.

;;; Code:

(require 'cl-lib)
(require 'tabulated-list)
(require 'tahiry)

(defcustom tahiry-library-width 0.4
  "Width of the library side window, a fraction of the frame width."
  :type 'number
  :group 'tahiry)

(defvar-local tahiry-library--query ""
  "Search text of the library.")
(defvar-local tahiry-library--tag nil
  "Tag filter of the library, or nil.")
(defvar-local tahiry-library--archived nil
  "Non-nil when the library also shows the archived cards.")
(defvar-local tahiry-library--count 0
  "Number of cards that the library shows.")

(defface tahiry-library-match '((t :inherit match))
  "Face of the search matches in the Match column of the library."
  :group 'tahiry)

(defvar-keymap tahiry-library-mode-map
  :parent tabulated-list-mode-map
  "RET" #'tahiry-library-place
  "o" #'tahiry-library-edit
  "a" #'tahiry-library-archive
  "A" #'tahiry-library-toggle-archived
  "s" #'tahiry-library-search
  "/" #'tahiry-library-search
  "t" #'tahiry-library-filter-tag
  "c" #'tahiry-library-clear
  "g" #'tahiry-library-refresh)

(define-derived-mode tahiry-library-mode tabulated-list-mode "Library"
  "Major mode of the library of the cards of tahiry.

\\{tahiry-library-mode-map}"
  (setq tabulated-list-format [("Title" 28 t) ("Tags" 14 t)
                               ("Updated" 9 tahiry-library--newer :right-align t :pad-right 2)
                               ("Match" 0 nil)]
        tabulated-list-padding 1
        tabulated-list-use-header-line nil
        truncate-lines t)
  (setq header-line-format '(:eval (tahiry-library--header)))
  (tabulated-list-init-header))

(defun tahiry-library--header ()
  "Return the header line: the search, the tag filter, the count and the keys."
  (concat " "
          (if (string-empty-p tahiry-library--query)
              (propertize "All cards" 'face 'bold)
            (concat "Search: " (propertize tahiry-library--query 'face 'bold)))
          (if tahiry-library--tag (concat "   Tag: " (propertize tahiry-library--tag 'face 'bold)) "")
          (if tahiry-library--archived "   With archived" "")
          (propertize (format "   %d   s search  t tag  c clear  RET place  o edit  a archive"
                              tahiry-library--count)
                      'face 'shadow)))

(defun tahiry-library--snippet (s)
  "Return the FTS snippet S with its matches in a face, on one line."
  (when s
    (let ((s (replace-regexp-in-string "[ \t\n]+" " " s)))
      (replace-regexp-in-string "\1\\([^\2]*\\)\2"
                                (lambda (m) (propertize (match-string 1 m) 'face 'tahiry-library-match))
                                s t t))))

(defun tahiry-library--date (time)
  "Return TIME in short: the hour today, else the day, else the date."
  (format-time-string (cond ((equal (format-time-string "%F" time) (format-time-string "%F")) "%R")
                            ((equal (format-time-string "%Y" time) (format-time-string "%Y")) "%b %e")
                            (t "%F"))
                      time))

(defun tahiry-library--newer (a b)
  "Return non-nil when the entry A was updated before the entry B."
  (< (get-text-property 0 'tahiry-time (aref (cadr a) 2))
     (get-text-property 0 'tahiry-time (aref (cadr b) 2))))

(defun tahiry-library--entries ()
  "Return the entries of the library for its search and its tag filter."
  (mapcar (lambda (c)
            (let ((face (and (plist-get c :archived) 'shadow)))
              (list (plist-get c :id)
                    (vector (propertize (if (string-empty-p (plist-get c :title)) "(no title)"
                                          (plist-get c :title))
                                        'face face)
                            (string-join (tahiry-tags-list (plist-get c :tags)) " ")
                            (propertize (tahiry-library--date (plist-get c :updated))
                                        'tahiry-time (plist-get c :updated))
                            (or (tahiry-library--snippet (plist-get c :snippet)) "")))))
          (tahiry-search tahiry-library--query :tag tahiry-library--tag
                         :archived tahiry-library--archived)))

(defun tahiry-library-refresh ()
  "Read the cards again for the search and the tag filter."
  (interactive)
  (setq tabulated-list-entries (tahiry-library--entries)
        tahiry-library--count (length tabulated-list-entries))
  (tabulated-list-print t)
  (force-mode-line-update))

(defun tahiry-library--refresh-buffer ()
  "Refresh the library buffer when it is live.  In `tahiry-cards-changed-hook'."
  (when-let* ((buf (get-buffer "*tahiry library*")))
    (with-current-buffer buf
      (tahiry-library-refresh))))

(add-hook 'tahiry-cards-changed-hook #'tahiry-library--refresh-buffer)

;;;###autoload
(defun tahiry-library ()
  "Show the library of the cards in a side window and start a search."
  (interactive)
  (let ((buf (get-buffer-create "*tahiry library*")))
    (with-current-buffer buf
      (unless (derived-mode-p 'tahiry-library-mode)
        (tahiry-library-mode))
      (tahiry-library-refresh))
    (select-window (display-buffer-in-side-window
                    buf `((side . right) (slot . 0) (window-width . ,tahiry-library-width)
                          (preserve-size . (t . nil)))))
    buf))

(defun tahiry-library-search (text)
  "Show the cards that match TEXT.  Interactively, the list follows each key."
  (interactive
   (let ((lib (current-buffer)))
     (list (minibuffer-with-setup-hook
               (lambda ()
                 (add-hook 'after-change-functions
                           (lambda (&rest _)
                             (let ((text (minibuffer-contents-no-properties)))
                               (with-current-buffer lib
                                 (setq tahiry-library--query text)
                                 (tahiry-library-refresh))))
                           nil t))
             (read-string "Search cards: " tahiry-library--query)))))
  (setq tahiry-library--query (string-trim text))
  (tahiry-library-refresh))

(defun tahiry-library-filter-tag (tag)
  "Show only the cards with TAG.  An empty TAG shows all cards."
  (interactive (list (completing-read "Tag (empty for all): " (tahiry-all-tags) nil t)))
  (setq tahiry-library--tag (and (not (string-empty-p tag)) tag))
  (tahiry-library-refresh))

(defun tahiry-library-clear ()
  "Clear the search and the tag filter."
  (interactive)
  (setq tahiry-library--query ""
        tahiry-library--tag nil)
  (tahiry-library-refresh))

(defun tahiry-library-toggle-archived ()
  "Show or hide the archived cards."
  (interactive)
  (setq tahiry-library--archived (not tahiry-library--archived))
  (tahiry-library-refresh))

(defun tahiry-library--card ()
  "Return the card ID at point, or signal a `user-error'."
  (or (tabulated-list-get-id) (user-error "No card on this line")))

(defun tahiry-library-archive (card)
  "Archive CARD, or bring it back when it is archived."
  (interactive (list (tahiry-library--card)))
  (let ((archived (not (plist-get (tahiry-card card) :archived))))
    (tahiry-card-update card :archived archived)
    (message (if archived "Archived. A shows the archived cards." "Back from the archive."))
    (unless (and archived tahiry-library--archived)
      (forward-line 1))
    (tahiry-library-refresh)))

(defun tahiry-library--board-window ()
  "Return a window that shows the current board.  Show the board when necessary."
  (let ((board (or (tahiry--current-board)
                   (save-window-excursion (tahiry)))))
    (or (get-buffer-window board)
        (display-buffer board '((display-buffer-reuse-window display-buffer-use-some-window)
                                (inhibit-same-window . t))))))

(defun tahiry-library-place (card)
  "Put CARD at the center of the current board, or show it there."
  (interactive (list (tahiry-library--card)))
  (with-selected-window (tahiry-library--board-window)
    (tahiry-place-card card)))

(defun tahiry-library-edit (card)
  "Open the editor of CARD on the current board.
Put the card on the board first when it is not there."
  (interactive (list (tahiry-library--card)))
  (let ((win (tahiry-library--board-window)))
    (select-window win)
    (rary-text-edit (tahiry-place-card card))))

(provide 'tahiry-library)
;;; tahiry-library.el ends here
