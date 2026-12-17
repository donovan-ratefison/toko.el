;;; toko.el --- A card workspace on rary boards  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; Author: Donovan
;; Version: 0.4.0
;; Package-Requires: ((emacs "32.0") (rary "0.3.1"))
;; Keywords: outlines, tools
;; URL: https://github.com/donovan-ratefison/toko.el
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; Toko keeps cards (Org or Markdown text with tags) in one SQLite
;; database and shows them on rary boards.  A card can be on several
;; boards: each place is a placement.  An edit of a card shows on all
;; boards.  The library (toko-library.el) finds cards with a full
;; text search, and toko-agent.el sends a card to a command line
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
(require 'rary-panel)
(require 'xml)
(require 'crm)

(defvar rary-image-assets-directory)
(defvar image-convert-to-format)
(declare-function image-convert "image-converter" (image &optional image-format))

(defgroup toko nil
  "Card workspace on rary boards."
  :group 'applications)

(defcustom toko-directory
  (expand-file-name "toko.el/" (or (getenv "XDG_DATA_HOME") "~/.local/share"))
  "Directory of the database file toko.db and of the images of the cards.
The images go in its subdirectory assets/."
  :type 'directory)

(defface toko-card '((t :inherit variable-pitch))
  "Face of the text of the cards on a board: its family and height.
Code blocks on the cards stay monospace."
  :group 'toko)

(defcustom toko-default-format 'org
  "Format of new cards: `org' or `markdown'.
The Board look panel (`toko-look') changes it and saves it in the
database: the saved value wins when toko opens the database."
  :type '(choice (const org) (const markdown)))

(defvar toko-appearance 'auto
  "The light or dark state of all of toko: `auto', `light' or `dark'.
`auto' follows the Emacs theme (`toko-look-dark-p').  The boards, the
threads, the history, the editors, the panels and the frame of `make
run' show it.  Use `toko-set-appearance' to change it: the setting
appearance of the database keeps it.")

(defcustom toko-tag-colors nil
  "Alist (TAG . COLOR) of the tag colors on the cards.
COLOR is a color name or #RRGGBB.  A tag without a color is dim.
Obsolete: the first open of a database copies these colors to its
table tags."
  :type '(alist :key-type string :value-type color))

(make-obsolete-variable 'toko-tag-colors
                        "tag colors live in the table tags of the database: use `toko-tags'."
                        "0.2.0")

(defcustom toko-minimap t
  "Non-nil means that a board shows the minimap at the bottom right.
A board keeps its own choice of `toko-toggle-minimap': this option is
the value of a board that has none."
  :type 'boolean)

(defcustom toko-save-delay 0.4
  "Seconds without a board change before the changes go to the database."
  :type 'number)

(defcustom toko-edit-autosave-delay 1.0
  "Seconds without a key in the editor of a card before the editor saves.
The save writes the text to the card and keeps the editor open.  A
session of the editor keeps one old body in the history.  Nil means no
automatic save."
  :type '(choice (number :tag "Seconds") (const :tag "No automatic save" nil)))

(defcustom toko-board-click-hides-windows t
  "Non-nil means that a click on an empty board hides the windows around it.
The click must be on the background, out of the cards.  The editors
of the cards of the board save and close.  The other windows of the
frame of the board go, the side windows too, but their buffers stay
open: a draft, a capture or a terminal keeps its state."
  :type 'boolean)

(defcustom toko-backup-count 7
  "Number of daily backups of the database to keep.
The first open of the database in a day copies it to
backups/toko-YYYY-MM-DD.db of `toko-directory', and deletes the older
backups.  0 makes no daily backup."
  :type 'natnum)

(defconst toko--history-limit 50 "Number of old bodies that a card keeps.")
(defconst toko--new-title "New card" "Title of a new card.")

(defvar toko--edit-sessions (make-hash-table :test #'equal)
  "The cards with an open editor: card ID -> `open' or `saved'.
`saved' means that the session put the body of before the edit in the
history: the next saves of the session add no version.")

(defun toko-rary-directory ()
  "Return the directory of the sources of rary.
A link to rary.el (for example in a build directory) leads to its target."
  (file-name-directory (file-truename (or (locate-library "rary.el") (locate-library "rary")))))

;;; Store

(defvar toko--db nil "The open database, or nil.")
(defvar toko--db-file nil "File name of `toko--db'.")
(defvar toko--tags)
(defvar toko--icons)

(defconst toko--migrations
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
        kind TEXT, color INTEGER, data TEXT, PRIMARY KEY (board, id))")
    ;; 2: the conversations of the agents (toko-agent.el).
    ("CREATE TABLE agent_sessions (agent TEXT PRIMARY KEY, session TEXT, updated REAL NOT NULL)"
     "CREATE TABLE threads (card TEXT PRIMARY KEY REFERENCES cards(id) ON DELETE CASCADE,
        parent TEXT REFERENCES cards(id) ON DELETE SET NULL,
        role TEXT NOT NULL, agent TEXT, session TEXT, created REAL NOT NULL)"
     "CREATE INDEX threads_parent ON threads(parent)")
    ;; 3: the sends at a later time (toko-queue.el).
    ("CREATE TABLE scheduled (id INTEGER PRIMARY KEY,
        card TEXT NOT NULL REFERENCES cards(id) ON DELETE CASCADE,
        board INTEGER NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
        agent TEXT NOT NULL, context TEXT NOT NULL, clear INTEGER NOT NULL, at REAL NOT NULL)")
    ;; 4: the Toko IDs of the imported boards and cards (toko-import.el).
    ("CREATE TABLE imports (source TEXT NOT NULL, kind TEXT NOT NULL, id TEXT NOT NULL,
        local TEXT NOT NULL, PRIMARY KEY (source, kind, id))")
    ;; 5: the tags, with their color, style, order and favorite (toko-tags.el).
    ;; The tags of the cards get a row each, in alphabetical order.
    ("CREATE TABLE tags (name TEXT PRIMARY KEY, color TEXT, style TEXT,
        position INTEGER NOT NULL, favorite INTEGER NOT NULL DEFAULT 0)"
     "WITH RECURSIVE split(rest, tag) AS (
        SELECT substr(tags, 2), NULL FROM cards WHERE tags != ''
        UNION ALL
        SELECT substr(rest, instr(rest, ':') + 1), substr(rest, 1, instr(rest, ':') - 1)
          FROM split WHERE rest != '')
      INSERT INTO tags (name, position)
        SELECT tag, row_number() OVER (ORDER BY tag) - 1
          FROM (SELECT DISTINCT tag FROM split WHERE tag != '')")
    ;; 6: the stacks of cards (toko-stack.el).  A card that leaves a
    ;; board leaves its stack on that board.
    ("CREATE TABLE stacks (id TEXT PRIMARY KEY,
        board INTEGER NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
        node TEXT NOT NULL, show TEXT NOT NULL DEFAULT 'last', x REAL, y REAL, created REAL NOT NULL)"
     "CREATE TABLE stack_members (stack TEXT NOT NULL REFERENCES stacks(id) ON DELETE CASCADE,
        card TEXT NOT NULL REFERENCES cards(id) ON DELETE CASCADE,
        position INTEGER NOT NULL, PRIMARY KEY (stack, card), UNIQUE (card))"
     "CREATE TRIGGER placements_stack_ad AFTER DELETE ON placements BEGIN
        DELETE FROM stack_members WHERE card = old.card
          AND stack IN (SELECT id FROM stacks WHERE board = old.board); END")
    ;; 7: the settings (JSON values), the agents added in toko and the
    ;; model of a scheduled send (toko-agent.el).
    ("CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)"
     "CREATE TABLE agents (name TEXT PRIMARY KEY, kind TEXT NOT NULL, program TEXT,
        directory TEXT, args TEXT NOT NULL DEFAULT '[]', models TEXT NOT NULL DEFAULT '[]',
        created REAL NOT NULL)"
     "ALTER TABLE scheduled ADD COLUMN model TEXT")
    ;; 8: the extra arguments of a scheduled send, a JSON list (toko-agent.el).
    ("ALTER TABLE scheduled ADD COLUMN extra TEXT")
    ;; 9: the queued sends, so they survive a restart, and the cards of a
    ;; send of several cards, a JSON list (toko-agent.el, toko-queue.el).
    ("CREATE TABLE queued (id INTEGER PRIMARY KEY,
        card TEXT NOT NULL REFERENCES cards(id) ON DELETE CASCADE,
        board INTEGER NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
        agent TEXT NOT NULL, model TEXT, context TEXT NOT NULL, clear INTEGER NOT NULL,
        extra TEXT, cards TEXT, created REAL NOT NULL)"
     "ALTER TABLE scheduled ADD COLUMN cards TEXT")
    ;; 10: the statistics of an answer, a JSON object: model, duration,
    ;; tokens and cost (toko-agent.el).
    ("ALTER TABLE threads ADD COLUMN stats TEXT")
    ;; 11: the choices of an answer, a JSON array (toko-agent.el).
    ("ALTER TABLE threads ADD COLUMN choices TEXT")
    ;; 12: the files that the run of an answer changed: two git trees
    ;; of its folder (toko-agent.el).
    ("CREATE TABLE changes (card TEXT PRIMARY KEY REFERENCES cards(id) ON DELETE CASCADE,
        dir TEXT NOT NULL, before TEXT NOT NULL, after TEXT NOT NULL, files INTEGER NOT NULL)")
    ;; 13: the reminders of the cards, one per card (toko-remind.el).
    ("CREATE TABLE reminders (card TEXT PRIMARY KEY REFERENCES cards(id) ON DELETE CASCADE,
        at REAL NOT NULL)")
    ;; 14: the status of an answer, `needs-input' or `failed'; NULL is
    ;; `done' (toko-agent.el).
    ("ALTER TABLE threads ADD COLUMN status TEXT")
    ;; 15: the order of the queued sends, which the user can change
    ;; (toko-agent.el).
    ("ALTER TABLE queued ADD COLUMN place INTEGER"
     "UPDATE queued SET place = id")
    ;; 16: the sends to the terminals of hc, so that a restart keeps the
    ;; sends that wait for a reply (toko-herdr-agent.el).  DATA is a JSON
    ;; object with the rest of the run.
    ("CREATE TABLE herdr_sends (id TEXT PRIMARY KEY,
        card TEXT NOT NULL REFERENCES cards(id) ON DELETE CASCADE,
        board INTEGER NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
        address TEXT NOT NULL, machine TEXT, reply TEXT NOT NULL, sent REAL NOT NULL,
        state TEXT NOT NULL, x REAL, y REAL, data TEXT)"))
  "Schema steps.  Step N brings the database to `user_version' N.
Add a new step at the end; never change an old one.")

(defun toko--migrate (db)
  "Bring DB to the last schema step of `toko--migrations'."
  (let ((version (caar (sqlite-select db "PRAGMA user_version"))))
    (when (> version (length toko--migrations))
      (error "The database has version %d; this toko knows %d"
             version (length toko--migrations)))
    (cl-loop for steps in (nthcdr version toko--migrations)
             for n from (1+ version)
             do (with-sqlite-transaction db
                  (dolist (sql steps)
                    (sqlite-execute db sql))
                  ;; A pragma takes no parameter; N is an integer of this file.
                  (sqlite-execute db (format "PRAGMA user_version = %d" n))))
    (when (< version 5)
      (toko--tags-upgrade db))))

(defvar toko--backup-timer nil
  "The timer that makes the backup of the day while Emacs stays open.")

(defun toko-db ()
  "Return the database of `toko-directory'.  Open it when necessary."
  (let ((file (expand-file-name "toko.db" toko-directory)))
    (unless (and toko--db (equal file toko--db-file))
      (toko-close)
      (make-directory toko-directory t)
      (let ((db (or (sqlite-open file) (error "Cannot open %s" file))))
        (sqlite-pragma db "foreign_keys = ON")
        ;; Before the migration: the backup has the old schema.  A
        ;; database of 20 MB takes about 0.3 s.
        (when (> toko-backup-count 0)
          (toko--backup db))
        ;; Emacs can stay open for days: check each hour too.
        (unless toko--backup-timer
          (setq toko--backup-timer (run-at-time 3600 3600 #'toko--backup-daily)))
        (toko--migrate db)
        (setq toko--db db
              toko--db-file file)
        (when-let* ((format (toko-setting "default-format")))
          (setq toko-default-format (intern format)))
        ;; The place of the editors that the user chose last, else the
        ;; default of rary.
        (let ((place (toko-setting "edit-place")))
          (setq rary-text--edit-place
                (and (member place '("child-frame" "side-window" "bottom-window" "window"))
                     (intern place))))
        (let ((appearance (intern (or (toko-setting "appearance") "auto"))))
          (if (eq appearance toko-appearance)
              (toko--look-faces)
            (setq toko-appearance appearance)
            (toko--look-changed)))
        ;; Each entry point opens the database first: the scheduled
        ;; sends and the reminders come back without a board on the screen.
        (toko-scheduled-restore)
        (toko-remind-restore)
        (toko-herdr-agent-restore)))
    toko--db))

(defun toko--backup-daily ()
  "Make the backup of today of the open database when it has none."
  (when (and toko--db (> toko-backup-count 0))
    (let ((toko-directory (file-name-directory toko--db-file)))
      (toko--backup toko--db))))

(defun toko--backup (db &optional again)
  "Copy DB to backups/toko-YYYY-MM-DD.db of `toko-directory' and return the file.
Do nothing when the backup of today exists, unless AGAIN.  Keep the
`toko-backup-count' newest backups, at least one.  A failure only
shows a message and returns nil."
  (let* ((dir (expand-file-name "backups" toko-directory))
         (file (expand-file-name (format-time-string "toko-%F.db") dir))
         (part (concat file ".part")))
    (when (or again (not (file-exists-p file)))
      (condition-case err
          (progn
            (make-directory dir t)
            ;; A copy that stops leaves no file of today.
            (sqlite-execute db "VACUUM INTO ?" (list part))
            (rename-file part file t)
            (dolist (old (nthcdr (max 1 toko-backup-count)
                                 (nreverse (directory-files dir t "\\`toko-[0-9]\\{4\\}-[0-9][0-9]-[0-9][0-9]\\.db\\'"))))
              (delete-file old))
            file)
        (error (ignore-errors (delete-file part))
               (message "toko: backup failed: %s" (error-message-string err))
               nil)))))

(defun toko-backup-now ()
  "Copy the database to backups/ of `toko-directory' now and say where.
The copy replaces the backup of today."
  (interactive)
  (dolist (buf (toko--boards))
    (with-current-buffer buf (toko-flush)))
  (when-let* ((file (toko--backup (toko-db) t)))
    (message "Backup in %s" (abbreviate-file-name file))))

(defun toko-close ()
  "Close the database."
  (when toko--db
    (sqlite-close toko--db))
  (setq toko--tags nil
        toko--db nil
        toko--db-file nil))

(defun toko--select (sql &optional values)
  "Return the rows of the query SQL with the bound VALUES."
  (sqlite-select (toko-db) sql values))

(defun toko--exec (sql &optional values)
  "Run the statement SQL with the bound VALUES."
  (sqlite-execute (toko-db) sql values))

(defun toko-setting (key)
  "Return the value of the setting KEY, or nil.
The value is the JSON of the table settings: an object is a plist, an
array is a list, null and false are nil."
  (toko--json-data (caar (toko--select "SELECT value FROM settings WHERE key = ?" (list key)))))

(defun toko-set-setting (key value)
  "Set the setting KEY to VALUE, a value that `json-serialize' takes.
An array is a vector, null is :null and false is :false."
  (toko--exec "INSERT INTO settings (key, value) VALUES (?, ?)
               ON CONFLICT (key) DO UPDATE SET value = excluded.value"
              (list key (json-serialize value))))

(defvar toko--in-transaction nil "Non-nil inside `toko--transaction'.")

(defmacro toko--transaction (&rest body)
  "Run BODY in one transaction of the database.
Inside another transaction, BODY is part of that one: SQLite has no
nested transactions."
  (declare (indent 0) (debug t))
  `(if toko--in-transaction
       (progn ,@body)
     (let ((toko--in-transaction t))
       (with-sqlite-transaction (toko-db) ,@body))))

;;; Cards

(defconst toko--card-columns
  '(id title body format tags color created updated archived)
  "Columns of the table cards, in the order of `toko--card-plist'.")

(defun toko--card-plist (row)
  "Return the card ROW of `toko--card-columns' as a plist."
  (cl-loop for col in toko--card-columns for v in row
           nconc (list (intern (format ":%s" col))
                       (pcase col
                         ('format (intern v))
                         ('archived (eql v 1))
                         (_ v)))))

(defun toko--new-id (prefix)
  "Return a new unique ID that starts with PREFIX."
  (concat prefix (substring (md5 (format "%s %s %s" (float-time) (random) (emacs-pid))) 0 12)))

(defun toko-tags-string (tags)
  "Return the list TAGS as an Org tag string \":a:b:\", or \"\"."
  (if tags (concat ":" (string-join tags ":") ":") ""))

(defun toko-tag-normalize (name)
  "Return NAME as a tag: trimmed, lower case, other characters as \"-\".
The other characters are all but letters, digits and _@#%-."
  (replace-regexp-in-string "[^[:alnum:]_@#%-]" "-" (downcase (string-trim name))))

(defun toko-tags-list (string)
  "Return the tags of the Org tag STRING as a list."
  (split-string (or string "") ":" t))

(defun toko-card-create (&rest plist)
  "Add a card from PLIST and return its ID.
Keys: :id :title :body :format :tags (a list of strings) :color."
  (let ((id (or (plist-get plist :id) (toko--new-id "c")))
        (now (float-time)))
    (toko--tag-ensure (plist-get plist :tags))
    (toko--exec
     "INSERT INTO cards (id, title, body, format, tags, color, created, updated)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
     (list id (or (plist-get plist :title) "") (or (plist-get plist :body) "")
           (symbol-name (or (plist-get plist :format) toko-default-format))
           (toko-tags-string (plist-get plist :tags))
           (plist-get plist :color) now now))
    id))

(defun toko-card (id)
  "Return card ID as a plist, or nil.
Keys: :id :title :body :format :tags (a string \":a:b:\") :color :created
:updated :archived."
  (when-let* ((row (car (toko--select
                         (format "SELECT %s FROM cards WHERE id = ?"
                                 (mapconcat #'symbol-name toko--card-columns ", "))
                         (list id)))))
    (toko--card-plist row)))

(defun toko-card-update (id &rest plist)
  "Change card ID from PLIST and return non-nil when a value changed.
Keys: :title :body :format :tags (a list) :color :archived.  A new body
keeps the old one in the history (the last 50).  In an edit session of
the card (see `toko--edit-sessions'), only the first new body does."
  (let ((old (or (toko-card id) (error "Unknown card: %s" id)))
        sets values)
    (cl-flet ((db (key val)
                (pcase key
                  (:format (symbol-name val))
                  ;; The old tags are a string, the new ones a list.
                  (:tags (if (listp val) (toko-tags-string val) val))
                  (:archived (if val 1 0))
                  (_ val))))
      (cl-loop for (key val) on plist by #'cddr
               unless (memq key '(:title :body :format :tags :color :archived))
               do (error "Unknown card key: %S" key)
               unless (equal (db key val) (db key (plist-get old key)))
               do (push (concat (substring (symbol-name key) 1) " = ?") sets)
               (push (db key val) values)))
    (when sets
      (toko--transaction
        (toko--tag-ensure (plist-get plist :tags))
        (when (and (plist-member plist :body)
                   (not (equal (plist-get plist :body) (plist-get old :body)))
                   ;; An edit session keeps only the body of before the edit.
                   (not (eq (gethash id toko--edit-sessions) 'saved)))
          (when (gethash id toko--edit-sessions)
            (puthash id 'saved toko--edit-sessions))
          (toko--exec "INSERT INTO history (card, body, saved) VALUES (?, ?, ?)"
                        (list id (plist-get old :body) (float-time)))
          (toko--exec "DELETE FROM history WHERE card = ? AND id NOT IN
                          (SELECT id FROM history WHERE card = ? ORDER BY id DESC LIMIT ?)"
                        (list id id toko--history-limit)))
        ;; The column names come from the list above, never from the caller.
        (toko--exec (format "UPDATE cards SET %s, updated = ? WHERE id = ?"
                              (string-join (nreverse sets) ", "))
                      (append (nreverse values) (list (float-time) id))))
      t)))

(defun toko-card-history (id)
  "Return the old bodies of card ID as a list of (BODY SAVED), the newest first."
  (toko--select "SELECT body, saved FROM history WHERE card = ? ORDER BY id DESC"
                  (list id)))

(defun toko--fts-query (text)
  "Return the FTS5 query for the words of TEXT, each word as a prefix.
Each word is a quoted string, so no word can be an FTS5 operator."
  (mapconcat (lambda (word)
               (concat "\"" (string-replace "\"" "\"\"" word) "\"*"))
             (split-string text nil t) " "))

(cl-defun toko-search (&optional text &key tag board after before archived (limit 500))
  "Return the cards that match TEXT and the filters, the last updated first.
TEXT is words; each word matches the start of a word of the title, the
body or the tags.  TAG is one tag or a list of tags: a card must have
all of them.  BOARD is the ID of a board: a card must be on it.  AFTER
and BEFORE are times: the last update of a card is at AFTER or later,
and before BEFORE.  ARCHIVED non-nil also returns the archived cards.
Each card is a plist of `toko-card' with :snippet, a part of the body
with the matches between the characters 1 and 2."
  (let ((query (and text (split-string text nil t) (toko--fts-query text)))
        (tags (ensure-list tag)))
    (mapcar (lambda (row)
              (append (toko--card-plist row) (list :snippet (car (last row)))))
            (toko--select
             (concat "SELECT "
                     (mapconcat (lambda (c) (concat "c." (symbol-name c))) toko--card-columns ", ")
                     (if query ", snippet(cards_fts, 1, char(1), char(2), '...', 12) FROM cards c
                                  JOIN cards_fts ON cards_fts.rowid = c.rowid AND cards_fts MATCH ?"
                       ", NULL FROM cards c")
                     " WHERE (? OR c.archived = 0)"
                     (mapconcat (lambda (_) " AND instr(c.tags, ?) > 0") tags "")
                     (if board " AND c.id IN (SELECT card FROM placements WHERE board = ?)" "")
                     (if after " AND c.updated >= ?" "")
                     (if before " AND c.updated < ?" "")
                     " ORDER BY c.updated DESC LIMIT ?")
             (append (and query (list query)) (list (if archived 1 0))
                     (mapcar (lambda (tag) (concat ":" tag ":")) tags)
                     (delq nil (list board after before)) (list limit))))))

(defun toko-excerpt (card &optional width)
  "Return the excerpt of the plist CARD of `toko-search' as plain text on one line.
It is the snippet of the search, else the start of the body.  The
match marks, the list, check box and heading marks, the emphasis marks
of Markdown and Org and the link targets go.  WIDTH is the maximum
width, 90 by default."
  (let ((s (or (plist-get card :snippet) (plist-get card :body) "")))
    (dolist (re '(("[\1\2]" . "")
                  ("^[ \t]*\\(?:[-+*#]+\\|[0-9]+[.)]\\)[ \t]+\\(?:\\[[ xX-]\\][ \t]+\\)?" . "")
                  ("\\[\\[[^]]*\\]\\[\\([^]]*\\)\\]\\]" . "\\1") ("\\[\\[\\([^]]*\\)\\]\\]" . "\\1")
                  ("!?\\[\\([^]]*\\)\\]([^)]*)" . "\\1")
                  ;; An emphasis mark at the end, then at the start of a word.
                  ("\\([^*=~`_[:space:]]\\)[*=~`_]+\\($\\|[[:space:].,;:!?)]\\)" . "\\1\\2")
                  ("\\(^\\|[[:space:](]\\)[*=~`_]+\\([^*=~`_[:space:]]\\)" . "\\1\\2")
                  ("[ \t\n]+" . " ")))
      (setq s (replace-regexp-in-string (car re) (cdr re) s)))
    (truncate-string-to-width (string-trim s) (or width 90) nil nil "...")))

;;; Boards in the database

(defun toko-board-create (name)
  "Add a board named NAME to the database and return its ID.
The board gets the look of the setting `default-look' when it exists:
its appearance, background color and pattern (see `toko-look')."
  (let ((look (toko-setting "default-look")))
    (toko--exec "INSERT INTO boards (name, opened, appearance, background, pattern)
                   VALUES (?, ?, ?, ?, ?)"
                (list name (float-time) (plist-get look :appearance) (plist-get look :background)
                      (plist-get look :pattern))))
  (caar (toko--select "SELECT id FROM boards WHERE name = ?" (list name))))

(defun toko-boards ()
  "Return the boards as a list of (ID NAME), the last opened first."
  (toko--select "SELECT id, name FROM boards ORDER BY opened DESC, id"))

(defun toko--board-counts ()
  "Return the boards as a list of (ID NAME COUNT), the last opened first.
COUNT is the number of the cards of the board that are not archived."
  (toko--select "SELECT b.id, b.name, count(c.id) FROM boards b
                   LEFT JOIN placements p ON p.board = b.id
                   LEFT JOIN cards c ON c.id = p.card AND c.archived = 0
                 GROUP BY b.id ORDER BY b.opened DESC, b.id"))

(defun toko--board-row (id)
  "Return (NAME VIEW APPEARANCE BACKGROUND PATTERN DIRECTORY) of board ID."
  (car (toko--select "SELECT name, view, appearance, background, pattern, directory
                        FROM boards WHERE id = ?" (list id))))

(defun toko-board-name (id)
  "Return the name of board ID."
  (car (toko--board-row id)))

(defun toko-card-boards (card)
  "Return the IDs of the boards that have a placement of CARD."
  (mapcar #'car (toko--select "SELECT board FROM placements WHERE card = ?" (list card))))

;;; Tags

(defconst toko-tag-palette
  '(("orange" "#ea580c" "#fb923c") ("violet" "#7c3aed" "#a78bfa")
    ("amber" "#d97706" "#fbbf24") ("teal" "#0d9488" "#2dd4bf")
    ("blue" "#2563eb" "#60a5fa") ("rose" "#e11d48" "#fb7185")
    ("emerald" "#059669" "#34d399") ("zinc" "#52525b" "#a1a1aa"))
  "The 8 tag colors of Toko: (NAME LIGHT DARK).
LIGHT is the color on a light board, DARK the color on a dark board.")

(defconst toko-tag-slots
  '((:silhouette note bubble-left bubble-right letter ticket tab)
    (:outline rail dashed double)
    (:halo t)
    (:mark stamp sticker badge watermark)
    (:icon check lock hourglass exclamation question bot lightbulb star flag pin)
    (:surface tint lined grid hatched striped)
    (:presence faded struck raised flat))
  "The slots of a tag style and their values: the keys of a rary node style.
:icon is the icon of the mark.")

(defconst toko-tag-presets
  '(("note" "Note, Lined" (:silhouette note :surface lined))
    ("reply" "Bubble, left" (:silhouette bubble-left))
    ("mail" "Letter" (:silhouette letter))
    ("todo" "Ticket" (:silhouette ticket))
    ("ref" "Tab, Double" (:silhouette tab :outline double))
    ("done" "Stamp check, Faded" (:mark stamp :icon check :presence faded))
    ("blocked" "Sticker lock, Hatched" (:mark sticker :icon lock :surface hatched))
    ("waiting" "Dashed, Sticker hourglass" (:outline dashed :mark sticker :icon hourglass))
    ("urgent" "Left rail, Halo, Sticker !" (:outline rail :halo t :mark sticker :icon exclamation))
    ("idea" "Dashed, Watermark light bulb" (:outline dashed :mark watermark :icon lightbulb)))
  "The 10 tag style presets of Toko: (NAME SUMMARY STYLE).")

(defconst toko--tag-default-styles
  '(("answer" :silhouette bubble-left :mark badge :icon bot)
    ("agent-reply" :silhouette bubble-left :mark badge :icon bot)
    ("bot-answer" :silhouette bubble-left :mark badge :icon bot)
    ("reply" :silhouette bubble-left))
  "Alist (TAG . STYLE): the style that a new row of TAG gets.")

(defvar toko--tags nil
  "Cache of the table tags: a hash table from a name to a plist, or nil.
The plist has :color (a name of `toko-tag-palette' or nil), :style (a
plist or nil), :position and :favorite.")

(defvar-local toko--dark nil "Non-nil when the styles of this board use the dark colors.")

(defconst toko-look-colors
  '((light :paper #xf6f6f7 :surface #xffffff :border #xe4e4e7 :ink #x09090b
           :text #x3f3f46 :muted #x71717a :edge #x8e8471 :accent #x5b5341 :tint #xefeee9)
    (dark :paper #x0d0d0f :surface #x131316 :border #x27272a :ink #xfafafa
          :text #xd4d4d8 :muted #xa1a1aa :edge #x7e7562 :accent #xb0a58d :tint #x1c1b1f))
  "The colors of the Toko look, light and dark, as integers #xRRGGBB.
They come from the default theme of the Toko app (src/styles.css):
:paper is the canvas, :surface the cards and the panels, :border the
borders, :ink the titles, :text the body text and :muted the dim text.
:edge and :accent are stones of the Toko logo (docs/logo.svg): the
arrows, the selection and the primary buttons.  :tint is a warm
surface for the code and the answers of a thread.")

(defun toko-look-color (key &optional dark)
  "Return the color KEY of the Toko look as \"#rrggbb\".
DARK non-nil gives the color of the dark look.  See `toko-look-colors'."
  (format "#%06x" (plist-get (alist-get (if dark 'dark 'light) toko-look-colors) key)))

(defface toko-paper
  `((((background dark)) :background ,(toko-look-color :paper t) :foreground ,(toko-look-color :text t))
    (t :background ,(toko-look-color :paper) :foreground ,(toko-look-color :text)))
  "Face of the editors of toko: the paper and the text of the Toko look.
The card editor, the capture and the editor of a card in a stack have
it (`toko-paper-remap').  It is light or dark as `toko-dark-p'."
  :group 'toko)

(defun toko-paper-remap ()
  "Give the current buffer the colors of the face `toko-paper'.
The text, the fringes and the header line get them."
  (dolist (face '(default fringe header-line header-line-inactive))
    (face-remap-add-relative face 'toko-paper)))

(defun toko-look-dark-p ()
  "Return non-nil when the Emacs theme of the selected frame is dark.
It is the look of a rary board in the appearance `auto'.  The
appearance `auto' of toko (`toko-appearance') follows it."
  (rary-dark-p (rary-theme)))

(defvar toko-look-changed-hook nil
  "Hook run after a change of the light or dark state of toko.
The state is `toko-dark-p'.  When it runs, the faces of toko already
have their new colors.  Each type of buffer gives itself the new state
from this hook: the boards, the threads, the frame of `make run'.")

(defun toko-dark-p ()
  "Return non-nil when toko shows its dark look.
See `toko-appearance'."
  (pcase toko-appearance
    ('dark t)
    ('light nil)
    (_ (toko-look-dark-p))))

(defun toko--look-faces ()
  "Give the faces of toko the colors of the state `toko-dark-p'.
A face with a dark spec first and a light spec last gets one of them as
its override spec: it follows toko, not the Emacs theme."
  (let ((dark (toko-dark-p)))
    (dolist (face (face-list))
      (when-let* (((string-prefix-p "toko-" (symbol-name face)))
                  (spec (get face 'face-defface-spec))
                  ((equal (caar spec) '((background dark)))))
        (face-spec-set face `((t ,@(cdr (if dark (car spec) (car (last spec))))))
                       'face-override-spec)))))

(defun toko--look-changed ()
  "Give all of toko the light or dark state of `toko-dark-p'.
Set the faces of toko, then run `toko-look-changed-hook'."
  (toko--look-faces)
  (run-hooks 'toko-look-changed-hook))

(defun toko-set-appearance (appearance)
  "Set the light or dark state of all of toko to APPEARANCE.
APPEARANCE is `auto' (follow the Emacs theme), `light' or `dark'.  All
the boards, the threads, the history, the editors and the frame of
`make run' change.  The database keeps it (setting appearance).
Interactively, read the appearance."
  (interactive (list (intern (completing-read "Appearance: " '("auto" "light" "dark") nil t nil nil
                                              (symbol-name toko-appearance)))))
  (unless (memq appearance '(auto light dark))
    (error "Bad appearance, need auto, light or dark: %S" appearance))
  (toko-set-setting "appearance" (symbol-name appearance))
  (unless (eq appearance toko-appearance)
    (setq toko-appearance appearance)
    (toko--look-changed)))

(defun toko-toggle-appearance ()
  "Switch all of toko between its light and its dark look.
This is the sun or moon button of a board and the key T."
  (interactive)
  (toko-set-appearance (if (toko-dark-p) 'light 'dark)))

(defun toko--theme-changed (&rest _)
  "Follow a new Emacs theme when `toko-appearance' is `auto'.
This is in `enable-theme-functions' and `disable-theme-functions'."
  (when (eq toko-appearance 'auto)
    (toko--look-changed)))

(add-hook 'enable-theme-functions #'toko--theme-changed)
(add-hook 'disable-theme-functions #'toko--theme-changed)

(defvar-local toko--emacs-colors nil
  "Non-nil when the board takes its colors from the Emacs theme.
The board then has the appearance `auto' of rary with the colors of
`rary-theme', in place of the Toko look.  The table boards keeps it as
the appearance \"emacs\".")

(defun toko--style-json (style)
  "Return the tag STYLE plist as a JSON object string, or nil for no style."
  (and style
       (json-serialize (cl-loop for (k v) on style by #'cddr
                                when v nconc (list k (if (eq v t) t (symbol-name v)))))))

(defun toko--json-style (json)
  "Return the tag style plist of the JSON object string, or nil."
  (toko-style-from-alist (and json (condition-case nil
                                       (json-parse-string json :object-type 'alist :null-object nil
                                                          :false-object nil)
                                     (error nil)))))

(defun toko-style-from-alist (data)
  "Return the tag style plist of the alist DATA of a JSON object, or nil.
The keys are the slot names without the colon, for example silhouette.
Unknown slots and values are dropped.  The icon goes without a mark."
  (let (style)
    (pcase-dolist (`(,key . ,values) toko-tag-slots)
      (let* ((raw (and (consp data) (alist-get (intern (substring (symbol-name key) 1)) data)))
             (val (cond ((eq key :halo) (and raw t))
                        ((stringp raw) (car (memq (intern raw) values))))))
        (when val
          (setq style (plist-put style key val)))))
    (unless (plist-get style :mark)
      (cl-remf style :icon))
    style))

(defun toko--tag-table ()
  "Return the cache `toko--tags'.  Read the table tags when necessary."
  (or toko--tags
      (let ((table (make-hash-table :test #'equal)))
        (pcase-dolist (`(,name ,color ,style ,position ,favorite)
                       (toko--select "SELECT name, color, style, position, favorite FROM tags"))
          (puthash name (list :color color :style (toko--json-style style)
                              :position position :favorite (eql favorite 1))
                   table))
        (setq toko--tags table))))

(defun toko-tag (name)
  "Return the row of the tag NAME as a plist, or nil.
Keys: :color :style :position :favorite."
  (gethash name (toko--tag-table)))

(defun toko-tag-names ()
  "Return the names of all tags in position order."
  (sort (cl-loop for name being the hash-keys of (toko--tag-table) collect name)
        :key (lambda (name) (plist-get (toko-tag name) :position)) :in-place t))

(defun toko--tag-ensure (tags)
  "Give each tag of the list TAGS a row when it has none.
A new row is at the last position, with no color.  Its style comes
from `toko--tag-default-styles'."
  (dolist (tag tags)
    (unless (toko-tag tag)
      (toko--exec "INSERT INTO tags (name, style, position)
                     VALUES (?, ?, (SELECT coalesce(max(position) + 1, 0) FROM tags))"
                  (list tag (toko--style-json (alist-get tag toko--tag-default-styles
                                                         nil nil #'equal))))
      (setq toko--tags nil))))

(defun toko--tags-upgrade (db)
  "Fill the new table tags of DB: the default styles, and the colors of
`toko-tag-colors' as the nearest color of `toko-tag-palette'."
  (pcase-dolist (`(,tag . ,style) toko--tag-default-styles)
    (sqlite-execute db "UPDATE tags SET style = ? WHERE name = ? AND style IS NULL"
                    (list (toko--style-json style) tag)))
  (cl-flet ((rgb (color)
              ;; `color-values' of a #RRGGBB color is wrong without a graphic display.
              (if (string-match "\\`#\\([[:xdigit:]]\\{2\\}\\)\\([[:xdigit:]]\\{2\\}\\)\\([[:xdigit:]]\\{2\\}\\)\\'" color)
                  (mapcar (lambda (i) (string-to-number (match-string i color) 16)) '(1 2 3))
                (mapcar (lambda (c) (/ c 257)) (color-values color)))))
    (pcase-dolist (`(,tag . ,color) (with-no-warnings toko-tag-colors))
      (when-let* ((own (rgb color))
                  (name (caar (cl-sort (copy-sequence toko-tag-palette) #'<
                                       :key (lambda (e)
                                              (cl-loop for a in own for b in (rgb (nth 1 e))
                                                       sum (expt (- a b) 2)))))))
        (sqlite-execute db "INSERT INTO tags (name, color, position)
                              VALUES (?, ?, (SELECT coalesce(max(position) + 1, 0) FROM tags))
                            ON CONFLICT (name) DO UPDATE SET color = excluded.color"
                        (list tag name))))))

(defun toko-tag-hex (tag &optional dark)
  "Return the #RRGGBB color of TAG, the DARK one when DARK is non-nil, or nil."
  (when-let* ((color (plist-get (toko-tag tag) :color))
              (entry (assoc color toko-tag-palette)))
    (nth (if dark 2 1) entry)))

(defun toko-tag-style-resolve (tags &optional dark)
  "Return the rary node style of a card with the list TAGS, or nil.
This is the rule of Toko.  Each slot comes from the first tag that
fills it, in position order (then name order).  The mark and its icon
come from one tag.  A faded card has no halo.  A tab gets the name of
its tag as :label.  rary takes one color for a style: it is the color
of the tag of the silhouette, else of the outline, else of the mark,
else of the first tag that fills a slot.  DARK non-nil takes the dark
colors of `toko-tag-palette'."
  (let ((styled (sort (cl-remove-if-not (lambda (tag) (plist-get (toko-tag tag) :style)) tags)
                      :key (lambda (tag) (list (plist-get (toko-tag tag) :position) tag))))
        style owners)
    (pcase-dolist (`(,key . ,_) toko-tag-slots)
      (unless (eq key :icon)
        (when-let* ((tag (cl-find-if (lambda (tag) (plist-get (plist-get (toko-tag tag) :style) key))
                                     styled)))
          (let ((own (plist-get (toko-tag tag) :style)))
            (setq style (plist-put style key (plist-get own key)))
            (when (eq key :mark)
              (setq style (plist-put style :icon (or (plist-get own :icon) 'check))))
            (push (cons key tag) owners)))))
    (when (eq (plist-get style :presence) 'faded)
      (cl-remf style :halo))
    (when (eq (plist-get style :silhouette) 'tab)
      (setq style (plist-put style :label (alist-get :silhouette owners))))
    (when style
      (let* ((owner (or (cl-some (lambda (k) (alist-get k owners)) '(:silhouette :outline :mark))
                        (cdar (last owners))))
             (hex (toko-tag-hex owner dark)))
        (if hex (plist-put style :color hex) style)))))

(defun toko-tag-set (name &rest plist)
  "Change the tag NAME from PLIST: the keys :color, :style and :favorite.
Make the row when NAME has none.  Then show the new looks on all boards."
  (toko--tag-ensure (list name))
  (cl-loop for (key val) on plist by #'cddr
           unless (memq key '(:color :style :favorite)) do (error "Unknown tag key: %S" key)
           ;; The column name comes from the list above, never from the caller.
           do (toko--exec (format "UPDATE tags SET %s = ? WHERE name = ?" (substring (symbol-name key) 1))
                          (list (pcase key
                                  (:style (toko--style-json val))
                                  (:favorite (if val 1 0))
                                  (_ val))
                                name)))
  (toko--tags-changed))

(defun toko-tag-move (name delta)
  "Move the tag NAME DELTA places in the order: -1 is up, 1 is down."
  (let* ((names (toko-tag-names))
         (i (cl-position name names :test #'equal))
         (j (and i (+ i delta))))
    (when (and j (<= 0 j) (< j (length names)))
      (cl-rotatef (nth i names) (nth j names))
      ;; All positions again, 0 to N-1: an import can leave gaps.
      (toko--transaction
        (cl-loop for n in names for k from 0
                 do (toko--exec "UPDATE tags SET position = ? WHERE name = ?" (list k n))))
      (toko--tags-changed))))

(defun toko--tags-changed ()
  "Read the table tags again and show the new looks on all boards."
  (setq toko--tags nil)
  (mapc #'toko--restyle (toko--boards))
  (run-hooks 'toko-tags-changed-hook))

(defvar toko-tags-changed-hook nil
  "Normal hook run after a change of the table tags.")

(defun toko--restyle (buf)
  "Give each card node of the board buffer BUF the style of its tags.
The tag line gets the tag colors again too."
  (with-current-buffer buf
    (let ((rary-inhibit-change-hooks t)
          (rary-inhibit-undo t)
          (dark (toko-dark-p)))
      (setq toko--dark dark)
      (dolist (node (rary-nodes))
        (when (toko--node-card node)
          (let ((tags (toko-tags-list (plist-get (rary-node-data node) :tags))))
            ;; :text again lays out the tag line in its new colors.
            (rary-update-node (rary-node-id node)
                              :style (toko--card-style tags (plist-get (rary-node-data node) :archived)
                                                       dark)
                              :text (rary-node-text node))))))))

(defun toko-tag-completions ()
  "Return a completion table of the tags: favorites first, then name order."
  (let ((names (sort (toko-tag-names)
                     :key (lambda (tag) (list (if (plist-get (toko-tag tag) :favorite) 0 1) (downcase tag)))
                     :in-place t)))
    (lambda (string pred action)
      (if (eq action 'metadata)
          '(metadata (display-sort-function . identity) (cycle-sort-function . identity))
        (complete-with-action action names string pred)))))

;;; Board buffers

(defvar-local toko--board nil "ID of the board of this buffer.")
(defvar-local toko--dirty-nodes nil "Hash table of the dirty node IDs.")
(defvar-local toko--dirty-edges nil "Hash table of the dirty edge IDs.")
(defvar-local toko--dirty-board nil "Non-nil when the board settings changed.")
(defvar-local toko--timer nil "Timer of the next `toko-flush', or nil.")
(defvar-local toko--show-archived nil
  "Non-nil when this board shows its archived cards (`toko-toggle-archived').")

(defun toko--boards ()
  "Return the live board buffers of toko."
  (cl-remove-if-not (lambda (b) (buffer-local-value 'toko--board b)) (buffer-list)))

(defun toko--board-buffer (id)
  "Return the live buffer of board ID, or nil."
  (cl-find id (toko--boards) :key (lambda (b) (buffer-local-value 'toko--board b))))

(defun toko--node-card (node)
  "Return the card ID of NODE, or nil."
  (plist-get (rary-node-data node) :card))

(defun toko--persistent-p (node)
  "Return non-nil when NODE goes to the database: a card or a frame.
A stack face is not a card: toko-stack.el keeps it in its own table."
  (and node (not (eq (rary-node-format node) 'live))
       (not (plist-get (rary-node-data node) :toko-run))
       (not (plist-get (rary-node-data node) :toko-stack))
       (memq (rary-node-kind node) '(card text frame))))

(defun toko--card-node (card)
  "Return the node of CARD on the current board, or nil."
  (cl-find card (rary-nodes) :key #'toko--node-card :test #'equal))

(defvar toko--card-labels (make-hash-table :test #'equal)
  "Hash table from a card ID to the list of its labels, for example \"later 18:00\".
A label shows after the tags of the card, but it is not a tag and is
not saved.")

(defun toko--tag-markup (tags &optional labels)
  "Return the Pango markup line of the tag string TAGS, or nil.
LABELS is a list of texts that are not tags: they show after the tags,
in italic."
  (when-let* ((list (append (toko-tags-list tags) labels)))
    (concat "\n<span size=\"small\">"
            (mapconcat (lambda (tag)
                         (let ((color (and (not (member tag labels))
                                           (toko-tag-hex tag (toko-dark-p)))))
                           (if color
                               (format "<span foreground=\"%s\"><b>#%s</b></span>"
                                       color (xml-escape-string tag))
                             (format (if (member tag labels) "<span alpha=\"62%%\"><i>%s</i></span>"
                                       "<span alpha=\"62%%\">#%s</span>")
                                     (xml-escape-string tag)))))
                       list "  ")
            "</span>")))

(defun toko--format (node)
  "Return the body of the card NODE as Pango markup: its text, then its tags."
  (concat (rary-text-format node)
          (toko--tag-markup (plist-get (rary-node-data node) :tags)
                            (gethash (toko--node-card node) toko--card-labels))))

(declare-function toko-agent-card-footer "toko-agent" (card))

(defun toko--card-footer (card)
  "Return the footer of the node of CARD (an ID): see `toko-agent-card-footer'."
  (and (fboundp 'toko-agent-card-footer) (toko-agent-card-footer card)))

(defun toko--node-plist (card)
  "Return the node keys :title :text :format :color :style :footer of CARD.
CARD is a card plist."
  (list :title (plist-get card :title) :text (plist-get card :body)
        :format (plist-get card :format) :color (plist-get card :color)
        :style (toko--card-style (toko-tags-list (plist-get card :tags)) (plist-get card :archived)
                                 (toko-dark-p))
        :footer (toko--card-footer (plist-get card :id))))

(defun toko--card-style (tags archived dark)
  "Return the rary style of a card with the list TAGS.
It is `toko-tag-style-resolve' of TAGS and DARK.  An ARCHIVED card is
faded and has the badge \"Archived\" in place of the mark of its tags."
  (let ((style (toko-tag-style-resolve tags dark)))
    (if (not archived)
        style
      (append (list :presence 'faded :mark 'badge :label "Archived")
              (cl-loop for (k v) on style by #'cddr
                       unless (memq k '(:presence :mark :icon :label :halo)) nconc (list k v))))))

(defun toko--data-json (data)
  "Return the node or edge DATA as JSON without the keys of toko, or nil.
The key :stack-home of an old version goes away too."
  (let ((plist (cl-loop for (k v) on data by #'cddr
                        unless (or (memq k '(:card :tags :archived :stack-src :stack-dst :stack-home)) (null v))
                        nconc (list k v))))
    (and plist (condition-case nil (json-serialize plist) (error nil)))))

(defun toko--json-data (json)
  "Return the data plist of the JSON string, or nil."
  (and json (condition-case nil
                (json-parse-string json :object-type 'plist :array-type 'list
                                   :null-object nil :false-object nil)
              (error nil))))

(defun toko--placement-nodes (board dark &optional stack)
  "Return the node plists of the placements of BOARD; DARK for dark colors.
Without STACK, the placements that no stack hides; with STACK (an ID),
the ones that it hides.  Archived cards need `toko--show-archived'."
  (mapcar (lambda (row)
            (pcase-let ((`(,node ,card ,x ,y ,w ,h ,kind ,title ,color ,data ,title2
                                 ,body ,format ,tags ,ccolor ,archived)
                         row))
              (append (list :id node :x x :y y :w w :h h :kind (intern kind))
                      (if card
                          (list :title title2 :text body :format (intern format)
                                :color ccolor
                                :style (toko--card-style (toko-tags-list tags) (eql archived 1) dark)
                                :footer (toko--card-footer card)
                                :data (append (list :card card :tags tags)
                                              (and (eql archived 1) (list :archived t))
                                              (toko--json-data data)))
                        (list :title title :color color :data (toko--json-data data))))))
          (toko--select
           (concat "SELECT p.node, p.card, p.x, p.y, p.w, p.h, p.kind, p.title, p.color, p.data,
                              c.title, c.body, c.format, c.tags, c.color, c.archived
                       FROM placements p LEFT JOIN cards c ON c.id = p.card
                       WHERE p.board = ? AND (? OR coalesce(c.archived, 0) = 0) AND "
                   (if stack "json_extract(p.data, '$.stack') = ?"
                     "NOT EXISTS (SELECT 1 FROM stacks s WHERE s.board = p.board
                                       AND s.id = json_extract(p.data, '$.stack'))")
                   " ORDER BY p.z")
           (append (list board (if toko--show-archived 1 0)) (and stack (list stack))))))

(declare-function toko-agent--color-edges "toko-agent" (&optional node-id))

(defun toko--load (board)
  "Fill the current buffer with the nodes and the edges of BOARD.
BOARD is the board of the buffer.  Its stacks show collapsed, and the
edges of the sends show their state (`toko-agent--color-edges')."
  (setq toko--show-archived (toko-setting (format "show-archived:%d" board)))
  (pcase-let* ((`(,_name ,view ,appearance ,background ,pattern ,_dir) (toko--board-row board))
               (rary-inhibit-change-hooks t)
               (rary-inhibit-undo t)
               ;; Light or dark is `toko-appearance': the board keeps only its colors.
               (dark (progn (setq toko--emacs-colors (equal appearance "emacs"))
                            (toko-dark-p))))
    (rary-add-nodes (toko--placement-nodes board dark))
    (pcase-dolist (`(,id ,src ,dst ,label ,kind ,color ,data)
                   (toko--select "SELECT id, src, dst, label, kind, color, data FROM edges
                                    WHERE board = ?" (list board)))
      (when (and (rary-node src) (rary-node dst))
        (rary-add-edge src dst :id id :label label :kind (intern kind) :color color
                       :data (toko--json-data data))))
    ;; A new node or edge must not take the ID of a placement or an edge
    ;; that does not show (a stack or the archive hides it).
    (rary-reserve-ids
     (or (caar (toko--select "SELECT max(CAST(substr(id, 2) AS INTEGER))
                                FROM (SELECT node AS id FROM placements WHERE board = ?
                                      UNION ALL SELECT id FROM edges WHERE board = ?)
                              WHERE id GLOB '[a-z][0-9]*'"
                             (list board board)))
         0))
    (setq toko--dark dark)
    (rary-set-background :color background :pattern (and pattern (intern pattern)))
    (pcase (and view (toko--json-data view))
      (`(,x ,y ,zoom) (rary-set-view x y zoom))))
  (toko-stack--show-all)
  ;; The edges of the sends show the state that they have now.
  (toko-agent--color-edges))

(defvar toko--new-card nil
  "(BOARD . ID) of the card that the current command added, or nil.")

(defun toko--center (id x y)
  "Center the node ID on world X, Y and return ID."
  (let ((n (rary-node id)))
    (rary-move-node id (- x (/ (rary-node-w n) 2.0)) (- y (/ (rary-node-h n) 2.0)))
    id))

(defun toko--new-node (x y)
  "Add a new card node centered on world X, Y and return its ID.
This is `rary-new-node-function' on a board of toko.  After a command of
the user (`n', a double click), the editor of the card opens."
  (let ((id (toko--center (rary-add-node :title toko--new-title :format toko-default-format) x y)))
    ;; After the command: `rary-new-node' selects the node, and some
    ;; commands move it after this function.
    (when this-command
      (setq toko--new-card (cons (current-buffer) id))
      (add-hook 'post-command-hook #'toko--edit-new-card))
    id))

(defun toko--edit-new-card ()
  "Open the editor of the card that the last command added.
This is in `post-command-hook' for one command."
  (remove-hook 'post-command-hook #'toko--edit-new-card)
  (pcase-let ((`(,board . ,id) toko--new-card))
    (setq toko--new-card nil)
    (when (buffer-live-p board)
      (with-current-buffer board
        (when (rary-node id)
          ;; The flush gives the node its card: the editor is a card editor.
          (toko-flush)
          (rary-text-edit id))))))

(defun toko--changed (_op type id)
  "Mark the node or the edge ID dirty.  This is in `rary-change-functions'.
TYPE is `node' or `edge'.  ID can be a list of IDs."
  (let ((table (if (eq type 'node) toko--dirty-nodes toko--dirty-edges)))
    (dolist (i (ensure-list id))
      (puthash i t table)))
  (toko--schedule))

(defun toko--board-changed ()
  "Mark the board settings dirty.  This is in `rary-board-changed-hook'.
A light or dark appearance of rary becomes the state of all of toko
\(`toko-set-appearance'), and the board goes back to `auto'."
  (let ((appearance (rary-appearance)))
    (unless (eq appearance 'auto)
      (rary-set-appearance 'auto)
      (toko-set-appearance appearance)))
  (unless (eq toko--dark (toko-dark-p))
    (toko--restyle (current-buffer)))
  (setq toko--dirty-board t)
  (toko--schedule))

(defun toko--boards-look ()
  "Give each board the light or dark state of toko (`toko-dark-p').
The board crossfades to its new colors.  This is in
`toko-look-changed-hook'."
  (dolist (buf (toko--boards))
    (with-current-buffer buf
      (if (eq (rary-appearance) 'auto)
          (progn (when (fboundp 'rary-fx-crossfade)
                   (rary-fx-crossfade))
                 (rary-refresh-theme))
        (rary-set-appearance 'auto))
      (unless (eq toko--dark (toko-dark-p))
        (toko--restyle buf))
      (toko--frame-border))))

;; Last: the frame of `make run' takes its colors first, then the
;; border of a board frame takes the color of its board.
(add-hook 'toko-look-changed-hook #'toko--boards-look 90)

(defun toko--schedule ()
  "Start the timer of `toko-flush' again."
  (when (timerp toko--timer)
    (cancel-timer toko--timer))
  (setq toko--timer (run-with-timer toko-save-delay nil #'toko--flush-buffer
                                      (current-buffer))))

(defun toko--flush-buffer (buf)
  "Run `toko-flush' in BUF when it is live."
  (when (buffer-live-p buf)
    (with-current-buffer buf
      (toko-flush))))

(defun toko--save-board ()
  "Write the view, the appearance and the background of the board."
  (pcase-let ((`(:color ,color :pattern ,pattern) (rary-background)))
    (toko--exec "UPDATE boards SET view = ?, appearance = ?, background = ?, pattern = ?
                   WHERE id = ?"
                  (list (json-serialize (vconcat (rary-view)))
                        (if toko--emacs-colors "emacs" "auto")
                        color (symbol-name pattern)
                        toko--board))))

(defun toko--save-card-node (node seen)
  "Write the card of NODE; give NODE a new card when it has none.
SEEN maps the cards of this flush to their node: a second node of a card
on one board gets a copy of the card.  Return the changed card IDs."
  (let* ((id (rary-node-id node))
         (card (toko--node-card node))
         (row (and card (toko-card card)))
         (other (and card (or (gethash card seen)
                              (caar (toko--select "SELECT node FROM placements WHERE board = ?
                                                     AND card = ? AND node != ?"
                                                    (list toko--board card id))))))
         (fields (list :title (or (rary-node-title node) "") :body (or (rary-node-text node) "")
                       :format (if (eq (rary-node-format node) 'markdown) 'markdown 'org)
                       :color (rary-node-color node))))
    (cond
     ((or (null card) other)
      (let ((new (apply #'toko-card-create
                        :tags (and row (toko-tags-list (plist-get row :tags))) fields))
            (rary-inhibit-change-hooks t)
            (rary-inhibit-undo t))
        ;; A copy of an archived card is a new card, not archived.
        (rary-update-node id :data (plist-put (plist-put (plist-put (copy-sequence (rary-node-data node))
                                                                    :card new)
                                                         :tags (if row (plist-get row :tags) ""))
                                              :archived nil)
                          :style (toko--card-style (and row (toko-tags-list (plist-get row :tags))) nil
                                                   (toko-dark-p)))
        (puthash new id seen)
        nil))
     ((null row)
      ;; The card is gone (an undo after its delete): make it again.
      (apply #'toko-card-create :id card fields)
      (puthash card id seen)
      nil)
     (t
      (puthash card id seen)
      (and (apply #'toko-card-update card fields) (list card))))))

(defun toko-flush ()
  "Write the dirty nodes and edges of the current board in one transaction.
Then show the changed cards on the other boards."
  (when (timerp toko--timer)
    (cancel-timer toko--timer))
  (setq toko--timer nil)
  (when (and toko--board (or (> (hash-table-count toko--dirty-nodes) 0)
                               (> (hash-table-count toko--dirty-edges) 0)
                               toko--dirty-board))
    (let ((seen (make-hash-table :test #'equal))
          changed gone)
      (toko--transaction
        (maphash
         (lambda (id _)
           (let ((node (rary-node id)))
             (if (not (toko--persistent-p node))
                 ;; An archived card keeps its place: the board shows it
                 ;; again when the card comes back, or with H.
                 (dolist (row (toko--select "DELETE FROM placements WHERE board = ? AND node = ?
                                               AND NOT EXISTS (SELECT 1 FROM cards c
                                                               WHERE c.id = placements.card AND c.archived = 1)
                                             RETURNING card"
                                            (list toko--board id)))
                   (push (car row) gone))
               (let ((card (and (not (eq (rary-node-kind node) 'frame))
                                (progn (setq changed (append (toko--save-card-node node seen)
                                                             changed))
                                       (toko--node-card node)))))
                 (toko--exec
                  "INSERT INTO placements (board, node, card, x, y, w, h, kind, title, color, data)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                   ON CONFLICT (board, node) DO UPDATE SET card = excluded.card, x = excluded.x,
                     y = excluded.y, w = excluded.w, h = excluded.h, kind = excluded.kind,
                     title = excluded.title, color = excluded.color, data = excluded.data"
                  (list toko--board id card (rary-node-x node) (rary-node-y node)
                        (rary-node-w node) (rary-node-h node)
                        (symbol-name (rary-node-kind node))
                        (and (not card) (rary-node-title node))
                        (and (not card) (rary-node-color node))
                        (toko--data-json (rary-node-data node))))))))
         toko--dirty-nodes)
        ;; The z of each node is its index in `rary-nodes'.
        (toko--exec "UPDATE placements SET z = (SELECT key FROM json_each(?1) WHERE value = node)
                       WHERE board = ?2 AND node IN (SELECT value FROM json_each(?1))"
                    (list (json-serialize (vconcat (mapcar #'rary-node-id (rary-nodes)))) toko--board))
        (maphash
         (lambda (id _)
           (let* ((edge (rary-edge id))
                  (ends (and edge (toko-stack-edge-ends edge))))
             (if (not ends)
                 ;; An edge that left with an archived card stays for its return.
                 (unless (and (null edge)
                              (cl-some (lambda (end) (and (not (rary-node end)) (toko--archived-placement-p end)))
                                       (car (toko--select "SELECT src, dst FROM edges
                                                             WHERE board = ? AND id = ?"
                                                          (list toko--board id)))))
                   (toko--exec "DELETE FROM edges WHERE board = ? AND id = ?"
                               (list toko--board id)))
               (toko--exec
                "INSERT OR REPLACE INTO edges (board, id, src, dst, label, kind, color, data)
                 VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
                (list toko--board id (car ends) (cdr ends)
                      (rary-edge-label edge) (symbol-name (rary-edge-kind edge))
                      (rary-edge-color edge) (toko--data-json (rary-edge-data edge)))))))
         toko--dirty-edges)
        ;; An empty new card that leaves its last board leaves the library too.
        (dolist (card gone)
          (toko--exec "DELETE FROM cards WHERE id = ? AND body = '' AND title = ?
                         AND NOT EXISTS (SELECT 1 FROM placements WHERE card = ?)"
                        (list card toko--new-title card)))
        (toko--save-board))
      (clrhash toko--dirty-nodes)
      (clrhash toko--dirty-edges)
      (setq toko--dirty-board nil)
      (dolist (card (delete-dups changed))
        (toko--show-card card (current-buffer)))
      (run-hooks 'toko-cards-changed-hook))))

(defvar toko-cards-changed-hook nil
  "Normal hook run after cards change in the database.
The library uses it to show the new state.")

(defun toko--show-card (card &optional except)
  "Show the database state of CARD on all boards, except the buffer EXCEPT.
A board in its kill has no canvas (`rary--free'): it is skipped too."
  (when-let* ((row (toko-card card)))
    (dolist (buf (toko--boards))
      (unless (or (eq buf except) (not (buffer-local-value 'rary--board buf)))
        (with-current-buffer buf
          (when-let* ((node (toko--card-node card)))
            (let ((rary-inhibit-change-hooks t)
                  (rary-inhibit-undo t))
              (apply #'rary-update-node (rary-node-id node)
                     :data (plist-put (plist-put (copy-sequence (rary-node-data node))
                                                 :tags (plist-get row :tags))
                                      :archived (plist-get row :archived))
                     (toko--node-plist row)))))))))

(defun toko--killed ()
  "Write the board before its buffer goes.  This is in `kill-buffer-hook'."
  (toko-flush)
  (toko--save-board))

(defun toko--flush-all ()
  "Write all boards.  This is in `kill-emacs-hook'."
  (dolist (buf (toko--boards))
    (with-current-buffer buf
      (toko--killed))))

(add-hook 'kill-emacs-hook #'toko--flush-all)

(defvar-keymap toko-board-mode-map
  :parent rary-mode-map
  "t" #'toko-set-tags
  "#" #'toko-tags
  "C-k" #'toko-palette
  "a" #'toko-send-to-agent
  "A" #'toko-send-later
  "E" #'toko-send-each
  "R" #'toko-runs
  "i" #'toko-tasks
  "J" #'toko-tasks-next
  "G" #'toko-goto-latest
  "@" #'toko-remind
  "S" #'toko-scheduled
  "b" #'toko-boards-panel
  "?" #'toko-help
  "j" #'toko-find
  ;; The last key of a command comes first in `where-is-internal': "/".
  "s" #'toko-library
  "/" #'toko-library
  "h" #'toko-history
  "v" #'toko-thread
  "V" #'toko-threads
  "K" #'toko-stack-collapse
  "F" #'toko-set-format
  "y" #'toko-tidy-chain
  "Y" #'toko-tidy-board
  "B" #'toko-look
  "T" #'toko-toggle-appearance
  "m" #'toko-toggle-minimap
  "x" #'toko-board-text
  "w" #'toko-copy-text
  "W" #'toko-copy-image
  "<remap> <yank>" #'toko-yank
  "DEL" #'toko-archive
  "<delete>" #'toko-archive
  "<deletechar>" #'toko-archive
  "S-<delete>" #'toko-remove-from-board
  "M" #'toko-move-to-board
  "D" #'toko-delete-card
  "H" #'toko-toggle-archived
  "U" #'toko-restore)

(declare-function toko-agent--finish-glide "toko-tidy" ())

(define-derived-mode toko-board-mode rary-mode "Toko"
  "Major mode of a board of toko.
The cards of the board come from the database, and each change goes
back to it.  Keys of rary boards work, and:

\\{toko-board-mode-map}"
  (setq-local default-directory (file-name-as-directory (expand-file-name toko-directory))
              rary-new-node-function #'toko--new-node
              rary-format-functions (append '((org . toko--format) (markdown . toko--format)
                                              (toko-stack . toko-stack--format))
                                            rary-format-functions)
              toko--dirty-nodes (make-hash-table :test #'equal)
              toko--dirty-edges (make-hash-table :test #'equal)
              ;; No Emacs chrome: the title pill gives the board name and
              ;; its count.  rary-mode removes the fringes.
              mode-line-format nil
              vertical-scroll-bar nil
              horizontal-scroll-bar nil
              rary-text-face 'toko-card)
  (add-hook 'window-buffer-change-functions #'toko--frame-border nil t)
  (add-hook 'window-selection-change-functions #'toko--frame-border nil t)
  (add-hook 'rary-board-changed-hook #'toko--frame-border nil t)
  ;; The images of the cards go to assets/ of `toko-directory'.
  (setq-local rary-image-assets-directory
              (file-name-as-directory (expand-file-name "assets" toko-directory)))
  (add-hook 'kill-buffer-hook #'toko--killed nil t)
  ;; An undo during a glide reverts the whole glide.
  (add-hook 'pre-command-hook #'toko-agent--finish-glide nil t)
  (add-hook 'rary-context-menu-functions #'toko--context-menu 95 t)
  (add-hook 'rary-context-menu-functions #'toko--menu-tidy 99 t)
  ;; The agent buttons and menu items show on the answer cards of earlier sessions too.
  (require 'toko-agent)
  (require 'toko-thread)
  (require 'toko-queue)
  (require 'toko-stack)
  (require 'toko-ui)
  (require 'toko-remind)
  (require 'toko-herdr-agent)
  (require 'toko-text)
  ;; A selection of the card of an answer removes it from the inbox.
  (add-hook 'rary-selection-changed-hook #'toko-tasks--selected nil t)
  (add-hook 'rary-background-click-functions #'toko--hide-around nil t))

(defconst toko--toolbar
  '((toko-look "palette" toko-look "Board look")
    (toko-legend "tags" toko-legend "Tag legend")
    (toko-library "list" toko-library "Library")
    (toko-minimap "minimap" toko-toggle-minimap "Minimap")
    (toko-archived "archive" toko-toggle-archived "Show archived cards")
    (toko-help "help" toko-help "Help"))
  "The toolbar of a board: (KEY ICON COMMAND TIP).")

(declare-function toko-tasks--button "toko-queue" ())
(declare-function toko-tasks--selected "toko-queue" ())

(defun toko--toolbar-click (key)
  "Run the command of the toolbar button KEY.  This is in `rary-toolbar-functions'."
  (if (eq key 'toko-tasks)
      (toko-tasks)
    (when-let* ((button (assq key toko--toolbar)))
      (funcall (nth 2 button)))))

(defun toko--set-toolbar ()
  "Show the toolbar of this board: the tasks button first when it shows.
See `toko--toolbar' and `toko-tasks--button'."
  (rary-set-toolbar
   'top-right
   ;; A nil button is a separator: no tasks button, no nil.
   (delq nil (cons (toko-tasks--button)
                   (cl-loop for (key icon command tip) in toko--toolbar
                            collect (list :key key :icon (toko--icon icon) :tip (toko--tip tip command)
                                          :state (and (eq key 'toko-minimap)
                                                      (if rary--minimap 'on 'normal))))))))

(defun toko-board-buffer (board)
  "Return the buffer of board BOARD (an ID).  Make it, but do not show it."
  (or (toko--board-buffer board)
      (with-current-buffer (generate-new-buffer (format "*toko: %s*" (toko-board-name board)))
        ;; A board without a choice of its own follows `toko-minimap'.
        (let ((rary-minimap (pcase (caar (toko--select "SELECT value FROM settings WHERE key = ?"
                                                       (list (format "minimap:%d" board))))
                              ('nil toko-minimap)
                              ("false" nil)
                              (_ t))))
          (toko-board-mode))
        (setq toko--board board)
        (toko--load board)
        (add-hook 'rary-change-functions #'toko--changed nil t)
        (toko--fit-to-font)
        (add-hook 'rary-board-changed-hook #'toko--board-changed nil t)
        (toko--set-toolbar)
        (add-hook 'rary-toolbar-functions #'toko--toolbar-click nil t)
        (toko-ui-setup)
        (current-buffer))))

(defun toko-toggle-minimap ()
  "Show or hide the minimap at the bottom right of this board.
A press in the minimap centers the view on that point, and a drag
moves the view.  The board keeps the choice (see `toko-minimap')."
  (interactive)
  (toko--board-check)
  (rary-toggle-minimap)
  (toko-set-setting (format "minimap:%d" toko--board) (if rary--minimap t :false))
  (rary-update-toolbar-button 'toko-minimap :state (if rary--minimap 'on 'normal)))

(defun toko-open-board (board)
  "Show board BOARD (an ID) in the selected window and return its buffer."
  (let ((buf (toko-board-buffer board)))
    (toko--exec "UPDATE boards SET opened = ? WHERE id = ?" (list (float-time) board))
    (pop-to-buffer-same-window buf)
    (unless (nth 1 (toko--board-row board))
      ;; No saved view: fit the cards to the window, once it has its size.
      (redisplay)
      (when (rary-nodes)
        (apply #'rary-set-view (rary-fit-target 48 1.25))))
    buf))

(defun toko--fit-key (board)
  "Return the key in the table settings that says BOARD had `toko--fit-to-font'."
  (format "text-fit:%d" board))

(defun toko--fit-to-font ()
  "Fit the cards of this board to the font of the face `toko-card', once.
A card with the height of its text in the default face gets the height
of its text in `toko-card'.  Other cards keep their height."
  (let ((key (toko--fit-key toko--board)))
    (unless (toko-setting key)
      (let* ((ids (cl-loop for n in (rary-nodes)
                           when (toko--card-node-p n) collect (rary-node-id n)))
             (old (unwind-protect
                      (let ((rary-text-face 'default)
                            (rary-inhibit-change-hooks t)
                            (rary-inhibit-undo t))
                        (rary-refresh-theme)
                        (mapcar (lambda (id)
                                  (let ((h (rary-node-h (rary-node id))))
                                    (rary-node-fit-height id)
                                    (prog1 (rary-node-h (rary-node id))
                                      (rary-update-node id :h h))))
                                ids))
                    (rary-refresh-theme)))
             (rary-inhibit-undo t))
        (cl-loop for id in ids for h in old
                 when (< (abs (- (rary-node-h (rary-node id)) h)) 1)
                 do (rary-node-fit-height id))
        (toko-flush))
      (toko-set-setting key t))))

(defun toko--frame-border (&optional window)
  "Give the internal border of the frame of WINDOW the background of its board.
WINDOW nil is a window of the current buffer.  A frame without an
internal border (all but the frame of `make run') does not change."
  (when-let* ((win (or window (get-buffer-window nil t)))
              (buf (window-buffer win))
              ((buffer-local-value 'toko--board buf))
              (frame (window-frame win))
              ((> (frame-internal-border-width frame) 0))
              ;; The background that rary gives to the default face of the board.
              (bg (cl-some (lambda (spec) (and (consp spec) (plist-get spec :background)))
                           (alist-get 'default (buffer-local-value 'face-remapping-alist buf)))))
    (set-face-background 'internal-border bg frame)))

(defun toko--tell (text &rest props)
  "Show TEXT as a toast on the current board when a window shows it.
PROPS are the properties of `rary-show-toast'.  Else show TEXT in the
echo area."
  (if (and toko--board (get-buffer-window nil t))
      (apply #'rary-show-toast text props)
    (message "%s" text)))

(defun toko--count (n singular &optional plural)
  "Return \"N SINGULAR\" when N is 1, else \"N PLURAL\" (by default SINGULAR and s)."
  (format "%d %s" n (if (= n 1) singular (or plural (concat singular "s")))))

(defun toko--current-board ()
  "Return the board buffer of the selected window, else the last used one, or nil."
  (if toko--board (current-buffer)
    (car (toko--boards))))

(defun toko--board-check ()
  "Signal a `user-error' when the current buffer is not a board of toko."
  (unless toko--board
    (user-error "Not a board of toko")))

;;;###autoload
(defun toko ()
  "Open the last board of toko, or the board \"Inbox\" at the first run.
On a new database, show the welcome panel."
  (interactive)
  (prog1 (toko-open-board (or (caar (toko-boards)) (toko-board-create "Inbox")))
    (toko-ui-welcome)))

(defun toko--read-board (prompt &optional new except)
  "Read a board name with PROMPT and return its ID.
With NEW non-nil, the choice \"New board...\" reads a name and makes a board.
The board EXCEPT is not a choice."
  (let* ((boards (cl-remove except (toko--board-counts) :key #'car))
         (names (append (mapcar #'cadr boards) (and new '("New board..."))))
         (choice (completing-read
                  prompt
                  (completion-table-with-metadata
                   names
                   `((category . toko-board)
                     (annotation-function
                      . ,(lambda (name)
                           (when-let* ((row (cl-find name boards :key #'cadr :test #'equal)))
                             (propertize (concat "  " (toko--count (nth 2 row) "card"))
                                         'face 'completions-annotations))))))
                  nil t)))
    (if (and new (equal choice "New board..."))
        (toko-read-new-board)
      (car (cl-find choice boards :key #'cadr :test #'equal)))))

(defun toko-read-new-board ()
  "Read the name of a new board, make the board and return its ID."
  (let ((name (string-trim (read-string "Name of the new board: "))))
    (when (string-empty-p name)
      (user-error "A board needs a name"))
    (when (toko--select "SELECT 1 FROM boards WHERE name = ?" (list name))
      (user-error "A board named %s exists" name))
    (toko-board-create name)))

(defun toko-switch-board (board)
  "Show BOARD.  Interactively, read its name, or \"New board...\"."
  (interactive (list (toko--read-board "Board: " t)))
  (when toko--board
    (toko-flush)
    (toko--save-board))
  (toko-open-board board))

(defun toko-rename-board (board name)
  "Rename BOARD to NAME."
  (interactive
   (let ((board (or toko--board (toko--read-board "Rename board: "))))
     (list board (read-string "New name: " (toko-board-name board)))))
  (toko--exec "UPDATE boards SET name = ? WHERE id = ?" (list (string-trim name) board))
  (when-let* ((buf (toko--board-buffer board)))
    (with-current-buffer buf
      (rename-buffer (format "*toko: %s*" (string-trim name)) t)
      (toko-ui-update-title))))

(defun toko-delete-board (board &optional confirm)
  "Delete BOARD and its placements.  The cards stay in the library.
With CONFIRM non-nil (always for an interactive call), ask first."
  (interactive (list (or toko--board (toko--read-board "Delete board: ")) t))
  (when (or (not confirm)
            (yes-or-no-p (format "Delete the board %s? The cards stay in the library. "
                                 (toko-board-name board))))
    (when-let* ((buf (toko--board-buffer board)))
      (with-current-buffer buf
        (remove-hook 'kill-buffer-hook #'toko--killed t)
        (setq toko--board nil))
      (kill-buffer buf))
    (toko--exec "DELETE FROM boards WHERE id = ?" (list board))
    (run-hooks 'toko-cards-changed-hook)))

(defvar x-gtk-file-dialog-help-text)

(defun toko-browse-path (prompt dir &optional directory-p new)
  "Return a file chosen in the file dialog of the system, or nil.
PROMPT is the dialog title and DIR the folder where it opens.  A file
name at the end of DIR is the name that the dialog shows first.  With
DIRECTORY-P non-nil, choose a folder.  With NEW non-nil, the file can
be a new file.  Without a graphic display, read the name in the
minibuffer.  Cancel returns nil."
  ;; `read-file-name' opens the dialog only when `last-nonmenu-event'
  ;; is nil or a mouse event (see `next-read-file-uses-dialog-p'), and
  ;; only on a graphic display.
  (let ((last-nonmenu-event nil)
        (use-dialog-box t)
        (use-file-dialog t)
        (x-gtk-file-dialog-help-text nil))
    (ignore-error quit
      (if directory-p
          (read-directory-name prompt dir nil t)
        (read-file-name prompt dir nil (not new))))))

(defun toko-read-path--browse ()
  "Stop the minibuffer read of `toko-read-path' and open the file dialog."
  (interactive)
  (throw 'toko-read-path (list 'browse (minibuffer-contents))))

(defvar-keymap toko-read-path-map
  :doc "Keys of the minibuffer in `toko-read-path'."
  "C-c C-o" #'toko-read-path--browse)

(defun toko-read-path (prompt dir &optional directory-p mustmatch default initial predicate)
  "Read a file name in the minibuffer with PROMPT, or in the file dialog.
The arguments DIR, MUSTMATCH, DEFAULT, INITIAL and PREDICATE are as in
`read-file-name'.  With DIRECTORY-P non-nil, read a folder name as
`read-directory-name' does.  The prompt shows the key \\`C-c C-o': it
opens the file dialog of `toko-browse-path' in the folder of the
input.  The path chosen in the dialog is the result.  Cancel in the
dialog goes back to the minibuffer with the same input."
  (let ((shown (replace-regexp-in-string ": *\\'" " (C-c C-o: browse): " prompt))
        result back)
    (while (not result)
      (let ((value (catch 'toko-read-path
                     (minibuffer-with-setup-hook
                         (lambda ()
                           (use-local-map (make-composed-keymap toko-read-path-map
                                                                (current-local-map)))
                           ;; Back from the dialog: the point is at the end of the input.
                           (when back
                             (goto-char (point-max))))
                       (if directory-p
                           (read-directory-name shown dir default mustmatch initial)
                         (read-file-name shown dir default mustmatch initial predicate))))))
        (if (stringp value)
            (setq result value)
          (let* ((input (expand-file-name (substitute-in-file-name (cadr value)) dir))
                 (folder (file-name-directory input)))
            (setq result (toko-browse-path prompt (if (file-directory-p folder) input dir)
                                           directory-p (not mustmatch))
                  back t
                  dir folder
                  initial (file-name-nondirectory input))))))
    result))

(defun toko-set-board-directory (dir)
  "Set the working directory DIR of the agents of the current board."
  (interactive (progn (toko--board-check)
                      (list (toko-read-path "Agent directory of this board: "
                                            (toko-board-directory) t t))))
  (toko--board-check)
  (toko--exec "UPDATE boards SET directory = ? WHERE id = ?"
                (list (abbreviate-file-name (file-name-as-directory dir)) toko--board)))

(defun toko-board-directory ()
  "Return the agent directory of the current board: its option, else \"~/\"."
  (or (nth 5 (toko--board-row toko--board)) "~/"))

;;; Cards on the board

(defun toko-free-spot (x y w h &optional ignore)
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

(defun toko--selected-card ()
  "Return the node of the single selected card, or signal a `user-error'."
  (toko--board-check)
  (let ((node (rary-node (car (or (rary-selected-nodes) (user-error "Select a card"))))))
    (unless (toko--card-node-p node)
      (user-error "Select a card"))
    (toko-flush)
    node))

(defun toko-place-card (card)
  "Show CARD on the current board: reveal its node, or add it at the center.
Return the node ID.  When a stack of the board hides CARD, show the
stack and open the editor of CARD, and return the ID of the stack node:
the stack stays collapsed."
  (toko--board-check)
  (if-let* ((node (toko--card-node card)))
      (progn (rary-select (list (rary-node-id node)))
             (rary-reveal-node (rary-node-id node))
             (rary-node-id node))
    (if-let* ((stack (toko-stack-hiding card)))
        (toko-stack-reveal stack card)
      (if (plist-get (toko-card card) :archived)
          ;; An archived card comes back first, at its place when it has one.
          (progn (toko-restore-cards (list card))
                 (toko-place-card card))
      (let* ((row (or (toko-card card) (error "Unknown card: %s" card)))
           (rary-new-node-function
            (lambda (x y)
              (let ((id (apply #'rary-add-node
                               :data (list :card card :tags (plist-get row :tags))
                               (toko--node-plist row))))
                (rary-node-fit-height id)
                (toko--center id x y)))))
        (rary-new-node))))))

(defun toko-set-tags (node tags)
  "Set the TAGS (a list of strings) of the card of NODE.
Interactively, read them with completion of the existing tags."
  (interactive
   (let* ((node (toko--selected-card))
          (old (toko-tags-list (plist-get (toko-card (toko--node-card node)) :tags))))
     (list node (toko-read-tags old))))
  (toko-card-update (toko--node-card node) :tags tags)
  (toko--show-card (toko--node-card node))
  (run-hooks 'toko-cards-changed-hook))

(defun toko-read-tags (old)
  "Read a list of tags with completion; OLD is the initial list."
  (let* ((crm-separator "[ \t]*[,:][ \t]*")
         (tags (completing-read-multiple
                "Tags (comma between tags): "
                (toko-tag-table)
                nil nil (and old (string-join old ",")))))
    (delete-dups
     (mapcar (lambda (tag)
               (unless (string-match-p "\\`[[:alnum:]_@#%-]+\\'" tag)
                 (user-error "A tag has letters, digits and _@#%%- only: %s" tag))
               tag)
             (cl-remove-if #'string-empty-p (mapcar #'string-trim tags))))))

(declare-function toko-agent-answer-p "toko-agent" (node))
(declare-function toko-thread-row "toko-agent" (card))
(declare-function toko-agent-card-choices "toko-agent" (card))
(declare-function toko-agent-choose "toko-agent" (answer n))
(declare-function toko-agent-choices-panel "toko-agent" (answer))
(declare-function toko-thread-children "toko-agent" (card))
(declare-function toko-stack-chain "toko-stack" (node-id))
(declare-function toko-stack--archive "toko-stack" (cards))
(declare-function toko-stack--unarchive "toko-stack" (cards))
(declare-function toko-stack--record "toko-stack" (fn &rest args))
(declare-function toko-stack--id "toko-stack" (node-id))
(declare-function toko-stack-expand "toko-stack" (id &optional reveal))
(declare-function toko-stack--draw-edges "toko-stack" ())
(declare-function toko-stack-edge-ends "toko-stack" (edge))

(defun toko--radio-menu (choices current fn &optional keys)
  "Return a submenu of the CHOICES, a list of (VALUE LABEL).
The VALUE that is `eq' to CURRENT is marked.  An item calls FN with its
VALUE.  The other items show KEYS."
  (let ((map (make-sparse-keymap)))
    (pcase-dolist (`(,value ,label) choices)
      (define-key-after map (vector value)
        `(menu-item ,label ,(lambda () (interactive) (funcall fn value))
                    :button (:radio . ,(eq value current))
                    ,@(and keys (not (eq value current)) (list :keys keys)))))
    map))

(defun toko--context-menu (menu hit x y)
  "Add the items of toko to the context MENU of HIT at world X, Y.
`toko--menu-tidy' puts them in their place.  This is in
`rary-context-menu-functions' of a board of toko."
  (cl-flet ((add (key label command &rest props)
              (let ((keys (and (symbolp command) (toko--key command))))
                (define-key-after menu (vector key)
                  `(menu-item ,label ,command ,@props ,@(and keys (list :keys keys)))))))
    (unless hit
      (require 'toko-tags)
      (add 'toko-look "Board look..." 'toko-look)
      (add 'toko-tidy-board "Tidy board" 'toko-tidy-board)
      (add 'toko-tag-list "Tag list..." 'toko-tags)
      (add 'toko-legend "Legend..." 'toko-legend)
      (add 'toko-goto-latest "Go to latest card" 'toko-goto-latest)
      (add 'toko-library "Library..." 'toko-library)
      (add 'toko-palette "Command palette..." 'toko-palette)
      (add 'toko-board-text "Board as text" 'toko-board-text)
      (add 'toko-toggle-archived (if toko--show-archived "Hide archived cards" "Show archived cards")
           'toko-toggle-archived)
      (add 'toko-archive-done "Archive done cards" 'toko-archive-done)
      (add 'toko-tasks "Tasks..." 'toko-tasks)
      (add 'toko-capture-buffer "Card from a buffer..." 'toko-capture-buffer)
      (add 'toko-capture-file "Card from a file..." 'toko-capture-file)
      (add 'toko-export-board "Export board..." 'toko-export-board)
      (add 'toko-import "Import board..." 'toko-import)
      ;; The Appearance submenu of rary: light or dark is the state of all of toko.
      (add 'appearance "Appearance"
           (toko--radio-menu '((auto "Auto (Emacs theme)") (light "Light") (dark "Dark"))
                             toko-appearance #'toko-set-appearance))
      ;; The Minimap item of rary: the board keeps the choice.
      (add 'minimap "Minimap" 'toko-toggle-minimap :button (cons :toggle rary--minimap))
      ;; Paste here: an image of the clipboard becomes a card, not an image node.
      (add 'paste "Paste here" (lambda () (interactive) (toko-yank x y))
           :enable (and (or rary--clipboard (rary-image--clipboard)) t)))
    (when-let* ((id (and (eq (car hit) 'node) (cadr hit)))
                (node (rary-node id))
                ((toko--node-card node)))
      (pcase-dolist (`(,key ,label ,command ,_ ,keys ,enabled) (toko--card-actions node t))
        (define-key-after menu (vector key)
          `(menu-item ,label ,command :enable ,enabled ,@(and keys (list :keys keys)))))
      (when-let* ((choices (toko-agent-card-choices (toko--node-card node))))
        (let ((sub (make-sparse-keymap)))
          (cl-loop for c in choices for i from 1
                   do (let ((n i))
                        (define-key-after sub (vector (intern (format "toko-choice-%d" n)))
                          `(menu-item ,(format "%d. %s" n c)
                                      ,(lambda () (interactive) (toko-agent-choose id n))))))
          (define-key-after menu [toko-choose] `(menu-item "Choose" ,sub))))
      (define-key-after menu [toko-format]
        `(menu-item "Format" ,(toko--radio-menu
                               '((org "Org") (markdown "Markdown"))
                               (if (eq (rary-node-format node) 'markdown) 'markdown 'org)
                               (lambda (format) (toko-set-format (toko--card-nodes) format))
                               (toko--key 'toko-set-format))))
      (when (and (rary-image--card-p node) (rary-image--clipboard))
        (define-key-after menu [toko-paste-image]
          `(menu-item "Paste image into the card" ,(lambda () (interactive) (toko-paste-image id)))))))
  menu)

;;; Layout of the context menus

(defconst toko--card-menu
  '(rary-text-follow rary-text-edit toko-choose toko-reply toko-open-terminal toko-review-changes
    toko-thread
    "--"
    toko-send ("Send" toko-send-now toko-send-later toko-send-each) toko-remind
    "--"
    toko-tags color toko-format toko-paste-image
    ("Copy" toko-copy-text toko-copy-image toko-copy-link copy cut duplicate)
    ("Arrange" rary-group rary-ungroup rary-group-select-members link-new rary-text-fit
     zoom-to raise toko-stack-collapse toko-tidy-chain)
    "--"
    toko-archive toko-restore toko-move
    ("More" rename rary-text-edit-side rary-text-edit-bottom toko-history
     rary-image-insert-into-card rary-text-visit-source rary-text-detach delete toko-delete))
  "Layout of the context menu of a card, as in the Toko app.
An element is the key of an item, \"--\" (a separator) or (NAME KEY...),
a submenu.  The frequent actions are at the top level.  An item that
the layout does not name goes to the submenu More: all actions stay
reachable.  See `toko--menu-layout'.")

(defconst toko--background-menu
  '(new-node paste toko-goto-latest
    ("Add" paste-text rary-text-add-org-heading rary-text-add-file rary-insert-image
     rary-new-group rary-live toko-capture-buffer toko-capture-file)
    "--"
    toko-library toko-palette toko-tag-list search toko-board-text
    "--"
    toko-look toko-tidy-board
    ("View" fit-view select-all layout minimap toko-toggle-archived toko-legend appearance background)
    ("Agents" toko-tasks toko-runs toko-scheduled toko-clear-context)
    ("More" toko-archive-done toko-export-board toko-import undo redo))
  "Layout of the context menu of the background of a board.
See `toko--card-menu'.")

(defconst toko--menu-labels
  '((copy . "Copy card") (cut . "Cut card") (new-node . "New card here"))
  "New labels of some items of rary in the menus of toko.")

(defun toko--menu-sep-p (binding)
  "Return non-nil when the menu BINDING is a separator."
  (and (eq (car-safe binding) 'menu-item) (string-prefix-p "--" (nth 1 binding))))

(defun toko--menu-layout (menu layout)
  "Return a new menu with the items of the keymap MENU in the order of LAYOUT.
Missing items, empty submenus and extra separators do not show.  The
items that LAYOUT does not name go to the end of the submenu More."
  (let* ((items (let (l) (map-keymap (lambda (k b) (push (cons k b) l)) menu) (nreverse l)))
         (named (flatten-tree layout))
         (out (make-sparse-keymap))
         (n 0)
         sep)
    (cl-flet ((item (key)
                ;; The binding of KEY in MENU, with its label of `toko--menu-labels'.
                (when-let* ((binding (alist-get key items)))
                  (if-let* ((label (alist-get key toko--menu-labels)))
                      (cl-list* 'menu-item label (cddr binding))
                    binding)))
              (add (key binding)
                (when sep
                  (define-key-after out (vector (intern (format "toko-sep-%d" (cl-incf n)))) '(menu-item "--"))
                  (setq sep nil))
                (define-key-after out (vector key) binding)))
      (dolist (entry layout)
        (pcase entry
          ("--" (setq sep (and (cdr out) t)))
          ((pred symbolp) (when-let* ((binding (item entry))) (add entry binding)))
          (`(,name . ,keys)
           (let ((sub (make-sparse-keymap)))
             (dolist (key keys)
               (when-let* ((binding (item key)))
                 (define-key-after sub (vector key) binding)))
             (when (equal name "More")
               (pcase-dolist (`(,key . ,binding) items)
                 (unless (or (memq key named) (toko--menu-sep-p binding))
                   (define-key-after sub (vector key) binding))))
             (when (cdr sub)
               (add (intern (concat "toko-menu-" (downcase name))) `(menu-item ,name ,sub))))))))
    out))

(defun toko--menu-tidy (menu hit _x _y)
  "Return the context MENU of HIT in the layout of the Toko app.
A card gets `toko--card-menu', the background `toko--background-menu'.
This is the last function of `rary-context-menu-functions'."
  (cond ((null hit) (toko--menu-layout menu toko--background-menu))
        ((and (eq (car hit) 'node) (toko--node-card (rary-node (cadr hit))))
         (toko--menu-layout menu toko--card-menu))
        (t menu)))

;;; Card format

(defun toko--format-name (format)
  "Return the name of the card FORMAT: \"Markdown\" or \"Org\"."
  (if (eq format 'markdown) "Markdown" "Org"))

(defun toko--card-nodes ()
  "Return the selected card nodes of this board, or signal a `user-error'."
  (or (cl-remove-if-not #'toko--node-card (mapcar #'rary-node (rary-selected-nodes)))
      (user-error "Select a card first")))

(defun toko-set-format (nodes format)
  "Give the card NODES the FORMAT, `org' or `markdown'.
The text stays the same: the cards render in the new format at once.
The change is one undo step, and it goes to the database and to the
other boards of the cards.  Interactively, the selected cards get the
other format of the first one."
  (interactive (let ((nodes (toko--card-nodes)))
                 (list nodes (if (eq (rary-node-format (car nodes)) 'markdown) 'org 'markdown))))
  (rary-undo-group
    (dolist (node nodes)
      (unless (eq (rary-node-format node) format)
        (rary-update-node (rary-node-id node) :format format))))
  (toko-flush)
  (toko--tell (format "Format: %s" (toko--format-name format))))

(declare-function toko-capture--button "toko-capture" (label command help))
(declare-function markdown-mode "ext:markdown-mode" ())
(declare-function markdown-ts-mode "markdown-ts-mode" ())
(declare-function treesit-ready-p "treesit" (language &optional quiet))

(defun toko-format-mode (format)
  "Turn on the major mode of the card FORMAT: `org-mode' for `org'.
Markdown is `markdown-mode' when the package is there, else
`markdown-ts-mode' when Emacs has its tree-sitter grammars, else
`text-mode'."
  (cond ((eq format 'org) (org-mode))
        ((fboundp 'markdown-mode) (markdown-mode))
        ((and (fboundp 'markdown-ts-mode) (fboundp 'treesit-ready-p)
              (treesit-ready-p '(markdown markdown-inline) t))
         (markdown-ts-mode))
        (t (text-mode))))

(defun toko--editor-node ()
  "Return the card node of the editor of this buffer, or nil.
The editor must be the editor of a card of a board of toko."
  (and (bound-and-true-p rary-text-edit-mode)
       (not rary-text--edit-ref) (not rary-text--edit-entry)
       (buffer-live-p rary-text--edit-board)
       (let ((id rary-text--edit-id))
         (with-current-buffer rary-text--edit-board
           (and toko--board
                (when-let* ((node (rary-node id)))
                  (and (toko--node-card node) node)))))))

(defun toko-edit-toggle-format ()
  "In the editor of a card, give the card its other format, Org or Markdown.
The editor gets the major mode of the new format; its text does not change."
  (interactive)
  (let ((node (or (toko--editor-node) (user-error "Not the editor of a card")))
        (modified (buffer-modified-p)))
    (with-current-buffer rary-text--edit-board
      (toko-set-format (list node) (if (eq (rary-node-format node) 'markdown) 'org 'markdown)))
    ;; The major mode change gives the editor the header line of rary,
    ;; then `rary-text-edit-functions' adds the format again.
    (toko-format-mode (rary-node-format node))
    (set-buffer-modified-p modified)))

(declare-function toko-agent-runs "toko-agent" ())

(defvar-local toko--send-on-close nil
  "Non-nil in the editor of a new reply card (see `toko-agent-reply').
A save and close of the editor shows the Send dialog of the card.")
(put 'toko--send-on-close 'permanent-local t)

(defun toko--send-dialog-on (board id)
  "Select the card node ID of BOARD and show its Send dialog."
  (with-current-buffer board
    (rary-select (list id))
    (toko-send-dialog (rary-node id))))

(defun toko-edit-send ()
  "In the editor of a card, save the card, close the editor and show Send.
The Send dialog of the card opens on its board."
  (interactive)
  (let ((id (rary-node-id (or (toko--editor-node) (user-error "Not the editor of a card"))))
        (board rary-text--edit-board))
    ;; The close must not show the dialog a second time.
    (setq toko--send-on-close nil)
    (rary-text-edit-finish)
    (toko--send-dialog-on board id)))

;; The editor of a card saves after each pause of the keys, and its
;; session keeps one version in the history.

(defvar-local toko--edit-origin nil
  "In the editor of a card: (CARD TITLE TEXT) of the card at the open.
Cancel puts TITLE and TEXT back.  Nil in other editors.")
(put 'toko--edit-origin 'permanent-local t)

(defvar-local toko--edit-timer nil
  "In the editor of a card: the timer of its next automatic save.")
(put 'toko--edit-timer 'permanent-local t)

(defvar toko-stack-edit-mode)
(declare-function toko-stack--save "toko-stack" ())

(defun toko--edit-session-start (card title text)
  "Start the edit session of CARD in the current editor.
TITLE and TEXT are the title and the text of the card at the open."
  (setq toko--edit-origin (list card title text))
  (unless (gethash card toko--edit-sessions)
    (puthash card 'open toko--edit-sessions)))

(defun toko--edit-session-end ()
  "End the edit session of the current editor: stop its automatic save."
  (when (timerp toko--edit-timer)
    (cancel-timer toko--edit-timer))
  (setq toko--edit-timer nil)
  (when toko--edit-origin
    (remhash (car toko--edit-origin) toko--edit-sessions)))

(defun toko--edit-schedule (&rest _)
  "Start again the timer of the automatic save of the current editor.
This is in `after-change-functions' of the editor of a card.  See
`toko-edit-autosave-delay'."
  (when toko-edit-autosave-delay
    (when (timerp toko--edit-timer)
      (cancel-timer toko--edit-timer))
    (setq toko--edit-timer (run-at-time toko-edit-autosave-delay nil
                                        #'toko--edit-autosave (current-buffer)))))

(defun toko--edit-autosave (buf)
  "Save the editor BUF when it has changes.  The editor stays open.
Point, the windows and the selection do not move.  An error gives a
message."
  (when (buffer-live-p buf)
    (with-current-buffer buf
      (setq toko--edit-timer nil)
      (when (buffer-modified-p)
        (condition-case err
            (save-excursion
              (if (bound-and-true-p toko-stack-edit-mode)
                  (toko-stack--save)
                (rary-text-edit-save)))
          (error (message "No automatic save: %s" (error-message-string err))))))))

(defun toko--editor-closed (_base)
  "End the session of a card editor, and maybe show the Send dialog of the card.
The changes of the editor go to the database before the session ends.
The Send dialog of a new reply card shows after a save and close of its
editor.  This is in `rary-text-edit-closed-functions'.  Not after a
cancel, for an empty card, or for a card with an answer or a run."
  (when toko--edit-origin
    (let ((board rary-text--edit-board))
      (when (and (buffer-live-p board) (buffer-local-value 'rary--board board))
        (with-current-buffer board
          (toko-flush))))
    (toko--edit-session-end))
  (when-let* ((toko--send-on-close)
              (node (toko--editor-node))
              (split (toko--editor-split))
              ((not (nth 1 split)))
              (text (buffer-substring-no-properties (nth 2 split) (point-max)))
              ((equal text (or (rary-node-text node) "")))
              ((not (and (string-blank-p text) (equal (rary-node-title node) toko--new-title))))
              (card (toko--node-card node))
              ((not (toko-thread-children card)))
              ((not (cl-find card (toko-agent-runs) :key (lambda (r) (plist-get r :card)) :test #'equal))))
    (toko--send-dialog-on rary-text--edit-board (rary-node-id node))))

(add-hook 'rary-text-edit-closed-functions #'toko--editor-closed)

(defvar toko-stack--board)
(declare-function toko-stack-edit-save "toko-stack" ())

(defun toko--hide-around (_x _y)
  "Save and close the editors of this board, and hide the windows around it.
The other windows of the frame of the board go, the side windows too,
but their buffers stay open.  The windows of the boards stay.  The board
keeps the focus.  This is in `rary-background-click-functions'.  See
`toko-board-click-hides-windows'."
  (when (and toko-board-click-hides-windows (not (active-minibuffer-window)))
    (let* ((board (current-buffer))
           (win (or (get-buffer-window board) (selected-window)))
           (hidden 0))
      (dolist (b (buffer-list))
        (cond ((and (buffer-local-value 'rary-text-edit-mode b)
                    (eq (buffer-local-value 'rary-text--edit-board b) board)
                    (not (buffer-local-value 'rary-text--edit-entry b)))
               (with-current-buffer b
                 (condition-case err
                     (rary-text-edit-finish)
                   (error (message "%s" (error-message-string err))))))
              ((and (buffer-local-value 'toko-stack-edit-mode b)
                    (eq (buffer-local-value 'toko-stack--board b) board))
               (with-current-buffer b
                 (condition-case err
                     (toko-stack-edit-save)
                   (error (message "%s" (error-message-string err))))))))
      (dolist (w (window-list (window-frame win) 'nomini))
        (unless (with-current-buffer (window-buffer w) (derived-mode-p 'toko-board-mode))
          (ignore-errors (delete-window w))
          (unless (window-live-p w)
            (setq hidden (1+ hidden)))))
      (when (window-live-p win)
        (select-window win))
      (when (> hidden 0)
        (message "Hid %d window%s; their buffers stay open" hidden (if (= hidden 1) "" "s"))))))

;; The editor of a card shows the title of the card on its first line.

(declare-function toko-capture--title "toko-capture" (line))

(defvar-local toko--editor-title nil
  "In the editor of a card: its first line at the open or at the last save.
The first line is the title of the card.  Nil in other editors.")
(put 'toko--editor-title 'permanent-local t)

(defvar-local toko--editor-title-overlay nil
  "In the editor of a card: the overlay of its first line.")
(put 'toko--editor-title-overlay 'permanent-local t)

(defun toko--editor-title-look (&rest _)
  "Make the first line of the current card editor bold.
When the line is empty, show the placeholder \"Title\".  This is in
`after-change-functions' of the editor."
  (let ((ov toko--editor-title-overlay)
        (end (save-excursion (goto-char (point-min)) (line-end-position))))
    (move-overlay ov (point-min) end)
    (overlay-put ov 'before-string
                 (and (= end (point-min)) (propertize "Title" 'face 'shadow 'cursor t)))))

(defun toko--editor-title-setup (node)
  "Put the title of the card NODE on the first line of the current editor, once.
A new card has an empty first line.  A text that starts with an empty
line gets one more (see `toko--editor-split')."
  (unless toko--editor-title
    (let ((line (if (equal (rary-node-title node) toko--new-title)
                    ""
                  (string-replace "\n" " " (or (rary-node-title node) ""))))
          (text (> (buffer-size) 0))
          (blank (eq (char-after (point-min)) ?\n)))
      (setq toko--editor-title line)
      (goto-char (point-min))
      (insert line (if text "\n" "") (if blank "\n" ""))
      (when (string-empty-p line)
        (goto-char (point-min)))
      (set-buffer-modified-p nil)
      ;; Undo cannot remove the title or the text that the editor opened with.
      (setq buffer-undo-list nil
            toko--editor-title-overlay (make-overlay (point-min) (point-min)))
      (overlay-put toko--editor-title-overlay 'face 'bold)))
  ;; A major mode change empties the local hooks.
  (add-hook 'after-change-functions #'toko--editor-title-look nil t)
  (toko--editor-title-look))

(defun toko--editor-split ()
  "Return (LINE TITLE START) of the text of the current card editor.
TITLE is the new title from the first LINE, or nil when LINE is empty or
did not change.  START is the start of the text of the card."
  (require 'toko-capture)
  (save-excursion
    (goto-char (point-min))
    (let* ((line (buffer-substring-no-properties (point) (line-end-position)))
           (title (toko-capture--title line)))
      (goto-char (min (point-max) (1+ (line-end-position))))
      (when (looking-at-p "\n")
        (forward-char 1))
      (list line
            (and (not (string-empty-p title)) (not (equal line toko--editor-title)) title)
            (point)))))

(defun toko--editor-save (save)
  "Call SAVE, the save of an editor; in the editor of a card, save its title.
This is an `:around' advice of `rary-text-edit-save'.  The title and the
text are one undo step; the database gets the new title at once."
  (if-let* ((toko--editor-title)
            (node (toko--editor-node)))
      (pcase-let ((`(,line ,title ,start) (toko--editor-split))
                  (editor (current-buffer)))
        ;; The narrowing moves point out of the title line: put it back.
        (save-excursion
          (save-restriction
            ;; The save of rary reads the text between `point-min' and `point-max'.
            (narrow-to-region start (point-max))
            (with-current-buffer rary-text--edit-board
              (rary-undo-group
                (when title
                  (rary-update-node (rary-node-id node) :title title))
                (with-current-buffer editor
                  (funcall save)))
              (when title
                (toko-flush)))))
        (setq toko--editor-title line)
        (when title
          ;; The header line of rary shows the new title.
          (setq rary-text--edit-title title)
          (force-mode-line-update)))
    (funcall save)))

(advice-add 'rary-text-edit-save :around #'toko--editor-save)

(defun toko--editor-abort (abort &optional confirm)
  "Call ABORT with CONFIRM; in the editor of a card, undo the edit first.
This is an `:around' advice of `rary-text-edit-abort'.  The automatic
saves put the text on the card before the cancel.  With CONFIRM
non-nil (always for Cancel and \\`C-c C-k'), when the title or the text
of the card is not the same as at the open, ask first.  Yes puts them
back as one undo step of the board and closes the editor.  No keeps
the editor open.  A cancel never shows the Send dialog."
  (let ((editor (current-buffer)))
    (unwind-protect
        (progn
          (when-let* ((origin toko--edit-origin)
                      (node (toko--editor-node)))
            ;; No automatic save during the question.
            (when (timerp toko--edit-timer)
              (cancel-timer toko--edit-timer))
            (when (and confirm
                       (not (equal (list (rary-node-title node) (or (rary-node-text node) ""))
                                   (cdr origin))))
              (unless (y-or-n-p "Undo the changes of this edit? ")
                (user-error "The editor stays open"))
              (with-current-buffer rary-text--edit-board
                (rary-undo-group
                  (rary-update-node (rary-node-id node) :title (nth 1 origin) :text (nth 2 origin))))
              ;; The text of the card is back: no second question.
              (setq confirm nil)))
          ;; The value of the editor comes back when it stays open.
          (let ((toko--send-on-close nil))
            (funcall abort confirm)))
      ;; An editor that stays open saves its changes later.
      (when (buffer-live-p editor)
        (with-current-buffer editor
          (when (and toko--edit-origin (buffer-modified-p))
            (toko--edit-schedule)))))))

(advice-add 'rary-text-edit-abort :around #'toko--editor-abort)

(defvar-keymap toko-card-edit-mode-map
  "C-c C-x F" #'toko-edit-toggle-format
  ;; C-c C-s is `org-schedule' and a prefix of Markdown mode.
  "C-c C-x S" #'toko-edit-send)

(define-minor-mode toko-card-edit-mode
  "Minor mode of the editor of a card of toko: the keys of the format and Send.
\\{toko-card-edit-mode-map}"
  :lighter nil)

;; A change of the major mode (the format) keeps the key.
(put 'toko-card-edit-mode 'permanent-local t)

(defun toko--editor-header ()
  "Add the format of the card and a Send button to the header line of its editor.
A click on the format gives the card its other format.  Send runs
`toko-edit-send'."
  (when (toko--editor-node)
    (toko-card-edit-mode 1)
    ;; A major mode change empties the local hooks.
    (add-hook 'after-change-functions #'toko--edit-schedule nil t)
    ;; A major mode change empties the remaps: give them again.
    (unless (assq 'fringe face-remapping-alist)
      (toko-paper-remap)
      (toko--editor-look))
    ;; First: the header of rary is wider than a small editor.
    (setq header-line-format
          (list '(:eval (when-let* ((node (toko--editor-node)))
                          (require 'toko-capture)
                          (concat " " (toko-capture--button
                                       (toko--format-name (rary-node-format node))
                                       #'toko-edit-toggle-format
                                       "The format of the card: click for the other one (C-c C-x F)")
                                  "  "
                                  (toko-capture--button
                                   "Send" #'toko-edit-send
                                   "Save the card, close the editor and show the Send dialog (C-c C-x S)")
                                  " ")))
                header-line-format))))

(defface toko-editor-heading
  `((((background dark)) :foreground ,(toko-look-color :ink t) :weight bold)
    (t :foreground ,(toko-look-color :ink) :weight bold))
  "Face of the headings in the editor of a card: the ink of the Toko look."
  :group 'toko)

(defconst toko--editor-fixed-faces
  '(org-table org-formula org-code org-verbatim org-block org-block-begin-line
    org-block-end-line org-meta-line org-document-info-keyword org-drawer
    org-special-keyword org-property-value org-date
    markdown-table-face markdown-code-face markdown-inline-code-face markdown-pre-face
    markdown-language-keyword-face markdown-language-info-face
    markdown-metadata-key-face markdown-metadata-value-face)
  "Faces that keep a fixed pitch in the editor of a card.
They are the tables, the code and the metadata: a table stays a grid.
A theme can remove `fixed-pitch' from them (the Modus themes do).")

(defun toko--editor-look ()
  "Give the current card editor the look of the cards of a board.
The text has the sans family of `variable-pitch', the tables and the
code keep a fixed pitch (`toko--editor-fixed-faces'), and the headings
have the sizes of the headings of a card.  All the changes are local
to the buffer: other Org and Markdown buffers do not change."
  (face-remap-add-relative 'default 'variable-pitch)
  (dolist (face toko--editor-fixed-faces)
    (face-remap-add-relative face 'fixed-pitch))
  ;; The sizes of rary for a heading of a card: x-large, large, normal.
  (dotimes (i 8)
    (let ((spec (list :height (pcase i (0 1.44) (1 1.2) (_ 1.0)))))
      (face-remap-add-relative (intern (format "org-level-%d" (1+ i))) spec 'toko-editor-heading)
      (when (< i 6)
        (face-remap-add-relative (intern (format "markdown-header-face-%d" (1+ i)))
                                 spec 'toko-editor-heading))))
  ;; The fringes have the color of the paper: they are the margins.
  (setq-local line-spacing 0.25
              left-fringe-width 20
              right-fringe-width 20))

(declare-function markdown-table-align "ext:markdown-mode" ())
(declare-function markdown-table-at-point-p "ext:markdown-mode" ())
(declare-function markdown-table-begin "ext:markdown-mode" ())
(declare-function markdown-table-end "ext:markdown-mode" ())

(defun toko--align-tables (room)
  "Align each table of the current editor that fits in ROOM pixels.
Org mode and Markdown mode give each column of a table one width.  This
changes only the spaces and the rule lines of the table, so it is not a
change of the card: the modified flag of the buffer stays the same.  A
table that gets wider than ROOM keeps its text: its long rows wrap as
text, without the spaces of a grid.  ROOM nil means no limit.  Return
the width in pixels of the widest table, at most ROOM, or nil."
  (let ((modified (buffer-modified-p))
        (org (derived-mode-p 'org-mode))
        (char (string-pixel-width (propertize "x" 'face 'fixed-pitch) (current-buffer)))
        widest)
    (when (or org (derived-mode-p 'markdown-mode))
      (save-excursion
        (with-demoted-errors "No table alignment: %S"
          ;; Markdown mode finds the code blocks from the syntax properties.
          (syntax-propertize (point-max))
          (goto-char (point-min))
          (while (re-search-forward "^[ \t]*|" nil t)
            (when (if org (org-at-table-p) (markdown-table-at-point-p))
              (let* ((beg (if org (org-table-begin) (markdown-table-begin)))
                     (end (copy-marker (if org (org-table-end) (markdown-table-end))))
                     (old (buffer-substring beg end))
                     (width (progn
                              (if org (org-table-align) (markdown-table-align))
                              (* char (apply #'max (mapcar #'string-width
                                                           (split-string (buffer-substring beg end)
                                                                         "\n")))))))
                (goto-char beg)
                (if (and room (> width room))
                    (progn (delete-region beg end)
                           (insert old)
                           (setq width room))
                  (goto-char end))
                (setq widest (max width (or widest 0)))))))))
    (set-buffer-modified-p modified)
    widest))

(defun toko--editor-opened (_editor _id)
  "Add the header line, the look and the title line of a card to this editor.
At the first call, align the tables of the card.  This is in
`rary-text-edit-functions': it runs again after a major mode change."
  (toko--editor-header)
  (when-let* ((node (toko--editor-node)))
    (unless toko--editor-title
      (toko--edit-session-start (toko--node-card node) (rary-node-title node)
                                (or (rary-node-text node) ""))
      ;; The editor can be about as wide as the board, and it is at
      ;; least as wide as its smallest child frame.
      (let* ((win (get-buffer-window rary-text--edit-board t))
             (width (toko--align-tables
                     (and win (max (car rary-text-edit-min-size)
                                   (- (window-body-width win t) 96))))))
        ;; The wide fringes of the editor take a part of the frame width.
        (when width
          (setq rary-text-edit-width (+ width left-fringe-width right-fringe-width)))))
    (toko--editor-title-setup node)))

(add-hook 'rary-text-edit-functions #'toko--editor-opened)

(defun toko--edit-place-changed (place)
  "Save PLACE, the place of the editors that the user chose.
This is in `rary-text-edit-place-functions'.  The next session of toko
opens the editors there."
  (when toko--db
    (toko-set-setting "edit-place" (symbol-name place))))

(add-hook 'rary-text-edit-place-functions #'toko--edit-place-changed)

;;; Action bar

(defconst toko--icons
  (expand-file-name "icons" (file-name-directory (or load-file-name buffer-file-name "")))
  "Directory of the icons of toko.")

(defun toko--icon (name)
  "Return the file name of the icon NAME.svg of toko, else of rary."
  (let ((own (expand-file-name (concat name ".svg") toko--icons)))
    (if (file-exists-p own) own
      (expand-file-name (concat "icons/" name ".svg") (toko-rary-directory)))))

(defun toko--context-button (node)
  "Return the contextual button of the card NODE, or nil.
The first that applies: Restore, Choose, Reply, View thread, Collapse."
  (cond ((toko--archived-node-p node)
         (toko--button 'toko-restore))
        ((and (toko-agent-card-choices (toko--node-card node))
              (null (toko-thread-children (toko--node-card node))))
         (list :key 'toko-choose :icon (toko--icon "list") :tip "Choose"
               :run #'toko-agent-choices-panel))
        ((toko-agent-answer-p node)
         (toko--button 'toko-reply))
        ((toko-thread-row (toko--node-card node))
         (toko--button 'toko-thread))
        ((cdr (toko-stack-chain (rary-node-id node)))
         (toko--button 'toko-stack-collapse))))

(defun toko--format-button (node)
  "Return the format button of the card NODE: \"MD\" or \"Org\".
A click gives the card its other format."
  (let ((md (eq (rary-node-format node) 'markdown)))
    (list :key 'toko-format :icon (toko--icon (if md "format-md" "format-org"))
          :tip (toko--tip (format "Format: %s. Click for %s" (if md "Markdown" "Org") (if md "Org" "Markdown"))
                          'toko-set-format)
          :run (lambda (id)
                 (rary-select (list id))
                 (toko-set-format (list (rary-node id)) (if md 'org 'markdown))))))

(defun toko--bar-buttons (node buttons)
  "Return the action bar BUTTONS of NODE for a board of toko.
A bar has 6 buttons at most: with 7, Copy image goes (More has it).
This is in `rary-node-actions-filter-functions'."
  (cond
   ((not toko--board) buttons)
   ((toko--node-card node)
    (let ((bar (delq nil
                     (list (cl-find 'edit buttons :key (lambda (b) (plist-get b :key)))
                           (plist-put (toko--button 'toko-send) :run #'toko-agent-send-button)
                           (toko--button 'toko-copy-text)
                           (and (toko-card-images node) (toko--button 'toko-copy-image))
                           (toko--context-button node)
                           (toko--format-button node)
                           (list :key 'toko-more :icon (toko--icon "ellipsis") :tip "More actions"
                                 :run #'toko-card-more)))))
      (if (> (length bar) 6)
          (cl-remove 'toko-copy-image bar :key (lambda (b) (plist-get b :key)))
        bar)))
   ((eq (rary-node-kind node) 'image)
    (append (take 1 buttons)
            (list (toko--button 'toko-copy-image))
            (cdr buttons)))
   (t buttons)))

(add-hook 'rary-node-actions-filter-functions #'toko--bar-buttons)

(defun toko--pick (spec rows fn)
  "Show the panel SPEC with a choice list of ROWS, and call FN on a choice.
A click on a row, or `RET', calls FN with the value of the row."
  (rary-actions-hide t)
  (rary-show-panel
   (append spec `(:sections ((:items ((:type choice :key pick :value nil :radio nil :rows ,rows))))
                  :buttons ((:key run :label "Run" :hint "RET" :primary t))))
   (lambda (action values)
     (let ((value (alist-get 'pick values)))
       (pcase action
         ;; A key that moves in the list changes the value too: only a
         ;; click runs at once.
         ('change (when (and value (mouse-event-p last-input-event))
                    (rary-hide-panel)
                    (funcall fn value)))
         ('run (when value (funcall fn value))))))))

;; One table of the card actions for the context menu, More and the palette.

(defconst toko--actions
  '((edit "Edit" rary-actions-edit "edit" :key rary-activate :not (menu palette))
    (toko-send "Send to agent..." toko-send-to-agent "send")
    (toko-send-now "Send with the last choices" toko-send-now nil
     :key (universal-argument toko-send-to-agent) :not (more))
    (toko-send-later "Send later..." toko-send-later "clock")
    (toko-send-each "Send each..." toko-send-each "send"
     :if (or (cdr (toko-agent-selected-cards)) (toko-agent-card-agent-tag card)))
    (toko-remind "Remind me..." toko-remind "bell")
    (toko-copy-text "Copy text" toko-copy-text "copy")
    (toko-copy-image "Copy image" toko-copy-image "image" :enable (toko-card-images node))
    (toko-copy-link "Copy link" toko-copy-link "copy")
    (duplicate "Duplicate" rary-duplicate "duplicate" :not (menu palette))
    (color "Color..." rary-set-color "color" :not (menu palette))
    (toko-tags "Tags..." toko-set-tags "tag")
    (toko-format "Format" toko-set-format nil :not (menu))
    (toko-history "History" toko-history "history")
    (toko-thread "View thread" toko-thread "thread" :if (toko-thread-row card))
    (toko-reply "Reply" toko-agent-reply "reply" :if (toko-agent-answer-p node))
    (toko-open-terminal "Open in terminal" toko-agent-open-terminal "source"
     :if (toko-agent-terminal-p node))
    (toko-review-changes "Review changes" toko-review-changes "view" :if (toko-agent-card-changes card))
    (toko-stack-collapse "Collapse chain" toko-stack-collapse "layers"
     :if (cdr (toko-stack-chain id)) :not (menu))
    (toko-tidy-chain "Tidy chain" toko-tidy-chain nil :not (menu more))
    (toko-restore "Restore" toko-restore "restore" :if (toko--archived-node-p node))
    (toko-archive "Archive" toko-archive "archive" :if (not (toko--archived-node-p node)))
    (toko-move "Move to board..." toko-move-to-board "board")
    ;; The Delete item of rary: the node leaves the board, the card stays.
    (delete "Remove from board..." toko-remove-from-board "delete")
    (toko-delete "Delete for good..." toko-delete-card "delete"))
  "The actions of a card: (KEY LABEL COMMAND ICON . PROPS), in the order of More.
KEY is the key of the item in the context menu (see `toko--card-menu')
and of the row in More.  COMMAND runs on the selected card; a function
that is not a command gets the node ID.  ICON is the icon in More.
PROPS: :if FORM shows the action only when FORM gives non-nil; :enable
FORM disables it when FORM gives nil; :key COMMANDS shows their keys;
:not PLACES leaves out the places `menu', `more' or `palette' (rary
and toko-stack.el add some menu items).  A FORM sees `node', `card'
and `id'.")

(defun toko--key (commands)
  "Return the text of the keys of COMMANDS in `toko-board-mode-map', or nil.
COMMANDS is a command or a list of commands: their keys in a row, for
example \"C-u a\" for (universal-argument toko-send-to-agent)."
  (let ((keys (mapcar (lambda (c) (where-is-internal c toko-board-mode-map t))
                      (ensure-list commands))))
    (unless (memq nil keys)
      (mapconcat #'key-description keys " "))))

(defun toko--tip (label commands)
  "Return LABEL with the keys of COMMANDS in parentheses, as a tooltip."
  (if-let* ((keys (toko--key commands))) (format "%s (%s)" label keys) label))

(defun toko--button (key)
  "Return the action bar button of the action KEY of `toko--actions'."
  (pcase-let ((`(,_ ,label ,command ,icon . ,props) (assq key toko--actions)))
    (list :key key :icon (toko--icon icon) :tip (toko--tip label (or (plist-get props :key) command))
          :run (rary-actions--on-selection command))))

(defun toko--card-actions (node &optional menu)
  "Return the actions of the card NODE in More, or with MENU in the context menu.
They are the rows of `toko--actions' that show for NODE.  Each is (KEY
LABEL COMMAND ICON KEYS ENABLED): KEYS is the text of the keys or nil."
  (let ((env `((node . ,node) (card . ,(toko--node-card node)) (id . ,(rary-node-id node)))))
    (cl-loop for (key label command icon . props) in toko--actions
             when (and (not (memq (if menu 'menu 'more) (plist-get props :not)))
                       (eval (or (plist-get props :if) t) env))
             collect (list key label command icon
                           (toko--key (or (plist-get props :key) command))
                           (and (eval (or (plist-get props :enable) t) env) t)))))

(defun toko-card-more (id)
  "Show the More panel of the card node ID, next to the card.
It lists all the actions of the card; a click on a row or `RET' runs it.
The row Format gives the other format, with its icon."
  (interactive (list (rary-node-id (toko--selected-card))))
  (let* ((node (rary-node id))
         (other (if (eq (rary-node-format node) 'markdown) 'org 'markdown))
         (actions (toko--card-actions node)))
    (rary-select (list id))
    (toko--pick (list :title (truncate-string-to-width (or (rary-node-title node) "") 36 nil nil "...")
                      :icon (toko--icon "ellipsis") :anchor id :width 300)
                (mapcar (pcase-lambda (`(,key ,label ,_ ,icon ,keys ,enabled))
                          (let ((fmt (eq key 'toko-format)))
                            (list :value key :badge keys :disabled (not enabled)
                                  :title (if fmt (format "%s: %s" label (toko--format-name other)) label)
                                  :icon (toko--icon (if fmt (if (eq other 'org) "format-org" "format-md")
                                                      icon)))))
                        actions)
                (lambda (key)
                  (let ((command (nth 2 (assq key actions))))
                    (if (commandp command)
                        (funcall (rary-actions--on-selection command) id)
                      (funcall command id)))))))

;;; Archive

;; Archive is the delete of a board (DEL): the card leaves the board,
;; and its placement stays.  `toko-toggle-archived' (H) shows the
;; archived cards of a board, faded, and `toko-restore' (U) brings a
;; card back at its place.  `toko-remove-from-board' (S-<delete>) is
;; the old delete: the node and its placement go, the card stays in the
;; library.  `toko-delete-card' (D) deletes the card for good: it
;; leaves the database, all boards and the library, with no undo.

(defun toko--archived-node-p (node)
  "Return non-nil when NODE is the node of an archived card."
  (plist-get (rary-node-data node) :archived))

(defun toko--card-node-p (node)
  "Return non-nil when NODE is a card node: not a frame, a stack or a run."
  (and (toko--persistent-p node) (not (eq (rary-node-kind node) 'frame))))

(defun toko--archived-placement-p (node)
  "Return non-nil when the placement NODE of this board has an archived card."
  (toko--select "SELECT 1 FROM placements p JOIN cards c ON c.id = p.card
                  WHERE p.board = ? AND p.node = ? AND c.archived = 1"
                (list toko--board node)))

(defun toko-archived-cards ()
  "Return the archived cards that have a placement on this board."
  (mapcar #'car (toko--select "SELECT p.card FROM placements p JOIN cards c ON c.id = p.card
                                 WHERE p.board = ? AND c.archived = 1"
                              (list toko--board))))

(defun toko--archive-apply (cards)
  "Show the archive state of the database of CARDS on the current board.
These are model changes: for a change of the view only, bind
`rary-inhibit-change-hooks' and `rary-inhibit-undo'."
  (let ((dark (toko-dark-p)) gone add)
    (dolist (card cards)
      (let ((node (toko--card-node card))
            (archived (plist-get (toko-card card) :archived)))
        (cond ((and node archived (not toko--show-archived))
               (push (rary-node-id node) gone))
              (node
               (rary-update-node (rary-node-id node)
                                 :style (toko--card-style
                                         (toko-tags-list (plist-get (rary-node-data node) :tags))
                                         archived dark)
                                 :data (plist-put (copy-sequence (rary-node-data node))
                                                  :archived archived)))
              ((or toko--show-archived (not archived))
               (push card add)))))
    (when gone
      (rary-delete-nodes gone))
    (when add
      (rary-add-nodes (cl-remove-if (lambda (p) (or (rary-node (plist-get p :id))
                                                    (not (member (plist-get (plist-get p :data) :card)
                                                                 add))))
                                    (let ((toko--show-archived t))
                                      (toko--placement-nodes toko--board dark))))
      (toko-stack--draw-edges))))

(defun toko--archive-sync (cards)
  "Show the archive state of CARDS on all boards.
On the other boards it is a change of the view: no undo step, no save."
  (dolist (buf (toko--boards))
    (unless (eq buf (current-buffer))
      (with-current-buffer buf
        (let ((rary-inhibit-change-hooks t)
              (rary-inhibit-undo t))
          (toko--archive-apply cards))
        (toko-ui-update-title))))
  (when toko--board
    (toko-ui-update-title)))

(defun toko--archive (nodes edges)
  "Archive the cards of NODES and delete EDGES (IDs), as one undo step.
A stack archives its cards; other nodes go as with
`rary-delete-selection'.  Show a toast with Undo.  Return the cards."
  (toko-flush)
  (let (cards others step)
    (rary-undo-group
      (dolist (id nodes)
        (when-let* ((stack (toko-stack--id id)))
          (dolist (c (plist-get (toko-stack-expand stack) :members))
            (when-let* ((n (toko--card-node c)))
              (push (rary-node-id n) nodes)))))
      (rary-select (delete-dups (cl-remove-if-not #'rary-node nodes))
                   (cl-remove-if-not #'rary-edge edges))
      ;; A group adds its members to the selection.
      (run-hook-with-args 'rary-delete-selection-functions nil)
      (mapc #'rary-delete-edge (rary-selected-edges))
      ;; The edges leave the database while their two ends are on the board.
      (toko-flush)
      (dolist (id (rary-selected-nodes))
        (let ((n (rary-node id)))
          (cond ((not (toko--card-node-p n)) (push id others))
                ((not (toko--archived-node-p n)) (push (toko--node-card n) cards)))))
      (setq cards (nreverse cards))
      (when cards
        (toko-stack--archive cards)
        (toko--archive-apply cards))
      (when others
        (rary-select others)
        ;; rary-live closes the buffer that it made for a live node only
        ;; in this command.
        (let ((this-command 'rary-delete-selection))
          (rary-delete-selection))))
    (setq step (rary-last-undo-step))
    (toko-flush)
    (run-hooks 'toko-cards-changed-hook)
    (when cards
      (rary-show-toast (if (cdr cards) (format "%d cards archived" (length cards)) "Card archived")
                       ;; rary binds C-/ and C-_: `substitute-command-keys' gives C-_.
                       :action "Undo" :hint "C-/" :icon (toko--icon "archive")
                       ;; Undo the step while it is the last one: a redo works then.
                       :callback (lambda () (if (eq (rary-last-undo-step) step)
                                                (rary-undo)
                                              (toko-restore-cards cards)))))
    cards))

(defun toko-archive ()
  "Archive the selected cards and delete the selected edges, as one undo step.
The cards leave the board and keep their place: `toko-restore' or an
undo brings them back there, and `toko-toggle-archived' shows them.
A selected stack archives its cards.  Groups and frames go as with
`rary-delete-selection'.  A toast offers Undo."
  (interactive)
  (toko--board-check)
  (let* ((nodes (rary-selected-nodes))
         (edges (rary-selected-edges))
         (live (cl-remove-if (lambda (id) (toko--archived-node-p (rary-node id))) nodes)))
    (if (and nodes (null live) (null edges))
        (toko--tell "This card is archived" :action "Restore" :callback #'toko-restore
                    :hint (substitute-command-keys "\\<toko-board-mode-map>\\[toko-restore]"))
      (toko--archive live edges))))

(defun toko-archive-done ()
  "Archive the cards of this board that have the tag done, as one undo step."
  (interactive)
  (toko--board-check)
  (toko-flush)
  (let ((nodes (cl-loop for n in (rary-nodes)
                        when (and (toko--card-node-p n) (not (toko--archived-node-p n))
                                  (member "done" (toko-tags-list (plist-get (rary-node-data n) :tags))))
                        collect (rary-node-id n))))
    (if nodes
        (toko--archive nodes nil)
      (toko--tell "No card with the tag done on this board"))))

(defun toko-restore-cards (cards)
  "Bring CARDS back from the archive, at their place, as one undo step.
Return the cards that were archived."
  (let ((cards (cl-remove-if-not (lambda (c) (plist-get (toko-card c) :archived)) cards)))
    (when cards
      (rary-undo-group
        (toko-stack--unarchive cards)
        (toko--archive-apply cards))
      (toko-flush)
      (run-hooks 'toko-cards-changed-hook))
    cards))

(defun toko-restore ()
  "Bring the selected archived cards back from the archive.
The change is one undo step."
  (interactive)
  (toko--board-check)
  (let ((cards (cl-loop for id in (rary-selected-nodes)
                        for n = (rary-node id)
                        when (and (toko--card-node-p n) (toko--archived-node-p n))
                        collect (toko--node-card n))))
    (unless cards
      (user-error "Select an archived card (%s shows them)"
                  (substitute-command-keys "\\<toko-board-mode-map>\\[toko-toggle-archived]")))
    (toko-restore-cards cards)
    (toko--tell (if (cdr cards) (format "%d cards restored" (length cards)) "Card restored"))))

(defun toko-toggle-archived ()
  "Show or hide the archived cards of this board.
The board keeps the choice.  A shown archived card is faded.  This is
a change of the view: the database keeps the cards and their places."
  (interactive)
  (toko--board-check)
  (toko-flush)
  (setq toko--show-archived (not toko--show-archived))
  (toko-set-setting (format "show-archived:%d" toko--board) (if toko--show-archived t :false))
  (let ((rary-inhibit-change-hooks t)
        (rary-inhibit-undo t))
    (if toko--show-archived
        (toko--archive-apply (toko-archived-cards))
      (when-let* ((ids (cl-loop for n in (rary-nodes)
                                when (toko--archived-node-p n) collect (rary-node-id n))))
        (rary-delete-nodes ids))))
  (toko-ui-update-title))

(defun toko--drop-placements (nodes)
  "Delete the placements of NODES of this board: the nodes of archived cards.
Record the way back for an undo: the undo puts the nodes back, and
the next save writes their placements again."
  (dolist (node nodes)
    (toko--exec "DELETE FROM placements WHERE board = ? AND node = ?" (list toko--board node)))
  (toko-stack--record #'toko--keep-placements nodes))

(defun toko--keep-placements (nodes)
  "Record `toko--drop-placements' of NODES for a redo.  This is its undo."
  (toko-stack--record #'toko--drop-placements nodes))

(defun toko--detach-archived-placement (placement edges)
  "Remove archived PLACEMENT and its incident EDGES from this board.
Keep the card in the library and record the inverse change."
  (let ((board (nth 0 placement))
        (node (nth 1 placement)))
    (toko--transaction
      (dolist (edge edges)
        (toko--exec "DELETE FROM edges WHERE board = ? AND id = ?" (list board (nth 1 edge))))
      (toko--exec "DELETE FROM placements WHERE board = ? AND node = ?" (list board node)))
    (let ((rary-inhibit-change-hooks t)
          (rary-inhibit-undo t))
      (when (rary-node node)
        (rary-delete-node node))
      (dolist (edge edges)
        (when (rary-edge (nth 1 edge))
          (rary-delete-edge (nth 1 edge)))))
    (toko-stack--record #'toko--restore-archived-placement placement edges)))

(defun toko--restore-archived-placement (placement edges)
  "Restore archived PLACEMENT and EDGES on this board; record its inverse."
  (let ((board (nth 0 placement))
        (node (nth 1 placement)))
    (toko--transaction
      (toko--exec
       "INSERT OR REPLACE INTO placements
          (board, node, card, x, y, w, h, z, kind, title, color, data)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
       placement)
      (dolist (edge edges)
        (toko--exec
         "INSERT OR REPLACE INTO edges (board, id, src, dst, label, kind, color, data)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
         edge)))
    (when (and (eql board toko--board) toko--show-archived (not (rary-node node)))
      (let ((rary-inhibit-change-hooks t)
            (rary-inhibit-undo t)
            (toko--show-archived t))
        (rary-add-nodes
         (cl-remove-if-not (lambda (spec) (equal (plist-get spec :id) node))
                           (toko--placement-nodes board toko--dark)))
        (toko-stack--draw-edges)))
    (toko-stack--record #'toko--detach-archived-placement placement edges)))

(defun toko-detach-archived-card (card-id)
  "Detach archived CARD-ID from the current board, keeping it in the library.
Remove its placement and incident arrows as one undoable change."
  (interactive (list (let ((node (rary-node (car (rary-selected-nodes)))))
                       (or (and node (toko--node-card node))
                           (user-error "Select an archived card")))))
  (toko--board-check)
  (toko-flush)
  (let* ((card (toko-card card-id))
         (placement (car (toko--select
                          "SELECT board, node, card, x, y, w, h, z, kind, title, color, data
                             FROM placements WHERE board = ? AND card = ?"
                          (list toko--board card-id)))))
    (unless (and card (plist-get card :archived))
      (user-error "Card is not archived"))
    (unless placement
      (user-error "Archived card is not on this board"))
    (let* ((node (nth 1 placement))
           (edges (toko--select
                   "SELECT board, id, src, dst, label, kind, color, data FROM edges
                     WHERE board = ? AND (src = ? OR dst = ?)"
                   (list toko--board node node))))
      (rary-undo-group
        (toko--detach-archived-placement placement edges)))
    (toko-ui-update-title)
    card-id))

(defun toko-remove-from-board ()
  "Remove the selected nodes and edges from the board, after a question.
The cards stay in the library; an archived card loses its place too.
The change is one undo step."
  (interactive)
  (toko--board-check)
  (let ((archived (cl-remove-if-not (lambda (id) (toko--archived-node-p (rary-node id)))
                                    (rary-selected-nodes))))
    (rary-undo-group
      (rary-delete-selection t)
      (when archived
        (toko--drop-placements archived)))
    (toko-flush)))

;; A move is a remove from this board and a placement on the other
;; board.  An undo on this board brings the card back here, and the
;; card stays on the other board.
(defun toko-move-to-board (nodes board)
  "Move the card NODES of this board to BOARD.
The cards go at the right of the cards of BOARD, one under the other.
A card that BOARD already has keeps its place there.  The nodes and
their edges leave this board, as one undo step.  Interactively, move
the selected cards, and read BOARD, or \"New board...\"."
  (interactive (progn (toko--board-check)
                      (list (toko--card-nodes) (toko--read-board "Move to board: " t toko--board))))
  (toko--board-check)
  (when (eql board toko--board)
    (user-error "The cards are on this board"))
  (toko-flush)
  (let ((buf (toko--board-buffer board)))
    (when buf
      (with-current-buffer buf (toko-flush)))
    (pcase-let ((`(,x ,y) (car (toko--select "SELECT max(x + w), min(y) FROM placements WHERE board = ?"
                                             (list board)))))
      (setq x (if x (+ x 80) 0) y (or y 0))
      (dolist (node nodes)
        (let ((card (toko--node-card node))
              (w (rary-node-w node))
              (h (rary-node-h node)))
          (unless (toko--select "SELECT 1 FROM placements WHERE board = ? AND card = ?" (list board card))
            (if buf
                (with-current-buffer buf
                  (let ((row (toko-card card)))
                    (apply #'rary-add-node :x x :y y :w w :h h
                           :data (list :card card :tags (plist-get row :tags))
                           (toko--node-plist row))))
              ;; A closed board: a node ID after the IDs of the board (see `toko--load').
              (toko--exec "INSERT INTO placements (board, node, card, x, y, w, h, kind)
                             VALUES (?1, 'n' || (1 + coalesce((SELECT max(CAST(substr(id, 2) AS INTEGER))
                                       FROM (SELECT node AS id FROM placements WHERE board = ?1
                                             UNION ALL SELECT id FROM edges WHERE board = ?1)
                                       WHERE id GLOB '[a-z][0-9]*'), 0)), ?2, ?3, ?4, ?5, ?6, 'card')"
                          (list board card x y w h)))
            (setq y (+ y h 40))))))
    (when buf
      (with-current-buffer buf (toko-flush))))
  (let ((archived (cl-remove-if-not #'toko--archived-node-p nodes)))
    (rary-undo-group
      (rary-delete-nodes (mapcar #'rary-node-id nodes))
      (when archived
        (toko--drop-placements (mapcar #'rary-node-id archived)))))
  (toko-flush)
  (run-hooks 'toko-cards-changed-hook)
  (toko--tell (format "%s moved to %s" (toko--count (length nodes) "card") (toko-board-name board))))

(defun toko-delete-cards (cards &optional confirm)
  "Delete CARDS (a list of card IDs) for good, from the database.
They leave all boards and the library.  Their history, threads, stack
places and scheduled sends go with them (the foreign keys of the
database), and the edges of their nodes too.  With CONFIRM non-nil,
ask first.  A card with a running or a queued send signals a
`user-error'.  This is not an undo step, and the boards that had the
cards lose their undo history.  Return the deleted cards, or nil when
the answer is no."
  (when (and (featurep 'toko-agent)
             (cl-find-if (lambda (run) (member (plist-get run :card) cards)) (toko-agent-runs)))
    (user-error "A send of this card runs or waits: stop it first"))
  (let ((n (toko--count (length cards) "card")))
    (when (or (not confirm)
              (yes-or-no-p (format "Delete %s for good? They leave all boards and the library. \
This cannot be undone. " n)))
      (toko--flush-all)
      (let* ((json (json-serialize (vconcat cards)))
             (boards (mapcar #'car (toko--select "SELECT DISTINCT board FROM placements
                                                   WHERE card IN (SELECT value FROM json_each(?))"
                                                 (list json)))))
        (toko--transaction
          (toko--exec "DELETE FROM edges WHERE EXISTS
                         (SELECT 1 FROM placements p WHERE p.board = edges.board
                            AND p.node IN (edges.src, edges.dst)
                            AND p.card IN (SELECT value FROM json_each(?)))"
                      (list json))
          (toko--exec "DELETE FROM cards WHERE id IN (SELECT value FROM json_each(?))" (list json)))
        ;; The database has the change: the boards only show it.  An
        ;; older undo step of a board with the card would make the card
        ;; again (`toko--save-card-node'), so these boards lose their undo
        ;; history.
        (dolist (buf (toko--boards))
          (with-current-buffer buf
            (when (memq toko--board boards)
              (rary--reset-undo)))))
      (dolist (buf (toko--boards))
        (with-current-buffer buf
          (let ((rary-inhibit-change-hooks t)
                (rary-inhibit-undo t))
            (when-let* ((ids (cl-loop for node in (rary-nodes)
                                      when (member (toko--node-card node) cards)
                                      collect (rary-node-id node))))
              (rary-delete-nodes ids)))
          (toko-ui-update-title)))
      (dolist (card cards)
        (remhash card toko--card-labels))
      ;; The stacks show their new members (`toko-stack--sync').
      (run-hooks 'toko-cards-changed-hook)
      (toko--tell (format "%s deleted" n))
      cards)))

(defun toko-delete-card ()
  "Delete the selected cards for good, after a question.
The cards leave the database, all boards and the library.  Archived
cards that the board shows can go too.  There is no undo."
  (interactive)
  (toko--board-check)
  ;; A new card gets its ID on the save.
  (toko-flush)
  (toko-delete-cards (or (cl-loop for id in (rary-selected-nodes)
                                  for node = (rary-node id)
                                  when (toko--card-node-p node)
                                  collect (toko--node-card node))
                         (user-error "Select a card"))
                     t))

;;; Copy text and images

(defun toko-copy-text (node)
  "Put the text of the card NODE in the kill ring and on the clipboard.
The text is the title, an empty line and the body."
  (interactive (list (toko--selected-card)))
  (kill-new (string-join (seq-remove #'string-empty-p
                                     (list (or (rary-node-title node) "") (or (rary-node-text node) "")))
                         "\n\n"))
  (toko--tell (format "Copied the text of \"%s\"" (rary-node-title node))))

(defun toko-card-images (node)
  "Return the image files of NODE that exist.
For an image node, it is its image.  For a card, it is the local images
of the Org and Markdown image links of its text, in text order."
  (seq-filter #'file-readable-p (delete-dups (rary-image-files node))))

(defun toko--image-target-p (_selection type value)
  "Return non-nil when the clipboard VALUE has image data of TYPE.
This is in `selection-converter-alist'."
  (and (stringp value) (get-text-property 0 type value) t))

(defun toko--image-convert (_selection type value)
  "Return (TYPE . DATA) for the image VALUE (toko-image . DATA), else nil.
Emacs gives the property TYPE of the clipboard string as VALUE.  This
is in `selection-converter-alist'."
  (and (eq (car-safe value) 'toko-image) (cons type (cdr value))))

(dolist (type '(image/png image/svg+xml))
  (add-to-list 'selection-converter-alist (cons type '(toko--image-target-p . toko--image-convert))))

(defun toko--file-bytes (file)
  "Return the bytes of FILE as a unibyte string."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file)
    (buffer-string)))

(defun toko--image-data (file)
  "Return the clipboard data of the image FILE: a list of (TYPE . BYTES).
An SVG file also gives PNG data, another image only PNG data, when
`image-convert' can make it."
  (require 'image-converter)
  (cl-flet ((png () (ignore-errors
                      (let ((image-convert-to-format "png"))
                        (cons 'image/png (encode-coding-string (image-convert file) 'binary))))))
    (pcase (downcase (or (file-name-extension file) ""))
      ("png" (list (cons 'image/png (toko--file-bytes file))))
      ("svg" (delq nil (list (cons 'image/svg+xml (toko--file-bytes file)) (png))))
      (_ (delq nil (list (png)))))))

(defun toko--copy-with-program (file data)
  "Put the image DATA of FILE on the clipboard with wl-copy or xclip.
DATA is a list of (TYPE . BYTES); the first one goes.  Return non-nil
when a program ran."
  (pcase-let* ((`(,type . ,bytes) (car data))
               (own (and (eq type 'image/png) (string-suffix-p ".png" file t)))
               (input (if own file (make-temp-file "toko-image-" nil ".bin")))
               (args (cond ((and (getenv "WAYLAND_DISPLAY") (executable-find "wl-copy"))
                            (list "wl-copy" "--type" (symbol-name type)))
                           ((and (getenv "DISPLAY") (executable-find "xclip"))
                            (list "xclip" "-selection" "clipboard" "-t" (symbol-name type))))))
    (unwind-protect
        (when args
          (unless own
            (let ((coding-system-for-write 'binary))
              (write-region bytes nil input nil 'silent)))
          ;; The program reads its standard input and stays to serve the
          ;; clipboard: do not wait for it.
          (apply #'call-process (car args) input 0 nil (cdr args))
          t)
      (unless own
        (delete-file input)))))

(defun toko--copy-image-file (file)
  "Put the image data of FILE on the clipboard.
Under X and pgtk, the string FILE carries the data as text properties
\(see `toko--image-convert'); else wl-copy or xclip take it."
  (let ((data (or (toko--image-data file)
                  (user-error "Cannot read the image %s as PNG" (file-name-nondirectory file)))))
    (unless (if (memq window-system '(x pgtk))
                (progn (gui-set-selection
                        'CLIPBOARD
                        (apply #'propertize file
                               (mapcan (lambda (d) (list (car d) (cons 'toko-image (cdr d)))) data)))
                       t)
              (toko--copy-with-program file data))
      (user-error "No clipboard for images: install wl-copy or xclip"))
    (toko--tell (format "Copied the image %s" (file-name-nondirectory file)))))

(defun toko-copy-image (node)
  "Put an image of the card NODE on the clipboard, as image data.
NODE can be an image node too.  A card with several images shows a
panel of its images next to it: the chosen one goes."
  (interactive (progn (toko--board-check)
                      (list (rary-node (car (or (rary-selected-nodes) (user-error "Select a card")))))))
  (let ((files (toko-card-images node)))
    (cond
     ((null files) (user-error "This card has no image"))
     ((null (cdr files)) (toko--copy-image-file (car files)))
     (t (toko--pick (list :title "Copy image" :icon (toko--icon "image") :anchor (rary-node-id node)
                          :width 360)
                    (mapcar (lambda (f)
                              (list :value f :title (file-name-nondirectory f)
                                    :detail (file-size-human-readable
                                             (file-attribute-size (file-attributes f)))))
                            files)
                    #'toko--copy-image-file)))))

;;; Paste an image

(defun toko--clipboard-images ()
  "Return the image files of the clipboard of another program, or nil.
PNG data goes to a new file in the assets directory first.  See
`rary-image--clipboard'."
  (when-let* ((clip (rary-image--clipboard)))
    (if (eq (car clip) 'png)
        (list (rary-image--paste-data (cdr clip)))
      (cdr clip))))

(defun toko--image-card-p (id)
  "Return non-nil when the node ID is a card that can take an image link."
  (when-let* ((node (rary-node id)))
    (and (toko--node-card node) (rary-image--card-p node))))

(defun toko--insert-images (id files)
  "Add a link to each image of FILES at the end of the text of the card node ID.
This is one undo step.  A toast says it.  Return ID."
  (rary-undo-group
    (dolist (file files)
      (rary-image-insert-into-card id file)))
  (toko--tell (format "Image added to \"%s\"" (rary-node-title (rary-node id))))
  id)

(defun toko-paste-image (id)
  "Add the image of the clipboard at the end of the text of the card node ID.
The image comes from another program: PNG data, an image file name or
a file: URI.  It goes to assets/ of `toko-directory', and a link to it
goes at the end of the text.  The card grows to show it.  This is one
undo step.  Interactively, ID is the selected card."
  (interactive (progn (toko--board-check)
                      (let ((sel (rary-selected-nodes)))
                        (unless (and sel (null (cdr sel)))
                          (user-error "Select one card"))
                        (list (car sel)))))
  (unless (toko--image-card-p id)
    (user-error "Images go in a card with Org or Markdown text"))
  (toko--insert-images id (or (toko--clipboard-images) (user-error "The clipboard has no image"))))

(defun toko-yank (&optional x y)
  "Paste the image of the clipboard in a card, or else the copied nodes.
An image of another program (PNG data, an image file name or a file:
URI) goes at the end of the text of the selected card, when exactly
one card is selected.  Else a new card \"Pasted image\" with the image
comes centered on world X, Y.  Without X and Y, it comes under the
pointer when the pointer is on the board, else at the center of the
view.  Without an image, run `rary-paste' with X and Y.  This is C-y on
a board."
  (interactive)
  (toko--board-check)
  (let ((sel (rary-selected-nodes))
        (files (toko--clipboard-images)))
    (cond
     ((not files) (rary-paste x y))
     ((and sel (null (cdr sel)) (toko--image-card-p (car sel)))
      (toko--insert-images (car sel) files))
     (t
      ;; Under the pointer; `rary-new-node' takes the center of the view.
      (when-let* (((not x))
                  (xy (rary--pointer-xy)))
        (pcase-setq `(,x . ,y) (rary-pixel-to-world (car xy) (cdr xy))))
      (let ((rary-new-node-function
             (lambda (x y)
               (let ((id (rary-add-node :title "Pasted image" :format toko-default-format)))
                 (dolist (file files)
                   (rary-image-insert-into-card id file))
                 (toko--center id x y)))))
        (rary-new-node x y))))))

;;; Find

;;;###autoload
(defun toko-read-card (prompt)
  "Read a card with PROMPT and return its ID.
A choice is the title of a card and its tags.  The completion category
is `toko-card': the annotation gives the boards of the card and the
date of its last update."
  (let* ((cards (toko-search))
         (choices (mapcar (lambda (c)
                            (cons (format "%s  %s" (if (string-empty-p (plist-get c :title)) "(no title)"
                                                     (plist-get c :title))
                                          (propertize (plist-get c :tags) 'face 'shadow))
                                  c))
                          cards))
         (boards (make-hash-table :test #'equal)))
    (pcase-dolist (`(,card ,names)
                   (toko--select "SELECT p.card, group_concat(b.name, ', ') FROM placements p
                                    JOIN boards b ON b.id = p.board GROUP BY p.card"))
      (puthash card names boards))
    (plist-get
     (cdr (assoc (completing-read
                  prompt
                  (completion-table-with-metadata
                   choices
                   `((category . toko-card)
                     (annotation-function
                      . ,(lambda (label)
                           (when-let* ((c (cdr (assoc label choices))))
                             (propertize (concat "  " (string-join
                                                       (delq nil (list (gethash (plist-get c :id) boards)
                                                                       (string-trim
                                                                        (format-time-string
                                                                         "%e %b" (plist-get c :updated)))))
                                                       "  "))
                                         'face 'completions-annotations))))))
                  nil t)
                 choices))
     :id)))

(defun toko-find (card)
  "Show CARD on the current board.  Interactively, read its title.
A card that a stack hides shows on the board of the stack: the board
centers on the stack, and the editor of the card opens."
  (interactive (list (toko-read-card "Card: ")))
  (unless (toko--current-board)
    (toko))
  (with-current-buffer (if-let* ((board (toko-stack-hidden-board card)))
                           (toko-board-buffer board)
                         (toko--current-board))
    (unless (get-buffer-window (current-buffer))
      (pop-to-buffer-same-window (current-buffer)))
    (toko-place-card card)))

(defvar-local toko--latest-index 0
  "The place of the card of the last `toko-goto-latest', 0 for the newest.")

(defun toko-goto-latest ()
  "Select the newest card of the board and move the view to it.
The newest card has the latest creation time of the cards on the
canvas.  Each new call just after this command goes to the next older
card, then back to the newest after the oldest."
  (interactive)
  (toko--board-check)
  (let* ((cards (delq nil (mapcar #'toko--node-card
                                  (cl-remove-if-not #'toko--card-node-p (rary-nodes)))))
         (rows (or (toko--select
                    "SELECT id, title FROM cards WHERE id IN (SELECT value FROM json_each(?))
                      ORDER BY created DESC"
                    (list (json-serialize (vconcat cards))))
                   (user-error "This board has no cards")))
         (n (length rows)))
    (setq toko--latest-index (if (eq last-command 'toko-goto-latest)
                                 (% (1+ toko--latest-index) n)
                               0))
    (pcase-let* ((`(,card ,title) (nth toko--latest-index rows))
                 (title (if (string-empty-p title) "(no title)" title)))
      (rary-select (list (rary-node-id (toko--card-node card))))
      (rary-zoom-to-selection)
      (toko--tell (if (= toko--latest-index 0)
                      (format "Latest card: %s" title)
                    (format "Card %d of %d by date: %s" (1+ toko--latest-index) n title))))))

(autoload 'toko-library "toko-library" "Show the library of the cards." t)
(autoload 'toko-send-to-agent "toko-agent" "Send the selected card to an agent." t)
(autoload 'toko-capture "toko-capture" "Make a card from the region or a capture buffer." t)
(autoload 'toko-send-region "toko-capture" "Make a card from the region and send it to an agent." t)
(autoload 'toko-capture-org-target "toko-capture" "Go to a new buffer for an org-capture of a card.")
(autoload 'toko-thread "toko-thread" "Show the thread of a card as a chat." t)
(autoload 'toko-threads "toko-thread" "Show the list of the threads of the agents." t)
(autoload 'toko-history "toko-history" "Show the versions of a card: view, compare, restore." t)
(autoload 'toko-review-changes "toko-history" "Show the files that the run of an answer changed." t)
(autoload 'toko-agent-open-terminal "toko-term" "Open the conversation of a card in a terminal." t)
(autoload 'toko-agent-terminal-p "toko-term" "Return non-nil when NODE shows an answer with a session.")
(autoload 'toko-api "toko-api" "The entry point of the agents: add and link cards.")
(autoload 'toko-send-later "toko-queue" "Send the selected card to an agent at a later time." t)
(autoload 'toko-scheduled "toko-queue" "Show the list of the scheduled sends." t)
(autoload 'toko-runs "toko-queue" "Show the list of the running and the queued sends." t)
(autoload 'toko-tasks "toko-queue" "Show the running sends and the answers that wait." t)
(autoload 'toko-tasks-next "toko-queue" "Open the next answer, failure or reminder." t)
(autoload 'toko-scheduled-restore "toko-queue" "Start the timers of the scheduled sends.")
(autoload 'toko-remind "toko-remind" "Remind me of the selected cards at a time." t)
(autoload 'toko-remind-restore "toko-remind" "Start the timers of the reminders.")
(autoload 'toko-herdr-agent-restore "toko-herdr-agent" "Bring back the herdr-core sends that wait.")
(autoload 'toko-tags "toko-tags" "Show the tags in a panel: order, color, style and favorite." t)
(autoload 'toko-legend "toko-tags" "Show the legend of the board: its tags with a style or a color." t)
(autoload 'toko-palette "toko-palette" "Show the command palette of the board." t)
(autoload 'toko-board-text "toko-text" "Show this board as a read-only Org outline in another window." t)
(autoload 'toko-send-dialog "toko-ui" "Show the Send dialog of a card." t)
(autoload 'toko-help "toko-ui" "Show the welcome panel." t)
(autoload 'toko-boards-panel "toko-ui" "Show the boards panel." t)
(autoload 'toko-look "toko-ui" "Show the look panel of the board." t)
(autoload 'toko-send-now "toko-agent" "Send the selected card with the last choices." t)
(autoload 'toko-send-each "toko-agent" "Send each selected card to the agent of its tag." t)
(autoload 'toko-agent-send-button "toko-agent" "Show the Send dialog from the action bar.")
(declare-function toko-ui-setup "toko-ui" ())
(declare-function toko-ui-welcome "toko-ui" ())
(declare-function toko-ui-update-title "toko-ui" ())
(autoload 'toko-import "toko-import" "Import a board export of toko.el or a JSON export of the Toko app." t)
(autoload 'toko-export-board "toko-export" "Export a board to a JSON file." t)
(autoload 'toko-capture-buffer "toko-capture" "Make a card from all the text of a buffer." t)
(autoload 'toko-capture-file "toko-capture" "Make a card from each file." t)
(autoload 'toko-capture-section "toko-capture" "Make a card from the region or the section at point." t)
(autoload 'toko-stack-collapse "toko-stack" "Collapse the chain of the selected card into a stack." t)
(autoload 'toko-tidy-chain "toko-tidy" "Put the chain of the selected card in the column layout of the answers." t)
(autoload 'toko-tidy-board "toko-tidy" "Tidy the board: put its conversations, groups and cards in rows." t)
(autoload 'toko-stack-expand "toko-stack" "Expand a stack: show its cards again." t)
(autoload 'toko-stack-hiding "toko-stack" "Return the stack of the current board that hides a card.")
(autoload 'toko-stack-hidden-board "toko-stack" "Return the board where a stack hides a card.")
(autoload 'toko-stack-reveal "toko-stack" "Show a stack and open the editor of one of its cards.")
(autoload 'toko-stack-hidden-cards "toko-stack" "Return the hidden cards and the names of their boards.")
(declare-function toko-stack--show-all "toko-stack" ())
(autoload 'toko-tag-table "toko-tags" "Return the completion table of the tags.")
(autoload 'toko-diary "toko-remind" "Return the reminders and the scheduled sends of the day of the diary.")
(autoload 'toko-capture-protocol "toko-capture" "Make a card from a web page (org-protocol://toko).")

;; Built-in Emacs features: org-protocol://toko makes a card, and
;; toko-link.el gives the toko: links, the bookmarks and the project
;; board.  It loads after toko, as it needs toko.
(defvar org-protocol-protocol-alist)
(with-eval-after-load 'org-protocol
  (add-to-list 'org-protocol-protocol-alist
               '("toko" :protocol "toko" :function toko-capture-protocol)))
(with-eval-after-load 'toko
  (require 'toko-link))

(provide 'toko)
;;; toko.el ends here
