;;; toko-test.el --- Tests of toko  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  Each test uses a new temporary
;; directory for `toko-directory', so a new database.

;;; Code:

(require 'ert)
(require 'ert-x)
(require 'toko)
(require 'toko-library)
(require 'toko-agent)
(declare-function toko-ui--send-spec "toko-ui" ())
(defvar toko-tasks--items)
(defvar toko-herdr-program)
(defvar toko-herdr-agent--list)

(defconst toko-test--fake-agent
  (expand-file-name "../scripts/fake-agent.sh"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "The fake agent script.")

(defmacro toko-test--with-db (&rest body)
  "Run BODY with a new database in a temporary directory.
Kill the board buffers and delete the directory at the end."
  (declare (indent 0) (debug t))
  `(let* ((dir (make-temp-file "toko-test-" t))
          (toko-directory (file-name-as-directory dir))
          (toko--db nil)
          (toko--db-file nil)
          (toko-default-format toko-default-format)
          (toko-appearance toko-appearance)
          ;; The database sets the place of the editors.
          (rary-text--edit-place nil)
          ;; Out of a command: `ert-simulate-keys' of an earlier test
          ;; leaves `exit-minibuffer', and a new card of a command
          ;; opens its editor.
          (this-command nil)
          ;; No Emacs server for the runs of the tests: see toko-api-test.el.
          (toko-agent-board-access nil)
          ;; The inbox of toko-queue.el: no item of an earlier test.
          (toko-tasks--items nil)
          ;; Not the hc of this computer: see test/fake-hc.
          (toko-herdr-program "toko-test-no-hc")
          (toko-herdr-agent--list nil))
     (unwind-protect
         (progn ,@body)
       (dolist (b (toko--boards))
         (let ((kill-buffer-query-functions nil))
           (kill-buffer b)))
       (toko-close)
       (delete-directory dir t))))

(defun toko-test--open (name)
  "Make the board NAME, open it with a 1000 x 800 canvas and return its buffer."
  (let ((buf (toko-open-board (toko-board-create name))))
    (with-current-buffer buf
      (setf (plist-get (cdr rary--canvas) :data-width) 1000
            (plist-get (cdr rary--canvas) :data-height) 800))
    buf))

(defun toko-test--wait (pred &optional seconds)
  "Wait until PRED returns non-nil, at most SECONDS (default 10).
PRED runs in the current buffer.  The wait runs in another buffer, as
in a real session: a process callback must not need the board buffer."
  (let ((end (+ (float-time) (or seconds 10)))
        (buf (current-buffer)))
    (while (and (not (with-current-buffer buf (funcall pred))) (< (float-time) end))
      (with-temp-buffer
        (accept-process-output nil 0.05)))
    (with-current-buffer buf (funcall pred))))

;;; Store

(ert-deftest toko-test-schema ()
  "A new database has the last schema version and all tables."
  (toko-test--with-db
    (let ((db (toko-db)))
      (should (= (caar (sqlite-select db "PRAGMA user_version")) (length toko--migrations)))
      (dolist (table '("cards" "cards_fts" "history" "boards" "placements" "edges"
                       "agent_sessions" "threads" "scheduled" "imports" "tags"
                       "stacks" "stack_members" "placements_stack_ad" "settings" "agents"))
        (should (sqlite-select db "SELECT name FROM sqlite_master WHERE name = ?" (list table))))
      ;; A second open runs no step again.
      (toko-card-create :title "Kept")
      (toko-close)
      (should (equal (caar (toko--select "SELECT title FROM cards")) "Kept")))))

(ert-deftest toko-test-newer-database ()
  "A database of a newer version is refused and does not change."
  (toko-test--with-db
    (toko-db)
    (toko--exec "PRAGMA user_version = 99")
    (toko-close)
    (should-error (toko-db))
    (let ((db (sqlite-open (expand-file-name "toko.db" toko-directory))))
      (should (= (caar (sqlite-select db "PRAGMA user_version")) 99))
      (sqlite-close db))))

