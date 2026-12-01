;;; toko-capture.el --- Capture a card from any buffer  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; `toko-capture' makes a card from any buffer.  With an active region,
;; the region becomes a card at once.  Without a region, a capture
;; buffer opens at the bottom of the frame: its first line is the title.
;; The card goes to the board `toko-capture-board' (with a prefix
;; argument, to a board that you choose).  The board does not show and
;; the window configuration does not change.
;;
;; `toko-send-region' does the same, then sends the new card to an
;; agent.  `toko-capture-org-target' is a target for an entry of
;; `org-capture-templates' that makes a card from the captured text.

;;; Code:

(require 'cl-lib)
(require 'browse-url)
(require 'toko)

(declare-function toko-agent--read "toko-agent" ())
(declare-function org-capture-get "org-capture" (prop &optional local))
(declare-function org-capture-put "org-capture" (&rest elements))
(declare-function org-mode "org" ())
(defvar org-todo-keywords-1)
(defvar org-note-abort)
(defvar org-capture-bookmark)

(defgroup toko-capture nil
  "Capture of cards from any buffer."
  :group 'toko)

(defcustom toko-capture-board "Inbox"
  "Name of the board of the captured cards.
The capture makes the board when it does not exist."
  :type 'string)

(defcustom toko-capture-tags nil
  "Tags of the captured cards: a list of strings."
  :type '(repeat string))

(defcustom toko-capture-source-link t
  "Non-nil means that a card from a file region ends with a link to the file."
  :type 'boolean)

;;; Text of the card

(defun toko-capture--title (line)
  "Return the title of the first LINE of a capture.
Remove the Org or Markdown heading mark and the Org TODO keyword.
Cut the title at 80 characters."
  (let ((title (string-trim line))
        (case-fold-search nil))
    (when (string-match "\\`\\(\\*+\\|#+\\)[ \t]+" title)
      (let ((org (eq (aref title 0) ?*)))
        (setq title (substring title (match-end 0)))
        (when (and org (string-match (concat "\\`" (regexp-opt (or (bound-and-true-p org-todo-keywords-1)
                                                                    '("TODO" "DONE")))
                                             "\\(?:[ \t]+\\|\\'\\)")
                                     title))
          (setq title (substring title (match-end 0))))))
    (string-trim-right (substring title 0 (min 80 (length title))))))

(defun toko-capture--trim (text)
  "Return TEXT without its first and last empty lines.
The indentation of the first line stays."
  (string-trim text "\\(?:[ \t]*\n\\)+" "[ \t\n]+"))

(defun toko-capture--split (text)
  "Return (TITLE . BODY) of TEXT, or nil when TEXT has no visible character.
TITLE comes from the first non-empty line, BODY is the lines after it."
  (when (string-match "^[ \t]*\\S-.*$" text)
    (let ((line (match-string 0 text))
          (rest (substring text (match-end 0))))
      (cons (toko-capture--title line) (toko-capture--trim rest)))))

