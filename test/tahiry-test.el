;;; tahiry-test.el --- Tests of tahiry  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  Each test uses a new temporary
;; directory for `tahiry-directory', so a new database.

;;; Code:

(require 'ert)
(require 'tahiry)
(require 'tahiry-library)
(require 'tahiry-agent)

(defconst tahiry-test--fake-agent
  (expand-file-name "../scripts/fake-agent.sh"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "The fake agent script.")

(defmacro tahiry-test--with-db (&rest body)
  "Run BODY with a new database in a temporary directory.
Kill the board buffers and delete the directory at the end."
  (declare (indent 0) (debug t))
  `(let* ((dir (make-temp-file "tahiry-test-" t))
          (tahiry-directory (file-name-as-directory dir))
          (tahiry--db nil)
          (tahiry--db-file nil))
     (unwind-protect
         (progn ,@body)
       (dolist (b (tahiry--boards))
         (let ((kill-buffer-query-functions nil))
           (kill-buffer b)))
       (tahiry-close)
       (delete-directory dir t))))

(defun tahiry-test--open (name)
  "Make the board NAME, open it with a 1000 x 800 canvas and return its buffer."
  (let ((buf (tahiry-open-board (tahiry-board-create name))))
    (with-current-buffer buf
      (setf (plist-get (cdr rary--canvas) :data-width) 1000
            (plist-get (cdr rary--canvas) :data-height) 800))
    buf))

(defun tahiry-test--wait (pred &optional seconds)
  "Wait until PRED returns non-nil, at most SECONDS (default 10)."
  (let ((end (+ (float-time) (or seconds 10))))
    (while (and (not (funcall pred)) (< (float-time) end))
      (accept-process-output nil 0.05))
    (funcall pred)))

;;; Store

