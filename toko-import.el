;;; toko-import.el --- Import a JSON export of the Toko app  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.  See the file LICENSE.

;;; Commentary:

;; `toko-import' reads a JSON export of the Toko desktop app ("Export
;; all data" or "Export board") and adds its boards and cards to the
;; database of toko.el.  The file does not change.  The table imports
;; keeps the Toko ID of each board and card, so a second import of the
;; same file makes no duplicates.

;;; Code:

(require 'toko)
(require 'toko-agent)
(require 'toko-capture)

(defvar rary-colors)
(defvar image-convert-to-format)
(declare-function image-convert "image-converter" (image &optional image-format))

(defconst toko-import--colors
  '(("gray" . "Gray") ("red" . "Red") ("orange" . "Orange") ("yellow" . "Yellow")
    ("green" . "Green") ("teal" . "Green") ("blue" . "Blue") ("purple" . "Purple"))
  "Alist from a Toko surface color to the nearest name in `rary-colors'.")

(defconst toko-import--default-height 120
  "Height of a card that has no height in Toko, before it fits its text.")

(defconst toko-import--max-height 200
  "Height at most of a card that has no height in Toko.
Toko shows such a card as its title and 3 lines of text, so the cards of
a Toko board are near each other.  A higher card would cover the next one.")

(defvar toko-import--counts nil "Alist (KEY . COUNT) of the current import.")
(defvar toko-import--files nil "Image files that the current import wrote.")

(defun toko-import--count (key &optional n)
  "Add N (default 1) to the count KEY of the current import."
  (cl-incf (alist-get key toko-import--counts 0) (or n 1)))

;;; The imports table

(defun toko-import--local (kind id)
  "Return the local ID of the Toko object ID of KIND, or nil."
  (caar (toko--select "SELECT local FROM imports WHERE source = 'toko' AND kind = ? AND id = ?"
                      (list kind id))))

(defun toko-import--map (kind id local)
  "Keep LOCAL as the local ID of the Toko object ID of KIND."
  (toko--exec "INSERT OR REPLACE INTO imports (source, kind, id, local) VALUES ('toko', ?, ?, ?)"
              (list kind id (format "%s" local))))

;;; Values

(defun toko-import--time (iso)
  "Return the ISO 8601 date ISO as a float time, or nil."
  (and (stringp iso) (float-time (date-to-time iso))))

(defun toko-import--markdown (md)
  "Return the Markdown MD of a Toko card as the user typed it.
The serializer of Toko writes &, < and > as entities and puts a
backslash before the punctuation.  Decode them outside the fenced code
blocks, as `markdownAsTyped' of Toko does."
  (let (fence)
    (mapconcat
     (lambda (line)
       (cond ((string-match-p "\\`[ \t]*```" line) (setq fence (not fence)) line)
             (fence line)
             (t (replace-regexp-in-string
                 "\\\\\\([][!\"#$%&'()*+,./:;<=>?@\\\\^_`{|}~-]\\)" "\\1"
                 (replace-regexp-in-string
                  "&\\(?:amp\\|lt\\|gt\\|quot\\|#39\\|nbsp\\);"
                  (lambda (e) (pcase e ("&amp;" "&") ("&lt;" "<") ("&gt;" ">") ("&quot;" "\"")
                                ("&#39;" "'") (_ " ")))
                  line t t)
                 t))))
     (split-string (or md "") "\n") "\n")))

(defun toko-import--without-title (text title)
  "Return TEXT without its first non-empty line when this line is TITLE.
A heading mark at the start of the line does not count.  Toko makes the
automatic title of a card from this line, so the card would show it twice."
  (if (and (string-match "\\`[ \t\n]*\\(?:#+[ \t]+\\)?\\(.*\\)\n*" text)
           (equal (string-trim (match-string 1 text)) (string-trim title)))
      (substring text (match-end 0))
    text))

(defun toko-import--tag (name)
  "Return the Toko tag NAME as a toko tag: lower case, other characters as \"-\"."
  (replace-regexp-in-string "[^[:alnum:]_@#%-]" "-" (downcase (string-trim name))))

(defun toko-import--color (name)
  "Return the rary color of the Toko surface color NAME, or nil."
  (cdr (assoc (cdr (assoc name toko-import--colors)) rary-colors)))

