;;; toko.el --- A card workspace on rary boards  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; Author: Donovan
;; Version: 0.1.0
;; Package-Requires: ((emacs "32.0") (rary "0.1.0"))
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

(defconst toko--history-limit 50 "Number of old bodies that a card keeps.")
(defconst toko--new-title "New card" "Title of a new card.")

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
        dir TEXT NOT NULL, before TEXT NOT NULL, after TEXT NOT NULL, files INTEGER NOT NULL)"))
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

(defun toko-db ()
  "Return the database of `toko-directory'.  Open it when necessary."
  (let ((file (expand-file-name "toko.db" toko-directory)))
    (unless (and toko--db (equal file toko--db-file))
      (toko-close)
      (make-directory toko-directory t)
      (let ((db (or (sqlite-open file) (error "Cannot open %s" file))))
        (sqlite-pragma db "foreign_keys = ON")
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
        ;; sends come back without a board on the screen.
        (toko-scheduled-restore)))
    toko--db))

(defun toko-close ()
  "Close the database."
  (when toko--db
    (sqlite-close toko--db))
  (setq toko--tags nil)
  (setq toko--db nil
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
  (when-let* ((json (caar (toko--select "SELECT value FROM settings WHERE key = ?" (list key)))))
    (json-parse-string json :object-type 'plist :array-type 'list
                       :null-object nil :false-object nil)))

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
keeps the old one in the history (the last 50)."
  (let ((old (or (toko-card id) (error "Unknown card: %s" id)))
        sets values)
    (cl-loop for (key val) on plist by #'cddr
             for col = (pcase key
                         (:title "title") (:body "body") (:format "format") (:tags "tags")
                         (:color "color") (:archived "archived")
                         (_ (error "Unknown card key: %S" key)))
             for db-val = (pcase key
                            (:format (symbol-name val))
                            (:tags (toko-tags-string val))
                            (:archived (if val 1 0))
                            (_ val))
             for old-val = (pcase key
                             (:format (symbol-name (plist-get old :format)))
                             (:archived (if (plist-get old :archived) 1 0))
                             (_ (plist-get old key)))
             unless (equal db-val old-val)
             do (push (concat col " = ?") sets) (push db-val values))
    (when sets
      (toko--transaction
        (toko--tag-ensure (plist-get plist :tags))
        (when (and (plist-member plist :body)
                   (not (equal (plist-get plist :body) (plist-get old :body))))
          (toko--exec "INSERT INTO history (card, body, saved) VALUES (?, ?, ?)"
                        (list id (plist-get old :body) (float-time)))
          (toko--exec "DELETE FROM history WHERE card = ? AND id NOT IN
                          (SELECT id FROM history WHERE card = ? ORDER BY id DESC LIMIT ?)"
                        (list id id toko--history-limit)))
        ;; The column names come from the `pcase' above, never from the caller.
        (toko--exec (format "UPDATE cards SET %s, updated = ? WHERE id = ?"
                              (string-join (nreverse sets) ", "))
                      (append (nreverse values) (list (float-time) id))))
      t)))

(defun toko-card-history (id)
  "Return the old bodies of card ID as a list of (BODY SAVED), the newest first."
  (toko--select "SELECT body, saved FROM history WHERE card = ? ORDER BY id DESC"
                  (list id)))

(defun toko-all-tags ()
  "Return the sorted list of the tags of all cards."
  (sort (delete-dups
         (mapcan (lambda (row) (toko-tags-list (car row)))
                 (toko--select "SELECT DISTINCT tags FROM cards WHERE tags != ''")))
        #'string<))

(defun toko--fts-query (text)
  "Return the FTS5 query for the words of TEXT, each word as a prefix.
Each word is a quoted string, so no word can be an FTS5 operator."
  (mapconcat (lambda (word)
               (concat "\"" (string-replace "\"" "\"\"" word) "\"*"))
             (split-string text nil t) " "))

(cl-defun toko-search (&optional text &key tag archived (limit 500))
  "Return the cards that match TEXT and TAG, the last updated first.
TEXT is words; each word matches the start of a word of the title, the
body or the tags.  TAG is one tag.  ARCHIVED non-nil also returns the
archived cards.  Each card is a plist of `toko-card' with :snippet,
a part of the body with the matches between the characters 1 and 2."
  (let* ((query (and text (toko--fts-query text)))
         (cols (mapconcat (lambda (c) (concat "c." (symbol-name c))) toko--card-columns ", "))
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
              (append (toko--card-plist row) (list :snippet (car (last row)))))
            (toko--select sql values))))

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
A face of toko with a dark spec first, ((background dark)), and a light
spec last gets one of the two as its override spec: the face does not
follow the Emacs theme, but the state of toko."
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
  (let (names)
    (maphash (lambda (k _) (push k names)) (toko--tag-table))
    (sort names (lambda (a b) (< (plist-get (toko-tag a) :position)
                                 (plist-get (toko-tag b) :position))))))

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
  "Fill the new table tags of DB with the values of Lisp.
The tags of `toko--tag-default-styles' get their style, and the colors
of `toko-tag-colors' go to the table, as the nearest color of
`toko-tag-palette'."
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
  (let* ((styled (sort (cl-remove-if-not (lambda (tag) (plist-get (toko-tag tag) :style))
                                         (copy-sequence tags))
                       (lambda (a b)
                         (let ((pa (plist-get (toko-tag a) :position))
                               (pb (plist-get (toko-tag b) :position)))
                           (or (< pa pb) (and (= pa pb) (string< a b)))))))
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
           do (toko--exec (pcase key
                            (:color "UPDATE tags SET color = ? WHERE name = ?")
                            (:style "UPDATE tags SET style = ? WHERE name = ?")
                            (:favorite "UPDATE tags SET favorite = ? WHERE name = ?")
                            (_ (error "Unknown tag key: %S" key)))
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
                     (lambda (a b)
                       (let ((fa (plist-get (toko-tag a) :favorite))
                             (fb (plist-get (toko-tag b) :favorite)))
                         (if (eq fa fb) (string< (downcase a) (downcase b)) fa))))))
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
  "Return the node keys :title :text :format :color :style :footer for CARD.
CARD is a card plist.  The style comes from the tags of the card and its
archive state \(`toko--card-style'), the footer from its answer
statistics (`toko--card-footer')."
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
  "Return the node plists of the placements of BOARD.
Without STACK, return the placements that no stack of BOARD hides.
With STACK (an ID), return the placements that STACK hides.  DARK
non-nil gives the dark tag colors.  The placements of archived cards
come only when `toko--show-archived' is non-nil."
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
  (setq toko--show-archived (toko-setting (toko--show-archived-key board)))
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

(defun toko--new-node (x y)
  "Add a new card node centered on world X, Y and return its ID.
This is `rary-new-node-function' on a board of toko.  In a command of
the user (`n', a double click on the board), the editor of the card
opens after the command."
  (let* ((id (rary-add-node :title toko--new-title :format toko-default-format))
         (n (rary-node id)))
    (rary-move-node id (- x (/ (rary-node-w n) 2.0)) (- y (/ (rary-node-h n) 2.0)))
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
A light or dark appearance of rary (its sun or moon button, its
Appearance menu) becomes the state of all of toko (`toko-set-appearance'),
and the board goes back to the appearance `auto' of rary.  A change
from a light to a dark look gives the tags their other color."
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
SEEN is a hash table of the cards of the nodes of this flush.  A second
node of the same card on one board (a paste, a duplicate) gets a copy
of the card.  Return the list of the changed card IDs."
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
          (z (make-hash-table :test #'equal))
          changed gone)
      (cl-loop for n in (rary-nodes) for i from 0 do (puthash (rary-node-id n) i z))
      (toko--transaction
        (maphash
         (lambda (id _)
           (let ((node (rary-node id)))
             (if (not (toko--persistent-p node))
                 (progn
                   (when-let* ((card (caar (toko--select
                                            "SELECT card FROM placements WHERE board = ? AND node = ?"
                                            (list toko--board id)))))
                     (push card gone))
                   ;; An archived card keeps its place: the board shows it
                   ;; again when the card comes back, or with H.
                   (toko--exec "DELETE FROM placements WHERE board = ? AND node = ?
                                  AND NOT EXISTS (SELECT 1 FROM cards c
                                                  WHERE c.id = placements.card AND c.archived = 1)"
                                 (list toko--board id)))
               (let ((card (and (not (eq (rary-node-kind node) 'frame))
                                (progn (setq changed (append (toko--save-card-node node seen)
                                                             changed))
                                       (toko--node-card node)))))
                 (toko--exec
                  "INSERT INTO placements (board, node, card, x, y, w, h, z, kind, title, color, data)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                   ON CONFLICT (board, node) DO UPDATE SET card = excluded.card, x = excluded.x,
                     y = excluded.y, w = excluded.w, h = excluded.h, z = excluded.z,
                     kind = excluded.kind, title = excluded.title, color = excluded.color,
                     data = excluded.data"
                  (list toko--board id card (rary-node-x node) (rary-node-y node)
                        (rary-node-w node) (rary-node-h node) (gethash id z)
                        (symbol-name (rary-node-kind node))
                        (and (not card) (rary-node-title node))
                        (and (not card) (rary-node-color node))
                        (toko--data-json (rary-node-data node))))))))
         toko--dirty-nodes)
        ;; ponytail: the z-order of all nodes on each flush; a raise moves
        ;; all indexes.  Keep only the changed ones if boards get very large.
        (maphash (lambda (id i)
                   (toko--exec "UPDATE placements SET z = ? WHERE board = ? AND node = ?"
                                 (list i toko--board id)))
                 z)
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
  "Show the database state of CARD on all boards, except the buffer EXCEPT."
  (when-let* ((row (toko-card card)))
    (dolist (buf (toko--boards))
      (unless (eq buf except)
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
      (toko-flush)
      (toko--save-board))))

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
  "S" #'toko-scheduled
  "b" #'toko-boards-panel
  "?" #'toko-help
  "j" #'toko-find
  "/" #'toko-library
  "s" #'toko-library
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
  "w" #'toko-copy-text
  "W" #'toko-copy-image
  "<remap> <yank>" #'toko-yank
  "DEL" #'toko-archive
  "<delete>" #'toko-archive
  "<deletechar>" #'toko-archive
  "S-<delete>" #'toko-remove-from-board
  "H" #'toko-toggle-archived
  "U" #'toko-restore)

(declare-function toko-agent--finish-glide "toko-agent" ())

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
  (require 'toko-ui))

(defun toko-board-buffer (board)
  "Return the buffer of board BOARD (an ID).  Make it, but do not show it."
  (or (toko--board-buffer board)
      (with-current-buffer (generate-new-buffer (format "*toko: %s*" (toko-board-name board)))
        (let ((rary-minimap (toko--minimap-p board)))
          (toko-board-mode))
        (setq toko--board board)
        (toko--load board)
        (add-hook 'rary-change-functions #'toko--changed nil t)
        (toko--fit-to-font)
        (add-hook 'rary-board-changed-hook #'toko--board-changed nil t)
        (rary-set-toolbar 'top-right
                          (list (list :key 'toko-look :icon (expand-file-name "palette.svg" toko--icons)
                                      :tip "Board look (B)")
                                (list :key 'toko-legend :icon (expand-file-name "tags.svg" toko--icons)
                                      :tip "Tag legend")
                                (list :key 'toko-library :icon (expand-file-name "list.svg" toko--icons)
                                      :tip "Library (/)")
                                (list :key 'toko-minimap :icon (expand-file-name "minimap.svg" toko--icons)
                                      :tip "Minimap (m)" :state (if rary--minimap 'on 'normal))
                                (list :key 'toko-archived :icon (expand-file-name "archive.svg" toko--icons)
                                      :tip "Show archived cards (H)")
                                (list :key 'toko-help :icon (expand-file-name "help.svg" toko--icons)
                                      :tip "Help (?)")))
        (add-hook 'rary-toolbar-functions #'toko--toolbar nil t)
        (toko-ui-setup)
        (current-buffer))))

(defun toko--toolbar (key)
  "Run the toolbar button KEY of a board.  This is in `rary-toolbar-functions'."
  (pcase key
    ('toko-look (toko-look))
    ('toko-legend (toko-legend))
    ('toko-library (toko-library))
    ('toko-minimap (toko-toggle-minimap))
    ('toko-archived (toko-toggle-archived))
    ('toko-help (toko-help))))

(defun toko--minimap-key (board)
  "Return the key in the table settings of the minimap choice of BOARD."
  (format "minimap:%d" board))

(defun toko--minimap-p (board)
  "Return non-nil when BOARD shows the minimap.
A board without a choice of its own follows `toko-minimap'."
  (pcase (caar (toko--select "SELECT value FROM settings WHERE key = ?"
                             (list (toko--minimap-key board))))
    ('nil toko-minimap)
    ("false" nil)
    (_ t)))

(defun toko-toggle-minimap ()
  "Show or hide the minimap at the bottom right of this board.
A press in the minimap centers the view on that point, and a drag
moves the view.  The board keeps the choice (see `toko-minimap')."
  (interactive)
  (toko--board-check)
  (rary-toggle-minimap)
  (toko-set-setting (toko--minimap-key toko--board) (if rary--minimap t :false))
  (rary-update-toolbar-button 'toko-minimap :state (if rary--minimap 'on 'normal)))

(defun toko-open-board (board)
  "Show board BOARD (an ID) in the selected window and return its buffer."
  (let ((buf (toko-board-buffer board)))
    (toko--exec "UPDATE boards SET opened = ? WHERE id = ?" (list (float-time) board))
    (pop-to-buffer-same-window buf)
    (unless (nth 1 (toko--board-row board))
      ;; No saved view: fit the cards to the window, once it has its size.
      (redisplay)
      (toko--fit-view))
    buf))

(defun toko--fit-key (board)
  "Return the key in the table settings that says BOARD had `toko--fit-to-font'."
  (format "text-fit:%d" board))

(defun toko--fit-to-font ()
  "Fit the cards of this board to the font of the face `toko-card', once.
Before `toko-card', the cards used the font of the default face.  A
card whose height is the height of its text in that font gets the
height of its text in the new font.  A card with another height (the
user resized it, or it has a maximum height) keeps it.  The fit is
not an undo step.  The setting `toko--fit-key' of the board keeps that
the fit is done."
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
WINDOW is nil or a window that shows a board: nil is a window of the
current buffer.  A frame without an internal border does not change.
The frame of `make run' has one: the board then fills the frame to
its edges.  This is in `window-buffer-change-functions',
`window-selection-change-functions' and `rary-board-changed-hook' of
a board."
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

(defun toko--fit-view ()
  "Show all nodes of the board, at a zoom of 1.25 at most."
  (when (rary-nodes)
    (apply #'rary-set-view (rary-fit-target 48 1.25))))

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

(defun toko--read-board (prompt &optional new)
  "Read a board name with PROMPT and return its ID.
With NEW non-nil, the choice \"New board...\" reads a name and makes a board."
  (let* ((boards (toko-boards))
         (names (append (mapcar #'cadr boards) (and new '("New board..."))))
         (choice (completing-read prompt names nil t)))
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
    (toko--exec "DELETE FROM boards WHERE id = ?" (list board))))

(defun toko-set-board-directory (dir)
  "Set the working directory DIR of the agents of the current board."
  (interactive (progn (toko--board-check)
                      (list (read-directory-name "Agent directory of this board: "
                                                 (toko-board-directory) nil t))))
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
    (unless (and (toko--persistent-p node) (not (eq (rary-node-kind node) 'frame)))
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
                (let ((n (rary-node id)))
                  (rary-move-node id (- x (/ (rary-node-w n) 2.0)) (- y (/ (rary-node-h n) 2.0))))
                id))))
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
         (tags (completing-read-multiple "Tags (comma between tags): " (toko-tag-completions)
                                         nil nil (and old (string-join old ",")))))
    (delete-dups
     (mapcar (lambda (tag)
               (unless (string-match-p "\\`[[:alnum:]_@#%-]+\\'" tag)
                 (user-error "A tag has letters, digits and _@#%%- only: %s" tag))
               tag)
             (cl-remove-if #'string-empty-p (mapcar #'string-trim tags))))))

(declare-function toko-agent-answer-p "toko-agent" (node))
(declare-function toko-thread-row "toko-agent" (card))
(declare-function toko-agent-reply "toko-agent" (answer))
(declare-function toko-agent-terminal-p "toko-agent" (node))
(declare-function toko-agent-card-choices "toko-agent" (card))
(declare-function toko-agent-card-changes "toko-agent" (card))
(declare-function toko-agent-card-agent-tag "toko-agent" (card))
(declare-function toko-agent-selected-cards "toko-agent" ())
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
(declare-function rary-show-toast "rary-panel" (text &rest props))

(defun toko--appearance-menu ()
  "Return the Appearance submenu: Auto, Light and Dark, for all of toko."
  (let ((map (make-sparse-keymap "Appearance")))
    ;; `define-key' puts a new item first.
    (pcase-dolist (`(,a ,label) '((dark "Dark") (light "Light") (auto "Auto (Emacs theme)")))
      (define-key map (vector a)
        `(menu-item ,label ,(lambda () (interactive) (toko-set-appearance a))
                    :button (:radio . ,(eq a toko-appearance)))))
    map))

(defun toko--context-menu (menu hit x y)
  "Add the card items to the context MENU of HIT at world X, Y.
On the background, add Tidy board, the tag list and the legend.
This is in `rary-context-menu-functions' of a board of toko."
  (unless hit
    (require 'toko-tags)
    ;; `define-key' puts a new item first: the look leads the background menu.
    (define-key menu [toko-look-sep] '(menu-item "--"))
    (define-key menu [toko-look] '(menu-item "Board look..." toko-look :keys "B"))
    (define-key-after menu [toko-tidy-board] '(menu-item "Tidy board" toko-tidy-board :keys "Y"))
    (define-key-after menu [toko-sep] '(menu-item "--"))
    (define-key-after menu [toko-tag-list] '(menu-item "Tags..." toko-tags :keys "#"))
    (define-key-after menu [toko-legend] '(menu-item "Legend..." toko-legend))
    (define-key-after menu [toko-library] '(menu-item "Library..." toko-library :keys "/"))
    (define-key-after menu [toko-palette] '(menu-item "Command palette..." toko-palette :keys "C-k"))
    (define-key-after menu [toko-archive-sep] '(menu-item "--"))
    (define-key-after menu [toko-toggle-archived]
      `(menu-item ,(if toko--show-archived "Hide archived cards" "Show archived cards")
                  toko-toggle-archived :keys "H"))
    (define-key-after menu [toko-archive-done] '(menu-item "Archive done cards" toko-archive-done))
    ;; The Appearance submenu of rary: light or dark is the state of all of toko.
    (define-key menu [appearance] `(menu-item "Appearance" ,(toko--appearance-menu)))
    ;; The Minimap item of rary: the board keeps the choice.
    (define-key menu [minimap]
      `(menu-item "Minimap" toko-toggle-minimap :keys "m" :button (:toggle . ,rary--minimap)))
    ;; Paste here: an image of the clipboard becomes a card, not an image node.
    (define-key menu [paste]
      `(menu-item "Paste here" ,(lambda () (interactive) (toko-yank x y))
                  :enable ,(and (or rary--clipboard (rary-image--clipboard)) t))))
  (when-let* ((id (and (eq (car hit) 'node) (cadr hit)))
              (node (rary-node id))
              ((toko--node-card node)))
    (define-key-after menu [toko-sep] '(menu-item "--"))
    (define-key-after menu [toko-send]
      '(menu-item "Send to agent..." toko-send-to-agent :keys "a"))
    (define-key-after menu [toko-send-now]
      '(menu-item "Send with the last choices" toko-send-now :keys "C-u a"))
    (define-key-after menu [toko-send-later]
      '(menu-item "Send later..." toko-send-later :keys "A"))
    (when (or (cdr (toko-agent-selected-cards)) (toko-agent-card-agent-tag (toko--node-card node)))
      (define-key-after menu [toko-send-each]
        '(menu-item "Send each..." toko-send-each :keys "E")))
    (when (toko-agent-answer-p node)
      (define-key-after menu [toko-reply] '(menu-item "Reply" toko-agent-reply)))
    (when (toko-agent-terminal-p node)
      (define-key-after menu [toko-open-terminal]
        '(menu-item "Open in terminal" toko-agent-open-terminal)))
    (when-let* ((choices (toko-agent-card-choices (toko--node-card node))))
      (let ((sub (make-sparse-keymap)))
        (cl-loop for c in choices for i from 1
                 do (let ((n i))
                      (define-key-after sub (vector (intern (format "toko-choice-%d" n)))
                        `(menu-item ,(format "%d. %s" n c)
                                    ,(lambda () (interactive) (toko-agent-choose id n))))))
        (define-key-after menu [toko-choose] `(menu-item "Choose" ,sub))))
    (when (toko-agent-card-changes (toko--node-card node))
      (define-key-after menu [toko-review-changes] '(menu-item "Review changes" toko-review-changes)))
    (when (toko-thread-row (toko--node-card node))
      (define-key-after menu [toko-thread] '(menu-item "View thread" toko-thread :keys "v")))
    (define-key-after menu [toko-tags] '(menu-item "Tags..." toko-set-tags :keys "t"))
    (define-key-after menu [toko-format] `(menu-item "Format" ,(toko--format-menu node)))
    (when (and (rary-image--card-p node) (rary-image--clipboard))
      (define-key-after menu [toko-paste-image]
        `(menu-item "Paste image into the card" ,(lambda () (interactive) (toko-paste-image id)))))
    (define-key-after menu [toko-history] '(menu-item "History" toko-history :keys "h"))
    (define-key-after menu [toko-copy-text] '(menu-item "Copy text" toko-copy-text :keys "w"))
    (when (toko-card-images node)
      (define-key-after menu [toko-copy-image] '(menu-item "Copy image" toko-copy-image :keys "W")))
    (if (toko--archived-node-p node)
        (define-key-after menu [toko-restore] '(menu-item "Restore" toko-restore :keys "U"))
      (define-key-after menu [toko-archive] '(menu-item "Archive" toko-archive :keys "DEL")))
    ;; The Delete item of rary: the node leaves the board, the card stays.
    (define-key menu [delete]
      '(menu-item "Remove from board..." toko-remove-from-board :keys "S-<delete>")))
  menu)

;;; Layout of the context menus

(defconst toko--card-menu
  '(rary-text-follow rary-text-edit toko-choose toko-reply toko-open-terminal toko-review-changes
    toko-thread
    "--"
    toko-send ("Send" toko-send-now toko-send-later toko-send-each)
    "--"
    toko-tags color toko-format toko-paste-image
    ("Copy" toko-copy-text toko-copy-image copy cut duplicate)
    ("Arrange" rary-group rary-ungroup rary-group-select-members link-new rary-text-fit
     zoom-to raise toko-stack-collapse toko-tidy-chain)
    "--"
    toko-archive toko-restore
    ("More" rename rary-text-edit-side rary-text-edit-bottom toko-history
     rary-image-insert-into-card rary-text-visit-source rary-text-detach delete))
  "Layout of the context menu of a card, as in the Toko app.
An element is the key of an item, \"--\" (a separator) or (NAME KEY...),
a submenu.  The frequent actions are at the top level.  An item that
the layout does not name goes to the submenu More: all actions stay
reachable.  See `toko--menu-layout'.")

(defconst toko--background-menu
  '(new-node paste
    ("Add" paste-text rary-text-add-org-heading rary-text-add-file rary-insert-image
     rary-new-group rary-live)
    "--"
    toko-library toko-palette toko-tag-list
    "--"
    toko-look toko-tidy-board
    ("View" fit-view select-all layout minimap toko-toggle-archived toko-legend appearance background)
    ("Agents" toko-runs toko-scheduled toko-clear-context)
    ("More" toko-archive-done undo redo))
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
LAYOUT is a list such as `toko--card-menu'.  An item that MENU does not
have, an empty submenu and a separator at the start, at the end or
after a separator do not show.  The items that LAYOUT does not name go
to the end of the submenu More; a LAYOUT without More gets one at its
end."
  (let* ((items nil)
         (out (make-sparse-keymap))
         (named (flatten-tree layout))
         (n 0)
         (sep nil)
         (copy (lambda (key binding)
                 (if-let* ((label (alist-get key toko--menu-labels)))
                     (cl-list* 'menu-item label (cddr binding))
                   binding))))
    (map-keymap (lambda (key binding) (push (cons key binding) items)) menu)
    (setq items (nreverse items))
    (let ((extra (cl-remove-if (lambda (kb) (or (memq (car kb) named) (toko--menu-sep-p (cdr kb))))
                               items))
          (add (lambda (key binding)
                 (when sep
                   (define-key-after out (vector (intern (format "toko-sep-%d" (cl-incf n))))
                     '(menu-item "--"))
                   (setq sep nil))
                 (define-key-after out (vector key) binding))))
      (dolist (entry (if (assoc "More" (cl-remove-if-not #'consp layout))
                         layout
                       (append layout (list (cons "More" nil)))))
        (pcase entry
          ("--" (setq sep (and (cdr out) t)))
          ((pred symbolp)
           (when-let* ((binding (alist-get entry items)))
             (funcall add entry (funcall copy entry binding))))
          (`(,name . ,keys)
           (let ((sub (make-sparse-keymap)))
             (dolist (key keys)
               (when-let* ((binding (alist-get key items)))
                 (define-key-after sub (vector key) (funcall copy key binding))))
             (when (equal name "More")
               (pcase-dolist (`(,key . ,binding) extra)
                 (define-key-after sub (vector key) binding)))
             (when (cdr sub)
               (funcall add (intern (concat "toko-menu-" (downcase name)))
                        `(menu-item ,name ,sub))))))))
    out))

(defun toko--menu-tidy (menu hit _x _y)
  "Return the context MENU of HIT in the layout of the Toko app.
On a card, the layout is `toko--card-menu'; on the background,
`toko--background-menu'.  Other menus (a stack, a live node, an edge)
do not change.  This is the last function of
`rary-context-menu-functions' of a board of toko."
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

(defun toko--format-menu (node)
  "Return the Format submenu of the card NODE: Org and Markdown.
The current format is marked."
  (let ((map (make-sparse-keymap))
        (current (if (eq (rary-node-format node) 'markdown) 'markdown 'org)))
    (dolist (format '(org markdown))
      (define-key-after map (vector format)
        `(menu-item ,(toko--format-name format)
                    ,(lambda () (interactive) (toko-set-format (toko--card-nodes) format))
                    :button (:radio . ,(eq format current))
                    ,@(and (not (eq format current)) '(:keys "F")))))
    map))

(defvar rary-text--edit-board)
(defvar rary-text--edit-id)
(defvar rary-text--edit-ref)
(defvar rary-text--edit-entry)
(declare-function toko-capture--button "toko-capture" (label command help))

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
    (if (eq (rary-node-format node) 'markdown)
        (if (fboundp 'markdown-mode) (markdown-mode) (text-mode))
      (org-mode))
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

(defun toko--editor-closed (_base)
  "Show the Send dialog of a new reply card after a save and close of its editor.
This is in `rary-text-edit-closed-functions'.  The editor must have
`toko--send-on-close'.  No dialog shows after a cancel (the title or the
text of the editor is not the one of the card), for an empty card (the
title `toko--new-title' and no text), or for a card that has an answer
or a run."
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

;; The editor of a card shows the title of the card on its first line.

(defvar rary-text--edit-title)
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
  "Put the title of the card NODE on the first line of the current editor.
Do it once: a major mode change keeps the text.  A new card (the title
`toko--new-title') has an empty first line.  The text of the card
follows on the next lines, after one more empty line when the text
starts with an empty line, so that a save keeps the text as it is (see
`toko--editor-split').  Point goes to the start of the text, or to the
empty first line."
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
LINE is the first line.  TITLE is the new title of the card from LINE
\(see `toko-capture--title'), or nil when LINE is empty or did not
change.  START is the start of the text of the card: the second line,
or the third line when the second line is empty."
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
This is an `:around' advice of `rary-text-edit-save'.  The first line
of the editor of a card is the title of the card, the other lines are
its text (see `toko--editor-split').  The title and the text are one
undo step.  The database gets a new title at once: the Send dialog
reads it there.  The editor keeps its first line."
  (if-let* ((toko--editor-title)
            (node (toko--editor-node)))
      (pcase-let ((`(,line ,title ,start) (toko--editor-split))
                  (editor (current-buffer)))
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
              (toko-flush))))
        (setq toko--editor-title line)
        (when title
          ;; The header line of rary shows the new title.
          (setq rary-text--edit-title title)
          (force-mode-line-update)))
    (funcall save)))

(advice-add 'rary-text-edit-save :around #'toko--editor-save)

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
    ;; A major mode change empties the remaps: give them again.
    (unless (assq 'fringe face-remapping-alist)
      (toko-paper-remap))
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
                                  "  ")))
                header-line-format))))

(defun toko--editor-opened (_editor _id)
  "Add the format of the card and Send to the header line of the current editor.
Put the title of the card on the first line of the editor.  This is in
`rary-text-edit-functions': it runs in a new editor and after each major
mode change in it, which sets the header line of rary again."
  (toko--editor-header)
  (when-let* ((node (toko--editor-node)))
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

(defun toko--on-card (command)
  "Return a function of a node ID that selects the node and runs COMMAND."
  (lambda (id)
    (rary-select (list id))
    (call-interactively command)))

(defun toko--context-button (node)
  "Return the contextual button of the card NODE, or nil.
It is Restore on an archived card, else Choose on an answer with
choices and no follow-up, else Reply on an answer, else View thread on
a card of a thread, else Collapse chain on a card with an arrow."
  (cond ((toko--archived-node-p node)
         (list :key 'toko-restore :icon (toko--icon "restore") :tip "Restore (U)"
               :run (toko--on-card #'toko-restore)))
        ((and (toko-agent-card-choices (toko--node-card node))
              (null (toko-thread-children (toko--node-card node))))
         (list :key 'toko-choose :icon (toko--icon "list") :tip "Choose"
               :run #'toko-agent-choices-panel))
        ((toko-agent-answer-p node)
         (list :key 'toko-reply :icon (toko--icon "reply") :tip "Reply"
               :run (lambda (id) (rary-select (list id)) (toko-agent-reply id))))
        ((toko-thread-row (toko--node-card node))
         (list :key 'toko-thread :icon (toko--icon "thread") :tip "View thread (v)"
               :run (lambda (id) (toko-thread (toko--node-card (rary-node id))))))
        ((cdr (toko-stack-chain (rary-node-id node)))
         (list :key 'toko-stack-collapse :icon (toko--icon "layers") :tip "Collapse chain (K)"
               :run #'toko-stack-collapse))))

(defun toko--format-button (node)
  "Return the format button of the card NODE: \"MD\" or \"Org\".
A click gives the card its other format."
  (let ((md (eq (rary-node-format node) 'markdown)))
    (list :key 'toko-format :icon (toko--icon (if md "format-md" "format-org"))
          :tip (format "Format: %s. Click for %s (F)" (if md "Markdown" "Org") (if md "Org" "Markdown"))
          :run (lambda (id)
                 (rary-select (list id))
                 (toko-set-format (list (rary-node id)) (if md 'org 'markdown))))))

(defun toko--bar-buttons (node buttons)
  "Return the action bar BUTTONS of NODE for a board of toko.
A card gets Edit, Send, Copy text, Copy image (when it has an image),
the button of `toko--context-button', the format of the card
\(`toko--format-button') and More.  A bar has 6 buttons at most: with
7, Copy image goes (More has it).  More shows all the actions of the
card (`toko-card-more').  An image node gets Copy image after View.
This is in `rary-node-actions-filter-functions'."
  (cond
   ((not toko--board) buttons)
   ((toko--node-card node)
    (let ((bar (delq nil
                     (list (cl-find 'edit buttons :key (lambda (b) (plist-get b :key)))
                           (list :key 'toko-send :icon (toko--icon "send") :tip "Send to agent (a)"
                                 :run #'toko-agent-send-button)
                           (list :key 'toko-copy-text :icon (toko--icon "copy") :tip "Copy text (w)"
                                 :run (toko--on-card #'toko-copy-text))
                           (and (toko-card-images node)
                                (list :key 'toko-copy-image :icon (toko--icon "image")
                                      :tip "Copy image (W)" :run (toko--on-card #'toko-copy-image)))
                           (toko--context-button node)
                           (toko--format-button node)
                           (list :key 'toko-more :icon (toko--icon "ellipsis") :tip "More actions"
                                 :run #'toko-card-more)))))
      (if (> (length bar) 6)
          (cl-remove 'toko-copy-image bar :key (lambda (b) (plist-get b :key)))
        bar)))
   ((eq (rary-node-kind node) 'image)
    (append (take 1 buttons)
            (list (list :key 'toko-copy-image :icon (toko--icon "image") :tip "Copy image (W)"
                        :run (toko--on-card #'toko-copy-image)))
            (cdr buttons)))
   (t buttons)))

(add-hook 'rary-node-actions-filter-functions #'toko--bar-buttons)

(defun toko--pick (spec rows fn)
  "Show the panel SPEC with a choice list of ROWS, and call FN on a choice.
ROWS are rows of a choice item of `rary-show-panel'.  A click on a row,
or `RET' on the selected row, closes the panel and calls FN with the
value of the row.  SPEC has no :sections and no :buttons."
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

(defun toko--card-actions (node)
  "Return the actions of the card NODE for its More panel.
Each action is (KEY TITLE HINT RUN DISABLED): RUN is a function of the
node ID, HINT the key of the action or nil."
  (let ((card (toko--node-card node))
        (id (rary-node-id node)))
    (delq nil
          (list (list 'edit "Edit" "RET" #'rary-actions-edit)
                (list 'send "Send to agent..." "a" (toko--on-card #'toko-send-to-agent))
                (list 'later "Send later..." "A" (toko--on-card #'toko-send-later))
                (and (toko-agent-card-agent-tag card)
                     (list 'send-each "Send each..." "E" (toko--on-card #'toko-send-each)))
                (list 'copy-text "Copy text" "w" (toko--on-card #'toko-copy-text))
                (list 'copy-image "Copy image" "W" (toko--on-card #'toko-copy-image)
                      (not (toko-card-images node)))
                (list 'duplicate "Duplicate" "d" (toko--on-card #'rary-duplicate))
                (list 'color "Color..." "c" (toko--on-card #'rary-set-color))
                (list 'tags "Tags..." "t" (toko--on-card #'toko-set-tags))
                (let ((other (if (eq (rary-node-format node) 'markdown) 'org 'markdown)))
                  (list 'format (format "Format: %s" (toko--format-name other)) "F"
                        (lambda (id) (toko-set-format (list (rary-node id)) other))))
                (list 'history "History" "h" (toko--on-card #'toko-history))
                (and (toko-thread-row card)
                     (list 'thread "View thread" "v" (toko--on-card #'toko-thread)))
                (and (toko-agent-answer-p node)
                     (list 'reply "Reply" nil (lambda (id) (rary-select (list id)) (toko-agent-reply id))))
                (and (toko-agent-terminal-p node)
                     (list 'terminal "Open in terminal" nil (toko--on-card #'toko-agent-open-terminal)))
                (and (toko-agent-card-changes card)
                     (list 'changes "Review changes" nil (toko--on-card #'toko-review-changes)))
                (and (cdr (toko-stack-chain id))
                     (list 'collapse "Collapse chain" "K" #'toko-stack-collapse))
                (if (toko--archived-node-p node)
                    (list 'restore "Restore" "U" (toko--on-card #'toko-restore))
                  (list 'archive "Archive" "DEL" (toko--on-card #'toko-archive)))
                (list 'remove "Remove from board..." "S-DEL"
                      (toko--on-card #'toko-remove-from-board))))))

(defconst toko--more-icons
  '((edit . "edit") (send . "send") (later . "clock") (send-each . "send") (copy-text . "copy") (copy-image . "image")
    (duplicate . "duplicate") (color . "color") (tags . "tag") (history . "history")
    (thread . "thread") (reply . "reply") (terminal . "send") (changes . "view") (collapse . "layers") (restore . "restore")
    (archive . "archive") (remove . "delete"))
  "The icon name of each row of the More panel, by action key (see `toko--icon').
The row Format has the icon of the format that it gives.")

(defun toko-card-more (id)
  "Show the More panel of the card node ID, next to the card.
It lists all the actions of the card; a click on a row or `RET' runs it."
  (interactive (list (rary-node-id (toko--selected-card))))
  (let* ((node (rary-node id))
         (actions (toko--card-actions node)))
    (rary-select (list id))
    (toko--pick (list :title (truncate-string-to-width (or (rary-node-title node) "") 36 nil nil "...")
                      :icon (toko--icon "ellipsis") :anchor id :width 300)
                (mapcar (lambda (a)
                          (list :value (car a) :title (nth 1 a) :badge (nth 2 a) :disabled (nth 4 a)
                                :icon (toko--icon
                                       (if (eq (car a) 'format)
                                           ;; The icon of the format that the row gives.
                                           (if (eq (rary-node-format node) 'markdown) "format-org" "format-md")
                                         (alist-get (car a) toko--more-icons)))))
                        actions)
                (lambda (key) (funcall (nth 3 (assq key actions)) id)))))

;;; Archive

;; Archive is the delete of a board (DEL): the card leaves the board,
;; and its placement stays.  `toko-toggle-archived' (H) shows the
;; archived cards of a board, faded, and `toko-restore' (U) brings a
;; card back at its place.  `toko-remove-from-board' (S-<delete>) is
;; the old delete: the node and its placement go, the card stays in the
;; library.

(defun toko--show-archived-key (board)
  "Return the key in the table settings of the Show archived choice of BOARD."
  (format "show-archived:%d" board))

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
An archived card leaves the board, or fades when the board shows the
archived cards.  A card back from the archive shows again at its
placement.  These are model changes: bind `rary-inhibit-change-hooks'
and `rary-inhibit-undo' for a change of the view only."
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
On the boards but the current buffer it is a change of the view: no
undo step and no save.  `toko-stack--archive' and
`toko-stack--unarchive' call it, also in an undo and a redo."
  (dolist (buf (toko--boards))
    (unless (eq buf (current-buffer))
      (with-current-buffer buf
        (let ((rary-inhibit-change-hooks t)
              (rary-inhibit-undo t))
          (toko--archive-apply cards))
        (toko-ui-update-title))))
  (when toko--board
    (toko-ui-update-title)))

(defun toko--archive-toast (cards step)
  "Show the toast of the archive of CARDS, the undo STEP, with Undo."
  (let ((text (if (cdr cards) (format "%d cards archived" (length cards)) "Card archived"))
        ;; rary binds C-/ and C-_: `substitute-command-keys' gives C-_.
        (key "C-/"))
    (rary-show-toast text :action "Undo" :hint key :icon (expand-file-name "archive.svg" toko--icons)
                     :callback (lambda () (toko--undo-archive cards step)))))

(defun toko--undo-archive (cards step)
  "Bring CARDS back from the archive of the undo STEP, at their place.
When STEP is still the last undo step, undo it: a redo works then.
Else restore CARDS as a new undo step.  This is the Undo of the toast."
  (if (eq (rary-last-undo-step) step)
      (rary-undo)
    (toko-restore-cards cards)))

(defun toko--archive (nodes edges)
  "Archive the cards of NODES and delete EDGES, as one undo step.
NODES and EDGES are IDs.  A stack node archives its cards, and the
members of a group go with it.  Another node (a group, a frame, an
image) goes as with `rary-delete-selection'.  The cards leave the board
and keep their placements; on a board that shows the archived cards,
they fade.  An archived card does not change.  Show a toast with Undo.
Return the archived cards."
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
      (toko--archive-toast cards step))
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
  (toko-set-setting (toko--show-archived-key toko--board) (if toko--show-archived t :false))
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
A PNG file gives image/png.  An SVG file gives image/svg+xml, and also
image/png when `image-convert' can make it.  Another image gives
image/png from `image-convert', or nil when that fails."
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
Under X and pgtk, Emacs owns the clipboard: the string FILE carries the
data of each type as a text property (see `toko--image-convert').
Else, wl-copy or xclip take the data."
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
      (unless x
        (let* ((xy (rary--pointer-xy))
               (c (rary-pixel-to-world (if xy (car xy) (/ (rary--width) 2.0))
                                       (if xy (cdr xy) (/ (rary--height) 2.0)))))
          (setq x (car c) y (cdr c))))
      (let ((id (rary-undo-group
                  (let ((id (rary-add-node :title "Pasted image" :format toko-default-format)))
                    (dolist (file files)
                      (rary-image-insert-into-card id file))
                    (let ((n (rary-node id)))
                      (rary-move-node id (- x (/ (rary-node-w n) 2.0)) (- y (/ (rary-node-h n) 2.0))))
                    id))))
        (rary-select (list id))
        (rary--fade-in (list id))
        id)))))

;;; Find

(defun toko--card-choices (cards)
  "Return an alist (LABEL . ID) for the CARDS plists."
  (mapcar (lambda (c)
            (cons (format "%s  %s" (if (string-empty-p (plist-get c :title)) "(no title)"
                                     (plist-get c :title))
                          (propertize (plist-get c :tags) 'face 'shadow))
                  (plist-get c :id)))
          cards))

(defun toko-find (card)
  "Show CARD on the current board.  Interactively, read its title.
A card that a stack hides shows on the board of the stack: the board
centers on the stack, and the editor of the card opens."
  (interactive
   (let* ((choices (toko--card-choices (toko-search)))
          (label (completing-read "Card: " choices nil t)))
     (list (cdr (assoc label choices)))))
  (unless (toko--current-board)
    (toko))
  (with-current-buffer (if-let* ((board (toko-stack-hidden-board card)))
                           (toko-board-buffer board)
                         (toko--current-board))
    (unless (get-buffer-window (current-buffer))
      (pop-to-buffer-same-window (current-buffer)))
    (toko-place-card card)))

(autoload 'toko-library "toko-library" "Show the library of the cards." t)
(autoload 'toko-send-to-agent "toko-agent" "Send the selected card to an agent." t)
(autoload 'toko-capture "toko-capture" "Make a card from the region or a capture buffer." t)
(autoload 'toko-send-region "toko-capture" "Make a card from the region and send it to an agent." t)
(autoload 'toko-capture-org-target "toko-capture" "Go to a new buffer for an org-capture of a card.")
(autoload 'toko-thread "toko-thread" "Show the thread of a card as a chat." t)
(autoload 'toko-threads "toko-thread" "Show the list of the threads of the agents." t)
(autoload 'toko-history "toko-history" "Show the versions of a card: view, compare, restore." t)
(autoload 'toko-review-changes "toko-history" "Show the files that the run of an answer changed." t)
(autoload 'toko-agent-open-terminal "toko-agent" "Open the conversation of a card in a terminal." t)
(autoload 'toko-api "toko-api" "The entry point of the agents: add and link cards.")
(autoload 'toko-send-later "toko-queue" "Send the selected card to an agent at a later time." t)
(autoload 'toko-scheduled "toko-queue" "Show the list of the scheduled sends." t)
(autoload 'toko-runs "toko-queue" "Show the list of the running and the queued sends." t)
(autoload 'toko-scheduled-restore "toko-queue" "Start the timers of the scheduled sends.")
(autoload 'toko-tags "toko-tags" "Show the tags in a panel: order, color, style and favorite." t)
(autoload 'toko-legend "toko-tags" "Show the legend of the board: its tags with a style or a color." t)
(autoload 'toko-palette "toko-palette" "Show the command palette of the board." t)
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
(autoload 'toko-import "toko-import" "Import a JSON export of the Toko app." t)
(autoload 'toko-stack-collapse "toko-stack" "Collapse the chain of the selected card into a stack." t)
(autoload 'toko-tidy-chain "toko-agent" "Put the chain of the selected card in the column layout of the answers." t)
(autoload 'toko-tidy-board "toko-agent" "Tidy the board: put its conversations, groups and cards in rows." t)
(autoload 'toko-stack-expand "toko-stack" "Expand a stack: show its cards again." t)
(autoload 'toko-stack-hiding "toko-stack" "Return the stack of the current board that hides a card.")
(autoload 'toko-stack-hidden-board "toko-stack" "Return the board where a stack hides a card.")
(autoload 'toko-stack-reveal "toko-stack" "Show a stack and open the editor of one of its cards.")
(autoload 'toko-stack-hidden-cards "toko-stack" "Return the hidden cards and the names of their boards.")
(declare-function toko-stack--show-all "toko-stack" ())

(provide 'toko)
;;; toko.el ends here