(ert-deftest tahiry-test-schema ()
  "A new database has the last schema version and all tables."
  (tahiry-test--with-db
    (let ((db (tahiry-db)))
      (should (= (caar (sqlite-select db "PRAGMA user_version")) (length tahiry--migrations)))
      (dolist (table '("cards" "cards_fts" "history" "boards" "placements" "edges"))
        (should (sqlite-select db "SELECT name FROM sqlite_master WHERE name = ?" (list table))))
      ;; A second open runs no step again.
      (tahiry-card-create :title "Kept")
      (tahiry-close)
      (should (equal (caar (tahiry--select "SELECT title FROM cards")) "Kept")))))

(ert-deftest tahiry-test-newer-database ()
  "A database of a newer version is refused and does not change."
  (tahiry-test--with-db
    (tahiry-db)
    (tahiry--exec "PRAGMA user_version = 99")
    (tahiry-close)
    (should-error (tahiry-db))
    (let ((db (sqlite-open (expand-file-name "tahiry.db" tahiry-directory))))
      (should (= (caar (sqlite-select db "PRAGMA user_version")) 99))
      (sqlite-close db))))

(ert-deftest tahiry-test-card-crud-history ()
  "Cards: create, read, update, and the history of the body."
  (tahiry-test--with-db
    (let ((id (tahiry-card-create :title "Plan" :body "one" :tags '("a" "b") :color #xdbeafe)))
      (let ((c (tahiry-card id)))
        (should (equal (plist-get c :title) "Plan"))
        (should (equal (plist-get c :body) "one"))
        (should (equal (plist-get c :tags) ":a:b:"))
        (should (eq (plist-get c :format) 'org))
        (should (eql (plist-get c :color) #xdbeafe))
        (should-not (plist-get c :archived)))
      (should (tahiry-card-update id :body "two"))
      (should (tahiry-card-update id :body "three" :title "Plan 2"))
      ;; The same values change nothing and add no history.
      (should-not (tahiry-card-update id :body "three" :title "Plan 2"))
      (should (equal (mapcar #'car (tahiry-card-history id)) '("two" "one")))
      (should (equal (plist-get (tahiry-card id) :title) "Plan 2"))
      (dotimes (i 60)
        (tahiry-card-update id :body (format "v%d" i)))
      (should (= (length (tahiry-card-history id)) 50))
      (should (equal (car (car (tahiry-card-history id))) "v58"))
      (tahiry-card-update id :archived t :tags '("c"))
      (should (plist-get (tahiry-card id) :archived))
      (should (equal (tahiry-all-tags) '("c"))))))

(ert-deftest tahiry-test-search ()
  "Full text search with prefixes, tags, snippets and archived cards."
  (tahiry-test--with-db
    (let ((parser (tahiry-card-create :title "Refactor the parser" :body "Split the functions."
                                      :tags '("prompt" "code")))
          (_release (tahiry-card-create :title "Release" :body "Tag the commit." :tags '("todo")))
          (old (tahiry-card-create :title "Old parser notes" :body "parsing")))
      (tahiry-card-update old :archived t)
      (should (equal (mapcar (lambda (c) (plist-get c :id)) (tahiry-search "pars")) (list parser)))
      (should (= (length (tahiry-search "pars" :archived t)) 2))
      ;; Two words: both must match.
      (should (equal (mapcar (lambda (c) (plist-get c :id)) (tahiry-search "refac fun")) (list parser)))
      (should-not (tahiry-search "refac commit"))
      ;; The tags are in the index too.
      (should (equal (mapcar (lambda (c) (plist-get c :id)) (tahiry-search "pro")) (list parser)))
      (should (equal (mapcar (lambda (c) (plist-get c :title)) (tahiry-search nil :tag "todo"))
                     '("Release")))
      (should-not (tahiry-search nil :tag "prom"))
      (should (string-match-p "\1Split\2" (plist-get (car (tahiry-search "spl")) :snippet)))
      ;; The last updated card comes first.
      (tahiry-card-update parser :body "Split the functions again.")
      (should (equal (plist-get (car (tahiry-search "")) :id) parser)))))

(ert-deftest tahiry-test-injection ()
  "Quotes, SQL text and FTS5 operators in a search are only words."
  (tahiry-test--with-db
    (tahiry-card-create :title "It's a \"quoted\" title" :body "x'); DROP TABLE cards; --")
    (dolist (q '("'; DROP TABLE cards; --" "\" OR 1=1 --" "a OR b" "NEAR(a b)" "title:x" "*"
                 "(" "\"" "-x" "a AND" "^" "drop table"))
      (should (listp (tahiry-search q)))
      (should (listp (tahiry-search q :tag "x' OR '1'='1"))))
    (should (= (length (tahiry-search "drop table")) 1))
    (should (= (length (tahiry-search "quoted")) 1))
    (should (= (caar (tahiry--select "SELECT count(*) FROM cards")) 1))
    (should (equal (plist-get (car (tahiry-search "it")) :title) "It's a \"quoted\" title"))))

;;; Boards

(ert-deftest tahiry-test-new-node-makes-card ()
  "A new node on a board is a new card; its text saves to the card."
  (tahiry-test--with-db
    (with-current-buffer (tahiry-test--open "Inbox")
      (let ((id (rary-new-node 100 100)))
        (rary-update-node id :text "Hello" :title "Greeting")
        (tahiry-flush)
        (let* ((card (tahiry--node-card (rary-node id)))
               (row (tahiry-card card)))
          (should card)
          (should (equal (plist-get row :body) "Hello"))
          (should (equal (plist-get row :title) "Greeting"))
          (should (equal (tahiry-card-boards card) (list tahiry--board)))
          (should-not (tahiry-card-history card)))))))

(ert-deftest tahiry-test-two-boards ()
  "One card on two boards: an edit on one board shows on the other."
  (tahiry-test--with-db
    (let* ((card (tahiry-card-create :title "Shared" :body "v1" :tags '("x")))
           (a (tahiry-test--open "A"))
           (b (tahiry-test--open "B"))
           (na (with-current-buffer a (tahiry-place-card card)))
           (nb (with-current-buffer b (tahiry-place-card card))))
      (with-current-buffer a (tahiry-flush))
      (with-current-buffer b (tahiry-flush))
      (should (= (length (tahiry-card-boards card)) 2))
      ;; The same card again on the same board shows the node.
      (with-current-buffer a
        (should (equal (tahiry-place-card card) na))
        (rary-update-node na :text "v2")
        (tahiry-flush))
      (should (equal (plist-get (tahiry-card card) :body) "v2"))
      (with-current-buffer b
        (should (equal (rary-node-text (rary-node nb)) "v2"))
        ;; The tags show on the card.
        (should (string-match-p "#x" (tahiry--format (rary-node nb)))))
      ;; Tags change everywhere.
      (with-current-buffer a
        (tahiry-set-tags (rary-node na) '("y" "z")))
      (with-current-buffer b
        (should (equal (plist-get (rary-node-data (rary-node nb)) :tags) ":y:z:"))))))

(ert-deftest tahiry-test-duplicate-copies-card ()
  "A duplicate on the same board makes a copy of the card."
  (tahiry-test--with-db
    (let ((card (tahiry-card-create :title "One" :body "text" :tags '("t"))))
      (with-current-buffer (tahiry-test--open "A")
        (let ((n (tahiry-place-card card)))
          (tahiry-flush)
          (rary-select (list n))
          (rary-duplicate)
          (tahiry-flush)
          (let ((cards (mapcar #'tahiry--node-card (rary-nodes))))
            (should (= (length (delete-dups (copy-sequence cards))) 2))
            (should (member card cards))
            (let ((copy (tahiry-card (car (remove card cards)))))
              (should (equal (plist-get copy :body) "text"))
              (should (equal (plist-get copy :tags) ":t:")))))))))

(ert-deftest tahiry-test-edges-groups-reload ()
  "Positions, edges, groups, colors and the appearance come back after a reload."
  (tahiry-test--with-db
    (let (board)
      (with-current-buffer (tahiry-test--open "A")
        (setq board tahiry--board)
        (let ((a (rary-new-node 100 100))
              (b (rary-new-node 500 100)))
          (rary-move-node a 10 20)
          (rary-update-node b :w 300 :h 140 :color #xdcfce7)
          (rary-add-edge a b :id "e1" :label "next" :kind 'step :color #x2563eb)
          (rary-group (list a b) "Pair")
          (rary-set-appearance 'dark)
          (rary-set-background :pattern 'grid)
          (tahiry-flush)
          (kill-buffer)))
      (with-current-buffer (tahiry-open-board board)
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

(ert-deftest tahiry-test-delete-placement-keeps-card ()
  "A delete on the board removes the placement; the card stays.
An empty new card goes with its last placement."
  (tahiry-test--with-db
    (let ((card (tahiry-card-create :title "Keep" :body "text")))
      (with-current-buffer (tahiry-test--open "A")
        (let ((n (tahiry-place-card card))
              (empty (rary-new-node 0 0)))
          (tahiry-flush)
          (let ((empty-card (tahiry--node-card (rary-node empty))))
            (should (tahiry-card empty-card))
            (rary-delete-nodes (list n empty))
            (tahiry-flush)
            (should (tahiry-card card))
            (should-not (tahiry-card-boards card))
            (should-not (tahiry-card empty-card))
            ;; Undo brings the card and its placement back.
            (rary-undo)
            (tahiry-flush)
            (should (tahiry-card empty-card))
            (should (= (length (tahiry-card-boards card)) 1))))))))

(ert-deftest tahiry-test-debounce-one-transaction ()
  "Many changes start one timer, and the flush is one transaction."
  (tahiry-test--with-db
    (with-current-buffer (tahiry-test--open "A")
      (let ((ids (cl-loop for i below 5 collect (rary-new-node (* i 300) 0)))
            (commits 0))
        (dolist (id ids)
          (rary-move-node id 5 5)
          (rary-update-node id :text "changed"))
        (should (timerp tahiry--timer))
        (should (= (length (cl-remove-if-not
                            (lambda (tm) (eq (timer--function tm) #'tahiry--flush-buffer))
                            timer-list))
                   1))
        (cl-letf* ((orig (symbol-function 'sqlite-commit))
                   ((symbol-function 'sqlite-commit)
                    (lambda (db) (cl-incf commits) (funcall orig db))))
          (tahiry-flush))
        (should (= commits 1))
        (should-not tahiry--timer)
        (should (= (caar (tahiry--select "SELECT count(*) FROM placements")) 5))
        (should (= (caar (tahiry--select "SELECT count(*) FROM cards WHERE body = 'changed'")) 5))))))

(ert-deftest tahiry-test-library ()
  "The library lists the cards, filters them and places a card."
  (tahiry-test--with-db
    (tahiry-card-create :title "Alpha" :body "first" :tags '("one"))
    (tahiry-card-create :title "Beta" :body "second" :tags '("two"))
    (let ((board (tahiry-test--open "A")))
      (with-current-buffer (tahiry-library)
        (should (= (length tabulated-list-entries) 2))
        (tahiry-library-search "sec")
        (should (= (length tabulated-list-entries) 1))
        (should (string-match-p "second" (aref (cadr (car tabulated-list-entries)) 3)))
        (tahiry-library-clear)
        (tahiry-library-filter-tag "one")
        (goto-char (point-min))
        (while (and (not (tabulated-list-get-id)) (not (eobp))) (forward-line 1))
        (let ((card (tabulated-list-get-id)))
          (cl-letf (((symbol-function 'tahiry-library--board-window)
                     (lambda () (selected-window))))
            (with-current-buffer board
              (tahiry-place-card card)))
          (with-current-buffer board
            (should (tahiry--card-node card))))
        (tahiry-library-archive (tabulated-list-get-id))
        (tahiry-library-clear)
        (should (= (length tabulated-list-entries) 1))
        (kill-buffer)))))

;;; Agents

(defun tahiry-test--agent-board ()
  "Open a board with one card and return (BUFFER NODE)."
  (let* ((card (tahiry-card-create :title "Refactor the parser" :body "Split it."))
         (buf (tahiry-test--open "A")))
    (with-current-buffer buf
      (list buf (tahiry-place-card card)))))

(ert-deftest tahiry-test-agent-success ()
  "A fake agent run: a live node with a flow edge, then an answer card."
  (tahiry-test--with-db
    (pcase-let* ((`(,buf ,q) (tahiry-test--agent-board))
                 (tahiry-agents `(("fake" ,tahiry-test--fake-agent)))
                 (tahiry-agent--confirmed nil)
                 (process-environment (cons "FAKE_AGENT_DELAY=1" process-environment)))
      (with-current-buffer buf
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
          (let ((live (tahiry-send-to-agent (rary-node q) "fake")))
            (should (eq (rary-node-format (rary-node live)) 'live))
            (should (string-prefix-p "[running] fake" (rary-node-title (rary-node live))))
            (should (cl-find-if (lambda (e) (and (eq (rary-edge-kind e) 'flow)
                                                 (equal (rary-edge-from e) q)))
                                (rary-node-edges live)))
            (tahiry-flush)
            ;; The live node is not in the database.
            (should (= (caar (tahiry--select "SELECT count(*) FROM placements")) 1))
            (should (tahiry-test--wait (lambda () (null (rary-node live)))))
            (let* ((answer (cl-find-if (lambda (n) (string-prefix-p "Answer:" (rary-node-title n)))
                                       (rary-nodes)))
                   (edge (car (rary-node-edges (rary-node-id answer)))))
              (should answer)
              (should (string-match-p "Plan for \"Refactor the parser\""
                                      (rary-node-text answer)))
              (should (eq (rary-node-format answer) 'markdown))
              (should (equal (rary-edge-label edge) "fake"))
              (should (equal (rary-edge-from edge) q))
              (should (= (caar (tahiry--select "SELECT count(*) FROM placements")) 2))
              (should (= (caar (tahiry--select "SELECT count(*) FROM edges")) 1))
              ;; The answer is the standard output only.
              (should-not (string-match-p "Reading the card\\|Waiting"
                                          (plist-get (tahiry-card (tahiry--node-card answer))
                                                     :body))))))))))

(ert-deftest tahiry-test-agent-failure ()
  "A failed run keeps the live node with its state, and Run again runs it again."
  (tahiry-test--with-db
    (pcase-let* ((`(,buf ,q) (tahiry-test--agent-board))
                 (tahiry-agents `(("fake" ,tahiry-test--fake-agent)))
                 (tahiry-agent--confirmed nil)
                 (asked 0)
                 (process-environment (append '("FAKE_AGENT_DELAY=0" "FAKE_AGENT_FAIL=1")
                                              process-environment)))
      (with-current-buffer buf
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) (cl-incf asked) t)))
          (let* ((live (tahiry-send-to-agent (rary-node q) "fake"))
                 (run (gethash live tahiry-agent--runs)))
            (should (tahiry-test--wait
                     (lambda () (not (process-live-p (plist-get run :process))))))
            (accept-process-output nil 0.2)
            (should (rary-node live))
            (should (string-prefix-p "[failed, exit 3] fake" (rary-node-title (rary-node live))))
            (should (string-match-p "model is not available"
                                    (with-current-buffer (plist-get run :out) (buffer-string))))
            (should (tahiry-agent--buttons (rary-node live)))
            (should (= (length (rary-nodes)) 2))
            ;; Run again: a new run at the same place, no new question.
            (let ((x (rary-node-x (rary-node live)))
                  (again (tahiry-agent-run-again live)))
              (should-not (rary-node live))
              (should (= (rary-node-x (rary-node again)) x))
              (should (= asked 1))
              (tahiry-agent-stop again)
              (should (= (length (rary-nodes)) 1)))))))))

(ert-deftest tahiry-test-agent-asks-first ()
  "A refused confirmation runs nothing."
  (tahiry-test--with-db
    (pcase-let* ((`(,buf ,q) (tahiry-test--agent-board))
                 (tahiry-agents `(("fake" ,tahiry-test--fake-agent)))
                 (tahiry-agent--confirmed nil))
      (with-current-buffer buf
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
          (should-error (tahiry-send-to-agent (rary-node q) "fake") :type 'user-error)
          (should (= (length (rary-nodes)) 1)))))))

(ert-deftest tahiry-test-action-bar-and-assets ()
  "Send and Tags replace Copy and Duplicate on a card; images go to assets/."
  (tahiry-test--with-db
    (pcase-let ((`(,buf ,q) (tahiry-test--agent-board)))
      (with-current-buffer buf
        (should (equal (mapcar (lambda (b) (plist-get b :key)) (rary-actions--buttons (rary-node q)))
                       '(edit tahiry-send tahiry-tags image color delete)))
        (should (equal (rary-image-directory)
                       (file-name-as-directory (expand-file-name "assets" tahiry-directory))))))))

(provide 'tahiry-test)
;;; tahiry-test.el ends here