(defun toko-import--image (id url)
  "Write the image of the data URL URL in assets/ and return its link target.
ID is the Toko ID of the image: the file is assets/toko-ID.png (or
.svg).  An image that is not PNG or SVG becomes PNG with
`image-convert'.  Return nil when URL has no image data or when the
conversion fails."
  (when (and (stringp url) (string-match "\\`data:image/\\([a-z0-9.+-]+\\);base64," url))
    (let* ((type (match-string 1 url))
           (svg (equal type "svg+xml"))
           (name (format "assets/toko-%s.%s" id (if svg "svg" "png")))
           (file (expand-file-name name toko-directory)))
      (or (and (file-exists-p file) name)
          (condition-case nil
              (let ((data (base64-decode-string (substring url (match-end 0)))))
                (unless (or svg (equal type "png"))
                  (require 'image-converter)
                  (setq data (let ((image-convert-to-format "png"))
                               (image-convert data (intern (concat "image/" type))))))
                (make-directory (file-name-directory file) t)
                (let ((coding-system-for-write 'binary))
                  (write-region data nil file nil 'silent))
                (push file toko-import--files)
                name)
            (error nil))))))

;;; Reading

(defun toko-import--read (file)
  "Return the Toko export in FILE as an alist.
Signal a `user-error' when FILE is not a Toko export."
  (let ((data (condition-case nil
                  (with-temp-buffer
                    (insert-file-contents file)
                    (json-parse-buffer :object-type 'alist :array-type 'list
                                       :null-object nil :false-object nil))
                (error nil))))
    (unless (and (consp data) (consp (car data))
                 (member (alist-get 'app data) '("toko" "prompt-forger"))
                 (eql (alist-get 'version data) 1)
                 (listp (alist-get 'boards data)) (listp (alist-get 'cards data)))
      (user-error "The file is not a Toko export"))
    data))

(defun toko-import--group (rows key)
  "Return a hash table from the value of KEY to the ROWS with it, in order."
  (let ((table (make-hash-table :test #'equal)))
    (dolist (row rows)
      (push row (gethash (alist-get key row) table)))
    (maphash (lambda (k v) (puthash k (nreverse v) table)) table)
    table))

;;; Import

(defun toko-import--board (board)
  "Return the local board of the Toko BOARD; make it when necessary.
A board of the same name gets the name \"NAME (Toko)\", then \"NAME
\(Toko 2)\" and so on."
  (let* ((id (alist-get 'id board))
         (local (toko-import--local "board" id)))
    (if (and local (toko-board-name (string-to-number local)))
        (progn (toko-import--count 'boards-updated) (string-to-number local))
      (let* ((name (or (alist-get 'name board) "Board"))
             (try name)
             (n 1))
        (while (toko--select "SELECT 1 FROM boards WHERE name = ?" (list try))
          (setq try (if (= n 1) (format "%s (Toko)" name) (format "%s (Toko %d)" name n))
                n (1+ n)))
        (let ((new (toko-board-create try)))
          (toko-import--map "board" id new)
          (toko-import--count 'boards-made)
          new)))))

(defun toko-import--body (card images comments)
  "Return the Markdown body of the Toko CARD.
An automatic title of Toko leaves the body (see `toko-import--without-title').
IMAGES are its image rows: each one becomes an image link at the end.
COMMENTS are its comment rows: they go under a heading \"Comments\"."
  (let ((body (string-trim-right
               (funcall (if (alist-get 'titleIsAuto card) #'toko-import--without-title
                          (lambda (text _title) text))
                        (toko-import--markdown (alist-get 'bodyMd card))
                        (or (alist-get 'title card) ""))))
        (links (delq nil (mapcar (lambda (row)
                                   (if-let* ((name (toko-import--image (alist-get 'id row)
                                                                       (alist-get 'dataUrl row))))
                                       (format "![](%s)" name)
                                     (toko-import--count 'images-skipped)
                                     nil))
                                 images))))
    (string-join
     (delq nil (list (and (not (string-empty-p body)) body)
                     (and links (string-join links "\n"))
                     (and comments
                          (concat "## Comments\n\n"
                                  (mapconcat (lambda (c)
                                               (format "*%s*\n\n%s"
                                                       (format-time-string
                                                        "%F %R" (toko-import--time (alist-get 'createdAt c)))
                                                       (string-trim (toko-import--markdown
                                                                     (alist-get 'body c)))))
                                             comments "\n\n")))))
     "\n\n")))

(defun toko-import--card (card tags images comments revisions)
  "Add or update the local card of the Toko CARD and return its ID.
TAGS is its list of tag names, IMAGES, COMMENTS and REVISIONS its rows.
An existing card changes only when the Toko update time is newer than
its own; its old body goes to the history."
  (let* ((id (alist-get 'id card))
         (local (toko-import--local "card" id))
         (row (and local (toko-card local)))
         (updated (or (toko-import--time (alist-get 'updatedAt card)) (float-time)))
         (body (toko-import--body card images comments))
         (text (string-trim-right (toko-import--markdown (alist-get 'bodyMd card))))
         (fields (list :title (or (alist-get 'title card) "") :body body :format 'markdown
                       :tags tags :color (toko-import--color (alist-get 'color card))))
         (archived (if (or (equal (alist-get 'status card) "archived") (alist-get 'archivedAt card))
                       1 0)))
    (cond
     ((and row (<= updated (plist-get row :updated)))
      (toko-import--count 'cards-unchanged)
      local)
     (row
      (apply #'toko-card-update local :archived (= archived 1) fields)
      (toko--exec "UPDATE cards SET updated = ? WHERE id = ?" (list updated local))
      (toko-import--count 'cards-updated)
      local)
     (t
      (let ((new (apply #'toko-card-create fields))
            old prev)
        ;; The history keeps the old texts of Toko: not the current one, not twice in a row.
        (dolist (r revisions)
          (let ((b (string-trim-right (toko-import--markdown (alist-get 'bodyMd r)))))
            (unless (or (equal b text) (equal b prev))
              (push (cons b r) old))
            (setq prev b)))
        (setq old (nreverse old))
        (toko--exec "UPDATE cards SET created = ?, updated = ?, archived = ? WHERE id = ?"
                    (list (or (toko-import--time (alist-get 'createdAt card)) updated)
                          updated archived new))
        (dolist (r (last old toko--history-limit))
          (toko--exec "INSERT INTO history (card, body, saved) VALUES (?, ?, ?)"
                      (list new (car r) (or (toko-import--time (alist-get 'createdAt (cdr r)))
                                            updated)))
          (toko-import--count 'revisions))
        (toko-import--map "card" id new)
        (toko-import--count 'cards-new)
        new)))))

(defun toko-import--place (board node card x y w h z kind &optional title color data)
  "Add the placement NODE of CARD on BOARD when it is new.
X Y W H is its box, Z its z-order, KIND, TITLE, COLOR and DATA its
other columns.  Return non-nil when the placement is new."
  (> (toko--exec "INSERT OR IGNORE INTO placements (board, node, card, x, y, w, h, z, kind,
                    title, color, data) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
                 (list board node card x y w h z kind title color data))
     0))

(defun toko-import--node (board card)
  "Return the node of the local CARD on the local BOARD, or nil."
  (caar (toko--select "SELECT node FROM placements WHERE board = ? AND card = ?"
                      (list board card))))

(defun toko-import--edge (board id src dst label kind)
  "Add the edge ID from node SRC to node DST on BOARD when it is new.
No edge is added when SRC and DST already have an edge.  LABEL and
KIND are its columns.  Return non-nil when the edge is new."
  (and src dst
       (not (toko--select "SELECT 1 FROM edges WHERE board = ? AND (id = ?
                             OR (src = ? AND dst = ?) OR (src = ? AND dst = ?))"
                          (list board id src dst dst src)))
       (toko--exec "INSERT INTO edges (board, id, src, dst, label, kind) VALUES (?, ?, ?, ?, ?, ?)"
                   (list board id src dst (and label (not (string-empty-p label)) label) kind))
       t))

(defun toko-import--answer (card cards in-links out-links comments)
  "Return (QUESTION AGENT) when the Toko CARD is an agent answer, else nil.
A Herdr reply and a robot answer have the origin \"herdr\" or
\"robot\".  The question is the card of the board link to CARD, else
the source of a link \"derived_by_recipe\" that is not a robot recipe.
The agent comes from the comment \"Reply from AGENT\" of Toko, else
from the label of the board link.  CARDS is the hash table of the
Toko cards, IN-LINKS the board links to CARD, OUT-LINKS its card
links and COMMENTS its comments."
  (let ((origin (alist-get 'origin card)))
    (when (member origin '("herdr" "robot"))
      (let* ((link (car in-links))
             (question (or (alist-get 'fromCardId link)
                           (cl-loop for l in out-links
                                    for to = (gethash (alist-get 'toCardId l) cards)
                                    when (and to (equal (alist-get 'relation l) "derived_by_recipe")
                                              (not (equal (alist-get 'kind to) "recipe")))
                                    return (alist-get 'id to))))
             (label (alist-get 'label link))
             (agent (or (cl-loop for c in comments
                                 when (string-match "\\`Reply from \\([^ ]+\\)" (alist-get 'body c))
                                 return (match-string 1 (alist-get 'body c)))
                        (and label (not (member label '("" "reply"))) label)
                        origin)))
        (and question (list question agent))))))

(defun toko-import--refresh (boards fits)
  "Show the new state of the imported BOARDS (local IDs) in their buffers.
An open buffer reads its board again.  FITS is an alist (BOARD . NODES)
of the cards without a height: they get the height of their text, at
most `toko-import--max-height'."
  (dolist (board boards)
    (let* ((open (toko--board-buffer board))
           (nodes (alist-get board fits)))
      (when (or open nodes)
        (with-current-buffer (or open (toko-board-buffer board))
          (let ((rary-inhibit-change-hooks t)
                (rary-inhibit-undo t))
            (when open
              ;; ponytail: a reload drops the live nodes of agent runs on
              ;; this board; keep them if an import during a run matters.
              (rary-clear)
              (toko--load board))
            (dolist (node nodes)
              (when (rary-node node)
                (rary-node-fit-height node)
                (when (> (rary-node-h (rary-node node)) toko-import--max-height)
                  (rary-update-node node :h toko-import--max-height))
                (toko--exec "UPDATE placements SET h = ? WHERE board = ? AND node = ?"
                            (list (rary-node-h (rary-node node)) board node)))))
          (unless open
            ;; This buffer only measured the texts: it goes without a save.
            (remove-hook 'kill-buffer-hook #'toko--killed t)
            (setq toko--board nil)
            (kill-buffer)))))))

(defun toko-import-file (file)
  "Import the Toko export FILE into the database and return the result.
The import is one transaction: an error leaves the database as it was.
The result is a plist: :counts is an alist (KEY . COUNT), :boards a
list of (ID NAME) of the imported boards."
  (let* ((data (toko-import--read file))
         (toko-import--counts nil)
         (toko-import--files nil)
         (cards (make-hash-table :test #'equal))
         (tag-names (make-hash-table :test #'equal))
         (card-tags (toko-import--group (alist-get 'cardTags data) 'cardId))
         (comments (toko-import--group (alist-get 'comments data) 'cardId))
         (revisions (toko-import--group
                     (sort (copy-sequence (alist-get 'revisions data))
                           (lambda (a b) (string< (alist-get 'createdAt a) (alist-get 'createdAt b))))
                     'cardId))
         (images (toko-import--group (alist-get 'images data) 'cardId))
         (in-links (toko-import--group (alist-get 'boardLinks data) 'toCardId))
         (out-links (toko-import--group (alist-get 'links data) 'fromCardId))
         (frames (make-hash-table :test #'equal))
         (boards (make-hash-table :test #'equal))
         (locals (make-hash-table :test #'equal))
         (z (make-hash-table))
         fits)
    (dolist (c (alist-get 'cards data))
      (puthash (alist-get 'id c) c cards))
    (dolist (tag (alist-get 'tags data))
      (puthash (alist-get 'id tag) (toko-import--tag (alist-get 'name tag)) tag-names))
    ;; The open boards write their changes first: a reload must not lose them.
    (toko--flush-all)
    (condition-case err
        (toko--transaction
          (toko-import--tags (alist-get 'tags data))
          (dolist (b (alist-get 'boards data))
            (let ((local (toko-import--board b)))
              (puthash (alist-get 'id b) local boards)
              (puthash local (or (caar (toko--select "SELECT max(z) + 1 FROM placements
                                                        WHERE board = ?" (list local)))
                                 0)
                       z)))
          (cl-flet ((next-z (board) (prog1 (gethash board z) (cl-incf (gethash board z)))))
            (maphash
             (lambda (id card)
               (puthash id (toko-import--card
                            card
                            (delete-dups (delq nil (mapcar (lambda (ct) (gethash (alist-get 'tagId ct)
                                                                                tag-names))
                                                           (gethash id card-tags))))
                            (gethash id images) (gethash id comments) (gethash id revisions))
                        locals))
             cards)
            (dolist (f (alist-get 'frames data))
              (when-let* ((board (gethash (alist-get 'boardId f) boards)))
                (puthash (alist-get 'id f) f frames)
                (when (toko-import--place board (alist-get 'id f) nil (alist-get 'x f) (alist-get 'y f)
                                          (alist-get 'w f) (alist-get 'h f) (next-z board) "frame"
                                          (or (alist-get 'title f) "Group")
                                          (toko-import--color (alist-get 'color f))
                                          (json-serialize '(:group t)))
                  (toko-import--count 'groups))))
            (dolist (p (alist-get 'placements data))
              (let* ((board (gethash (alist-get 'boardId p) boards))
                     (card (gethash (alist-get 'cardId p) locals))
                     (frame (gethash (alist-get 'frameId p) frames))
                     (node (alist-get 'id p)))
                (when (and board card
                           (toko-import--place
                            board node card
                            (+ (alist-get 'x p) (if frame (alist-get 'x frame) 0))
                            (+ (alist-get 'y p) (if frame (alist-get 'y frame) 0))
                            (alist-get 'w p) (or (alist-get 'h p) toko-import--default-height)
                            (next-z board) "card" nil nil
                            (and frame (json-serialize (list :parent (alist-get 'id frame))))))
                  (toko-import--count 'placements)
                  (unless (alist-get 'h p)
                    (push node (alist-get board fits))))))
            (dolist (i (alist-get 'boardImages data))
              (let ((board (gethash (alist-get 'boardId i) boards))
                    (name (toko-import--image (alist-get 'id i) (alist-get 'dataUrl i))))
                (if (not (and board name))
                    (toko-import--count 'images-skipped)
                  (let ((card (or (when-let* ((c (toko-import--local "boardImage" (alist-get 'id i))))
                                    (and (toko-card c) c))
                                  (let ((new (toko-card-create :title "Image" :format 'markdown
                                                               :body (format "![](%s)" name))))
                                    (toko-import--map "boardImage" (alist-get 'id i) new)
                                    new))))
                    (when (toko-import--place board (alist-get 'id i) card (alist-get 'x i)
                                              (alist-get 'y i) (alist-get 'w i) (alist-get 'h i)
                                              (next-z board) "card")
                      (toko-import--count 'board-images)))))))
          (dolist (l (alist-get 'boardLinks data))
            (let ((board (gethash (alist-get 'boardId l) boards))
                  (from (gethash (alist-get 'fromCardId l) locals))
                  (to (gethash (alist-get 'toCardId l) locals)))
              (when (and board from to
                         (toko-import--edge board (alist-get 'id l) (toko-import--node board from)
                                            (toko-import--node board to) (alist-get 'label l) "arrow"))
                (toko-import--count 'edges))))
          (dolist (l (alist-get 'links data))
            (let ((from (gethash (alist-get 'fromCardId l) locals))
                  (to (gethash (alist-get 'toCardId l) locals)))
              (when (and from to)
                (dolist (board (delete-dups (hash-table-values boards)))
                  (when (toko-import--edge board (alist-get 'id l) (toko-import--node board from)
                                           (toko-import--node board to)
                                           (string-replace "_" " " (or (alist-get 'relation l) ""))
                                           "dashed")
                    (toko-import--count 'edges))))))
          (maphash
           (lambda (id card)
             (pcase (toko-import--answer card cards (gethash id in-links) (gethash id out-links)
                                         (gethash id comments))
               (`(,question ,agent)
                (when-let* ((q (gethash question locals))
                            (a (gethash id locals))
                            ((not (toko-thread-row a))))
                  (toko-thread-add q nil "question")
                  (toko-thread-add a q "answer" agent)
                  (toko-import--count 'threads)))))
           cards))
      (error
       (mapc #'delete-file toko-import--files)
       (signal (car err) (cdr err))))
    (dolist (key '(labels robots dockItems boardGroups savedHighlights))
      (when-let* ((n (length (alist-get key data))) ((> n 0)))
        (toko-import--count key n)))
    (toko-import--count 'comments (length (alist-get 'comments data)))
    (let ((ids (delete-dups (hash-table-values boards))))
      (toko-import--refresh ids fits)
      (run-hooks 'toko-cards-changed-hook)
      (list :counts toko-import--counts
            :boards (mapcar (lambda (id) (list id (toko-board-name id))) ids)))))

;;; Tags

(defun toko-import--tags (tags)
  "Add the Toko TAGS (alists) to the table tags, in their Toko order.
A tag that exists keeps its color and its style when they are set;
else it gets the Toko values.  A Toko favorite becomes a favorite."
  (dolist (tag (sort (copy-sequence tags)
                     (lambda (a b) (< (or (alist-get 'position a) 0) (or (alist-get 'position b) 0)))))
    (let* ((name (toko-import--tag (alist-get 'name tag)))
           (color (car (assoc (alist-get 'color tag) toko-tag-palette)))
           (style (toko--style-json (toko-style-from-alist (alist-get 'style tag)))))
      (toko--tag-ensure (list name))
      (toko--exec "UPDATE tags SET color = coalesce(color, ?), style = coalesce(style, ?),
                     favorite = max(favorite, ?) WHERE name = ?"
                  (list color style (if (alist-get 'favorite tag) 1 0) name))))
  (toko--tags-changed))

;;; Command

(defconst toko-import--labels
  '((boards-made . "Boards made") (boards-updated . "Boards updated")
    (cards-new . "New cards") (cards-updated . "Updated cards")
    (cards-unchanged . "Unchanged cards") (placements . "Placements") (groups . "Groups")
    (edges . "Edges") (revisions . "Old texts in the history")
    (board-images . "Board images (as image cards)") (threads . "Agent answers in threads")
    (comments . "Comments (at the end of the card text)"))
  "Labels of the counts of an import, in the order of the summary.")

(defconst toko-import--skip-labels
  '((images-skipped . "Images without image data") (labels . "Labels") (robots . "Robots")
    (dockItems . "Dock items") (boardGroups . "Board groups") (savedHighlights . "Saved highlights"))
  "Labels of the skipped parts of an import.")

(defun toko-import--open (button)
  "Open the board of BUTTON."
  (toko-open-board (button-get button 'toko-board)))

(define-derived-mode toko-import-mode special-mode "Toko import"
  "Major mode of the summary of an import.
Click a board name, or press \\`RET' on it, to open the board."
  (setq header-line-format
        (concat " " (toko-capture--button "Quit q" #'quit-window "Close the summary"))))

(defun toko-import--summary (file result)
  "Show the RESULT of the import of FILE in the buffer *toko import*."
  (with-current-buffer (get-buffer-create "*toko import*")
    (let ((inhibit-read-only t)
          (counts (plist-get result :counts)))
      (erase-buffer)
      (toko-import-mode)
      (insert (format "Import of %s\n\n" (abbreviate-file-name file)))
      (pcase-dolist (`(,key . ,label) toko-import--labels)
        (insert (format "%-40s %6d\n" label (alist-get key counts 0))))
      (insert "\nSkipped:\n")
      (pcase-dolist (`(,key . ,label) toko-import--skip-labels)
        (insert (format "%-40s %6d\n" label (alist-get key counts 0))))
      (insert "\nBoards (click to open):\n")
      (pcase-dolist (`(,id ,name) (plist-get result :boards))
        (insert "  ")
        (insert-text-button name 'action #'toko-import--open 'toko-board id
                            'help-echo "Open this board")
        (insert "\n"))
      (goto-char (point-min))
      (pop-to-buffer (current-buffer)))))

;;;###autoload
(defun toko-import (file)
  "Import the Toko export FILE: its boards and cards go to toko.
FILE is a file of \"Export all data\" or \"Export board\" of the Toko
app.  The file does not change.  A second import of the same file
makes no duplicates: a card changes only when it is newer in FILE.
Show a summary in the buffer *toko import*."
  (interactive
   (list (read-file-name "Toko export: " "~/Documents/" nil t nil
                         (lambda (f) (or (file-directory-p f) (string-suffix-p ".json" f))))))
  (let ((result (toko-import-file file)))
    (when (called-interactively-p 'any)
      (toko-import--summary file result))
    result))

(provide 'toko-import)
;;; toko-import.el ends here
