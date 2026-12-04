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
;; `toko-capture-section' makes a card from the region, or else from the
;; section at point: the Org subtree, the outline heading, the function
;; or the paragraph.  `toko-capture-buffer' makes a card from a whole
;; buffer.  `toko-capture-file' makes a card from each file, also from
;; the marked files of Dired.
;;
;; The card goes to the board `toko-capture-board', or to the current
;; board when you start the command from a board (with a prefix
;; argument, to a board that you choose).  The board does not show and
;; the window configuration does not change.
;;
;; `toko-send-region' does the same, then sends the new card to an
;; agent.  `toko-capture-org-target' is a target for an entry of
;; `org-capture-templates' that makes a card from the captured text.
;; `toko-capture-protocol' makes a card from a web page: it is the
;; handler of the org-protocol URL org-protocol://toko?url=...&title=...

;;; Code:

(require 'cl-lib)
(require 'browse-url)
(require 'toko)

(declare-function toko-agent--read "toko-agent" ())
(declare-function org-capture-get "org-capture" (prop &optional local))
(declare-function org-capture-put "org-capture" (&rest elements))
(declare-function org-protocol-parse-parameters "org-protocol" (info &optional new-style default-order))
(declare-function org-link-make-string "ol" (link &optional description))
(declare-function org-mode "org" ())
(declare-function org-back-to-heading "org" (&optional invisible-ok))
(declare-function org-end-of-subtree "org" (&optional invisible-ok to-heading element))
(declare-function outline-back-to-heading "outline" (&optional invisible-ok))
(declare-function outline-end-of-subtree "outline" ())
(declare-function dired-get-marked-files "dired"
                  (&optional localp arg filter distinguish-one-marked error))
(defvar org-todo-keywords-1)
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

(defun toko-capture--title (line &optional whole)
  "Return the title of the first LINE of a capture.
Remove the Org or Markdown heading mark, the Org TODO keyword and the
Org tags.  Cut the title at 80 characters, unless WHOLE is non-nil."
  (let ((title (string-trim line))
        (case-fold-search nil))
    (when (string-match "\\`\\(\\*+\\|#+\\)[ \t]+" title)
      (let ((org (eq (aref title 0) ?*)))
        (setq title (substring title (match-end 0)))
        (when (and org (string-match (concat "\\`" (regexp-opt (or (bound-and-true-p org-todo-keywords-1)
                                                                    '("TODO" "DONE")))
                                             "\\(?:[ \t]+\\|\\'\\)")
                                     title))
          (setq title (substring title (match-end 0))))
        (when (and org (string-match "[ \t]+:\\(?:[[:alnum:]_@#%]+:\\)+\\'" title))
          (setq title (substring title 0 (match-beginning 0))))))
    (string-trim-right (if whole title (substring title 0 (min 80 (length title)))))))

(defun toko-capture--trim (text)
  "Return TEXT without its first and last empty lines.
The indentation of the first line stays."
  (string-trim text "\\(?:[ \t]*\n\\)+" "[ \t\n]+"))

(defun toko-capture--split (text)
  "Return (TITLE . BODY) of TEXT, or nil when TEXT has no visible character.
TITLE comes from the first non-empty line, BODY is the lines after it.
A first line longer than a title stays whole at the top of BODY: no
text is lost."
  (when (string-match "^[ \t]*\\S-.*$" text)
    (let* ((line (match-string 0 text))
           (rest (substring text (match-end 0)))
           (title (toko-capture--title line)))
      (cons title (toko-capture--trim (if (equal title (toko-capture--title line t))
                                          rest
                                        (concat line rest)))))))

(defun toko-capture--format ()
  "Return the card format of the current buffer: `org' or `markdown'."
  (cond ((derived-mode-p 'org-mode) 'org)
        ((derived-mode-p 'markdown-mode 'gfm-mode) 'markdown)
        (t toko-default-format)))

(defun toko-capture--region (beg end &optional title)
  "Return (TITLE BODY FORMAT) of a card from the text between BEG and END.
A region of code gives the title NAME:LINE and a code block.  A region
of a file ends with a link to the file, after `toko-capture-source-link'.
TITLE non-nil is the title, and all the text goes to the body."
  (let* ((text (buffer-substring-no-properties beg end))
         (line (line-number-at-pos beg t))
         (where (format "%s:%d" (buffer-name) line))
         (code (derived-mode-p 'prog-mode))
         (format (if code toko-default-format (toko-capture--format)))
         (split (if code
                    (cons (or title where)
                          (format (if (eq format 'org) "#+begin_src %s\n%s\n#+end_src" "```%s\n%s\n```")
                                  (string-remove-suffix "-ts" (string-remove-suffix "-mode" (symbol-name major-mode)))
                                  (toko-capture--trim text)))
                  (if title
                      (cons title (toko-capture--trim text))
                    (or (toko-capture--split text) (user-error "Nothing to capture")))))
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

(defun toko-capture--section ()
  "Return (BEG . END) of the section at point, or nil.
In Org, it is the subtree.  In code, it is the function at point.  Else
in Markdown and outline buffers it is the heading and its subheadings.
Without a section, or before the first heading, it is the paragraph."
  (save-excursion
    (or (cond ((derived-mode-p 'org-mode)
               (and (ignore-errors (org-back-to-heading t) t)
                    (cons (point) (progn (org-end-of-subtree t t) (point)))))
              ((derived-mode-p 'prog-mode) (bounds-of-thing-at-point 'defun))
              ((and (or (derived-mode-p 'outline-mode 'markdown-mode)
                        (bound-and-true-p outline-minor-mode))
                    (ignore-errors (outline-back-to-heading t) t))
               (cons (point) (progn (outline-end-of-subtree) (point)))))
        (bounds-of-thing-at-point 'paragraph))))

(defun toko-capture--whole ()
  "Return (TITLE BODY FORMAT) of a card from all the current buffer.
In Org, the title is the value of #+title, and this line is not in the
body.  In code, the title is the buffer name.  Else the title is the
first non-empty line."
  (save-restriction
    (widen)
    (let* ((case-fold-search t)
           (org-title (and (derived-mode-p 'org-mode)
                           (save-excursion
                             (goto-char (point-min))
                             (re-search-forward "^#\\+title:[ \t]*\\(.*\\S-\\)" nil t))
                           (toko-capture--title (match-string-no-properties 1))))
           (card (toko-capture--region (point-min) (point-max)
                                       (or org-title (and (derived-mode-p 'prog-mode) (buffer-name))))))
      (when org-title
        (setf (nth 1 card) (toko-capture--trim (replace-regexp-in-string
                                                "^#\\+title:.*\n?" "" (nth 1 card)))))
      card)))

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

(defun toko-capture--board-arg ()
  "Return the BOARD argument of a capture command.
With a prefix argument, read the board.  Else return the board of the
current buffer, or nil out of a board."
  (if current-prefix-arg (toko--read-board "Board: " t) toko--board))

;;;###autoload
(defun toko-capture (&optional board agent)
  "Make a card from the region, or open a capture buffer.
With an active region, the region becomes a card at once.  Else the
buffer *toko capture* opens: its first line is the title, the rest is
the body.  The card goes to BOARD (an ID), by default the board
`toko-capture-board'.  Interactively, BOARD is the current board, and
with a prefix argument, read the board.  AGENT non-nil sends the card
to this agent of `toko-agents'."
  (interactive (list (toko-capture--board-arg)))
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
  (interactive (list (toko-capture--board-arg)))
  (require 'toko-agent)
  (toko-capture board (toko-agent--read)))

;;;###autoload
(defun toko-capture-section (&optional board agent)
  "Make a card from the region, or else from the section at point.
The section is the Org subtree, the function in code, the outline
heading with its subheadings, or else the paragraph.  BOARD, AGENT and
the prefix argument are as in `toko-capture'."
  (interactive (list (toko-capture--board-arg)))
  (if (use-region-p)
      (toko-capture board agent)
    (let ((bounds (toko-capture--section)))
      (unless (and bounds (string-match-p "\\S-" (buffer-substring-no-properties
                                                  (car bounds) (cdr bounds))))
        (user-error "Nothing to capture"))
      (toko-capture--done (append (toko-capture--region (car bounds) (cdr bounds)) (list board))
                          agent))))

;;;###autoload
(defun toko-capture-buffer (buffer &optional board agent)
  "Make a card from all the text of BUFFER.
The title is the #+title of an Org buffer, the buffer name for code, or
else the first non-empty line.  Interactively, read the buffer: the
default is the current buffer, or the other buffer on a board.  BOARD,
AGENT and the prefix argument are as in `toko-capture'."
  (interactive (list (read-buffer "Capture buffer: "
                                  (if toko--board (other-buffer) (current-buffer)) t)
                     (toko-capture--board-arg)))
  (toko-capture--done (append (with-current-buffer buffer (toko-capture--whole)) (list board))
                      agent))

;;;###autoload
(defun toko-capture-file (files &optional board agent)
  "Make a card from each file of FILES, as `toko-capture-buffer' does.
A file that no buffer visits opens, then closes after the capture.
Ask first for a file of more than 200000 bytes.
Interactively, in Dired, FILES are the marked files or the file at
point, else read a file.  BOARD, AGENT and the prefix argument are as
in `toko-capture'."
  (interactive (list (if (derived-mode-p 'dired-mode)
                         (cl-remove-if #'file-directory-p (dired-get-marked-files))
                       (list (toko-read-path "Capture file: " nil nil t buffer-file-name)))
                     (toko-capture--board-arg)))
  (let* ((files (cl-remove-if-not
                 (lambda (file)
                   (let ((name (file-name-nondirectory file))
                         (size (file-attribute-size (file-attributes file))))
                     (unless (file-regular-p file)
                       (user-error "Not a file: %s" file))
                     (when (string-match-p (image-file-name-regexp) file)
                       (user-error "Not a text file: %s" name))
                     (or (<= size 200000)
                         (yes-or-no-p (format "%s has %s.  Make a card? "
                                              name (file-size-human-readable size))))))
                 files))
         (cards (mapcar (lambda (file)
                          (let ((visited (find-buffer-visiting file))
                                buf)
                            (unwind-protect
                                (with-current-buffer (setq buf (or visited (find-file-noselect file)))
                                  (when (save-excursion (goto-char (point-min)) (search-forward "\0" nil t))
                                    (user-error "Not a text file: %s" (file-name-nondirectory file)))
                                  (toko-capture--whole))
                              (unless (or visited (not buf))
                                (kill-buffer buf)))))
                        files)))
    (dolist (card cards)
      (toko-capture--done (append card (list board)) agent))
    (when (cdr cards)
      (message "%d cards are on board %s" (length cards)
               (toko-board-name (or board (toko-capture--board-id)))))))

;;; Capture buffer

(defconst toko-capture--buffer "*toko capture*" "Name of the capture buffer.")

(defvar-local toko-capture--target nil
  "In the capture buffer: (BOARD AGENT) of `toko-capture'.")

(defun toko-capture--click-map (command)
  "Return a keymap that runs COMMAND on a click in the header or mode line.
It binds mouse-2 too: with `follow-link', a mouse-1 click becomes mouse-2."
  (let ((map (make-sparse-keymap))
        (run (lambda (event)
               (interactive "e")
               (select-window (posn-window (event-start event)))
               (call-interactively command))))
    (dolist (key '("<header-line> <mouse-1>" "<header-line> <mouse-2>"
                   "<mode-line> <mouse-1>" "<mode-line> <mouse-2>"))
      (keymap-set map key run))
    map))

(defun toko-capture--button (label command help)
  "Return LABEL as a header line button that runs COMMAND on a click.
HELP is the tooltip.  The style is the one of the rary editor."
  (propertize label
              'face 'rary-text-button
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
        (toko-format-mode toko-default-format)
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

;;; org-protocol

(defun toko-capture--web (url title body format)
  "Return the text of a card from a web page, in FORMAT.
The text is BODY as a quote, then a link to URL with the description
TITLE.  An empty BODY gives only the link, a nil URL no link."
  (let* ((body (toko-capture--trim (string-replace "\r" "" (or body ""))))
         (org (eq format 'org))
         (cite (and (not (string-empty-p body))
                     (if org
                         (format "#+begin_quote\n%s\n#+end_quote" body)
                       (replace-regexp-in-string "^" "> " body))))
         (link (and url (if org
                            (org-link-make-string url title)
                          (format "[%s](%s)" (replace-regexp-in-string "[][]" "\\\\\\&" title) url)))))
    (string-join (delq nil (list cite link)) "\n\n")))

;;;###autoload
(defun toko-capture-protocol (info)
  "Make a card from a web page.  This is the handler of org-protocol://toko.
INFO is the plist of the URL org-protocol://toko?url=URL&title=TITLE&body=BODY.
The title of the card is TITLE, else URL.  Its text is BODY as a quote,
then a link to URL, in `toko-default-format'.  The card goes to the
board `toko-capture-board'.  Return nil: org-protocol opens no file."
  (require 'ol)
  (let* ((info (org-protocol-parse-parameters info nil '(:url :title :body)))
         (url (plist-get info :url))
         (title (or (seq-find (lambda (s) (and s (string-match-p "\\S-" s)))
                              (list (plist-get info :title) url))
                    "Web capture"))
         (title (string-trim (replace-regexp-in-string "[ \t\n\r]+" " " title))))
    ;; The database gives `toko-default-format'.
    (toko-db)
    (toko-capture--done (list title (toko-capture--web url title (plist-get info :body) toko-default-format)
                              toko-default-format nil)
                        nil)
    ;; The browser has the focus: show the message of the card.
    (raise-frame)
    nil))

(provide 'toko-capture)
;;; toko-capture.el ends here
