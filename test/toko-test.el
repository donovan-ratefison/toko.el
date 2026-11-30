;;; toko-test.el --- Tests of toko  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  Each test uses a new temporary
;; directory for `toko-directory', so a new database.

;;; Code:

(require 'ert)
(require 'toko)
(require 'toko-library)
(require 'toko-agent)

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
          (toko--db-file nil))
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
  "Wait until PRED returns non-nil, at most SECONDS (default 10)."
  (let ((end (+ (float-time) (or seconds 10))))
    (while (and (not (funcall pred)) (< (float-time) end))
      (accept-process-output nil 0.05))
    (funcall pred)))

;;; Store

(ert-deftest toko-test-schema ()
  "A new database has the last schema version and all tables."
  (toko-test--with-db
    (let ((db (toko-db)))
      (should (= (caar (sqlite-select db "PRAGMA user_version")) (length toko--migrations)))
      (dolist (table '("cards" "cards_fts" "history" "boards" "placements" "edges"))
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
      (should (equal (toko-all-tags) '("c"))))))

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
          (should (eq (rary-appearance) 'dark))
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

(ert-deftest toko-test-library ()
  "The library lists the cards, filters them and places a card."
  (toko-test--with-db
    (toko-card-create :title "Alpha" :body "first" :tags '("one"))
    (toko-card-create :title "Beta" :body "second" :tags '("two"))
    (let ((board (toko-test--open "A")))
      (with-current-buffer (toko-library)
        (should (= (length tabulated-list-entries) 2))
        (toko-library-search "sec")
        (should (= (length tabulated-list-entries) 1))
        (should (string-match-p "second" (aref (cadr (car tabulated-list-entries)) 3)))
        (toko-library-clear)
        (toko-library-filter-tag "one")
        (goto-char (point-min))
        (while (and (not (tabulated-list-get-id)) (not (eobp))) (forward-line 1))
        (let ((card (tabulated-list-get-id)))
          (cl-letf (((symbol-function 'toko-library--board-window)
                     (lambda () (selected-window))))
            (with-current-buffer board
              (toko-place-card card)))
          (with-current-buffer board
            (should (toko--card-node card))))
        (toko-library-archive (tabulated-list-get-id))
        (toko-library-clear)
        (should (= (length tabulated-list-entries) 1))
        (kill-buffer)))))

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
                 (toko-agents `(("fake" ,toko-test--fake-agent)))
                 (toko-agent--confirmed nil)
                 (process-environment (cons "FAKE_AGENT_DELAY=1" process-environment)))
      (with-current-buffer buf
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
          (let ((live (toko-send-to-agent (rary-node q) "fake")))
            (should (eq (rary-node-format (rary-node live)) 'live))
            (should (string-prefix-p "[running] fake" (rary-node-title (rary-node live))))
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
                 (toko-agents `(("fake" ,toko-test--fake-agent)))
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
            (should (string-prefix-p "[failed, exit 3] fake" (rary-node-title (rary-node live))))
            (should (string-match-p "model is not available"
                                    (with-current-buffer (plist-get run :out) (buffer-string))))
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
                 (toko-agents `(("fake" ,toko-test--fake-agent)))
                 (toko-agent--confirmed nil))
      (with-current-buffer buf
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
          (should-error (toko-send-to-agent (rary-node q) "fake") :type 'user-error)
          (should (= (length (rary-nodes)) 1)))))))

(ert-deftest toko-test-action-bar-and-assets ()
  "Send and Tags replace Copy and Duplicate on a card; images go to assets/."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (with-current-buffer buf
        (should (equal (mapcar (lambda (b) (plist-get b :key)) (rary-actions--buttons (rary-node q)))
                       '(edit toko-send toko-tags image color delete)))
        (should (equal (rary-image-directory)
                       (file-name-as-directory (expand-file-name "assets" toko-directory))))))))

(provide 'toko-test)
;;; toko-test.el ends here
