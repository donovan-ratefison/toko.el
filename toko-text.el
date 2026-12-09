;;; toko-text.el --- The board as text  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; A board is an image: isearch, occur, avy, ispell, imenu and screen
;; readers cannot read its cards.  `toko-board-text' (`x' on a board)
;; shows the board as a read-only Org outline in a second buffer: one
;; heading per node, in reading order.  The outline follows the board:
;; a change of the board refreshes it, and a selection on the board
;; moves its point.  `RET' selects the card of a heading on the board.

;;; Code:

(require 'toko)
(require 'toko-stack)
(require 'text-property-search)

(declare-function org-link-make-string "ol" (link &optional description))

(defvar-local toko-text--buffer nil
  "In a board buffer, its text buffer, or nil.")

(defvar-local toko-text--board nil
  "In a text buffer, its board buffer.")

(defvar toko-text--timer nil
  "Idle timer of the next `toko-text--refresh-all', or nil.")

;;; The outline

(defun toko-text--title (title text &optional image)
  "Return the heading of a node with TITLE, TEXT and the file IMAGE.
It is TITLE, else the file name of IMAGE, else the first line of TEXT."
  (cond ((not (string-empty-p (or title ""))) title)
        (image (file-name-nondirectory image))
        ((car (split-string (or text "") "\n" t "[ \t]+")))
        (t "(no title)")))

