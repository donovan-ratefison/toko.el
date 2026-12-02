;;; toko-export-test.el --- Tests of the board export of toko.el  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  Each test uses the macro of
;; toko-test.el: a new database in a temporary directory.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-export)
(require 'toko-import)
(require 'toko-ui)

(defmacro toko-export-test--with-file (var &rest body)
  "Run BODY with VAR bound to a new temporary file name, then delete it."
  (declare (indent 1) (debug t))
  `(let ((,var (make-temp-file "toko-export-" nil ".toko.json")))
     (unwind-protect (progn ,@body)
       (delete-file ,var))))

(defun toko-export-test--place (board node card x &optional data)
  "Add the placement NODE of CARD on BOARD at X, 0, with DATA."
  (toko--exec "INSERT INTO placements (board, node, card, x, y, w, h, z, kind, data)
                 VALUES (?, ?, ?, ?, 0, 200, 100, 0, 'card', ?)"
              (list board node card x data)))

(defun toko-export-test--card (title)
  "Return the card plist with TITLE."
  (toko-card (caar (toko--select "SELECT id FROM cards WHERE title = ?" (list title)))))

(defun toko-export-test--count (table)
  "Return the number of rows of TABLE (a name of this file)."
  (caar (toko--select (format "SELECT count(*) FROM %s" table))))

(defun toko-export-test--board ()
  "Make the board \"Plan\" with 3 cards, an edge, a tag, a thread and an image.
Return its ID."
  (let* ((board (toko-board-create "Plan"))
         (q (toko-card-create :title "Question" :format 'org :tags '("todo")
                              :body "* Ask\n[[file:assets/pic.png]]"))
         (a (toko-card-create :title "Answer" :format 'markdown :body "See ![](assets/pic.png)."))
         (old (toko-card-create :title "Old" :format 'markdown :body "Gone.")))
    (toko-card-update old :archived t)
    (toko--exec "UPDATE tags SET color = 'orange' WHERE name = 'todo'")
    (toko-export-test--place board "n1" q 0)
    (toko-export-test--place board "n2" a 300)
    (toko-export-test--place board "n3" old 600)
    (toko--exec "INSERT INTO edges (board, id, src, dst, label, kind)
                   VALUES (?, 'e1', 'n1', 'n2', 'reply', 'arrow')" (list board))
    (toko-thread-add q nil "question")
    (toko-thread-add a q "answer" "claude")
    (make-directory (expand-file-name "assets" toko-directory) t)
    (let ((coding-system-for-write 'binary))
      (write-region "\211PNG\r\n\032\n" nil (expand-file-name "assets/pic.png" toko-directory)
                    nil 'silent))
    board))

(ert-deftest toko-export-test-round-trip ()
  "A board goes to another database with its cards, edge, tag, thread and image."
  (toko-export-test--with-file file
    (toko-test--with-db
      (should (equal (toko-export-board (toko-export-test--board) file) file)))
    (toko-test--with-db
      (let* ((board (toko-export-import-file file))
             (q (toko-export-test--card "Question"))
             (a (toko-export-test--card "Answer"))
             (old (toko-export-test--card "Old")))
        (should (equal (toko-board-name board) "Plan"))
        (should (equal (plist-get q :body) "* Ask\n[[file:assets/pic.png]]"))
        (should (eq (plist-get q :format) 'org))
        (should (eq (plist-get a :format) 'markdown))
        (should (equal (plist-get q :tags) ":todo:"))
        (should (plist-get old :archived))
        (should-not (plist-get q :archived))
        (should (= (toko-export-test--count "placements") 3))
        (should (equal (toko--select "SELECT src, dst, label, kind FROM edges WHERE board = ?"
                                     (list board))
                       '(("n1" "n2" "reply" "arrow"))))
        (should (equal (plist-get (toko-tag "todo") :color) "orange"))
        (should (equal (toko-thread-parent (plist-get a :id)) (plist-get q :id)))
        (should (equal (plist-get (toko-thread-row (plist-get a :id)) :agent) "claude"))
        (let ((pic (expand-file-name "assets/pic.png" toko-directory)))
          (should (file-exists-p pic))
          (should (equal (with-temp-buffer
                           (set-buffer-multibyte nil)
                           (insert-file-contents-literally pic)
                           (buffer-string))
                         "\211PNG\r\n\032\n")))))))

(ert-deftest toko-export-test-same-database ()
  "A second import in the same database makes a new board and no new card."
  (toko-export-test--with-file file
    (toko-test--with-db
      (toko-export-board (toko-export-test--board) file)
      (let ((cards (toko-export-test--count "cards")))
        (should (equal (toko-board-name (toko-export-import-file file)) "Plan (2)"))
        (should (equal (toko-board-name (toko-export-import-file file)) "Plan (3)"))
        (should (= (toko-export-test--count "cards") cards))
        (should (= (length (toko-card-boards (plist-get (toko-export-test--card "Answer") :id)))
                   3))))))

(ert-deftest toko-export-test-newer-card ()
  "A card that is newer in the file changes the local card; an older one does not."
  (toko-export-test--with-file file
    (toko-test--with-db
      (let* ((board (toko-board-create "Plan"))
             (card (toko-card-create :title "Kept" :body "File text."))
             (updated (plist-get (toko-card card) :updated)))
        (toko-export-test--place board "n1" card 0)
        (toko-export-board board file)
        ;; The local card is older than the file: the file wins.
        (toko--exec "UPDATE cards SET title = 'Local', updated = ? WHERE id = ?"
                    (list (- updated 100) card))
        (toko-export-import-file file)
        (should (equal (plist-get (toko-card card) :title) "Kept"))
        (should (= (plist-get (toko-card card) :updated) updated))
        ;; The local card is newer than the file: it stays.
        (toko--exec "UPDATE cards SET title = 'Local', updated = ? WHERE id = ?"
                    (list (+ updated 100) card))
        (toko-export-import-file file)
        (should (equal (plist-get (toko-card card) :title) "Local"))))))

(ert-deftest toko-export-test-stack ()
  "A card of a stack goes without the key stack and shows after an import."
  (toko-export-test--with-file file
    (toko-test--with-db
      (let* ((board (toko-board-create "Plan"))
             (card (toko-card-create :title "Member" :body "Text.")))
        (toko--exec "INSERT INTO stacks (id, board, node, created) VALUES ('s1', ?, 'n9', 0)"
                    (list board))
        (toko--exec "INSERT INTO stack_members (stack, card, position) VALUES ('s1', ?, 0)"
                    (list card))
        (toko-export-test--place board "n1" card 0 "{\"stack\":\"s1\",\"keep\":1}")
        (toko-export-board board file)))
    (should-not (string-search "stack" (with-temp-buffer
                                         (insert-file-contents file)
                                         (buffer-string))))
    (toko-test--with-db
      (let ((board (toko-export-import-file file)))
        (should (equal (toko--select "SELECT data FROM placements WHERE board = ?" (list board))
                       '(("{\"keep\":1}"))))
        (should (equal (mapcar (lambda (n) (plist-get n :id)) (toko--placement-nodes board nil))
                       '("n1")))))))

(ert-deftest toko-export-test-toko-import ()
  "`toko-import' imports a board export of toko.el and opens the board."
  (toko-export-test--with-file file
    (toko-test--with-db
      (toko-export-board (toko-export-test--board) file))
    (toko-test--with-db
      (let ((board (toko-import file)))
        (should (equal (toko-board-name board) "Plan"))
        (should (eql (buffer-local-value 'toko--board (window-buffer)) board))
        (should (= (toko-export-test--count "cards") 3))))))

(ert-deftest toko-export-test-invalid ()
  "A file that is not a board export of toko.el gives a `user-error'."
  (toko-export-test--with-file file
    (toko-test--with-db
      (dolist (text '("not json" "{\"app\":\"other\",\"version\":1,\"board\":{\"name\":\"B\"}}"
                      "{\"app\":\"toko.el\",\"version\":2,\"board\":{\"name\":\"B\"}}"))
        (with-temp-file file (insert text))
        (should-error (toko-export-import-file file) :type 'user-error)
        (should-error (toko-import file) :type 'user-error))
      (should (= (toko-export-test--count "boards") 0)))))

(ert-deftest toko-export-test-error ()
  "An error in an import leaves the database as it was and no image."
  (toko-export-test--with-file file
    (toko-test--with-db
      (toko-export-board (toko-export-test--board) file))
    ;; Two placements of one card on the board: the second one fails.
    (let* ((data (with-temp-buffer
                   (insert-file-contents file)
                   (json-parse-buffer :object-type 'alist)))
           (places (alist-get 'placements data)))
      (setf (alist-get 'placements data) (vconcat (vector (aref places 0)) places))
      (with-temp-file file (insert (json-serialize data))))
    (toko-test--with-db
      (should-error (toko-export-import-file file))
      (should (= (toko-export-test--count "boards") 0))
      (should (= (toko-export-test--count "cards") 0))
      (should-not (file-exists-p (expand-file-name "assets/pic.png" toko-directory))))))

(ert-deftest toko-export-test-boards-panel ()
  "The button Export... of the boards panel exports the selected board."
  (toko-export-test--with-file file
    (toko-test--with-db
      (let ((board (toko-export-test--board))
            asked)
        (with-current-buffer (toko-test--open "Other")
          (should-error (toko-ui--boards-callback 'export '((board . custom))) :type 'user-error)
          (cl-letf (((symbol-function 'read-file-name)
                     (lambda (_prompt _dir default &rest _) (setq asked default) file))
                    ((symbol-function 'yes-or-no-p) #'always))
            (toko-ui--boards-callback 'export `((board . ,board)))))
        (should (equal asked (expand-file-name "~/Plan.toko.json")))
        (should (equal (alist-get 'name (alist-get 'board (toko-export--read file))) "Plan"))))))

(provide 'toko-export-test)
;;; toko-export-test.el ends here
