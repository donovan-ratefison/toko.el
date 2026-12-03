;;; toko-library.el --- The library of the cards of toko  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; `toko-library' (`/' or `s' on a board) shows all cards in a panel on
;; the board: the last updated first.  The search field searches as you
;; type (each word matches the start of a word of the title, the body or
;; the tags).  The filters tag:NAME, board:NAME, after:YYYY-MM-DD and
;; before:YYYY-MM-DD in the search text limit the rows
;; (`toko-library--parse').  A row shows the title, the tags and an excerpt with the
;; match, and the date of the last change.  A click on a row, or `RET',
;; puts the card on the board, or goes to it when the board has it.
;; The buttons act on the selected row: History, Edit, Delete (for
;; good, after a question) and Archive.

;;; Code:

(require 'cl-lib)
(require 'toko)
(require 'toko-stack)
(require 'rary-panel)

(declare-function toko-history "toko-history" (card))

(defvar-local toko-library--query ""
  "In a board buffer, the search text of the library panel.")
(defvar-local toko-library--tag nil
  "In a board buffer, the tag filter of the library panel, or nil.")
(defvar-local toko-library--archived nil
  "In a board buffer, non-nil when the library also shows the archived cards.")
(defvar-local toko-library--card nil
  "In a board buffer, the card of the selected row of the library panel, or nil.")
(defvar-local toko-library--shown nil
  "In a board buffer, non-nil while the library panel shows.")

(defun toko-library--date (time)
  "Return TIME in short: the hour today, else the day, else the date."
  (let ((system-time-locale "C"))
    (format-time-string (cond ((equal (format-time-string "%F" time) (format-time-string "%F")) "%R")
                              ((equal (format-time-string "%Y" time) (format-time-string "%Y")) "%b %-e")
                              (t "%F"))
                        time)))

(defun toko-library--parse (text)
  "Return the search TEXT as a plist of words and filters.
:text has the words for the full text search.  :tags has the NAME of
each `tag:NAME'.  :board is the ID of the board of `board:NAME': the
board with that name, else the first board whose name starts with it,
without case.  :after and :before are the times of `after:YYYY-MM-DD'
and `before:YYYY-MM-DD' (the start of the day).  :hint is a message for
a bad date or an unknown board.  A value in double quotes can have
spaces.  The keys have no case.  A key with no value does nothing."
  (let ((pos 0) words tags board after before hint)
    (while (string-match "\\([[:alpha:]]+\\):\\(\"[^\"]*\"?\\|[^[:space:]]*\\)\\|[^[:space:]]+" text pos)
      (setq pos (match-end 0))
      ;; `string-trim' changes the match data: it comes last.
      (let* ((word (match-string 0 text))
             (key (and (match-beginning 1) (downcase (match-string 1 text))))
             (value (and key (string-trim (match-string 2 text) "\"" "\""))))
        (cond ((not (member key '("tag" "board" "after" "before"))) (push word words))
              ((string-empty-p value))
              ((equal key "tag") (push value tags))
              ((equal key "board")
               (let ((boards (toko-boards)))
                 (setq board (car (or (cl-find value boards :key #'cadr :test #'string-equal-ignore-case)
                                      (cl-find value boards :key #'cadr
                                               :test (lambda (v name) (string-prefix-p v name t))))))
                 (unless board
                   (setq hint (format "No board named %s" value)))))
              (t (let ((time (ignore-errors
                               (encode-time (append '(0 0 0) (nthcdr 3 (parse-time-string value)))))))
                   ;; 2026-02-30 gives March 2: a bad date.
                   (if (not (equal (and time (format-time-string "%F" time)) value))
                       (setq hint (format "Bad date %s: use YYYY-MM-DD" value))
                     (if (equal key "after")
                         (setq after (float-time time))
                       (setq before (float-time time)))))))))
    (list :text (string-join (nreverse words) " ") :tags (nreverse tags)
          :board board :after after :before before :hint hint)))

(defun toko-library--rows (search)
  "Return the choice rows of the library panel for SEARCH and the filters.
SEARCH is a plist of `toko-library--parse'.  The detail is the stack,
Archived, the format, the tags and the excerpt."
  (let ((hidden (toko-stack-hidden-cards)))
    (mapcar (lambda (c)
              (let* ((id (plist-get c :id))
                     (board (gethash id hidden))
                     (tags (mapconcat (lambda (tag) (concat "#" tag)) (toko-tags-list (plist-get c :tags)) " ")))
                (list :value id
                      :title (if (string-empty-p (plist-get c :title)) "(no title)" (plist-get c :title))
                      :icon (and (plist-get c :archived) (toko--icon "archive"))
                      :detail (string-join
                               (cl-remove-if #'string-empty-p
                                             (list (if board (concat "In stack " board) "")
                                                   (if (plist-get c :archived) "Archived" "")
                                                   (if (eq (plist-get c :format) 'markdown) "MD" "Org")
                                                   tags (toko-excerpt c)))
                               " · ")
                      :badge (toko-library--date (plist-get c :updated)))))
            (unless (plist-get search :hint)
              (toko-search (plist-get search :text)
                           :tag (append (plist-get search :tags) (ensure-list toko-library--tag))
                           :board (plist-get search :board) :after (plist-get search :after)
                           :before (plist-get search :before) :archived toko-library--archived)))))

(defun toko-library--spec ()
  "Return the panel spec of the library of this board.
The selected row is `toko-library--card' when it is still a row, else
the first row."
  (let* ((search (toko-library--parse toko-library--query))
         (rows (toko-library--rows search))
         (card (if (cl-find toko-library--card rows :key (lambda (r) (plist-get r :value)) :test #'equal)
                   toko-library--card
                 (plist-get (car rows) :value)))
         (n (length rows))
         (archived (and card (plist-get (toko-card card) :archived))))
    (setq toko-library--card card)
    (list :title "Library"
          :subtitle "Search all cards. A click or RET puts a card on this board."
          :icon (toko--icon "list")
          :width 680
          :focus 'search
          :sections
          `((:items ((:type field :key search :prompt "Search cards" :value ,toko-library--query
                      :placeholder "Search titles, text and tags" :submit t)
                     ,@(and (string-empty-p toko-library--query)
                            '((:type text :face dim :text "Filters: tag:  board:  after:2026-11-01  before:")))
                     (:type toggle :key archived :label "Show archived cards" :value ,toko-library--archived)
                     ,@(and toko-library--tag
                            `((:type chips :key tag :value ,toko-library--tag
                               :options ((:value ,toko-library--tag :label ,(concat "#" toko-library--tag))
                                         (:value all :label "All tags")))))))
            (:label ,(cond ((zerop n) nil)
                           ((string-empty-p toko-library--query)
                            (concat (toko--count n "card") " · Last updated first"))
                           (t (toko--count n "match" "matches")))
             :items (,(if rows
                          `(:type choice :key card :radio nil :value ,card :rows ,rows)
                        `(:type text :face dim
                          :text ,(cond ((plist-get search :hint))
                                       ((string-empty-p toko-library--query) "No card yet.")
                                       (t "No card matches. Try other words, or show the archived cards.")))))))
          :buttons `((:key history :label "History")
                     (:key edit :label "Edit")
                     (:key delete :label "Delete...")
                     (:key archive :label ,(if archived "Restore" "Archive"))
                     (:key place :label ,(if (and card (or (toko--card-node card) (toko-stack-hiding card)))
                                                  "Show" "Place")
                      :hint "RET" :primary t)))))

(defun toko-library--callback (action values)
  "Answer the ACTION of the library panel with its VALUES.
A new search text, the archived switch and the tag chips filter the
rows.  A click on a row places its card; the arrow keys only select."
  (let ((card (alist-get 'card values)))
    (unless (eq action 'change)
      (setq toko-library--shown nil))
    (pcase action
      ('change
       (let ((search (string-trim (or (alist-get 'search values) ""))))
         (cond ((not (equal search toko-library--query))
                (setq toko-library--query search
                      toko-library--card nil))
               ((not (eq (alist-get 'archived values) toko-library--archived))
                (setq toko-library--archived (alist-get 'archived values)))
               ((eq (alist-get 'tag values) 'all)
                (setq toko-library--tag nil))
               (t (setq toko-library--card card)
                  (when (mouse-event-p last-input-event)
                    (setq toko-library--shown nil)
                    (rary-hide-panel)
                    (toko-library-place card))))
         (when toko-library--shown
           (rary-panel-update (toko-library--spec)))))
      ('cancel nil)
      (_ (unless card
           (user-error "No card"))
         (pcase action
           ('place (toko-library-place card))
           ('edit (toko-library-edit card))
           ('history (toko-history card))
           ('delete (toko-delete-cards (list card) t)
                    (toko-library--show))
           ('archive (toko-library-archive card)
                     (setq toko-library--card card)
                     (toko-library--show)))))))

(defun toko-library--show ()
  "Show the library panel on this board."
  (setq toko-library--shown t)
  (rary-show-panel (toko-library--spec) #'toko-library--callback))

(defun toko-library--refresh ()
  "Show the new rows in the library panels that show.
This is in `toko-cards-changed-hook'."
  (dolist (buf (toko--boards))
    (with-current-buffer buf
      (when (and toko-library--shown (rary-panel))
        (rary-panel-update (toko-library--spec))))))

(add-hook 'toko-cards-changed-hook #'toko-library--refresh)

(defun toko-library--board-window ()
  "Return a window that shows the current board.  Show the board when necessary."
  (let ((board (or (toko--current-board)
                   (save-window-excursion (toko)))))
    (or (get-buffer-window board)
        (display-buffer board '((display-buffer-reuse-window display-buffer-use-some-window)
                                (inhibit-same-window . t))))))

;;;###autoload
(defun toko-library (&optional tag)
  "Show the library panel on the current board and return the board buffer.
The search starts empty.  TAG non-nil shows only the cards with TAG.
Without a board in the selected window, show the last used board, or
the board of `toko'."
  (interactive)
  (select-window (toko-library--board-window))
  (setq toko-library--query ""
        toko-library--tag tag
        toko-library--card nil)
  (toko-library--show)
  (current-buffer))

(defun toko-library-search (text)
  "Show the cards that match TEXT in the library panel of this board."
  (setq toko-library--query (string-trim text)
        toko-library--card nil)
  (toko-library--show))

(defun toko-library-filter-tag (tag)
  "Show the library panel with only the cards with TAG.
An empty TAG shows all cards."
  (interactive (list (completing-read "Tag (empty for all): " (toko-tag-completions) nil t)))
  (toko-library (and (not (string-empty-p tag)) tag)))

(defun toko-library-archive (card)
  "Archive CARD, or bring it back when it is archived.
The open boards hide or show its node, at its place."
  (let ((archived (not (plist-get (toko-card card) :archived)))
        ;; The boards show the change; it is not an undo step of a board.
        (rary-inhibit-undo t))
    ;; The placements go to the database first: a restore reads them.
    (dolist (buf (toko--boards))
      (with-current-buffer buf (toko-flush)))
    ;; Out of a board buffer: `toko--archive-sync' then shows the change
    ;; on all boards, also on the board of the library panel.
    (with-temp-buffer
      (if archived (toko-stack--archive (list card)) (toko-stack--unarchive (list card))))
    ;; The stacks show their new count (`toko-stack--sync').
    (run-hooks 'toko-cards-changed-hook)
    (message (if archived "Archived. Show archived cards brings it back." "Back from the archive."))))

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
  (toko-library--select-board card)
  (toko-place-card card))

(defun toko-library-edit (card)
  "Open the editor of CARD on the current board.
Put the card on the board first when it is not there."
  (toko-library--select-board card)
  ;; A stack hides the card: `toko-place-card' opens its editor in
  ;; another buffer.  So ask the board first.  An archived member of a
  ;; stack comes back in its stack.
  (let* ((hidden (toko-stack-hidden-board card))
         (id (toko-place-card card)))
    (unless hidden
      (rary-text-edit id))))

(provide 'toko-library)
;;; toko-library.el ends here