(defun toko-text--entry (level id title &optional tags text links)
  "Return the Org heading of LEVEL for the node ID, with its body.
TITLE is the heading, TAGS a tag string \":a:b:\", TEXT the body and
LINKS the text of the Links line.  The body lines start with two
spaces per level.  All the text has the property `toko-text-id'."
  (let ((indent (make-string (* 2 level) ?\s))
        (tags (mapcar (lambda (tag) (replace-regexp-in-string "[^[:alnum:]_@#%]" "_" tag))
                      (toko-tags-list tags))))
    (propertize
     (concat (make-string level ?*) " " title
             (and tags (concat " :" (string-join tags ":") ":"))
             "\n"
             (unless (string-blank-p (or text ""))
               (concat (replace-regexp-in-string "^" indent (string-trim-right text)) "\n"))
             (unless (string-empty-p (or links ""))
               (concat indent "Links: " links "\n")))
     'toko-text-id id)))

(defun toko-text--links (id)
  "Return the links of the edges that leave the node ID, or \"\".
A card target is an Org link toko:CARD, with the edge label after the title."
  (mapconcat (lambda (e)
               (let* ((to (rary-node (rary-edge-to e)))
                      (title (toko-text--title (rary-node-title to) (rary-node-text to)
                                               (rary-node-image to)))
                      (label (rary-edge-label e))
                      (desc (if (string-empty-p (or label "")) title (format "%s (%s)" title label))))
                 (if-let* ((card (toko--node-card to)))
                     (org-link-make-string (concat "toko:" card) desc)
                   desc)))
             (cl-remove-if-not (lambda (e) (equal (rary-edge-from e) id)) (rary-node-edges id))
             ", "))

(defun toko-text--outline ()
  "Return the current board as Org text: a title line, then one heading per node.
A stack has its hidden cards as level 2 headings, with the stack node
ID and the property `toko-text-card'."
  (let ((count 0) parts)
    (dolist (node (rary--reading-order (rary-nodes)))
      (let* ((id (rary-node-id node))
             (data (rary-node-data node))
             (stack (plist-get data :toko-stack)))
        (cond ((plist-get data :card)
               (cl-incf count)
               (push (toko-text--entry 1 id (toko-text--title (rary-node-title node) (rary-node-text node))
                                       (plist-get data :tags) (rary-node-text node)
                                       (toko-text--links id))
                     parts))
              (stack
               (push (toko-text--entry 1 id (concat "Stack: " (rary-node-title node))) parts)
               (dolist (card (toko-stack-members stack))
                 ;; The shown card of the stack has its own heading.
                 (unless (toko--card-node card)
                   (cl-incf count)
                   (let ((row (toko-card card)))
                     (push (propertize (toko-text--entry 2 id (toko-text--title (plist-get row :title)
                                                                                (plist-get row :body))
                                                         (plist-get row :tags) (plist-get row :body))
                                       'toko-text-card card)
                           parts)))))
              (t (push (toko-text--entry 1 id (toko-text--title (rary-node-title node) nil
                                                                (rary-node-image node)))
                       parts)))))
    (apply #'concat (format "#+title: %s (%s)\n" (toko-board-name toko--board) (toko--count count "card"))
           (nreverse parts))))

;;; The text buffer

(defun toko-text--goto (id)
  "Move point to the heading of the node ID and return point, or return nil.
The IDs compare with `equal': a click on the board gives a new string."
  (when-let* ((match (and id (save-excursion
                               (goto-char (point-min))
                               (text-property-search-forward 'toko-text-id id t)))))
    (goto-char (prop-match-beginning match))))

(defun toko-text--id ()
  "Return the node ID of the heading at point, or signal a `user-error'."
  (or (get-text-property (point) 'toko-text-id)
      (get-text-property (max (point-min) (1- (point))) 'toko-text-id)
      (user-error "No card at point")))

(defun toko-text--board-buffer ()
  "Return the live board buffer of this text buffer, or signal a `user-error'."
  (if (buffer-live-p toko-text--board) toko-text--board (user-error "The board is closed")))

(defun toko-text-refresh ()
  "Show the current state of the board in this text buffer.
Point stays on the heading of the same node, else on the same line."
  (interactive)
  (let* ((win (get-buffer-window nil t))
         (_ (when win (goto-char (window-point win))))
         (id (get-text-property (point) 'toko-text-id))
         (line (line-number-at-pos))
         (text (with-current-buffer (toko-text--board-buffer) (toko-text--outline)))
         (inhibit-read-only t))
    (erase-buffer)
    (insert text)
    (unless (toko-text--goto id)
      (goto-char (point-min))
      (forward-line (1- line)))
    (when win (set-window-point win (point)))))

(defun toko-text-select ()
  "Select the card of the heading at point on its board, and show the board."
  (interactive)
  (let ((id (toko-text--id)))
    (pop-to-buffer (toko-text--board-buffer))
    (unless (rary-node id)
      (user-error "The card is not on the board any more"))
    (rary-select (list id))
    (rary-reveal-node id)))

(defun toko-text-edit ()
  "Open the editor of the card of the heading at point."
  (interactive)
  (let ((card (get-text-property (point) 'toko-text-card)))
    (toko-text-select)
    (if card
        (toko-stack--open-card (toko-stack--id (car (rary-selected-nodes))) card)
      (rary-activate))))

(defun toko-text-board ()
  "Go to the board of this text buffer."
  (interactive)
  (pop-to-buffer (toko-text--board-buffer)))

(defvar-keymap toko-text-mode-map
  "RET" #'toko-text-select
  "o" #'toko-text-edit
  "g" #'toko-text-refresh
  "x" #'toko-text-board
  "q" #'quit-window)

(define-derived-mode toko-text-mode org-mode "Toko text"
  "Major mode of a board as text: a read-only Org outline of its cards.
Each node of the board is a heading, in reading order.  isearch,
occur, imenu, ispell and screen readers read the cards.

\\{toko-text-mode-map}"
  (setq-local org-startup-folded nil)
  (setq buffer-read-only t
        buffer-undo-list t
        header-line-format
        (substitute-command-keys
         "\\<toko-text-mode-map> \\[toko-text-select] select  \\[toko-text-edit] edit  \
\\[toko-text-refresh] refresh  \\[toko-text-board] board  \\[quit-window] close")))

;;;###autoload
(defun toko-board-text ()
  "Show this board as a read-only Org outline in another window.
Point goes to the heading of the selected card, else to the first
heading.  The outline follows the changes of the board."
  (interactive)
  (unless toko--board
    (user-error "Not on a board"))
  (let ((board (current-buffer))
        (selected (car (rary-selected-nodes))))
    (unless (buffer-live-p toko-text--buffer)
      (setq toko-text--buffer (generate-new-buffer (format "*toko text: %s*" (toko-board-name toko--board))))
      (with-current-buffer toko-text--buffer
        (toko-text-mode)
        (setq toko-text--board board)))
    (add-hook 'kill-buffer-hook #'toko-text--kill nil t)
    (with-current-buffer toko-text--buffer
      (toko-text-refresh))
    (pop-to-buffer toko-text--buffer t)
    (or (toko-text--goto selected)
        (goto-char (or (next-single-property-change (point-min) 'toko-text-id) (point-min))))))

;;; Sync with the board

(defun toko-text--kill ()
  "Kill the text buffer of this board.  This is in `kill-buffer-hook' of a board."
  (when (buffer-live-p toko-text--buffer)
    (kill-buffer toko-text--buffer)))

(defun toko-text--refresh-all ()
  "Refresh each text buffer of a live board."
  (setq toko-text--timer nil)
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (and (derived-mode-p 'toko-text-mode) (buffer-live-p toko-text--board))
        (toko-text-refresh)))))

(defun toko-text--schedule (&rest _)
  "Refresh the text buffers after 0.3 seconds of idle time.
One timer serves all the changes.  This is in `rary-change-functions'
and `toko-cards-changed-hook'."
  (unless toko-text--timer
    (setq toko-text--timer (run-with-idle-timer 0.3 nil #'toko-text--refresh-all))))

(defun toko-text--follow ()
  "Move the window of the text buffer to the heading of the selected node.
Point stays when it is in the heading already, for example after `RET'.
This is in `rary-selection-changed-hook'."
  (when-let* ((buf (and (buffer-live-p toko-text--buffer) toko-text--buffer))
              (win (get-buffer-window buf t))
              (id (car (rary-selected-nodes))))
    (with-current-buffer buf
      (unless (equal (get-text-property (window-point win) 'toko-text-id) id)
        (when (toko-text--goto id)
          (set-window-point win (point)))))))

(add-hook 'rary-change-functions #'toko-text--schedule)
(add-hook 'toko-cards-changed-hook #'toko-text--schedule)
(add-hook 'rary-selection-changed-hook #'toko-text--follow)

(provide 'toko-text)
;;; toko-text.el ends here
