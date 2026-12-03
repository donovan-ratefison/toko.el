;;; toko-export.el --- Export a board to a file, import it in another database  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; `toko-export-board' writes one board to a JSON file (".toko.json"):
;; the board, its cards (the archived cards too), its placements and
;; edges, the threads and the tags of its cards, and the images of
;; assets/ that the cards show.  `toko-export-import-file' adds the
;; board of such a file to the database as a new board, for a backup,
;; another computer or another user.  `toko-import' calls it for a file
;; of toko.el.
;;
;; A card keeps its ID: a second import in the same database makes no
;; copy of the card, the card is then on two boards.

;;; Code:

(require 'toko)

(defconst toko-export--version 1 "Version of the file format.")

(defun toko-export--asset-file (name)
  "Return the absolute file of the asset NAME (\"assets/...\"), or nil.
nil when the file is not in the folder assets/ of `toko-directory'."
  (let ((dir (expand-file-name "assets/" toko-directory))
        (file (expand-file-name name toko-directory)))
    (and (string-prefix-p "assets/" name) (string-prefix-p dir file) file)))

(defun toko-export--objects (columns sql &rest values)
  "Return the rows of the query SQL with VALUES as a vector of alists.
COLUMNS are the keys of the alists, in the order of the columns of SQL.
A NULL value becomes :null for `json-serialize'."
  (vconcat (mapcar (lambda (row) (cl-mapcar (lambda (c v) (cons c (or v :null))) columns row))
                   (toko--select sql values))))

(defun toko-export--images (cards)
  "Return the images of assets/ that the bodies of CARDS show, as an alist.
CARDS are alists with the key body.  Each element is (NAME . BASE64)."
  (let (names)
    (cl-loop for card across cards
             do (let ((body (alist-get 'body card)) (start 0))
                  (while (string-match "assets/[^][:space:])\"]+" body start)
                    (push (match-string 0 body) names)
                    (setq start (match-end 0)))))
    (cl-loop for name in (delete-dups names)
             for file = (toko-export--asset-file name)
             when (and file (file-regular-p file))
             collect (cons (intern name)
                           (base64-encode-string
                            (with-temp-buffer
                              (set-buffer-multibyte nil)
                              (insert-file-contents-literally file)
                              (buffer-string))
                            t)))))

(defun toko-export--data (board)
  "Return the export of BOARD as an alist for `json-serialize'."
  (let* ((in "IN (SELECT card FROM placements WHERE board = ?)")
         (cards (apply #'toko-export--objects toko--card-columns
                       (format "SELECT %s FROM cards WHERE id %s"
                               (mapconcat #'symbol-name toko--card-columns ", ") in)
                       (list board)))
         (tags (vconcat (delete-dups (cl-loop for card across cards
                                              append (toko-tags-list (alist-get 'tags card)))))))
    `((app . "toko.el")
      (version . ,toko-export--version)
      (exported . ,(format-time-string "%FT%TZ" nil t))
      (board . ,(aref (toko-export--objects
                       '(name view appearance background pattern directory)
                       "SELECT name, view, appearance, background, pattern, directory
                          FROM boards WHERE id = ?" board)
                      0))
      (cards . ,cards)
      ;; ponytail: the stacks (tables stacks and stack_members) are not
      ;; in the file, so their cards show expanded after an import.
      ;; Export them if users need their stacks on the other side.
      (placements . ,(toko-export--objects
                      '(node card x y w h z kind title color data)
                      "SELECT node, card, x, y, w, h, z, kind, title, color,
                              json_remove(data, '$.stack')
                         FROM placements WHERE board = ? ORDER BY z" board))
      (edges . ,(toko-export--objects
                 '(id src dst label kind color data)
                 "SELECT id, src, dst, label, kind, color, data FROM edges WHERE board = ?" board))
      (threads . ,(toko-export--objects
                   '(card parent role agent session created stats choices status)
                   (format "SELECT card, CASE WHEN parent %s THEN parent END,
                                   role, agent, session, created, stats, choices, status
                              FROM threads WHERE card %s" in in)
                   board board))
      (tags . ,(toko-export--objects
                '(name color style position favorite)
                "SELECT name, color, style, position, favorite FROM tags
                  WHERE name IN (SELECT value FROM json_each(?)) ORDER BY position"
                (json-serialize tags)))
      (images . ,(toko-export--images cards)))))

(defun toko-export--read-file (board)
  "Read the file name of the export of BOARD and return it.
The default is ~/NAME.toko.json.  Ask before a file is overwritten."
  (let* ((name (concat (replace-regexp-in-string "[^[:alnum:]_.-]" "-" (toko-board-name board))
                       ".toko.json"))
         (file (toko-read-path "Export board to: " "~/" nil nil (expand-file-name name "~/") name)))
    (when (and (file-exists-p file)
               (not (yes-or-no-p (format "Overwrite %s? " (abbreviate-file-name file)))))
      (user-error "Export canceled"))
    file))

;;;###autoload
(defun toko-export-board (board file)
  "Export BOARD to FILE, a JSON file, and return FILE.
FILE gets the board, its cards (the archived cards too), its
placements and edges, the threads and tags of its cards and the images
of assets/ that its cards show.  `toko-import' reads it in another
database.  Interactively, BOARD is the board of the buffer, else read
its name; ask before FILE is overwritten."
  (interactive
   (let ((board (or toko--board (toko--read-board "Export board: "))))
     (list board (toko-export--read-file board))))
  ;; The open boards write their changes first.
  (toko--flush-all)
  (let ((data (toko-export--data board))
        (coding-system-for-write 'utf-8-unix))
    (write-region (json-serialize data) nil file nil 'silent)
    (message "Board %s exported to %s (%s)" (toko-board-name board) (abbreviate-file-name file)
             (toko--count (length (alist-get 'cards data)) "card")))
  file)

;;; Import

(defun toko-export--read (file)
  "Return the board export of toko.el in FILE as an alist, or nil.
nil when FILE is not JSON or not a board export of toko.el."
  (let ((data (condition-case nil
                  (with-temp-buffer
                    (insert-file-contents file)
                    (json-parse-buffer :object-type 'alist :array-type 'list
                                       :null-object nil :false-object nil))
                (error nil))))
    (and (consp data) (consp (car data))
         (equal (alist-get 'app data) "toko.el")
         (eql (alist-get 'version data) toko-export--version)
         (consp (alist-get 'board data))
         data)))

(defun toko-export--card (card)
  "Add the CARD of an export (an alist) when its ID is new.
An existing card changes only when CARD is newer."
  (let-alist card
    (let ((local (toko-card .id))
          (fields (list :title .title :body .body :format (intern .format)
                        :tags (toko-tags-list .tags) :color .color)))
      (cond
       ((not local)
        (apply #'toko-card-create :id .id fields)
        (toko--exec "UPDATE cards SET created = ?, updated = ?, archived = ? WHERE id = ?"
                    (list .created .updated .archived .id)))
       ((> .updated (plist-get local :updated))
        (apply #'toko-card-update .id :archived (eql .archived 1) fields)
        (toko--exec "UPDATE cards SET updated = ? WHERE id = ?" (list .updated .id)))))))

(defun toko-export--import (data)
  "Add the board export DATA (see `toko-export--read') as a new board.
Return the ID of the new board."
  (let ((name (or (alist-get 'name (alist-get 'board data)) "Board"))
        (n 1)
        files board)
    (toko--flush-all)
    (condition-case err
        (toko--transaction
          (let ((try name))
            (while (toko--select "SELECT 1 FROM boards WHERE name = ?" (list try))
              (setq n (1+ n) try (format "%s (%d)" name n)))
            (setq board (toko-board-create try)))
          (let-alist (alist-get 'board data)
            (toko--exec "UPDATE boards SET view = ?, appearance = ?, background = ?, pattern = ?,
                           directory = ? WHERE id = ?"
                        (list .view .appearance .background .pattern .directory board)))
          ;; A tag that exists keeps its color and its style when they are set.
          (dolist (tag (sort (alist-get 'tags data) :key (lambda (tag) (or (alist-get 'position tag) 0))))
            (let-alist tag
              (toko--tag-ensure (list .name))
              (toko--exec "UPDATE tags SET color = coalesce(color, ?), style = coalesce(style, ?),
                             favorite = max(favorite, ?) WHERE name = ?"
                          (list .color .style (or .favorite 0) .name))))
          (mapc #'toko-export--card (alist-get 'cards data))
          (dolist (p (alist-get 'placements data))
            (let-alist p
              (toko--exec "INSERT INTO placements (board, node, card, x, y, w, h, z, kind, title,
                             color, data) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
                          (list board .node .card .x .y .w .h .z .kind .title .color .data))))
          (dolist (e (alist-get 'edges data))
            (let-alist e
              (toko--exec "INSERT INTO edges (board, id, src, dst, label, kind, color, data)
                             VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
                          (list board .id .src .dst .label .kind .color .data))))
          (dolist (th (alist-get 'threads data))
            (let-alist th
              (toko--exec "INSERT OR IGNORE INTO threads (card, parent, role, agent, session,
                             created, stats, choices, status) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)"
                          (list .card .parent .role .agent .session .created .stats .choices .status))))
          ;; An image file that exists stays: never overwrite a file.
          (pcase-dolist (`(,name . ,base64) (alist-get 'images data))
            (let ((file (toko-export--asset-file (symbol-name name))))
              (when (and file (not (file-exists-p file)))
                (make-directory (file-name-directory file) t)
                (let ((coding-system-for-write 'binary))
                  (write-region (base64-decode-string base64) nil file nil 'silent))
                (push file files)))))
      (error
       (mapc #'delete-file files)
       (signal (car err) (cdr err))))
    (toko--tags-changed)
    (run-hooks 'toko-cards-changed-hook)
    board))

(defun toko-export-import-file (file)
  "Import the board export FILE of `toko-export-board' as a new board.
Return the ID of the new board.  Its name is the name in FILE, else
\"NAME (2)\", \"NAME (3)\" and so on.  A card keeps its ID: a card that
exists changes only when it is newer in FILE.  An image file that
exists does not change.  The import is one transaction: an error leaves
the database as it was."
  (toko-export--import (or (toko-export--read file)
                           (user-error "The file is not a board export of toko.el"))))

(provide 'toko-export)
;;; toko-export.el ends here