(ert-deftest toko-test-card-crud-history ()
  "Cards: create, read, update, and the history of the body."
  (toko-test--with-db
    (let ((id (toko-card-create :title "Plan" :body "one" :tags '("a" "b") :color #xdbeafe)))
      (let ((c (toko-card id)))
        (should (equal (plist-get c :title) "Plan"))
        (should (equal (plist-get c :body) "one"))
        (should (equal (plist-get c :tags) ":a:b:"))
        (should (eq (plist-get c :format) 'org))
        (should (eql (plist-get c :color) #xdbeafe))
        (should-not (plist-get c :archived)))
      (should (toko-card-update id :body "two"))
      (should (toko-card-update id :body "three" :title "Plan 2"))
      ;; The same values change nothing and add no history.
      (should-not (toko-card-update id :body "three" :title "Plan 2"))
      (should (equal (mapcar #'car (toko-card-history id)) '("two" "one")))
      (should (equal (plist-get (toko-card id) :title) "Plan 2"))
      (dotimes (i 60)
        (toko-card-update id :body (format "v%d" i)))
      (should (= (length (toko-card-history id)) 50))
      (should (equal (car (car (toko-card-history id))) "v58"))
      (toko-card-update id :archived t :tags '("c"))
      (should (plist-get (toko-card id) :archived))
      (should (equal (plist-get (toko-card id) :tags) ":c:")))))

(ert-deftest toko-test-search ()
  "Full text search with prefixes, tags, snippets and archived cards."
  (toko-test--with-db
    (let ((parser (toko-card-create :title "Refactor the parser" :body "Split the functions."
                                      :tags '("prompt" "code")))
          (_release (toko-card-create :title "Release" :body "Tag the commit." :tags '("todo")))
          (old (toko-card-create :title "Old parser notes" :body "parsing")))
      (toko-card-update old :archived t)
      (should (equal (mapcar (lambda (c) (plist-get c :id)) (toko-search "pars")) (list parser)))
      (should (= (length (toko-search "pars" :archived t)) 2))
      ;; Two words: both must match.
      (should (equal (mapcar (lambda (c) (plist-get c :id)) (toko-search "refac fun")) (list parser)))
      (should-not (toko-search "refac commit"))
      ;; The tags are in the index too.
      (should (equal (mapcar (lambda (c) (plist-get c :id)) (toko-search "pro")) (list parser)))
      (should (equal (mapcar (lambda (c) (plist-get c :title)) (toko-search nil :tag "todo"))
                     '("Release")))
      (should-not (toko-search nil :tag "prom"))
      (should (string-match-p "\1Split\2" (plist-get (car (toko-search "spl")) :snippet)))
      ;; The last updated card comes first.
      (toko-card-update parser :body "Split the functions again.")
      (should (equal (plist-get (car (toko-search "")) :id) parser)))))

(ert-deftest toko-test-injection ()
  "Quotes, SQL text and FTS5 operators in a search are only words."
  (toko-test--with-db
    (toko-card-create :title "It's a \"quoted\" title" :body "x'); DROP TABLE cards; --")
    (dolist (q '("'; DROP TABLE cards; --" "\" OR 1=1 --" "a OR b" "NEAR(a b)" "title:x" "*"
                 "(" "\"" "-x" "a AND" "^" "drop table"))
      (should (listp (toko-search q)))
      (should (listp (toko-search q :tag "x' OR '1'='1"))))
    (should (= (length (toko-search "drop table")) 1))
    (should (= (length (toko-search "quoted")) 1))
    (should (= (caar (toko--select "SELECT count(*) FROM cards")) 1))
    (should (equal (plist-get (car (toko-search "it")) :title) "It's a \"quoted\" title"))))

;;; Backups

(ert-deftest toko-test-backup ()
  "The first open of a day makes a backup; old backups go; 0 makes none."
  (toko-test--with-db
    (let* ((dir (expand-file-name "backups" toko-directory))
           (today (expand-file-name (format-time-string "toko-%F.db") dir))
           (read (lambda (file) (with-temp-buffer (insert-file-contents file) (buffer-string)))))
      (toko-card-create :title "Kept")
      (should (file-exists-p today))
      ;; A second open of the same day makes no new copy.
      (toko-close)
      (with-temp-file today (insert "old"))
      (toko-db)
      (should (equal (funcall read today) "old"))
      ;; Back up now replaces the backup of today.
      (toko-backup-now)
      (let ((db (sqlite-open today)))
        (should (equal (caar (sqlite-select db "SELECT title FROM cards")) "Kept"))
        (sqlite-close db))
      ;; The new backup keeps the newest files of the count; other files stay.
      (toko-close)
      (delete-file today)
      (dotimes (i 9)
        (with-temp-file (expand-file-name (format "toko-2020-01-%02d.db" (1+ i)) dir)))
      (with-temp-file (expand-file-name "notes.db" dir))
      (let ((toko-backup-count 3))
        (toko-db))
      (should (equal (directory-files dir nil "\\.db\\'")
                     (list "notes.db" "toko-2020-01-08.db" "toko-2020-01-09.db"
                           (file-name-nondirectory today))))
      ;; The hourly check makes the backup of a new day.
      (delete-file today)
      (should toko--backup-timer)
      (let ((toko-directory "/nonexistent/"))
        (toko--backup-daily))
      (should (file-exists-p today))
      ;; 0 makes no backup.
      (toko-close)
      (delete-directory dir t)
      (let ((toko-backup-count 0))
        (toko-db))
      (should-not (file-exists-p dir))
      ;; A failure gives a message, and the database opens.
      (toko-close)
      (with-temp-file dir)
      (let (messages)
        (cl-letf (((symbol-function 'message)
                   (lambda (format &rest args) (push (apply #'format-message format args) messages))))
          (should (toko-db)))
        (should (cl-find "toko: backup failed: " messages :test #'string-prefix-p)))
      (should (equal (caar (toko--select "SELECT title FROM cards")) "Kept"))
      (should (equal (directory-files toko-directory nil "\\`[^.]")
                     '("backups" "toko.db"))))))

;;; Boards

(ert-deftest toko-test-new-node-makes-card ()
  "A new node on a board is a new card; its text saves to the card."
  (toko-test--with-db
    (with-current-buffer (toko-test--open "Inbox")
      (let ((id (rary-new-node 100 100)))
        (rary-update-node id :text "Hello" :title "Greeting")
        (toko-flush)
        (let* ((card (toko--node-card (rary-node id)))
               (row (toko-card card)))
          (should card)
          (should (equal (plist-get row :body) "Hello"))
          (should (equal (plist-get row :title) "Greeting"))
          (should (equal (toko-card-boards card) (list toko--board)))
          (should-not (toko-card-history card)))))))

(ert-deftest toko-test-two-boards ()
  "One card on two boards: an edit on one board shows on the other."
  (toko-test--with-db
    (let* ((card (toko-card-create :title "Shared" :body "v1" :tags '("x")))
           (a (toko-test--open "A"))
           (b (toko-test--open "B"))
           (na (with-current-buffer a (toko-place-card card)))
           (nb (with-current-buffer b (toko-place-card card))))
      (with-current-buffer a (toko-flush))
      (with-current-buffer b (toko-flush))
      (should (= (length (toko-card-boards card)) 2))
      ;; The same card again on the same board shows the node.
      (with-current-buffer a
        (should (equal (toko-place-card card) na))
        (rary-update-node na :text "v2")
        (toko-flush))
      (should (equal (plist-get (toko-card card) :body) "v2"))
      (with-current-buffer b
        (should (equal (rary-node-text (rary-node nb)) "v2"))
        ;; The tags show on the card.
        (should (string-match-p "#x" (toko--format (rary-node nb)))))
      ;; Tags change everywhere.
      (with-current-buffer a
        (toko-set-tags (rary-node na) '("y" "z")))
      (with-current-buffer b
        (should (equal (plist-get (rary-node-data (rary-node nb)) :tags) ":y:z:"))))))

(ert-deftest toko-test-duplicate-copies-card ()
  "A duplicate on the same board makes a copy of the card."
  (toko-test--with-db
    (let ((card (toko-card-create :title "One" :body "text" :tags '("t"))))
      (with-current-buffer (toko-test--open "A")
        (let ((n (toko-place-card card)))
          (toko-flush)
          (rary-select (list n))
          (rary-duplicate)
          (toko-flush)
          (let ((cards (mapcar #'toko--node-card (rary-nodes))))
            (should (= (length (delete-dups (copy-sequence cards))) 2))
            (should (member card cards))
            (let ((copy (toko-card (car (remove card cards)))))
              (should (equal (plist-get copy :body) "text"))
              (should (equal (plist-get copy :tags) ":t:")))))))))

(ert-deftest toko-test-edges-groups-reload ()
  "Positions, edges, groups, colors and the appearance come back after a reload."
  (toko-test--with-db
    (let (board)
      (with-current-buffer (toko-test--open "A")
        (setq board toko--board)
        (let ((a (rary-new-node 100 100))
              (b (rary-new-node 500 100)))
          (rary-move-node a 10 20)
          (rary-update-node b :w 300 :h 140 :color #xdcfce7)
          (rary-add-edge a b :id "e1" :label "next" :kind 'step :color #x2563eb)
          (rary-group (list a b) "Pair")
          (rary-set-appearance 'dark)
          (rary-set-background :pattern 'grid)
          (toko-flush)
          (kill-buffer)))
      (with-current-buffer (toko-open-board board)
        (let* ((frame (cl-find 'frame (rary-nodes) :key #'rary-node-kind))
               (cards (cl-remove 'frame (rary-nodes) :key #'rary-node-kind))
               (a (cl-find 10 cards :key #'rary-node-x :test #'=))
               (b (cl-find 300 cards :key #'rary-node-w :test #'=))
               (e (rary-edge "e1")))
          (should frame)
          (should (equal (rary-node-title frame) "Pair"))
          (should (rary-group-p frame))
          (should (= (length cards) 2))
          (should (= (rary-node-y a) 20))
          (should (= (rary-node-h b) 140))
          (should (eql (rary-node-color b) #xdcfce7))
          (dolist (n cards)
            (should (equal (rary-group-parent n) (rary-node-id frame))))
          ;; The frame is below its members.
          (should (eq (car (rary-nodes)) frame))
          (should e)
          (should (equal (rary-edge-label e) "next"))
          (should (eq (rary-edge-kind e) 'step))
          (should (eql (rary-edge-color e) #x2563eb))
          (should (equal (rary-edge-from e) (rary-node-id a)))
          ;; The dark appearance of rary is the state of all of toko.
          (should (eq toko-appearance 'dark))
          (should (eq (rary-appearance) 'auto))
          (should (rary-dark-p))
          (should (eq (plist-get (rary-background) :pattern) 'grid)))))))

(ert-deftest toko-test-delete-placement-keeps-card ()
  "A delete on the board removes the placement; the card stays.
An empty new card goes with its last placement."
  (toko-test--with-db
    (let ((card (toko-card-create :title "Keep" :body "text")))
      (with-current-buffer (toko-test--open "A")
        (let ((n (toko-place-card card))
              (empty (rary-new-node 0 0)))
          (toko-flush)
          (let ((empty-card (toko--node-card (rary-node empty))))
            (should (toko-card empty-card))
            (rary-delete-nodes (list n empty))
            (toko-flush)
            (should (toko-card card))
            (should-not (toko-card-boards card))
            (should-not (toko-card empty-card))
            ;; Undo brings the card and its placement back.
            (rary-undo)
            (toko-flush)
            (should (toko-card empty-card))
            (should (= (length (toko-card-boards card)) 1))))))))

(ert-deftest toko-test-debounce-one-transaction ()
  "Many changes start one timer, and the flush is one transaction."
  (toko-test--with-db
    (with-current-buffer (toko-test--open "A")
      (let ((ids (cl-loop for i below 5 collect (rary-new-node (* i 300) 0)))
            (commits 0))
        (dolist (id ids)
          (rary-move-node id 5 5)
          (rary-update-node id :text "changed"))
        (should (timerp toko--timer))
        (should (= (length (cl-remove-if-not
                            (lambda (tm) (eq (timer--function tm) #'toko--flush-buffer))
                            timer-list))
                   1))
        (cl-letf* ((orig (symbol-function 'sqlite-commit))
                   ((symbol-function 'sqlite-commit)
                    (lambda (db) (cl-incf commits) (funcall orig db))))
          (toko-flush))
        (should (= commits 1))
        (should-not toko--timer)
        (should (= (caar (toko--select "SELECT count(*) FROM placements")) 5))
        (should (= (caar (toko--select "SELECT count(*) FROM cards WHERE body = 'changed'")) 5))))))

(defun toko-test--library-rows ()
  "Return the rows of the library panel that shows, or nil."
  (cl-loop for sec in (plist-get (rary-panel) :sections)
           thereis (plist-get (cl-find 'card (plist-get sec :items) :key (lambda (i) (plist-get i :key)))
                              :rows)))

(defun toko-test--library-button (key)
  "Return the label of the button KEY of the panel that shows."
  (plist-get (cl-find key (plist-get (rary-panel) :buttons) :key (lambda (b) (plist-get b :key)))
             :label))

(ert-deftest toko-test-library ()
  "The library panel searches the cards, filters them, places and archives a card."
  (toko-test--with-db
    (let* ((alpha (toko-card-create :title "Alpha" :body "first" :tags '("one")))
           (beta (toko-card-create :title "Beta" :body "second" :tags '("two")))
           (board (toko-test--open "A"))
           (rary-animate nil)
           (titles (lambda () (mapcar (lambda (r) (plist-get r :title)) (toko-test--library-rows)))))
      (toko-card-update beta :body "second text")
      (with-current-buffer board
        (should (eq (toko-library) board))
        (should (equal (plist-get (rary-panel) :title) "Library"))
        ;; The last updated first, with the tags, the excerpt and the date.
        (should (equal (funcall titles) '("Beta" "Alpha")))
        (should (equal (plist-get (cadr (toko-test--library-rows)) :detail) "Org · #one · first"))
        (should (plist-get (car (toko-test--library-rows)) :badge))
        (should (equal (toko-test--library-button 'place) "Place"))
        ;; The search: the excerpt has the match.
        (rary-panel--set 'search "sec")
        (should (equal (funcall titles) '("Beta")))
        (should (equal (plist-get (car (toko-test--library-rows)) :detail) "Org · #two · second text"))
        (rary-panel--set 'search "nothing")
        (should-not (toko-test--library-rows))
        (rary-panel--set 'search "")
        ;; The tag filter, and All tags.
        (toko-library-filter-tag "one")
        (should (equal (funcall titles) '("Alpha")))
        (rary-panel--set 'tag 'all)
        (should (equal (funcall titles) '("Beta" "Alpha")))
        ;; Place puts the selected card on the board; then it is Show.
        (rary-panel--set 'card alpha)
        (rary-panel--press 'place)
        (should-not (rary-panel))
        (should (toko--card-node alpha))
        (toko-library)
        (rary-panel--set 'card alpha)
        (should (equal (toko-test--library-button 'place) "Show"))
        ;; A click on a row places its card; the keys only select.
        (rary-panel--set 'card beta)
        (should (rary-panel))
        (rary-panel--set 'card alpha)
        (let ((last-input-event (list 'mouse-1 (posn-at-point))))
          (rary-panel--set 'card beta))
        (should-not (rary-panel))
        (should (toko--card-node beta))
        ;; Archive keeps the panel; the archived card shows with the switch.
        (toko-library)
        (rary-panel--set 'card alpha)
        (rary-panel--press 'archive)
        (should (plist-get (toko-card alpha) :archived))
        (should-not (toko--card-node alpha))
        (should (equal (funcall titles) '("Beta")))
        (rary-panel--set 'archived t)
        (should (equal (funcall titles) '("Alpha" "Beta")))
        (should (string-prefix-p "Archived · " (plist-get (car (toko-test--library-rows)) :detail)))
        (rary-panel--set 'card alpha)
        (should (equal (toko-test--library-button 'archive) "Restore"))
        (rary-panel--press 'archive)
        (should-not (plist-get (toko-card alpha) :archived))
        (should (toko--card-node alpha))
        (rary-panel-cancel)
        (should-not (rary-panel))))))

(ert-deftest toko-test-library-parse ()
  "The search text gives the words, the tags, the board, the dates and a hint."
  (toko-test--with-db
    (let ((main (toko-board-create "Main"))
          (main-board (toko-board-create "Main board"))
          (work (toko-board-create "Work"))
          (nov (float-time (encode-time '(0 0 0 1 11 2026 nil -1 nil)))))
      (should (equal (toko-library--parse "fix TAG:code parser Tag:\"to do\"")
                     '(:text "fix parser" :tags ("code" "to do") :board nil :after nil :before nil :hint nil)))
      ;; The exact name first, else a prefix, without case.
      (should (eql (plist-get (toko-library--parse "board:main") :board) main))
      (should (eql (plist-get (toko-library--parse "BOARD:\"main BO\"") :board) main-board))
      (should (eql (plist-get (toko-library--parse "board:wo") :board) work))
      (should (equal (plist-get (toko-library--parse "board:\"No such\"") :hint) "No board named No such"))
      (should (equal (toko-library--parse "after:2026-11-01 Before:2026-11-01")
                     (list :text "" :tags nil :board nil :after nov :before nov :hint nil)))
      (dolist (bad '("after:2026-02-30" "before:soon" "after:2026-11-1"))
        (should (string-prefix-p "Bad date " (plist-get (toko-library--parse bad) :hint))))
      ;; A key with no value does nothing; other keys are words.
      (should (equal (plist-get (toko-library--parse "tag: x title:y \"a b\"") :text) "x title:y \"a b\""))
      (should-not (plist-get (toko-library--parse "tag: board:\"") :hint)))))

(ert-deftest toko-test-library-filters ()
  "The filters of the search text choose the rows of the library panel."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (old (toko-card-create :title "Old plan" :tags '("plan")))
           (new (toko-card-create :title "New plan" :tags '("plan" "code")))
           (other (toko-card-create :title "Notes" :tags '("code")))
           (work (toko-board-create "Work board"))
           (board (toko-test--open "A"))
           (titles (lambda () (mapcar (lambda (r) (plist-get r :title)) (toko-test--library-rows))))
           (texts (lambda () (cl-loop for sec in (plist-get (rary-panel) :sections)
                                      append (cl-loop for i in (plist-get sec :items)
                                                      when (eq (plist-get i :type) 'text)
                                                      collect (plist-get i :text))))))
      (cl-loop for (card time) in (list (list old (float-time (encode-time '(0 0 12 15 10 2026 nil -1 nil))))
                                        (list new (float-time (encode-time '(0 0 12 15 11 2026 nil -1 nil))))
                                        (list other (float-time (encode-time '(0 0 12 1 12 2026 nil -1 nil)))))
               do (toko--exec "UPDATE cards SET updated = ? WHERE id = ?" (list time card)))
      (dolist (card (list old new))
        (toko--exec "INSERT INTO placements (board, node, card) VALUES (?, ?, ?)" (list work card card)))
      (with-current-buffer board
        (toko-library)
        ;; The hint of the filters shows while the field is empty.
        (should (member "Filters: tag:  board:  after:2026-11-01  before:" (funcall texts)))
        (rary-panel--set 'search "tag:plan")
        (should (equal (funcall titles) '("New plan" "Old plan")))
        (should-not (cl-find "Filters: " (funcall texts) :test #'string-prefix-p))
        (rary-panel--set 'search "tag:plan tag:code")
        (should (equal (funcall titles) '("New plan")))
        (rary-panel--set 'search "board:\"work board\"")
        (should (equal (funcall titles) '("New plan" "Old plan")))
        (rary-panel--set 'search "board:work old")
        (should (equal (funcall titles) '("Old plan")))
        (rary-panel--set 'search "after:2026-11-01")
        (should (equal (funcall titles) '("Notes" "New plan")))
        (rary-panel--set 'search "before:2026-11-15 after:2026-10-01")
        (should (equal (funcall titles) '("Old plan")))
        (rary-panel--set 'search "board:nowhere")
        (should-not (toko-test--library-rows))
        (should (member "No board named nowhere" (funcall texts)))
        (rary-panel--set 'search "before:2026-13-01")
        (should (member "Bad date 2026-13-01: use YYYY-MM-DD" (funcall texts)))
        ;; The tag chips and tag: of the text together.
        (rary-panel--set 'search "")
        (toko-library-filter-tag "code")
        (should (equal (funcall titles) '("Notes" "New plan")))
        (rary-panel--set 'search "tag:plan")
        (should (equal (funcall titles) '("New plan")))))))

(ert-deftest toko-test-library-speed ()
  "The library panel with 500 cards: a search shows its rows fast."
  (toko-test--with-db
    (dotimes (i 500)
      (toko-card-create :title (format "Card %d" i) :body (format "Body of card %d with some words" i)
                        :tags (list (format "tag%d" (% i 7)))))
    (with-current-buffer (toko-test--open "A")
      (let ((rary-animate nil)
            (start (float-time)))
        (toko-library)
        (should (= (length (toko-test--library-rows)) 500))
        (dolist (text '("c" "ca" "car" "card" "card 4" "card 42"))
          (rary-panel--set 'search text))
        (should (= (length (toko-test--library-rows)) 11))
        (let ((time (/ (- (float-time) start) 7)))
          (message "library: %.0f ms per update with 500 cards" (* 1000 time))
          ;; ponytail: a loose bound for a slow CI machine; the report has the real time.
          (should (< time 0.5)))))))

;;; The column of the answers

(defun toko-test--answer-node (node)
  "Return the node of the first answer of the card of NODE, or nil."
  (cl-loop for c in (toko-thread-children (toko--node-card (rary-node node)))
           when (equal (plist-get (toko-thread-row c) :role) "answer")
           return (toko--card-node c)))

(defun toko-test--box (id)
  "Return (X Y RIGHT BOTTOM) of node ID."
  (let ((n (rary-node id)))
    (list (rary-node-x n) (rary-node-y n)
          (+ (rary-node-x n) (rary-node-w n)) (+ (rary-node-y n) (rary-node-h n)))))

(defun toko-test--overlap-p (a b)
  "Return non-nil when the nodes A and B overlap."
  (pcase-let ((`(,ax ,ay ,ar ,ab) (toko-test--box a))
              (`(,bx ,by ,br ,bb) (toko-test--box b)))
    (and (< ax br) (< bx ar) (< ay bb) (< by ab))))

(ert-deftest toko-test-answer-column ()
  "The first answer goes at the right of its question; the next one under the reply, past a node."
  (toko-test--with-db
    (pcase-let* ((`(,buf ,q) (toko-test--agent-board))
                 (toko-agents `(("fake" :kind plain :program ,toko-test--fake-agent)))
                 (toko-agent--confirmed nil)
                 (rary-animate nil))
      (with-current-buffer buf
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
          (pcase-let* ((`(,qx ,qy ,qr ,_) (toko-test--box q))
                       (live (toko-send-to-agent (rary-node q) "fake")))
            ;; The live node and then the answer: at the right, at the same top.
            (should (equal (butlast (toko-test--box live) 2) (list (+ qr 120) qy)))
            (should (toko-test--wait (lambda () (toko-test--answer-node q))))
            (let* ((a1 (rary-node-id (toko-test--answer-node q)))
                   (r1 (toko-agent-follow-up a1 (toko--node-card (rary-node a1)) "Next" "Which first?"))
                   (blocker (toko-place-card (toko-card-create :title "In the way"))))
              (should (equal (butlast (toko-test--box a1) 2) (list (+ qr 120) qy)))
              (should (< qx (+ qr 120)))
              ;; The reply goes under the answer, in its column.
              (should (equal (butlast (toko-test--box r1) 2)
                             (list (+ qr 120) (+ (nth 3 (toko-test--box a1)) 60))))
              ;; A node in the way of the next answer: the answer goes under it.
              (rary-move-node blocker (+ qr 200) (+ (nth 3 (toko-test--box r1)) 60))
              (toko-send-to-agent (rary-node r1) "fake")
              (should (toko-test--wait (lambda () (toko-test--answer-node r1))))
              (let ((a2 (rary-node-id (toko-test--answer-node r1))))
                (should (= (rary-node-x (rary-node a2)) (+ qr 120)))
                (should (>= (rary-node-y (rary-node a2)) (+ (nth 3 (toko-test--box blocker)) 24)))
                (dolist (n (rary-nodes))
                  (unless (equal (rary-node-id n) a2)
                    (should-not (toko-test--overlap-p a2 (rary-node-id n)))))))))))))

(ert-deftest toko-test-tidy-chain ()
  "Tidy puts a chain of 3 cards in the column layout as one undo step; a stack stays collapsed."
  (toko-test--with-db
    (let ((buf (toko-test--open "A"))
          (rary-animate nil))
      (with-current-buffer buf
        (let* ((ids (cl-loop for (title x y) in '(("Q" 0 0) ("A" 900 400) ("R" 100 700)
                                                   ("S1" 0 1600) ("S2" 400 1600))
                             collect (let ((id (toko-place-card (toko-card-create :title title))))
                                       (rary-move-node id x y)
                                       id)))
               (before (mapcar #'toko-test--box ids))
               stack)
          (pcase-let ((`(,q ,a ,r ,s1 ,s2) ids))
            (rary-add-edge q a)
            (rary-add-edge a r)
            (rary-add-edge s1 s2)
            (require 'toko-stack)
            (setq stack (toko-stack-collapse s1))
            (setq before (append before (list (toko-test--box s2))))
            ;; The context menu of a card of the chain has Tidy chain.
            (should (lookup-key (toko-stack--context-menu (make-sparse-keymap) (list 'node a) 0 0)
                                [toko-tidy-chain]))
            (should (= (toko-tidy-chain a) 3))
            (pcase-let ((`(,qx ,qy ,qr ,_) (toko-test--box q)))
              (should (equal (list qx qy) '(0 0)))
              ;; On the grid from Q.
              (should (equal (butlast (toko-test--box a) 2) (list (toko-agent--snap (+ qr 120)) qy)))
              (should (equal (butlast (toko-test--box r) 2)
                             (list (toko-agent--snap (+ qr 120))
                                   (toko-agent--snap (+ (nth 3 (toko-test--box a)) 60))))))
            ;; The stack stays collapsed: S1 hidden, S2 shown at its place.
            (should (rary-node (car (toko-stack--row stack))))
            (should-not (rary-node s1))
            (should (equal (toko-test--box s2) (car (last before))))
            ;; One undo step brings all cards back.
            (rary-undo)
            (should (equal (mapcar #'toko-test--box (list q a r)) (take 3 before)))))))))

;;; Agents

(defun toko-test--agent-board ()
  "Open a board with one card and return (BUFFER NODE)."
  (let* ((card (toko-card-create :title "Refactor the parser" :body "Split it."))
         (buf (toko-test--open "A")))
    (with-current-buffer buf
      (list buf (toko-place-card card)))))

(ert-deftest toko-test-agent-success ()
  "A fake agent run: a live node with a flow edge, then an answer card."
  (toko-test--with-db
    (pcase-let* ((`(,buf ,q) (toko-test--agent-board))
                 (toko-agents `(("fake" :kind plain :program ,toko-test--fake-agent)))
                 (toko-agent--confirmed nil)
                 (process-environment (cons "FAKE_AGENT_DELAY=1" process-environment)))
      (with-current-buffer buf
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
          (let ((live (toko-send-to-agent (rary-node q) "fake")))
            (should (eq (rary-node-format (rary-node live)) 'live))
            (should (equal "[running 0:00] fake · Default model" (rary-node-title (rary-node live))))
            (should (cl-find-if (lambda (e) (and (eq (rary-edge-kind e) 'flow)
                                                 (equal (rary-edge-from e) q)))
                                (rary-node-edges live)))
            (toko-flush)
            ;; The live node is not in the database.
            (should (= (caar (toko--select "SELECT count(*) FROM placements")) 1))
            (should (toko-test--wait (lambda () (null (rary-node live)))))
            (let* ((answer (cl-find-if (lambda (n) (string-prefix-p "Answer:" (rary-node-title n)))
                                       (rary-nodes)))
                   (edge (car (rary-node-edges (rary-node-id answer)))))
              (should answer)
              (should (string-match-p "Plan for \"Refactor the parser\""
                                      (rary-node-text answer)))
              (should (eq (rary-node-format answer) 'markdown))
              ;; The tag answer gives the bot answer style.
              (should (equal (plist-get (toko-card (toko--node-card answer)) :tags) ":answer:"))
              (should (equal (rary-node-style answer) '(:silhouette bubble-left :mark badge :icon bot)))
              (should (equal (rary-edge-label edge) "fake"))
              (should (equal (rary-edge-from edge) q))
              (should (= (caar (toko--select "SELECT count(*) FROM placements")) 2))
              (should (= (caar (toko--select "SELECT count(*) FROM edges")) 1))
              ;; The answer is the standard output only.
              (should-not (string-match-p "Reading the card\\|Waiting"
                                          (plist-get (toko-card (toko--node-card answer))
                                                     :body))))))))))

(ert-deftest toko-test-agent-failure ()
  "A failed run keeps the live node with its state, and Run again runs it again."
  (toko-test--with-db
    (pcase-let* ((`(,buf ,q) (toko-test--agent-board))
                 (toko-agents `(("fake" :kind plain :program ,toko-test--fake-agent)))
                 (toko-agent--confirmed nil)
                 (asked 0)
                 (process-environment (append '("FAKE_AGENT_DELAY=0" "FAKE_AGENT_FAIL=1")
                                              process-environment)))
      (with-current-buffer buf
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) (cl-incf asked) t)))
          (let* ((live (toko-send-to-agent (rary-node q) "fake"))
                 (run (gethash live toko-agent--runs)))
            (should (toko-test--wait
                     (lambda () (not (process-live-p (plist-get run :process))))))
            (accept-process-output nil 0.2)
            (should (rary-node live))
            (should (equal "fake could not answer" (rary-node-title (rary-node live))))
            (should (string-match-p "model is not available"
                                    (with-current-buffer (plist-get run :out) (buffer-string))))
            (should-not (string-match-p "Process"
                                        (with-current-buffer (plist-get run :view) (buffer-string))))
            (should (toko-agent--buttons (rary-node live)))
            (should (= (length (rary-nodes)) 2))
            ;; Run again: a new run at the same place, no new question.
            (let ((x (rary-node-x (rary-node live)))
                  (again (toko-agent-run-again live)))
              (should-not (rary-node live))
              (should (= (rary-node-x (rary-node again)) x))
              (should (= asked 1))
              (toko-agent-stop again)
              (should (= (length (rary-nodes)) 1)))))))))

(ert-deftest toko-test-agent-asks-first ()
  "A refused confirmation runs nothing."
  (toko-test--with-db
    (pcase-let* ((`(,buf ,q) (toko-test--agent-board))
                 (toko-agents `(("fake" :kind plain :program ,toko-test--fake-agent)))
                 (toko-agent--confirmed nil))
      (with-current-buffer buf
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
          (should-error (toko-send-to-agent (rary-node q) "fake") :type 'user-error)
          (should (= (length (rary-nodes)) 1)))))))

(ert-deftest toko-test-migrate-from-version-1 ()
  "A database at version 1 migrates to the last version and keeps its cards."
  (toko-test--with-db
    (let ((db (sqlite-open (expand-file-name "toko.db" toko-directory))))
      (dolist (sql (car toko--migrations))
        (sqlite-execute db sql))
      (sqlite-execute db "PRAGMA user_version = 1")
      (sqlite-execute db "INSERT INTO cards (id, title, created, updated) VALUES ('c1', 'Old', 1, 1)")
      (sqlite-close db))
    (should (= (caar (toko--select "PRAGMA user_version")) (length toko--migrations)))
    (should (equal (plist-get (toko-card "c1") :title) "Old"))
    (toko-thread-add "c1" nil "question")
    (should (equal (plist-get (toko-thread-row "c1") :role) "question"))
    (toko-agent-set-session "claude" "s1")
    (should (equal (toko-agent-session "claude") "s1"))))

(ert-deftest toko-test-agent-command ()
  "The arguments of claude, pi and plain agents, with and without a session."
  (should (equal (toko-agent-command '(:kind claude) nil) '("-p" "--output-format" "stream-json" "--verbose" "--include-partial-messages")))
  (should (equal (toko-agent-command '(:kind claude :args ("--model" "opus")) "c3039ab9")
                 '("-p" "--output-format" "stream-json" "--verbose" "--include-partial-messages" "--resume" "c3039ab9" "--model" "opus")))
  (should (equal (toko-agent-command '(:kind pi :args ("--thinking" "high")) nil)
                 '("-p" "--mode" "json" "--thinking" "high")))
  (should (equal (toko-agent-command '(:kind pi) "6b1f0a52")
                 '("-p" "--mode" "json" "--session-id" "6b1f0a52")))
  (should (equal (toko-agent-command '(:kind plain :args ("--yes")) "s1") '("--yes")))
  (should (equal (toko-agent-command '(:kind plain) nil) nil)))

(defconst toko-test--claude-output
  "{\"duration_api_ms\":4654,\"stop_reason\":\"end_turn\",\"session_id\":\"c3039ab9-3e40-4bfd-8ddb-4ef5ea3da250\",\"total_cost_usd\":0.3954572,\"usage\":{\"input_tokens\":4,\"output_tokens\":4},\"permission_denials\":[],\"terminal_reason\":\"completed\",\"api_error_status\":null,\"fallback_credit\":null,\"is_error\":false,\"num_turns\":1,\"subtype\":\"success\",\"result\":\"OK\",\"type\":\"result\",\"duration_ms\":2599}\n"
  "The output of a real claude run (from direct-client.test.ts of Toko, shorter).")

(defconst toko-test--pi-output
  (string-join
   '("{\"type\":\"session\",\"version\":3,\"id\":\"6b1f0a52-4c1e-4d8e-9a57-2f3e8c9d0a11\",\"timestamp\":\"2026-11-28T17:29:37.637Z\",\"cwd\":\"/tmp/toko-direct-pi\"}"
     "{\"type\":\"agent_start\"}"
     "{\"type\":\"turn_start\"}"
     "{\"type\":\"message_update\",\"assistantMessageEvent\":{\"type\":\"text_end\",\"contentIndex\":1,\"content\":\"OK\"}}"
     "{\"type\":\"message_end\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"thinking\",\"thinking\":\"The user asked what word I replied with. My previous message was just \\\"OK\\\".\",\"thinkingSignature\":\"reasoning_content\"},{\"type\":\"text\",\"text\":\"OK\"}],\"api\":\"openai-completions\",\"stopReason\":\"stop\",\"timestamp\":1795886996337}}"
     "{\"type\":\"turn_end\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"OK\"}],\"stopReason\":\"stop\"},\"toolResults\":[]}"
     "{\"type\":\"agent_settled\",\"aborted\":false}")
   "\n")
  "The output of a real pi run (from direct-client.test.ts of Toko, shorter).")

(ert-deftest toko-test-agent-parse ()
  "The answer, the session and the error of claude and pi outputs."
  (should (equal (toko-agent-parse 'claude toko-test--claude-output)
                 '(:text "OK" :session "c3039ab9-3e40-4bfd-8ddb-4ef5ea3da250" :error nil)))
  (should (equal (toko-agent-parse 'pi toko-test--pi-output)
                 '(:text "OK" :session "6b1f0a52-4c1e-4d8e-9a57-2f3e8c9d0a11" :error nil)))
  ;; An error result, and a session ID that is an option.
  (should (equal (toko-agent-parse
                  'claude (json-serialize '(:type "result" :subtype "success" :is_error t
                                            :result "Invalid API key" :session_id "--x")))
                 '(:text "" :session nil :error "Invalid API key")))
  (should (equal (toko-agent-parse
                  'claude (json-serialize '(:type "result" :subtype "error_max_turns"
                                            :is_error :false :session_id "s1")))
                 '(:text "" :session "s1" :error "error_max_turns")))
  (should (equal (toko-agent-parse
                  'pi (concat (json-serialize '(:type "session" :id "s2")) "\n"
                              (json-serialize '(:type "message_end"
                                                :message (:role "assistant" :content []
                                                          :stopReason "error"
                                                          :errorMessage "No API key")))))
                 '(:text "" :session "s2" :error "No API key")))
  ;; The answer, a tool, then the toko-choices block alone (a real glm run).
  (let ((end (lambda (&rest parts)
               (json-serialize `(:type "message_end"
                                 :message (:role "assistant" :stopReason "stop"
                                           :content ,(vconcat (mapcar (lambda (p) `(:type "text" :text ,p)) parts))))))))
    (should (equal (plist-get (toko-agent-parse
                               'pi (string-join (list (funcall end "Let me look.") (funcall end)
                                                      (funcall end "It is a board.")
                                                      (funcall end "```toko-choices\n- More\n- Stop\n```"))
                                                "\n"))
                              :text)
                   "It is a board.\n\n```toko-choices\n- More\n- Stop\n```"))
    (should (equal (plist-get (toko-agent-parse 'pi (concat (funcall end "Old.") "\n" (funcall end "New.")))
                              :text)
                   "New.")))
  (should (equal (toko-agent-parse 'pi "not json") '(:text "" :session nil :error nil)))
  (should (equal (toko-agent-parse 'claude "not json\n{broken") '(:text "" :session nil :error nil)))
  (should (equal (toko-agent-parse 'plain "## Answer\n") '(:text "## Answer\n" :session nil :error nil))))

(defmacro toko-test--with-fake-claude (&rest body)
  "Run BODY with the agent \"fake\": the fake agent as a claude agent.
The variable `log' is the file of the arguments of its runs."
  (declare (indent 0) (debug t))
  `(let* ((log (expand-file-name "fake.log" toko-directory))
          (toko-agents `(("fake" :kind claude :program ,toko-test--fake-agent)))
          (toko-agent--confirmed nil)
          (process-environment (append (list "FAKE_AGENT_DELAY=0"
                                             (concat "FAKE_AGENT_STATE=" toko-directory "fake")
                                             (concat "FAKE_AGENT_LOG=" log))
                                       process-environment)))
     (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
       ,@body)))

(defmacro toko-test--with-prompts (&rest body)
  "Run BODY; the variable `prompts' gets the prompts that the sends write."
  (declare (indent 0) (debug t))
  `(let ((prompts nil)
         (real (symbol-function 'process-send-string)))
     (cl-letf (((symbol-function 'process-send-string)
                (lambda (proc string)
                  (push string prompts)
                  (funcall real proc string))))
       ,@body)))

(defun toko-test--log (log)
  "Return the lines of the fake agent LOG."
  (with-temp-buffer
    (insert-file-contents log)
    (split-string (buffer-string) "\n" t)))

(defun toko-test--send (node &rest options)
  "Send the card of NODE to the agent \"fake\" with OPTIONS and wait.
OPTIONS are CONTEXT and CLEAR.  Return the card ID of the answer."
  (let* ((card (toko--node-card (rary-node node)))
         (live (apply #'toko-send-to-agent (rary-node node) "fake" options)))
    (should (toko-test--wait (lambda () (null (rary-node live)))))
    (car (last (cl-remove-if-not (lambda (c) (equal (plist-get (toko-thread-row c) :role) "answer"))
                                 (toko-thread-children card))))))

(ert-deftest toko-test-agent-conversation ()
  "A second send continues the session of the first one."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((a1 (toko-test--send q))
                 (q2 (toko-place-card (toko-card-create :title "Second card" :body "More.")))
                 (a2 (toko-test--send q2)))
            (should (equal (toko-test--log log)
                           '("-p --output-format stream-json --verbose --include-partial-messages"
                             "-p --output-format stream-json --verbose --include-partial-messages --resume fake-session-1")))
            (should (equal (toko-agent-session "fake") "fake-session-1"))
            (should (equal (plist-get (toko-thread-row a1) :session) "fake-session-1"))
            (should (equal (plist-get (toko-thread-row a2) :agent) "fake"))
            (should (equal (plist-get (toko-thread-row a2) :session) "fake-session-1"))
            (should (equal (plist-get (toko-thread-row (toko--node-card (rary-node q))) :role)
                           "question"))
            (should (equal (toko-thread-chain a2) (list (toko--node-card (rary-node q2)) a2)))
            ;; The answer is the text of the result, never the JSON.
            (should (string-match-p "\\`## Plan for \"Second card\"" (plist-get (toko-card a2) :body)))
            (should (string-match-p "Turn 2 of the conversation fake-session-1"
                                    (plist-get (toko-card a2) :body)))))))))

(ert-deftest toko-test-agent-clear-context ()
  "Clear context: the next run starts a new session, and it becomes the current one."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (toko-test--send q)
          (toko-agent-clear-context "fake")
          (should-not (toko-agent-session "fake"))
          (let ((a2 (toko-test--send q)))
            (should (equal (plist-get (toko-thread-row a2) :session) "fake-session-2")))
          (should (equal (toko-agent-session "fake") "fake-session-2"))
          ;; The option "Clear context first" of a send does the same.
          (toko-test--send q 'card t)
          (should (equal (toko-test--log log)
                         '("-p --output-format stream-json --verbose --include-partial-messages" "-p --output-format stream-json --verbose --include-partial-messages"
                           "-p --output-format stream-json --verbose --include-partial-messages")))
          (should (equal (toko-agent-session "fake") "fake-session-3")))))))

(ert-deftest toko-test-agent-reply ()
  "A Reply card on the answer of an old session continues that session."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((a1 (toko-test--send q))
                 (a1-node (rary-node-id (toko--card-node a1))))
            ;; The agent moves to another session.
            (toko-test--send q 'card t)
            (should (equal (toko-agent-session "fake") "fake-session-2"))
            (should (equal (mapcar (lambda (b) (plist-get b :key))
                                   (rary-actions--buttons (rary-node a1-node)))
                           '(edit toko-send toko-copy-text toko-reply toko-format toko-more)))
            (should (lookup-key (rary-context-menu (list 'node a1-node) 0 0) [toko-reply]))
            (let* ((reply (cl-letf (((symbol-function 'rary-text-edit) #'ignore))
                            (toko-agent-reply a1-node)))
                   (rcard (toko--node-card (rary-node reply))))
              (should (cl-find-if (lambda (e) (and (equal (rary-edge-from e) a1-node)
                                                   (equal (rary-edge-to e) reply)))
                                  (rary-node-edges reply)))
              (should (equal (plist-get (toko-card rcard) :tags) ":reply:"))
              (should (equal (toko-thread-parent rcard) a1))
              (should (equal (plist-get (toko-thread-row rcard) :role) "question"))
              (rary-update-node reply :text "And the tests?")
              (let ((a3 (toko-test--send reply)))
                (should (equal (car (last (toko-test--log log)))
                               "-p --output-format stream-json --verbose --include-partial-messages --resume fake-session-1"))
                (should (equal (plist-get (toko-thread-row a3) :session) "fake-session-1"))
                (should (equal (toko-thread-chain a3)
                               (list (toko--node-card (rary-node q)) a1 rcard a3)))
                (should (string-match-p "Turn 2 of the conversation fake-session-1"
                                        (plist-get (toko-card a3) :body)))))))))))

(defvar toko-ui--send)

(ert-deftest toko-test-agent-reply-send ()
  "A save and close of a new reply shows its Send dialog, with the agent of the answer.
An empty reply, a cancel and a note show nothing.  The Send button of
an editor saves, closes and shows the dialog once."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((toko-agents (append toko-agents `(("other" :kind plain :program ,toko-test--fake-agent))))
                 ;; Batch has no child frame: the editors are side windows.
                 (rary-text-edit-display 'bottom-window)
                 (a1 (rary-node-id (toko--card-node (toko-test--send q))))
                 dialogs)
            (cl-flet ((reply (text)
                        (let* ((id (toko-agent-reply a1))
                               (editor (rary-text--editor buf id)))
                          (with-current-buffer editor
                            (should toko--send-on-close)
                            (insert text))
                          (list id editor))))
              ;; The last agent is "other", but a reply goes to the agent of its answer.
              (toko-set-setting "last-agent" "other")
              (pcase-let ((`(,id ,editor) (reply "And the tests?")))
                (with-current-buffer editor (rary-text-edit-ctrl-c-ctrl-c))
                (should-not (buffer-live-p editor))
                ;; The first line is the title of the reply.
                (should (equal (rary-node-title (rary-node id)) "And the tests?"))
                (should (equal (rary-node-text (rary-node id)) ""))
                (should (equal (rary-selected-nodes) (list id)))
                (should (equal (plist-get toko-ui--send :node) id))
                (should (equal (plist-get (toko-ui--send-spec) :title) "Send \"And the tests?\""))
                (should (equal (alist-get 'agent (rary-panel-values)) "fake"))
                ;; The send continues the conversation of the answer.
                (should (equal (plist-get (cl-find "fake" (plist-get (plist-get toko-ui--send :options) :agents)
                                                   :key (lambda (a) (plist-get a :name)) :test #'equal)
                                          :session)
                               "fake-session-1"))
                (rary-hide-panel))
              ;; A reply with a title and a text.
              (pcase-let ((`(,id ,editor) (reply "Tests\nAnd the edge cases?")))
                (with-current-buffer editor (rary-text-edit-ctrl-c-ctrl-c))
                (should (equal (rary-node-title (rary-node id)) "Tests"))
                (should (equal (rary-node-text (rary-node id)) "And the edge cases?"))
                (should (equal (plist-get (toko-ui--send-spec) :title) "Send \"Tests\""))
                (rary-hide-panel))
              (cl-letf (((symbol-function 'toko-send-dialog) (lambda (node) (push (rary-node-id node) dialogs)))
                        ((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
                ;; An empty reply and a cancel show nothing.
                (pcase-let ((`(,_ ,editor) (reply "")))
                  (with-current-buffer editor (rary-text-edit-ctrl-c-ctrl-c)))
                (pcase-let ((`(,_ ,editor) (reply "Never mind")))
                  (with-current-buffer editor (call-interactively #'rary-text-edit-abort))
                  (should-not (buffer-live-p editor)))
                (should-not dialogs)
                ;; A note shows nothing after a save; its Send button shows the dialog.
                (let* ((note (toko-place-card (toko-card-create :title "Note" :body "Text")))
                       (editor (rary-text-edit note)))
                  (with-current-buffer editor
                    (should-not toko--send-on-close)
                    (rary-text-edit-ctrl-c-ctrl-c))
                  (should-not dialogs)
                  (setq editor (rary-text-edit note))
                  (with-current-buffer editor
                    ;; The toko part of the header line: `format-mode-line' is empty in batch.
                    (should (string-match-p " Send " (eval (nth 1 (car header-line-format)) t)))
                    (should (eq (keymap-lookup toko-card-edit-mode-map "C-c C-x S") #'toko-edit-send))
                    (insert "More ")
                    (toko-edit-send))
                  (should-not (buffer-live-p editor))
                  (should (equal (rary-node-text (rary-node note)) "More Text"))
                  (should (equal dialogs (list note))))
                ;; The Send button of a new reply: one dialog, not two.
                (setq dialogs nil)
                (pcase-let ((`(,id ,editor) (reply "Once")))
                  (with-current-buffer editor (toko-edit-send))
                  (should (equal dialogs (list id))))))))))))

(ert-deftest toko-test-agent-context-prompts ()
  "The prompts of \"This card\", \"Last exchange\" and \"Whole chain\"."
  (toko-test--with-db
    (let (prev ids)
      (dotimes (i 3)
        (let ((q (toko-card-create :title (format "Q%d" (1+ i)) :body (format "Question %d." (1+ i))))
              (a (toko-card-create :title (format "Answer: Q%d" (1+ i)) :body (format "Answer %d." (1+ i)))))
          (toko-thread-add q prev "question")
          (toko-thread-add a q "answer" "claude" "s1")
          (setq prev a)
          (push q ids) (push a ids)))
      (let ((card (toko-card-create :title "Q4" :body "Follow-up.")))
        (toko-thread-add card prev "question")
        (should (equal (length (toko-thread-chain card)) 7))
        (should (equal (toko-thread-children (nth 1 ids)) (list (nth 0 ids))))
        (should (equal (toko-agent-context-prompt card 'card) "Q4\n\nFollow-up."))
        (should (equal (toko-agent-context-prompt card 'last)
                       "## Question\n\nQ3\n\nQuestion 3.\n\n## Answer (claude)\n\nAnswer: Q3\n\nAnswer 3.\n\n## Follow-up\n\nQ4\n\nFollow-up."))
        (should (equal (toko-agent-context-prompt card 'chain)
                       (concat "## Question\n\nQ1\n\nQuestion 1.\n\n"
                               "## Answer (claude)\n\nAnswer: Q1\n\nAnswer 1.\n\n"
                               "## Question\n\nQ2\n\nQuestion 2.\n\n"
                               "## Answer (claude)\n\nAnswer: Q2\n\nAnswer 2.\n\n"
                               "## Question\n\nQ3\n\nQuestion 3.\n\n"
                               "## Answer (claude)\n\nAnswer: Q3\n\nAnswer 3.\n\n"
                               "## Follow-up\n\nQ4\n\nFollow-up.")))
        ;; A first question has no earlier card: the prompt is the card.
        (should (equal (toko-agent-context-prompt (car (last ids)) 'chain) "Q1\n\nQuestion 1."))))))

(ert-deftest toko-test-agent-options-read ()
  "a shows the Send dialog; with a prefix argument, a send uses the last choices."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (rary-select (list q))
          (cl-letf (((symbol-function 'toko-agent-send)
                     (lambda (node &rest args) (cons (rary-node-id node) args)))
                    ((symbol-function 'toko-send-dialog) (lambda (node) (list 'dialog (rary-node-id node)))))
            (should (equal (toko-send-now)
                           (list q "fake" :model nil :context 'card :clear nil :when nil :extra nil)))
            (should (equal (call-interactively #'toko-send-to-agent) (list 'dialog q)))))))))

(ert-deftest toko-test-agent-error-result ()
  "An is_error result fails in the live node with its text, and Run again works."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((live (let ((process-environment (cons "FAKE_AGENT_ERROR=Invalid API key"
                                                        process-environment)))
                         (toko-send-to-agent (rary-node q) "fake")))
                 (run (gethash live toko-agent--runs)))
            (should (string-match-p "New conversation"
                                    (with-current-buffer (plist-get run :view) (buffer-string))))
            (should (toko-test--wait
                     (lambda () (string-prefix-p "fake could not answer"
                                                 (rary-node-title (rary-node live))))))
            (should (string-match-p "Invalid API key"
                                    (with-current-buffer (plist-get run :view) (buffer-string))))
            ;; The JSON output never shows in the live node.
            (should-not (string-match-p "is_error"
                                        (with-current-buffer (plist-get run :view) (buffer-string))))
            (should-not (toko-agent-session "fake"))
            (should (toko-agent--buttons (rary-node live)))
            ;; Run again without the error: the answer comes.
            (let ((again (toko-agent-run-again live)))
              (should (toko-test--wait (lambda () (null (rary-node again)))))
              (should (equal (toko-agent-session "fake") "fake-session-2"))
              (should (cl-find-if (lambda (n) (string-prefix-p "Answer:" (rary-node-title n)))
                                  (rary-nodes))))))))))

(ert-deftest toko-test-action-bar-and-assets ()
  "A plain card has Edit, Send, Copy text and More; images go to assets/."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (with-current-buffer buf
        (should (equal (mapcar (lambda (b) (plist-get b :key)) (rary-actions--buttons (rary-node q)))
                       '(edit toko-send toko-copy-text toko-format toko-more)))
        (should (equal (rary-image-directory)
                       (file-name-as-directory (expand-file-name "assets" toko-directory))))))))

(ert-deftest toko-test-read-path-browse ()
  "C-c C-o in the minibuffer opens the file dialog; its path is the result.
Cancel in the dialog goes back to the minibuffer with the same input."
  (let* ((dir (make-temp-file "toko-test-" t))
         (folder (file-name-as-directory dir))
         (file (expand-file-name "board.json" dir))
         calls)
    (unwind-protect
        (cl-letf (((symbol-function 'toko-browse-path)
                   (lambda (&rest args) (push args calls) file)))
          (should (equal (ert-simulate-keys (kbd "b o a r d C-c C-o")
                           (toko-read-path "Import board: " folder nil t))
                         file))
          (should (equal calls (list (list "Import board: " (concat folder "board")
                                           nil nil))))
          ;; Cancel: the read goes on with the input "board".
          (cl-letf (((symbol-function 'toko-browse-path) #'ignore))
            (should (equal (ert-simulate-keys (kbd "C-c C-o . j s o n RET")
                             (toko-read-path "Export to: " folder nil nil nil "board"))
                           (concat folder "board.json")))))
      (delete-directory dir t))))

(ert-deftest toko-test-goto-latest ()
  "`toko-goto-latest' selects the newest card, then the next older ones."
  (toko-test--with-db
    (with-current-buffer (toko-test--open "Dates")
      (cl-loop for title in '("Old" "New" "Mid") for time in '(100 300 200)
               do (let ((card (toko-card-create :title title)))
                    (toko--exec "UPDATE cards SET created = ? WHERE id = ?" (list time card))
                    (toko-place-card card)))
      ;; A newer archived card that is not on the board does not count.
      (toko-card-update (toko-card-create :title "Archived") :archived t)
      (let (told)
        (cl-letf (((symbol-function 'toko--tell) (lambda (text &rest _) (setq told text))))
          (cl-flet ((go (last)
                      (let ((last-command last))
                        (toko-goto-latest))
                      (list (plist-get (toko-card (toko--node-card (rary-node (car (rary-selected-nodes)))))
                                       :title)
                            told)))
            (should (equal (go nil) '("New" "Latest card: New")))
            (should (equal (go 'toko-goto-latest) '("Mid" "Card 2 of 3 by date: Mid")))
            (should (equal (go 'toko-goto-latest) '("Old" "Card 3 of 3 by date: Old")))
            (should (equal (go 'toko-goto-latest) '("New" "Latest card: New")))
            (should (equal (go 'toko-find) '("New" "Latest card: New")))))))))

(provide 'toko-test)
;;; toko-test.el ends here
