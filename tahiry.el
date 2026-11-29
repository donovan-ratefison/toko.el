;;; tahiry.el --- A card workspace on rary boards  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; Author: Donovan
;; Version: 0.1.0
;; Package-Requires: ((emacs "32.0") (rary "0.1.0"))
;; Keywords: outlines, tools
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; Tahiry keeps cards (Org or Markdown text with tags) in one SQLite
;; database and shows them on rary boards.  A card can be on several
;; boards: each place is a placement.  An edit of a card shows on all
;; boards.  The library (tahiry-library.el) finds cards with a full
;; text search, and tahiry-agent.el sends a card to a command line
;; agent and keeps its answer as a new card.
;;
;; The board is the user interface; the database is the source of
;; truth.  Each change on a board marks the node or the edge dirty, and
;; a short timer writes all dirty elements in one transaction.

;;; Code:

(require 'cl-lib)
(require 'sqlite)
(require 'rary)
(require 'rary-text)
(require 'rary-group)
(require 'rary-actions)
(require 'xml)
(require 'crm)

(defvar rary-image--temp)
(declare-function rary-image--kill "rary-image" ())

(defgroup tahiry nil
  "Card workspace on rary boards."
  :group 'applications)

(defcustom tahiry-directory
  (expand-file-name "tahiry/" (or (getenv "XDG_DATA_HOME") "~/.local/share"))
  "Directory of the database file tahiry.db and of the images of the cards.
The images go in its subdirectory assets/."
  :type 'directory)

(defcustom tahiry-default-format 'org
  "Format of new cards: `org' or `markdown'."
  :type '(choice (const org) (const markdown)))

(defcustom tahiry-tag-colors nil
  "Alist (TAG . COLOR) of the tag colors on the cards.
COLOR is a color name or #RRGGBB.  A tag without a color is dim."
  :type '(alist :key-type string :value-type color))

(defcustom tahiry-save-delay 0.4
  "Seconds without a board change before the changes go to the database."
  :type 'number)

(defconst tahiry--history-limit 50 "Number of old bodies that a card keeps.")
(defconst tahiry--new-title "New card" "Title of a new card.")

(defun tahiry-rary-directory ()
  "Return the directory of the sources of rary.
A link to rary.el (for example in a build directory) leads to its target."
  (file-name-directory (file-truename (or (locate-library "rary.el") (locate-library "rary")))))

;;; Store

(defvar tahiry--db nil "The open database, or nil.")
(defvar tahiry--db-file nil "File name of `tahiry--db'.")

(defconst tahiry--migrations
  '(("CREATE TABLE cards (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '',
        body TEXT NOT NULL DEFAULT '', format TEXT NOT NULL DEFAULT 'org',
        tags TEXT NOT NULL DEFAULT '', color INTEGER, created REAL NOT NULL,
        updated REAL NOT NULL, archived INTEGER NOT NULL DEFAULT 0)"
     "CREATE VIRTUAL TABLE cards_fts USING fts5(title, body, tags,
        content='cards', content_rowid='rowid')"
     "CREATE TRIGGER cards_ai AFTER INSERT ON cards BEGIN
        INSERT INTO cards_fts(rowid, title, body, tags)
        VALUES (new.rowid, new.title, new.body, new.tags); END"
     "CREATE TRIGGER cards_ad AFTER DELETE ON cards BEGIN
        INSERT INTO cards_fts(cards_fts, rowid, title, body, tags)
        VALUES ('delete', old.rowid, old.title, old.body, old.tags); END"
     "CREATE TRIGGER cards_au AFTER UPDATE OF title, body, tags ON cards BEGIN
        INSERT INTO cards_fts(cards_fts, rowid, title, body, tags)
        VALUES ('delete', old.rowid, old.title, old.body, old.tags);
        INSERT INTO cards_fts(rowid, title, body, tags)
        VALUES (new.rowid, new.title, new.body, new.tags); END"
     "CREATE TABLE history (id INTEGER PRIMARY KEY,
        card TEXT NOT NULL REFERENCES cards(id) ON DELETE CASCADE,
        body TEXT NOT NULL, saved REAL NOT NULL)"
     "CREATE INDEX history_card ON history(card, id)"
     "CREATE TABLE boards (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE,
        view TEXT, appearance TEXT, background INTEGER, pattern TEXT,
        directory TEXT, opened REAL)"
     "CREATE TABLE placements (
        board INTEGER NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
        node TEXT NOT NULL, card TEXT REFERENCES cards(id) ON DELETE CASCADE,
        x REAL, y REAL, w REAL, h REAL, z INTEGER, kind TEXT, title TEXT,
        color INTEGER, data TEXT, PRIMARY KEY (board, node), UNIQUE (board, card))"
     "CREATE TABLE edges (
        board INTEGER NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
        id TEXT NOT NULL, src TEXT NOT NULL, dst TEXT NOT NULL, label TEXT,
        kind TEXT, color INTEGER, data TEXT, PRIMARY KEY (board, id))"))
  "Schema steps.  Step N brings the database to `user_version' N.
Add a new step at the end; never change an old one.")

(defun tahiry--migrate (db)
  "Bring DB to the last schema step of `tahiry--migrations'."
  (let ((version (caar (sqlite-select db "PRAGMA user_version"))))
    (when (> version (length tahiry--migrations))
      (error "The database has version %d; this tahiry knows %d"
             version (length tahiry--migrations)))
    (cl-loop for steps in (nthcdr version tahiry--migrations)
             for n from (1+ version)
             do (with-sqlite-transaction db
                  (dolist (sql steps)
                    (sqlite-execute db sql))
                  ;; A pragma takes no parameter; N is an integer of this file.
                  (sqlite-execute db (format "PRAGMA user_version = %d" n))))))

(defun tahiry-db ()
  "Return the database of `tahiry-directory'.  Open it when necessary."
  (let ((file (expand-file-name "tahiry.db" tahiry-directory)))
    (unless (and tahiry--db (equal file tahiry--db-file))
      (tahiry-close)
      (make-directory tahiry-directory t)
      (let ((db (or (sqlite-open file) (error "Cannot open %s" file))))
        (sqlite-pragma db "foreign_keys = ON")
        (tahiry--migrate db)
        (setq tahiry--db db
              tahiry--db-file file)))
    tahiry--db))

(defun tahiry-close ()
  "Close the database."
  (when tahiry--db
    (sqlite-close tahiry--db))
  (setq tahiry--db nil
        tahiry--db-file nil))

(defun tahiry--select (sql &optional values)
  "Return the rows of the query SQL with the bound VALUES."
  (sqlite-select (tahiry-db) sql values))

(defun tahiry--exec (sql &optional values)
  "Run the statement SQL with the bound VALUES."
  (sqlite-execute (tahiry-db) sql values))

(defvar tahiry--in-transaction nil "Non-nil inside `tahiry--transaction'.")

(defmacro tahiry--transaction (&rest body)
  "Run BODY in one transaction of the database.
Inside another transaction, BODY is part of that one: SQLite has no
nested transactions."
  (declare (indent 0) (debug t))
  `(if tahiry--in-transaction
       (progn ,@body)
     (let ((tahiry--in-transaction t))
       (with-sqlite-transaction (tahiry-db) ,@body))))

;;; Cards

(defconst tahiry--card-columns
  '(id title body format tags color created updated archived)
  "Columns of the table cards, in the order of `tahiry--card-plist'.")

(defun tahiry--card-plist (row)
  "Return the card ROW of `tahiry--card-columns' as a plist."
  (cl-loop for col in tahiry--card-columns for v in row
           nconc (list (intern (format ":%s" col))
                       (pcase col
                         ('format (intern v))
                         ('archived (eql v 1))
                         (_ v)))))

(defun tahiry--new-id (prefix)
  "Return a new unique ID that starts with PREFIX."
  (concat prefix (substring (md5 (format "%s %s %s" (float-time) (random) (emacs-pid))) 0 12)))

(defun tahiry-tags-string (tags)
  "Return the list TAGS as an Org tag string \":a:b:\", or \"\"."
  (if tags (concat ":" (string-join tags ":") ":") ""))

(defun tahiry-tags-list (string)
  "Return the tags of the Org tag STRING as a list."
  (split-string (or string "") ":" t))

(defun tahiry-card-create (&rest plist)
  "Add a card from PLIST and return its ID.
Keys: :id :title :body :format :tags (a list of strings) :color."
  (let ((id (or (plist-get plist :id) (tahiry--new-id "c")))
        (now (float-time)))
    (tahiry--exec
     "INSERT INTO cards (id, title, body, format, tags, color, created, updated)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
     (list id (or (plist-get plist :title) "") (or (plist-get plist :body) "")
           (symbol-name (or (plist-get plist :format) tahiry-default-format))
           (tahiry-tags-string (plist-get plist :tags))
           (plist-get plist :color) now now))
    id))

(defun tahiry-card (id)
  "Return card ID as a plist, or nil.
Keys: :id :title :body :format :tags (a string \":a:b:\") :color :created
:updated :archived."
  (when-let* ((row (car (tahiry--select
                         (format "SELECT %s FROM cards WHERE id = ?"
                                 (mapconcat #'symbol-name tahiry--card-columns ", "))
                         (list id)))))
    (tahiry--card-plist row)))

(defun tahiry-card-update (id &rest plist)
  "Change card ID from PLIST and return non-nil when a value changed.
Keys: :title :body :format :tags (a list) :color :archived.  A new body
keeps the old one in the history (the last 50)."
  (let ((old (or (tahiry-card id) (error "Unknown card: %s" id)))
        sets values)
    (cl-loop for (key val) on plist by #'cddr
             for col = (pcase key
                         (:title "title") (:body "body") (:format "format") (:tags "tags")
                         (:color "color") (:archived "archived")
                         (_ (error "Unknown card key: %S" key)))
             for db-val = (pcase key
                            (:format (symbol-name val))
                            (:tags (tahiry-tags-string val))
                            (:archived (if val 1 0))
                            (_ val))
             for old-val = (pcase key
                             (:format (symbol-name (plist-get old :format)))
                             (:archived (if (plist-get old :archived) 1 0))
                             (_ (plist-get old key)))
             unless (equal db-val old-val)
             do (push (concat col " = ?") sets) (push db-val values))
    (when sets
      (tahiry--transaction
        (when (and (plist-member plist :body)
                   (not (equal (plist-get plist :body) (plist-get old :body))))
          (tahiry--exec "INSERT INTO history (card, body, saved) VALUES (?, ?, ?)"
                        (list id (plist-get old :body) (float-time)))
          (tahiry--exec "DELETE FROM history WHERE card = ? AND id NOT IN
                          (SELECT id FROM history WHERE card = ? ORDER BY id DESC LIMIT ?)"
                        (list id id tahiry--history-limit)))
        ;; The column names come from the `pcase' above, never from the caller.
        (tahiry--exec (format "UPDATE cards SET %s, updated = ? WHERE id = ?"
                              (string-join (nreverse sets) ", "))
                      (append (nreverse values) (list (float-time) id))))
      t)))

(defun tahiry-card-history (id)
  "Return the old bodies of card ID as a list of (BODY SAVED), the newest first."
  (tahiry--select "SELECT body, saved FROM history WHERE card = ? ORDER BY id DESC"
                  (list id)))

(defun tahiry-all-tags ()
  "Return the sorted list of the tags of all cards."
  (sort (delete-dups
         (mapcan (lambda (row) (tahiry-tags-list (car row)))
                 (tahiry--select "SELECT DISTINCT tags FROM cards WHERE tags != ''")))
        #'string<))

(defun tahiry--fts-query (text)
  "Return the FTS5 query for the words of TEXT, each word as a prefix.
Each word is a quoted string, so no word can be an FTS5 operator."
  (mapconcat (lambda (word)
               (concat "\"" (string-replace "\"" "\"\"" word) "\"*"))
             (split-string text nil t) " "))

(cl-defun tahiry-search (&optional text &key tag archived (limit 500))
  "Return the cards that match TEXT and TAG, the last updated first.
TEXT is words; each word matches the start of a word of the title, the
body or the tags.  TAG is one tag.  ARCHIVED non-nil also returns the
archived cards.  Each card is a plist of `tahiry-card' with :snippet,
a part of the body with the matches between the characters 1 and 2."
  (let* ((query (and text (tahiry--fts-query text)))
         (cols (mapconcat (lambda (c) (concat "c." (symbol-name c))) tahiry--card-columns ", "))
         (sql (concat "SELECT " cols ", "
                      (if (string-empty-p (or query "")) "NULL"
                        "snippet(cards_fts, 1, char(1), char(2), '...', 12)")
                      " FROM cards c"
                      (if (string-empty-p (or query "")) ""
                        " JOIN cards_fts ON cards_fts.rowid = c.rowid AND cards_fts MATCH ?")
                      " WHERE (? OR c.archived = 0)"
                      (if tag " AND instr(c.tags, ?) > 0" "")
                      " ORDER BY c.updated DESC LIMIT ?"))
         (values (append (unless (string-empty-p (or query "")) (list query))
                         (list (if archived 1 0))
                         (and tag (list (concat ":" tag ":")))
                         (list limit))))
    (mapcar (lambda (row)
              (append (tahiry--card-plist row) (list :snippet (car (last row)))))
            (tahiry--select sql values))))

;;; Boards in the database

(defun tahiry-board-create (name)
  "Add a board named NAME to the database and return its ID."
  (tahiry--exec "INSERT INTO boards (name, opened) VALUES (?, ?)" (list name (float-time)))
  (caar (tahiry--select "SELECT id FROM boards WHERE name = ?" (list name))))

(defun tahiry-boards ()
  "Return the boards as a list of (ID NAME), the last opened first."
  (tahiry--select "SELECT id, name FROM boards ORDER BY opened DESC, id"))

(defun tahiry--board-row (id)
  "Return (NAME VIEW APPEARANCE BACKGROUND PATTERN DIRECTORY) of board ID."
  (car (tahiry--select "SELECT name, view, appearance, background, pattern, directory
                        FROM boards WHERE id = ?" (list id))))

(defun tahiry-board-name (id)
  "Return the name of board ID."
  (car (tahiry--board-row id)))

(defun tahiry-card-boards (card)
  "Return the IDs of the boards that have a placement of CARD."
  (mapcar #'car (tahiry--select "SELECT board FROM placements WHERE card = ?" (list card))))

;;; Board buffers

(defvar-local tahiry--board nil "ID of the board of this buffer.")
(defvar-local tahiry--dirty-nodes nil "Hash table of the dirty node IDs.")
(defvar-local tahiry--dirty-edges nil "Hash table of the dirty edge IDs.")
(defvar-local tahiry--dirty-board nil "Non-nil when the board settings changed.")
(defvar-local tahiry--timer nil "Timer of the next `tahiry-flush', or nil.")

(defun tahiry--boards ()
  "Return the live board buffers of tahiry."
  (cl-remove-if-not (lambda (b) (buffer-local-value 'tahiry--board b)) (buffer-list)))

(defun tahiry--board-buffer (id)
  "Return the live buffer of board ID, or nil."
  (cl-find id (tahiry--boards) :key (lambda (b) (buffer-local-value 'tahiry--board b))))

(defun tahiry--node-card (node)
  "Return the card ID of NODE, or nil."
  (plist-get (rary-node-data node) :card))

(defun tahiry--persistent-p (node)
  "Return non-nil when NODE goes to the database: a card or a frame."
  (and node (not (eq (rary-node-format node) 'live))
       (not (plist-get (rary-node-data node) :tahiry-run))
       (memq (rary-node-kind node) '(card text frame))))

(defun tahiry--card-node (card)
  "Return the node of CARD on the current board, or nil."
  (cl-find card (rary-nodes) :key #'tahiry--node-card :test #'equal))

(defun tahiry--tag-markup (tags)
  "Return the Pango markup line of the tag string TAGS, or nil."
  (when-let* ((list (tahiry-tags-list tags)))
    (concat "\n<span size=\"small\">"
            (mapconcat (lambda (tag)
                         (let ((color (cdr (assoc tag tahiry-tag-colors))))
                           (if color
                               (format "<span foreground=\"%s\"><b>#%s</b></span>"
                                       (xml-escape-string (if (string-prefix-p "#" color) color
                                                            (apply #'format "#%02x%02x%02x"
                                                                   (mapcar (lambda (c) (/ c 257))
                                                                           (color-values color)))))
                                       (xml-escape-string tag))
                             (format "<span alpha=\"62%%\">#%s</span>" (xml-escape-string tag)))))
                       list "  ")
            "</span>")))

(defun tahiry--format (node)
  "Return the body of the card NODE as Pango markup: its text, then its tags."
  (concat (rary-text-format node)
          (tahiry--tag-markup (plist-get (rary-node-data node) :tags))))

(defun tahiry--node-plist (card)
  "Return the node keys :title :text :format :color for the CARD plist."
  (list :title (plist-get card :title) :text (plist-get card :body)
        :format (plist-get card :format) :color (plist-get card :color)))

(defun tahiry--data-json (data)
  "Return the node or edge DATA as JSON without the keys of tahiry, or nil."
  (let ((plist (cl-loop for (k v) on data by #'cddr
                        unless (or (memq k '(:card :tags)) (null v)) nconc (list k v))))
    (and plist (condition-case nil (json-serialize plist) (error nil)))))

(defun tahiry--json-data (json)
  "Return the data plist of the JSON string, or nil."
  (and json (condition-case nil
                (json-parse-string json :object-type 'plist :array-type 'list
                                   :null-object nil :false-object nil)
              (error nil))))

(defun tahiry--load (board)
  "Fill the current buffer with the nodes and the edges of BOARD."
  (pcase-let* ((`(,_name ,view ,appearance ,background ,pattern ,_dir) (tahiry--board-row board))
               (rary-inhibit-change-hooks t)
               (rary-inhibit-undo t))
    (rary-add-nodes
     (mapcar (lambda (row)
               (pcase-let ((`(,node ,card ,x ,y ,w ,h ,kind ,title ,color ,data ,title2
                                    ,body ,format ,tags ,ccolor)
                            row))
                 (append (list :id node :x x :y y :w w :h h :kind (intern kind))
                         (if card
                             (list :title title2 :text body :format (intern format)
                                   :color ccolor
                                   :data (append (list :card card :tags tags)
                                                 (tahiry--json-data data)))
                           (list :title title :color color :data (tahiry--json-data data))))))
             (tahiry--select
              "SELECT p.node, p.card, p.x, p.y, p.w, p.h, p.kind, p.title, p.color, p.data,
                      c.title, c.body, c.format, c.tags, c.color
               FROM placements p LEFT JOIN cards c ON c.id = p.card
               WHERE p.board = ? ORDER BY p.z" (list board))))
    (pcase-dolist (`(,id ,src ,dst ,label ,kind ,color ,data)
                   (tahiry--select "SELECT id, src, dst, label, kind, color, data FROM edges
                                    WHERE board = ?" (list board)))
      (when (and (rary-node src) (rary-node dst))
        (rary-add-edge src dst :id id :label label :kind (intern kind) :color color
                       :data (tahiry--json-data data))))
    (when appearance
      (rary-set-appearance (intern appearance)))
    (rary-set-background :color background :pattern (and pattern (intern pattern)))
    (pcase (and view (tahiry--json-data view))
      (`(,x ,y ,zoom) (rary-set-view x y zoom)))))

(defun tahiry--new-node (x y)
  "Add a new card node centered on world X, Y and return its ID.
This is `rary-new-node-function' on a board of tahiry."
  (let* ((id (rary-add-node :title tahiry--new-title :format tahiry-default-format))
         (n (rary-node id)))
    (rary-move-node id (- x (/ (rary-node-w n) 2.0)) (- y (/ (rary-node-h n) 2.0)))
    id))

(defun tahiry--changed (_op type id)
  "Mark the node or the edge ID dirty.  This is in `rary-change-functions'.
TYPE is `node' or `edge'.  ID can be a list of IDs."
  (let ((table (if (eq type 'node) tahiry--dirty-nodes tahiry--dirty-edges)))
    (dolist (i (ensure-list id))
      (puthash i t table)))
  (tahiry--schedule))

(defun tahiry--board-changed ()
  "Mark the board settings dirty.  This is in `rary-board-changed-hook'."
  (setq tahiry--dirty-board t)
  (tahiry--schedule))

(defun tahiry--schedule ()
  "Start the timer of `tahiry-flush' again."
  (when (timerp tahiry--timer)
    (cancel-timer tahiry--timer))
  (setq tahiry--timer (run-with-timer tahiry-save-delay nil #'tahiry--flush-buffer
                                      (current-buffer))))

(defun tahiry--flush-buffer (buf)
  "Run `tahiry-flush' in BUF when it is live."
  (when (buffer-live-p buf)
    (with-current-buffer buf
      (tahiry-flush))))

(defun tahiry--save-board ()
  "Write the view, the appearance and the background of the board."
  (pcase-let ((`(:color ,color :pattern ,pattern) (rary-background)))
    (tahiry--exec "UPDATE boards SET view = ?, appearance = ?, background = ?, pattern = ?
                   WHERE id = ?"
                  (list (json-serialize (vconcat (rary-view)))
                        (symbol-name (rary-appearance)) color (symbol-name pattern)
                        tahiry--board))))

(defun tahiry--save-card-node (node seen)
  "Write the card of NODE; give NODE a new card when it has none.
SEEN is a hash table of the cards of the nodes of this flush.  A second
node of the same card on one board (a paste, a duplicate) gets a copy
of the card.  Return the list of the changed card IDs."
  (let* ((id (rary-node-id node))
         (card (tahiry--node-card node))
         (row (and card (tahiry-card card)))
         (other (and card (or (gethash card seen)
                              (caar (tahiry--select "SELECT node FROM placements WHERE board = ?
                                                     AND card = ? AND node != ?"
                                                    (list tahiry--board card id))))))
         (fields (list :title (or (rary-node-title node) "") :body (or (rary-node-text node) "")
                       :format (if (eq (rary-node-format node) 'markdown) 'markdown 'org)
                       :color (rary-node-color node))))
    (cond
     ((or (null card) other)
      (let ((new (apply #'tahiry-card-create
                        :tags (and row (tahiry-tags-list (plist-get row :tags))) fields))
            (rary-inhibit-change-hooks t)
            (rary-inhibit-undo t))
        (rary-update-node id :data (plist-put (plist-put (copy-sequence (rary-node-data node))
                                                         :card new)
                                              :tags (if row (plist-get row :tags) "")))
        (puthash new id seen)
        nil))
     ((null row)
      ;; The card is gone (an undo after its delete): make it again.
      (apply #'tahiry-card-create :id card fields)
      (puthash card id seen)
      nil)
     (t
      (puthash card id seen)
      (and (apply #'tahiry-card-update card fields) (list card))))))

(defun tahiry-flush ()
  "Write the dirty nodes and edges of the current board in one transaction.
Then show the changed cards on the other boards."
  (when (timerp tahiry--timer)
    (cancel-timer tahiry--timer))
  (setq tahiry--timer nil)
  (when (and tahiry--board (or (> (hash-table-count tahiry--dirty-nodes) 0)
                               (> (hash-table-count tahiry--dirty-edges) 0)
                               tahiry--dirty-board))
    (let ((seen (make-hash-table :test #'equal))
          (z (make-hash-table :test #'equal))
          changed gone)
      (cl-loop for n in (rary-nodes) for i from 0 do (puthash (rary-node-id n) i z))
      (tahiry--transaction
        (maphash
         (lambda (id _)
           (let ((node (rary-node id)))
             (if (not (tahiry--persistent-p node))
                 (progn
                   (when-let* ((card (caar (tahiry--select
                                            "SELECT card FROM placements WHERE board = ? AND node = ?"
                                            (list tahiry--board id)))))
                     (push card gone))
                   (tahiry--exec "DELETE FROM placements WHERE board = ? AND node = ?"
                                 (list tahiry--board id)))
               (let ((card (and (not (eq (rary-node-kind node) 'frame))
                                (progn (setq changed (append (tahiry--save-card-node node seen)
                                                             changed))
                                       (tahiry--node-card node)))))
                 (tahiry--exec
                  "INSERT INTO placements (board, node, card, x, y, w, h, z, kind, title, color, data)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                   ON CONFLICT (board, node) DO UPDATE SET card = excluded.card, x = excluded.x,
                     y = excluded.y, w = excluded.w, h = excluded.h, z = excluded.z,
                     kind = excluded.kind, title = excluded.title, color = excluded.color,
                     data = excluded.data"
                  (list tahiry--board id card (rary-node-x node) (rary-node-y node)
                        (rary-node-w node) (rary-node-h node) (gethash id z)
                        (symbol-name (rary-node-kind node))
                        (and (not card) (rary-node-title node))
                        (and (not card) (rary-node-color node))
                        (tahiry--data-json (rary-node-data node))))))))
         tahiry--dirty-nodes)
        ;; ponytail: the z-order of all nodes on each flush; a raise moves
        ;; all indexes.  Keep only the changed ones if boards get very large.
        (maphash (lambda (id i)
                   (tahiry--exec "UPDATE placements SET z = ? WHERE board = ? AND node = ?"
                                 (list i tahiry--board id)))
                 z)
        (maphash
         (lambda (id _)
           (let ((edge (rary-edge id)))
             (if (not (and edge (tahiry--persistent-p (rary-node (rary-edge-from edge)))
                           (tahiry--persistent-p (rary-node (rary-edge-to edge)))))
                 (tahiry--exec "DELETE FROM edges WHERE board = ? AND id = ?"
                               (list tahiry--board id))
               (tahiry--exec
                "INSERT OR REPLACE INTO edges (board, id, src, dst, label, kind, color, data)
                 VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
                (list tahiry--board id (rary-edge-from edge) (rary-edge-to edge)
                      (rary-edge-label edge) (symbol-name (rary-edge-kind edge))
                      (rary-edge-color edge) (tahiry--data-json (rary-edge-data edge)))))))
         tahiry--dirty-edges)
        ;; An empty new card that leaves its last board leaves the library too.
        (dolist (card gone)
          (tahiry--exec "DELETE FROM cards WHERE id = ? AND body = '' AND title = ?
                         AND NOT EXISTS (SELECT 1 FROM placements WHERE card = ?)"
                        (list card tahiry--new-title card)))
        (tahiry--save-board))
      (clrhash tahiry--dirty-nodes)
      (clrhash tahiry--dirty-edges)
      (setq tahiry--dirty-board nil)
      (dolist (card (delete-dups changed))
        (tahiry--show-card card (current-buffer)))
      (run-hooks 'tahiry-cards-changed-hook))))

(defvar tahiry-cards-changed-hook nil
  "Normal hook run after cards change in the database.
The library uses it to show the new state.")

(defun tahiry--show-card (card &optional except)
  "Show the database state of CARD on all boards, except the buffer EXCEPT."
  (when-let* ((row (tahiry-card card)))
    (dolist (buf (tahiry--boards))
      (unless (eq buf except)
        (with-current-buffer buf
          (when-let* ((node (tahiry--card-node card)))
            (let ((rary-inhibit-change-hooks t)
                  (rary-inhibit-undo t))
              (apply #'rary-update-node (rary-node-id node)
                     :data (plist-put (copy-sequence (rary-node-data node))
                                      :tags (plist-get row :tags))
                     (tahiry--node-plist row)))))))))

(defun tahiry--killed ()
  "Write the board before its buffer goes.  This is in `kill-buffer-hook'."
  (tahiry-flush)
  (tahiry--save-board))

(defun tahiry--flush-all ()
  "Write all boards.  This is in `kill-emacs-hook'."
  (dolist (buf (tahiry--boards))
    (with-current-buffer buf
      (tahiry-flush)
      (tahiry--save-board))))

(add-hook 'kill-emacs-hook #'tahiry--flush-all)

(defvar-keymap tahiry-board-mode-map
  :parent rary-mode-map
  "t" #'tahiry-set-tags
  "a" #'tahiry-send-to-agent
  "b" #'tahiry-switch-board
  "j" #'tahiry-find
  "/" #'tahiry-library
  "s" #'tahiry-library
  "h" #'tahiry-history)

(define-derived-mode tahiry-board-mode rary-mode "Tahiry"
  "Major mode of a board of tahiry.
The cards of the board come from the database, and each change goes
back to it.  Keys of rary boards work, and:

\\{tahiry-board-mode-map}"
  (setq-local default-directory (file-name-as-directory (expand-file-name tahiry-directory))
              rary-new-node-function #'tahiry--new-node
              rary-format-functions (append '((org . tahiry--format) (markdown . tahiry--format))
                                            rary-format-functions)
              tahiry--dirty-nodes (make-hash-table :test #'equal)
              tahiry--dirty-edges (make-hash-table :test #'equal))
  ;; ponytail: rary has no public setter for the assets directory of a
  ;; board without a file.  The images of the cards go to assets/ of
  ;; `tahiry-directory', and the kill of the board must not delete them.
  (setq-local rary-image--temp (file-name-as-directory (expand-file-name "assets" tahiry-directory)))
  (make-directory rary-image--temp t)
  (add-hook 'kill-buffer-hook #'tahiry--killed nil t)
  (add-hook 'rary-context-menu-functions #'tahiry--context-menu 95 t))

(defun tahiry--keep-assets ()
  "Keep the images when the board buffer goes.
`rary-mode-hook' adds a kill function that deletes a temporary assets
directory; `tahiry-board-mode-hook' runs after it."
  (remove-hook 'kill-buffer-hook #'rary-image--kill t))

(add-hook 'tahiry-board-mode-hook #'tahiry--keep-assets)

(defun tahiry-open-board (board)
  "Show board BOARD (an ID) in the selected window and return its buffer."
  (let ((buf (or (tahiry--board-buffer board)
                 (let ((buf (generate-new-buffer (format "*tahiry: %s*" (tahiry-board-name board)))))
                   (with-current-buffer buf
                     (tahiry-board-mode)
                     (setq tahiry--board board)
                     (tahiry--load board)
                     (add-hook 'rary-change-functions #'tahiry--changed nil t)
                     (add-hook 'rary-board-changed-hook #'tahiry--board-changed nil t))
                   buf))))
    (tahiry--exec "UPDATE boards SET opened = ? WHERE id = ?" (list (float-time) board))
    (pop-to-buffer-same-window buf)
    ;; A board that was hidden can miss a draw (a theme change): draw it.
    (with-current-buffer buf
      (rary-redraw))
    (unless (nth 1 (tahiry--board-row board))
      ;; No saved view: fit the cards to the window, once it has its size.
      (redisplay)
      (tahiry--fit-view))
    buf))

(defun tahiry--fit-view ()
  "Show all nodes of the board, at a zoom of 1.25 at most."
  (when-let* ((nodes (rary-nodes))
              (win (get-buffer-window (current-buffer))))
    ;; ponytail: logical pixels of the window; a HiDPI scale is not counted.
    (let* ((x0 (apply #'min (mapcar #'rary-node-x nodes)))
           (y0 (apply #'min (mapcar #'rary-node-y nodes)))
           (x1 (apply #'max (mapcar (lambda (n) (+ (rary-node-x n) (rary-node-w n))) nodes)))
           (y1 (apply #'max (mapcar (lambda (n) (+ (rary-node-y n) (rary-node-h n))) nodes)))
           (w (window-body-width win t))
           (h (window-body-height win t))
           (zoom (max 0.1 (min 1.25 (/ (- w 96.0) (- x1 x0)) (/ (- h 96.0) (- y1 y0))))))
      (rary-set-view (- (/ (+ x0 x1) 2.0) (/ w 2.0 zoom)) (- (/ (+ y0 y1) 2.0) (/ h 2.0 zoom))
                     zoom))))

(defun tahiry--current-board ()
  "Return the board buffer of the selected window, else the last used one, or nil."
  (if tahiry--board (current-buffer)
    (car (tahiry--boards))))

(defun tahiry--board-check ()
  "Signal a `user-error' when the current buffer is not a board of tahiry."
  (unless tahiry--board
    (user-error "Not a board of tahiry")))

;;;###autoload
(defun tahiry ()
  "Open the last board of tahiry, or the board \"Inbox\" at the first run."
  (interactive)
  (tahiry-open-board (or (caar (tahiry-boards)) (tahiry-board-create "Inbox"))))

(defun tahiry--read-board (prompt &optional new)
  "Read a board name with PROMPT and return its ID.
With NEW non-nil, the choice \"New board...\" reads a name and makes a board."
  (let* ((boards (tahiry-boards))
         (names (append (mapcar #'cadr boards) (and new '("New board..."))))
         (choice (completing-read prompt names nil t)))
    (if (and new (equal choice "New board..."))
        (let ((name (string-trim (read-string "Name of the new board: "))))
          (when (string-empty-p name)
            (user-error "A board needs a name"))
          (when (assoc name (mapcar #'reverse boards))
            (user-error "A board named %s exists" name))
          (tahiry-board-create name))
      (car (cl-find choice boards :key #'cadr :test #'equal)))))

(defun tahiry-switch-board (board)
  "Show BOARD.  Interactively, read its name, or \"New board...\"."
  (interactive (list (tahiry--read-board "Board: " t)))
  (when tahiry--board
    (tahiry-flush)
    (tahiry--save-board))
  (tahiry-open-board board))

(defun tahiry-rename-board (board name)
  "Rename BOARD to NAME."
  (interactive
   (let ((board (or tahiry--board (tahiry--read-board "Rename board: "))))
     (list board (read-string "New name: " (tahiry-board-name board)))))
  (tahiry--exec "UPDATE boards SET name = ? WHERE id = ?" (list (string-trim name) board))
  (when-let* ((buf (tahiry--board-buffer board)))
    (with-current-buffer buf
      (rename-buffer (format "*tahiry: %s*" (string-trim name)) t))))

(defun tahiry-delete-board (board &optional confirm)
  "Delete BOARD and its placements.  The cards stay in the library.
With CONFIRM non-nil (always for an interactive call), ask first."
  (interactive (list (or tahiry--board (tahiry--read-board "Delete board: ")) t))
  (when (or (not confirm)
            (yes-or-no-p (format "Delete the board %s? The cards stay in the library. "
                                 (tahiry-board-name board))))
    (when-let* ((buf (tahiry--board-buffer board)))
      (with-current-buffer buf
        (remove-hook 'kill-buffer-hook #'tahiry--killed t)
        (setq tahiry--board nil))
      (kill-buffer buf))
    (tahiry--exec "DELETE FROM boards WHERE id = ?" (list board))))

(defun tahiry-set-board-directory (dir)
  "Set the working directory DIR of the agents of the current board."
  (interactive (progn (tahiry--board-check)
                      (list (read-directory-name "Agent directory of this board: "
                                                 (tahiry-board-directory) nil t))))
  (tahiry--board-check)
  (tahiry--exec "UPDATE boards SET directory = ? WHERE id = ?"
                (list (abbreviate-file-name (file-name-as-directory dir)) tahiry--board)))

(defun tahiry-board-directory ()
  "Return the agent directory of the current board: its option, else \"~/\"."
  (or (nth 5 (tahiry--board-row tahiry--board)) "~/"))

;;; Cards on the board

(defun tahiry-free-spot (x y w h &optional ignore)
  "Return (X Y): the free place nearest to X, Y for a box of W x H.
Free means 24 units or more from all nodes but the node IGNORE.  The
search goes right and down from X, Y on a grid of 80 x 40 units."
  (let ((boxes (cl-loop for n in (rary-nodes)
                        unless (equal (rary-node-id n) ignore)
                        collect (list (- (rary-node-x n) 24) (- (rary-node-y n) 24)
                                      (+ (rary-node-x n) (rary-node-w n) 24)
                                      (+ (rary-node-y n) (rary-node-h n) 24))))
        best)
    (dotimes (i 12)
      (dotimes (j 24)
        (let ((cx (+ x (* i 80))) (cy (+ y (* j 40))) (d (+ (* i i 6400) (* j j 1600))))
          (unless (or (and best (>= d (car best)))
                      (cl-some (lambda (b) (and (< cx (nth 2 b)) (< (nth 0 b) (+ cx w))
                                                (< cy (nth 3 b)) (< (nth 1 b) (+ cy h))))
                               boxes))
            (setq best (list d cx cy))))))
    (if best (cdr best) (list x y))))

(defun tahiry--selected-card ()
  "Return the node of the single selected card, or signal a `user-error'."
  (tahiry--board-check)
  (let ((node (rary-node (car (or (rary-selected-nodes) (user-error "Select a card"))))))
    (unless (and (tahiry--persistent-p node) (not (eq (rary-node-kind node) 'frame)))
      (user-error "Select a card"))
    (tahiry-flush)
    node))

(defun tahiry-place-card (card)
  "Show CARD on the current board: reveal its node, or add it at the center.
Return the node ID."
  (tahiry--board-check)
  (if-let* ((node (tahiry--card-node card)))
      (progn (rary-select (list (rary-node-id node)))
             (rary-reveal-node (rary-node-id node))
             (rary-node-id node))
    (let* ((row (or (tahiry-card card) (error "Unknown card: %s" card)))
           (rary-new-node-function
            (lambda (x y)
              (let ((id (apply #'rary-add-node
                               :data (list :card card :tags (plist-get row :tags))
                               (tahiry--node-plist row))))
                (rary-node-fit-height id)
                (let ((n (rary-node id)))
                  (rary-move-node id (- x (/ (rary-node-w n) 2.0)) (- y (/ (rary-node-h n) 2.0))))
                id))))
      (rary-new-node))))

(defun tahiry-set-tags (node tags)
  "Set the TAGS (a list of strings) of the card of NODE.
Interactively, read them with completion of the existing tags."
  (interactive
   (let* ((node (tahiry--selected-card))
          (old (tahiry-tags-list (plist-get (tahiry-card (tahiry--node-card node)) :tags))))
     (list node (tahiry-read-tags old))))
  (tahiry-card-update (tahiry--node-card node) :tags tags)
  (tahiry--show-card (tahiry--node-card node))
  (run-hooks 'tahiry-cards-changed-hook))

(defun tahiry-read-tags (old)
  "Read a list of tags with completion; OLD is the initial list."
  (let* ((crm-separator "[ \t]*[,:][ \t]*")
         (tags (completing-read-multiple "Tags (comma between tags): " (tahiry-all-tags)
                                         nil nil (and old (string-join old ",")))))
    (delete-dups
     (mapcar (lambda (tag)
               (unless (string-match-p "\\`[[:alnum:]_@#%-]+\\'" tag)
                 (user-error "A tag has letters, digits and _@#%%- only: %s" tag))
               tag)
             (cl-remove-if #'string-empty-p (mapcar #'string-trim tags))))))

(defun tahiry-history (node)
  "Show the old bodies of the card of NODE in a buffer, the newest first."
  (interactive (list (tahiry--selected-card)))
  (let* ((card (tahiry--node-card node))
         (row (tahiry-card card)))
    (with-current-buffer (get-buffer-create "*tahiry history*")
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (format "#+TITLE: History of %s\n\n" (plist-get row :title)))
        (pcase-dolist (`(,body ,saved) (tahiry-card-history card))
          (insert (format "* %s\n%s\n\n" (format-time-string "%F %T" saved) body)))
        (when (null (tahiry-card-history card))
          (insert "No old versions.\n")))
      (org-mode)
      (setq buffer-read-only t)
      (goto-char (point-min))
      (pop-to-buffer (current-buffer)))))

(defun tahiry--context-menu (menu hit _x _y)
  "Add the card items to the context MENU of HIT.
This is in `rary-context-menu-functions' of a board of tahiry."
  (when-let* ((id (and (eq (car hit) 'node) (cadr hit)))
              (node (rary-node id))
              ((tahiry--node-card node)))
    (define-key-after menu [tahiry-sep] '(menu-item "--"))
    (define-key-after menu [tahiry-send]
      '(menu-item "Send to agent..." tahiry-send-to-agent :keys "a"))
    (define-key-after menu [tahiry-tags] '(menu-item "Tags..." tahiry-set-tags :keys "t"))
    (define-key-after menu [tahiry-history] '(menu-item "History" tahiry-history :keys "h")))
  menu)

;;; Action bar

(defconst tahiry--icons
  (expand-file-name "icons" (file-name-directory (or load-file-name buffer-file-name "")))
  "Directory of the icons of tahiry.")

(defun tahiry--card-buttons (node)
  "Return the Send and Tags buttons of the action bar of the card NODE."
  (when (and tahiry--board (tahiry--node-card node))
    (list (list :key 'tahiry-send :icon (expand-file-name "send.svg" tahiry--icons)
                :tip "Send to agent (a)"
                :run (lambda (id) (rary-select (list id))
                       (call-interactively #'tahiry-send-to-agent)))
          (list :key 'tahiry-tags :icon (expand-file-name "tag.svg" tahiry--icons)
                :tip "Tags (t)"
                :run (lambda (id) (rary-select (list id))
                       (call-interactively #'tahiry-set-tags))))))

(defun tahiry--bar-buttons (orig node)
  "Call ORIG, the button function of rary, for NODE.
On a card of tahiry, put Send and Tags after Edit, in place of Copy and
Duplicate: a bar has 6 buttons at most, and rary gives 6 to a card."
  (if (not (and tahiry--board (tahiry--node-card node)))
      (funcall orig node)
    (let ((own (cl-remove-if (lambda (b) (memq (plist-get b :key) '(copy duplicate)))
                             (let ((rary-node-actions-functions nil))
                               (funcall orig node)))))
      (ntake 6 (cons (car own) (append (tahiry--card-buttons node) (cdr own)))))))

;; ponytail: rary cuts the buttons of `rary-node-actions-functions' when
;; its own 6 buttons fill the bar, and has no public way to drop one.
;; This advice on a private function is the gap; see the README.
(with-eval-after-load 'rary-actions
  (advice-add 'rary-actions--buttons :around #'tahiry--bar-buttons))

;;; Find

(defun tahiry--card-choices (cards)
  "Return an alist (LABEL . ID) for the CARDS plists."
  (mapcar (lambda (c)
            (cons (format "%s  %s" (if (string-empty-p (plist-get c :title)) "(no title)"
                                     (plist-get c :title))
                          (propertize (plist-get c :tags) 'face 'shadow))
                  (plist-get c :id)))
          cards))

(defun tahiry-find (card)
  "Show CARD on the current board.  Interactively, read its title."
  (interactive
   (let* ((choices (tahiry--card-choices (tahiry-search)))
          (label (completing-read "Card: " choices nil t)))
     (list (cdr (assoc label choices)))))
  (unless (tahiry--current-board)
    (tahiry))
  (with-current-buffer (tahiry--current-board)
    (unless (get-buffer-window (current-buffer))
      (pop-to-buffer-same-window (current-buffer)))
    (tahiry-place-card card)))

(autoload 'tahiry-library "tahiry-library" "Show the library of the cards." t)
(autoload 'tahiry-send-to-agent "tahiry-agent" "Send the selected card to an agent." t)

(provide 'tahiry)
;;; tahiry.el ends here