(defun toko-capture--format ()
  "Return the card format of the current buffer: `org' or `markdown'."
  (cond ((derived-mode-p 'org-mode) 'org)
        ((derived-mode-p 'markdown-mode 'gfm-mode) 'markdown)
        (t toko-default-format)))

(defun toko-capture--lang ()
  "Return the language name of the current major mode, for a code block."
  (string-remove-suffix "-ts" (string-remove-suffix "-mode" (symbol-name major-mode))))

(defun toko-capture--region (beg end)
  "Return (TITLE BODY FORMAT) of a card from the text between BEG and END.
A region of code gives the title NAME:LINE and a code block.  A region
of a file ends with a link to the file, after `toko-capture-source-link'."
  (let* ((text (buffer-substring-no-properties beg end))
         (line (line-number-at-pos beg t))
         (where (format "%s:%d" (buffer-name) line))
         (code (derived-mode-p 'prog-mode))
         (format (if code toko-default-format (toko-capture--format)))
         (split (if code
                    (cons where
                          (format (if (eq format 'org) "#+begin_src %s\n%s\n#+end_src" "```%s\n%s\n```")
                                  (toko-capture--lang) (toko-capture--trim text)))
                  (or (toko-capture--split text) (user-error "Nothing to capture"))))
         (file (and toko-capture-source-link buffer-file-name
                    (expand-file-name buffer-file-name)))
         (link (and file (concat "Source: "
                                 (if (eq format 'org)
                                     (format "[[file:%s::%d][%s]]" file line where)
                                   (format "[%s](%s)" where (browse-url-file-url file)))))))
    (list (car split)
          (string-join (delq nil (list (and (not (string-empty-p (cdr split))) (cdr split)) link))
                       "\n\n")
          format)))

;;; The card on its board

(defun toko-capture--board-id ()
  "Return the ID of the board `toko-capture-board'.  Make it when necessary."
  (or (car (rassoc (list toko-capture-board) (toko-boards)))
      (toko-board-create toko-capture-board)))

(defun toko-capture-card (title body format &optional board)
  "Make a card with TITLE, BODY and FORMAT on BOARD (an ID).
BOARD nil means the board `toko-capture-board'.  The card gets the tags
`toko-capture-tags'.  The board does not show.  Return (BUFFER NODE),
the board buffer and the node of the card."
  (let* ((board (or board (toko-capture--board-id)))
         (card (toko-card-create :title title :body body :format format
                                 :tags toko-capture-tags))
         (buf (toko-board-buffer board)))
    (with-current-buffer buf
      ;; A board without a window has no size: its view center is its
      ;; top left corner.  Start 48 pixels in from that corner.
      (pcase-let* ((id (toko-place-card card))
                   (n (rary-node id))
                   (`(,vx ,vy ,zoom) (rary-view)))
        (apply #'rary-move-node id (toko-free-spot (+ vx (/ 48.0 zoom)) (+ vy (/ 48.0 zoom))
                                                   (rary-node-w n) (rary-node-h n) id))
        (toko-flush)
        (list buf id)))))

(defun toko-capture--done (card agent)
  "Show the message for CARD, a (TITLE BODY FORMAT BOARD) list.
With AGENT non-nil, send the card to AGENT first."
  (pcase-let* ((`(,title ,body ,format ,board) card)
               (`(,buf ,node) (toko-capture-card title body format board))
               (name (toko-board-name (buffer-local-value 'toko--board buf))))
    (with-current-buffer buf
      (if (not agent)
          (toko--tell (format "Card \"%s\" is on board %s" title name))
        (toko-send-to-agent (rary-node node) agent)
        (toko--tell (format "Sent \"%s\" to %s. The answer comes on board %s" title agent name))))))

;;; Commands

;;;###autoload
(defun toko-capture (&optional board agent)
  "Make a card from the region, or open a capture buffer.
With an active region, the region becomes a card at once.  Else the
buffer *toko capture* opens: its first line is the title, the rest is
the body.  The card goes to BOARD (an ID), by default the board
`toko-capture-board'.  With a prefix argument, read the board.
AGENT non-nil sends the card to this agent of `toko-agents'."
  (interactive (list (and current-prefix-arg (toko--read-board "Board: " t))))
  (if (use-region-p)
      (let ((card (toko-capture--region (region-beginning) (region-end))))
        (deactivate-mark)
        (toko-capture--done (append card (list board)) agent))
    (toko-capture--open board agent)))

;;;###autoload
(defun toko-send-region (&optional board)
  "Make a card from the region or a capture buffer, then send it to an agent.
Read the agent when `toko-agents' has several.  BOARD and the prefix
argument are as in `toko-capture'."
  (interactive (list (and current-prefix-arg (toko--read-board "Board: " t))))
  (require 'toko-agent)
  (toko-capture board (toko-agent--read)))

;;; Capture buffer

(defconst toko-capture--buffer "*toko capture*" "Name of the capture buffer.")

(defvar-local toko-capture--target nil
  "In the capture buffer: (BOARD AGENT) of `toko-capture'.")

(defun toko-capture--click-map (command)
  "Return a keymap that runs COMMAND on a click in the header line.
It binds mouse-2 too: in a buffer that binds `follow-link' (a tabulated
list), a mouse-1 click on text with a `mouse-face' becomes mouse-2.
It binds the same clicks in the mode line."
  (let ((map (make-sparse-keymap))
        (run (lambda (event)
               (interactive "e")
               (select-window (posn-window (event-start event)))
               (call-interactively command))))
    (keymap-set map "<header-line> <mouse-1>" run)
    (keymap-set map "<header-line> <mouse-2>" run)
    (keymap-set map "<mode-line> <mouse-1>" run)
    (keymap-set map "<mode-line> <mouse-2>" run)
    map))

(defun toko-capture--button (label command help)
  "Return LABEL as a header line button that runs COMMAND on a click.
HELP is the tooltip.  The style is the one of the rary editor."
  (propertize (concat " " label " ")
              'face '(:box (:line-width (1 . -1) :style released-button))
              'mouse-face 'header-line-highlight
              'help-echo help
              'keymap (toko-capture--click-map command)))

(defvar-keymap toko-capture-mode-map
  "C-c C-c" #'toko-capture-finish
  "C-c C-k" #'toko-capture-cancel)

(define-minor-mode toko-capture-mode
  "Minor mode of the capture buffer of toko.
The first line is the title of the card, the rest is its body.

\\{toko-capture-mode-map}"
  :lighter " Capture"
  (setq header-line-format
        (and toko-capture-mode
             (concat " " (toko-capture--button "Save" #'toko-capture-finish
                                               "Save the card and close (C-c C-c)")
                     "  " (toko-capture--button "Cancel" #'toko-capture-cancel
                                                "Close without a card (C-c C-k)")
                     (substitute-command-keys
                      "   \\[toko-capture-finish] save, \\[toko-capture-cancel] cancel.  \
The first line is the title.")))))

(defun toko-capture--open (board agent)
  "Show the capture buffer at the bottom of the frame and select it.
BOARD and AGENT are as in `toko-capture'."
  (let ((buf (get-buffer-create toko-capture--buffer)))
    (with-current-buffer buf
      (unless toko-capture-mode
        (cond ((eq toko-default-format 'org) (org-mode))
              ((fboundp 'markdown-mode) (markdown-mode))
              (t (text-mode)))
        (toko-capture-mode 1)
        (toko-paper-remap))
      (setq toko-capture--target (list board agent)))
    (select-window (display-buffer buf '((display-buffer-at-bottom) (window-height . 12))))
    buf))

(defun toko-capture--close ()
  "Close the window and kill the capture buffer."
  (let ((buf (current-buffer)))
    (if-let* ((win (get-buffer-window buf)))
        (quit-window t win)
      (kill-buffer buf))))

(defun toko-capture-finish ()
  "Save the capture buffer as a card, then close it.
An empty buffer saves nothing."
  (interactive)
  (let ((split (toko-capture--split (buffer-substring-no-properties (point-min) (point-max))))
        (format (toko-capture--format))
        (target toko-capture--target))
    (toko-capture--close)
    (if (not split)
        (message "Nothing to capture")
      (toko-capture--done (list (car split) (cdr split) format (car target)) (cadr target)))))

(defun toko-capture-cancel ()
  "Close the capture buffer without a card.
Ask first when the buffer has text."
  (interactive)
  (when (or (string-blank-p (buffer-string))
            (yes-or-no-p "Discard the text of the capture? "))
    (toko-capture--close)))

;;; org-capture

;;;###autoload
(defun toko-capture-org-target ()
  "Go to a new buffer for an org-capture of a toko card.
Use it as the target (function toko-capture-org-target) of an entry of
`org-capture-templates'.  At the end of the capture, the captured
text becomes a card on the board `toko-capture-board'."
  (set-buffer (generate-new-buffer " *toko org-capture*"))
  (org-mode)
  ;; The buffer visits no file: org-capture cannot set its bookmark.
  (with-no-warnings (setq-local org-capture-bookmark nil))
  (org-capture-put :no-save t :toko t))

(defun toko-capture--org-finalize ()
  "Make a card from the text of a toko org-capture.
This is in `org-capture-before-finalize-hook'."
  (when-let* (((org-capture-get :toko))
              (split (toko-capture--split (buffer-substring-no-properties (point-min) (point-max)))))
    (toko-capture--done (list (car split) (cdr split) 'org nil) nil)))

(defun toko-capture--org-cleanup ()
  "Kill the buffer of a toko org-capture.
This is in `org-capture-after-finalize-hook'."
  (when-let* (((org-capture-get :toko))
              (buf (org-capture-get :buffer))
              ((buffer-live-p buf)))
    (kill-buffer buf)))

(add-hook 'org-capture-before-finalize-hook #'toko-capture--org-finalize)
(add-hook 'org-capture-after-finalize-hook #'toko-capture--org-cleanup)

(provide 'toko-capture)
;;; toko-capture.el ends here
