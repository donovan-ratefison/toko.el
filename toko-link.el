;;; toko-link.el --- Links, bookmarks and project boards of toko  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; toko and the built-in features of Emacs:
;;
;; - The link type toko:ID opens a card on its board.  It works in the
;;   cards of a board (`rary-text-link-functions') and in Org
;;   (`org-store-link', `org-insert-link', `org-open-at-point').
;;   `toko-copy-link' puts the links of the selected cards in the kill
;;   ring.
;; - A board and a thread can be bookmarks (`bookmark-set',
;;   `bookmark-jump').
;; - `toko-project-board' opens the board whose agents run in the
;;   current project.  It is in the menu of `project-switch-project'.

;;; Code:

(require 'toko)

(defvar toko-thread--anchor)
(defvar toko-thread--root)
(defvar project-switch-commands)
(declare-function toko-thread--card-at "toko-thread" (&optional pos))
(declare-function toko-thread-mode "toko-thread" ())
(declare-function org-link-set-parameters "ol" (type &rest parameters))
(declare-function org-link-store-props "ol" (&rest plist))
(declare-function org-link-escape "ol" (link))
(declare-function bookmark-prop-get "bookmark" (bookmark-name-or-record prop))
(declare-function project-root "project" (project))
(declare-function project-name "project" (project))

;;; Open a card

;;;###autoload
(defun toko-open-card (card)
  "Show the card with the ID CARD on a board, and select it.
The board is the board of the stack that hides CARD, else the current
board when CARD is on it, else the last opened board of CARD.  A card
on no board goes to the current board, else to the last board.  From
a board, the board shows in the same window; else in another window."
  (unless (toko-card card)
    (user-error "No card with the ID %s" card))
  (let ((board (or (toko-stack-hidden-board card)
                   (and toko--board (member toko--board (toko-card-boards card)) toko--board)
                   (caar (toko--select "SELECT p.board FROM placements p JOIN boards b ON b.id = p.board
                                         WHERE p.card = ? ORDER BY b.opened DESC LIMIT 1"
                                       (list card)))
                   toko--board
                   (caar (toko-boards))
                   (toko-board-create "Inbox"))))
    (if toko--board
        (toko-switch-board board)
      (pop-to-buffer (toko-board-buffer board)))
    (with-current-buffer (toko-board-buffer board)
      (toko-place-card card))))

;;; Links

(defun toko-link--follow (target _node)
  "Open the card of TARGET when it is a toko: link, and return t.
Return nil for other links.  This is in `rary-text-link-functions'."
  (when (string-match "\\`toko:\\(.+\\)\\'" target)
    (toko-open-card (match-string 1 target))
    t))

(add-hook 'rary-text-link-functions #'toko-link--follow)

(defun toko-link--title (card)
  "Return the title of CARD, or \"(no title)\"."
  (let ((title (plist-get (toko-card card) :title)))
    (if (string-empty-p title) "(no title)" title)))

(defun toko-link--card ()
  "Return the card of this buffer for a link, or nil.
On a board, it is the card of the single selected node.  In a thread,
it is the card of the message at point."
  (cond (toko--board
         (when-let* ((sel (rary-selected-nodes))
                     ((null (cdr sel)))
                     (node (rary-node (car sel))))
           (toko--node-card node)))
        ((derived-mode-p 'toko-thread-mode)
         (ignore-error user-error (toko-thread--card-at)))))

;;;###autoload
(defun toko-link-org-store ()
  "Store an Org link to the card of this board or thread, and return t.
Return nil when there is no card: see `toko-link--card'."
  (when-let* ((card (toko-link--card)))
    (org-link-store-props :type "toko" :link (concat "toko:" card)
                          :description (toko-link--title card))
    t))

;;;###autoload
(with-eval-after-load 'ol
  (org-link-set-parameters
   "toko"
   :follow (lambda (id &optional _arg) (toko-open-card id))
   ;; Load toko only for a buffer of toko.
   :store (lambda (&rest _)
            (and (derived-mode-p '(toko-board-mode toko-thread-mode)) (toko-link-org-store)))
   :complete (lambda (&rest _) (concat "toko:" (toko-read-card "Card: ")))))

(defun toko-link-text (card &optional format)
  "Return a link to CARD in FORMAT, by default `toko-default-format'.
Org: [[toko:ID][TITLE]].  Markdown: [TITLE](toko:ID)."
  (let ((title (toko-link--title card)))
    (if (eq (or format toko-default-format) 'org)
        (progn
          (require 'ol)
          (format "[[%s][%s]]" (org-link-escape (concat "toko:" card))
                  (replace-regexp-in-string "\\]" ")" (replace-regexp-in-string "\\[" "(" title))))
      (format "[%s](toko:%s)" (replace-regexp-in-string "\\([][]\\)" "\\\\\\1" title) card))))

(defun toko-copy-link (nodes)
  "Put links to the cards of NODES in the kill ring, one per line.
The links have the format of `toko-default-format'.  Interactively,
NODES are the selected cards.  A link opens its card: see
`toko-open-card'."
  (interactive (list (toko--card-nodes)))
  (let ((cards (mapcar #'toko--node-card nodes)))
    (kill-new (mapconcat #'toko-link-text cards "\n"))
    (toko--tell (if (cdr cards)
                    (format "%d links copied" (length cards))
                  (format "Link copied: %s" (toko-link--title (car cards)))))))

;;; Bookmarks

(defun toko-link--board-record ()
  "Return the bookmark record of this board.
This is `bookmark-make-record-function' of a board."
  (let ((name (toko-board-name toko--board)))
    `(,name (board . ,toko--board) (board-name . ,name)
            (handler . toko-bookmark-board-jump))))

;;;###autoload
(defun toko-bookmark-board-jump (bookmark)
  "Make the board of BOOKMARK the current buffer, for `bookmark-jump'.
Find the board by its ID, else by its name."
  (let ((name (bookmark-prop-get bookmark 'board-name)))
    (set-buffer
     (toko-board-buffer
      (or (car (assoc (bookmark-prop-get bookmark 'board) (toko-boards)))
          (car (cl-find name (toko-boards) :key #'cadr :test #'equal))
          (user-error "No board %s" name))))))

(defun toko-link--thread-record ()
  "Return the bookmark record of this thread.
This is `bookmark-make-record-function' of a thread."
  `(,(concat "Thread: " (toko-link--title toko-thread--root))
    (card . ,toko-thread--anchor) (handler . toko-bookmark-thread-jump)))

;;;###autoload
(defun toko-bookmark-thread-jump (bookmark)
  "Make the thread of BOOKMARK the current buffer, for `bookmark-jump'."
  (set-buffer (save-window-excursion (toko-thread (bookmark-prop-get bookmark 'card)))))

(defun toko-link--board-bookmarks ()
  "Make this board a bookmark target."
  (setq-local bookmark-make-record-function #'toko-link--board-record))

(defun toko-link--thread-bookmarks ()
  "Make this thread a bookmark target."
  (setq-local bookmark-make-record-function #'toko-link--thread-record))

(add-hook 'toko-board-mode-hook #'toko-link--board-bookmarks)
(add-hook 'toko-thread-mode-hook #'toko-link--thread-bookmarks)

;;; Project board

;;;###autoload
(defun toko-project-board ()
  "Open the board whose agents run in the current project.
The agent directory of the board (`toko-set-board-directory') is the
root of the project.  With no such board, ask, then make a board with
the name of the project and this directory."
  (interactive)
  (let* ((project (project-current t))
         (root (file-name-as-directory (expand-file-name (project-root project))))
         (board (car (cl-find-if (lambda (row)
                                   (and (cadr row)
                                        (equal (file-name-as-directory (expand-file-name (cadr row)))
                                               root)))
                                 (toko--select "SELECT id, directory FROM boards")))))
    (if board
        (toko-open-board board)
      (let ((name (project-name project)))
        (when (y-or-n-p (format "No toko board for %s.  Make the board \"%s\" with this folder for the agents? "
                                (abbreviate-file-name root) name))
          (when (toko--select "SELECT 1 FROM boards WHERE name = ?" (list name))
            (let ((other (concat name " 2")))
              (setq name (string-trim (read-string (format-prompt "Name of the new board" other)
                                                   nil nil other)))
              (when (string-empty-p name)
                (user-error "A board needs a name"))
              (when (toko--select "SELECT 1 FROM boards WHERE name = ?" (list name))
                (user-error "A board named %s exists" name))))
          (with-current-buffer (toko-open-board (toko-board-create name))
            (toko-set-board-directory root)
            (toko--tell (format "Agents of this board run in %s" (abbreviate-file-name root)))))))))

;;;###autoload
(with-eval-after-load 'project
  (when (and (consp project-switch-commands)
             (not (assq 'toko-project-board project-switch-commands)))
    (setq project-switch-commands
          (append project-switch-commands '((toko-project-board "Toko board" ?t))))))

(provide 'toko-link)
;;; toko-link.el ends here
