;;; toko-archive-test.el --- Tests of the archive of toko  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  Archive (DEL) keeps the placement of
;; a card; H shows the archived cards; U restores; S-<delete> removes
;; the node and its placement.  The toast of rary is a mock: it keeps
;; its arguments in `toko-archive-test--toast'.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-stack)
(require 'toko-ui)

(defvar toko-archive-test--toast nil "The arguments of the last `rary-show-toast'.")

(defmacro toko-archive-test--with-board (&rest body)
  "Run BODY in a new board \"A\" of a new database, with a toast mock.
In BODY, `one' and `two' are the nodes of the cards \"One\" and \"Two\"."
  (declare (indent 0) (debug t))
  `(toko-test--with-db
     (let ((rary-animate nil)
           (toko-archive-test--toast nil))
       (cl-letf (((symbol-function 'rary-show-toast)
                  (lambda (&rest args) (setq toko-archive-test--toast args))))
         (with-current-buffer (toko-test--open "A")
           (let ((one (toko-place-card (toko-card-create :title "One")))
                 (two (toko-place-card (toko-card-create :title "Two"))))
             (rary-move-node one 100 200)
             (rary-move-node two 600 200)
             (toko-flush)
             (ignore one two)
             ,@body))))))

(defun toko-archive-test--card (node)
  "Return the card of the placement NODE of the current board."
  (caar (toko--select "SELECT card FROM placements WHERE board = ? AND node = ?"
                      (list toko--board node))))

(defun toko-archive-test--place (node)
  "Return (X Y W H) of the placement NODE of the current board, or nil."
  (car (toko--select "SELECT x, y, w, h FROM placements WHERE board = ? AND node = ?"
                     (list toko--board node))))

(defun toko-archive-test--archived-p (node)
  "Return non-nil when the card of the placement NODE is archived."
  (plist-get (toko-card (toko-archive-test--card node)) :archived))

(defun toko-archive-test--reopen ()
  "Kill the board buffer and open the board again.  Return the new buffer."
  (let ((board toko--board))
    (kill-buffer (current-buffer))
    (set-buffer (toko-open-board board))))

(defun toko-archive-test--button ()
  "Return the Show archived button of the toolbar."
  (cl-find 'toko-archived (cadr (rary-toolbar)) :key (lambda (b) (plist-get b :key))))

(ert-deftest toko-archive-test-keys ()
  "DEL archives, S-<delete> removes from the board, H shows, U restores."
  (should (eq (keymap-lookup toko-board-mode-map "DEL") #'toko-archive))
  (should (eq (keymap-lookup toko-board-mode-map "<delete>") #'toko-archive))
  (should (eq (keymap-lookup toko-board-mode-map "S-<delete>") #'toko-remove-from-board))
  (should (eq (keymap-lookup toko-board-mode-map "H") #'toko-toggle-archived))
  (should (eq (keymap-lookup toko-board-mode-map "U") #'toko-restore)))

(ert-deftest toko-archive-test-keeps-place ()
  "An archive keeps the placement; a reload hides the card; H shows it and persists."
  (toko-archive-test--with-board
    (let ((place (toko-archive-test--place one)))
      (rary-select (list one))
      (execute-kbd-macro (kbd "DEL"))
      (should-not (rary-node one))
      (should (toko-archive-test--archived-p one))
      (toko-flush)
      (should (equal (toko-archive-test--place one) place))
      (should (equal (seq-take toko-archive-test--toast 5)
                     (list "Card archived" :action "Undo"
                           :hint "C-/")))
      (should (equal (butlast rary-panel--title) '("A" "1 card")))
      (should (equal (plist-get (toko-archive-test--button) :tip) "Show 1 archived card (H)"))
      ;; A reload does not show the archived card.
      (toko-archive-test--reopen)
      (should-not (rary-node one))
      (should (rary-node two))
      ;; H shows it, faded, with the badge Archived, at its place.
      (execute-kbd-macro "H")
      (let ((n (rary-node one)))
        (should n)
        (should (equal (list (rary-node-x n) (rary-node-y n)) (seq-take place 2)))
        (should (toko--archived-node-p n))
        (should (eq (plist-get (rary-node-style n) :presence) 'faded))
        (should (equal (plist-get (rary-node-style n) :label) "Archived")))
      (should (eq (plist-get (toko-archive-test--button) :state) 'on))
      (should (equal (plist-get (toko-archive-test--button) :tip) "Hide 1 archived card (H)"))
      (should (equal (butlast rary-panel--title) '("A" "1 card")))
      ;; The choice of the board stays after a reload.
      (toko-archive-test--reopen)
      (should (rary-node one))
      (should (eq (plist-get (toko-archive-test--button) :state) 'on))
      ;; Its action bar has Restore; DEL does nothing on it.
      (should (memq 'toko-restore (mapcar (lambda (b) (plist-get b :key))
                                          (toko--bar-buttons (rary-node one) nil))))
      (rary-select (list one))
      (execute-kbd-macro (kbd "DEL"))
      (should (rary-node one))
      (should (toko-archive-test--archived-p one))
      ;; H again hides it, without a change of the database.
      (execute-kbd-macro "H")
      (should-not (rary-node one))
      (toko-flush)
      (should (equal (toko-archive-test--place one) place))
      (should (toko-archive-test--archived-p one)))))

(ert-deftest toko-archive-test-restore ()
  "U restores a shown archived card in place, as one undo step."
  (toko-archive-test--with-board
    (rary-select (list one))
    (toko-archive)
    (toko-toggle-archived)
    (rary-select (list one))
    (execute-kbd-macro "U")
    (should-not (toko-archive-test--archived-p one))
    (should-not (toko--archived-node-p (rary-node one)))
    (should-not (plist-get (rary-node-style (rary-node one)) :presence))
    (should (equal (butlast rary-panel--title) '("A" "2 cards")))
    (rary-undo)
    (should (toko-archive-test--archived-p one))
    (should (toko--archived-node-p (rary-node one)))
    ;; With the archived cards shown, an archive fades the card in place.
    (toko-restore-cards (list (toko-archive-test--card one)))
    (rary-select (list two))
    (toko-archive)
    (should (rary-node two))
    (should (toko--archived-node-p (rary-node two)))
    (rary-undo)
    (should-not (toko--archived-node-p (rary-node two)))
    (should-not (toko-archive-test--archived-p two))))

(ert-deftest toko-archive-test-toast-undo-last-step ()
  "Undo of the toast undoes the archive when it is the last step: redo works."
  (toko-archive-test--with-board
    (rary-select (list one two))
    (toko-archive)
    (should (equal (car toko-archive-test--toast) "2 cards archived"))
    (funcall (plist-get (cdr toko-archive-test--toast) :callback))
    (should (rary-node one))
    (should (rary-node two))
    (should-not (toko-archive-test--archived-p one))
    (rary-redo)
    (should-not (rary-node one))
    (should (toko-archive-test--archived-p two))
    (rary-undo)
    (should (rary-node one))
    (toko-flush)
    (should (= (caar (toko--select "SELECT count(*) FROM placements")) 2))))

(ert-deftest toko-archive-test-toast-undo-later ()
  "Undo of the toast after another change restores the card as a new step."
  (toko-archive-test--with-board
    (let ((place (toko-archive-test--place one)))
      (rary-select (list one))
      (toko-archive)
      (rary-move-node two 700 300)
      (funcall (plist-get (cdr toko-archive-test--toast) :callback))
      (should (rary-node one))
      (should (equal (list (rary-node-x (rary-node one)) (rary-node-y (rary-node one)))
                     (seq-take place 2)))
      (should-not (toko-archive-test--archived-p one))
      ;; The move of Two stays; an undo archives the card again.
      (should (= (rary-node-x (rary-node two)) 700))
      (rary-undo)
      (should-not (rary-node one))
      (should (toko-archive-test--archived-p one))
      (should (= (rary-node-x (rary-node two)) 700)))))

(ert-deftest toko-archive-test-edges ()
  "The selected edges go with an archive; the edges of an archived card stay for it."
  (toko-archive-test--with-board
    (let* ((three (toko-place-card (toko-card-create :title "Three")))
           (kept (rary-add-edge one two))
           (gone (rary-add-edge two three)))
      (toko-flush)
      (rary-select (list one) (list gone))
      (toko-archive)
      (should-not (rary-edge gone))
      (should-not (rary-edge kept))
      (toko-flush)
      (should (equal (mapcar #'car (toko--select "SELECT id FROM edges")) (list kept)))
      ;; Shown again, the card has its edge.
      (toko-toggle-archived)
      (should (rary-edge kept))
      (toko-toggle-archived)
      (should-not (rary-edge kept))
      (toko-flush)
      (should (equal (mapcar #'car (toko--select "SELECT id FROM edges")) (list kept))))))

(ert-deftest toko-archive-test-remove-from-board ()
  "S-<delete> removes the node and its placement; the card stays in the library."
  (toko-archive-test--with-board
    (let ((card (toko-archive-test--card one)))
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
        (rary-select (list one))
        (execute-kbd-macro (kbd "S-<delete>"))
        (should-not (rary-node one))
        (toko-flush)
        (should-not (toko-archive-test--place one))
        (should (toko-card card))
        (should-not (plist-get (toko-card card) :archived))
        (rary-undo)
        (toko-flush)
        (should (toko-archive-test--place one))
        ;; A shown archived card loses its placement too; undo and redo work.
        (rary-select (list two))
        (toko-archive)
        (toko-toggle-archived)
        (rary-select (list two))
        (toko-remove-from-board)
        (toko-flush)
        (should-not (toko-archive-test--place two))
        (rary-undo)
        (toko-flush)
        (should (toko-archive-test--place two))
        (rary-redo)
        (toko-flush)
        (should-not (toko-archive-test--place two))))))

(ert-deftest toko-archive-test-detach-archived-card ()
  "Detach a hidden or shown archived card with incident arrows, undo, redo and reload."
  (toko-archive-test--with-board
    (let* ((card (toko-archive-test--card one))
           (arrow (rary-add-edge one two :label "incident")))
      (toko-flush)
      (rary-select (list one))
      (toko-archive)
      (toko-flush)
      (should-not (rary-node one))
      (should (toko-archive-test--place one))
      (should (toko--select "SELECT 1 FROM edges WHERE board = ? AND id = ?"
                            (list toko--board arrow)))
      ;; Hidden archive state: detach edits SQL, while undo restores the
      ;; library placement and the edge without showing the card.
      (toko-detach-archived-card card)
      (should-not (toko-archive-test--place one))
      (should-not (toko--select "SELECT 1 FROM edges WHERE board = ? AND id = ?"
                                (list toko--board arrow)))
      (should (plist-get (toko-card card) :archived))
      (rary-undo)
      (should (toko-archive-test--place one))
      (should (toko--select "SELECT 1 FROM edges WHERE board = ? AND id = ?"
                            (list toko--board arrow)))
      (should-not (rary-node one))
      (rary-redo)
      (should-not (toko-archive-test--place one))
      (rary-undo)
      (toko-toggle-archived)
      (should (rary-node one))
      (should (rary-edge arrow))
      ;; Shown archive state has the same undo/redo behavior in the model.
      (toko-detach-archived-card card)
      (should-not (rary-node one))
      (should-not (rary-edge arrow))
      (rary-undo)
      (should (rary-node one))
      (should (rary-edge arrow))
      (rary-redo)
      (toko-flush)
      (should (toko-card card))
      (should-not (toko-archive-test--place one))
      (should-not (toko--select "SELECT 1 FROM edges WHERE board = ? AND id = ?"
                                (list toko--board arrow)))
      ;; A flush and reload keep the detached library card and no arrow.
      (toko-archive-test--reopen)
      (should (toko-card card))
      (should-not (rary-node one))
      (should-not (toko-archive-test--place one))
      (should-not (toko--select "SELECT 1 FROM edges WHERE board = ? AND id = ?"
                                (list toko--board arrow))))))

(ert-deftest toko-archive-test-done ()
  "Archive done cards archives the cards with the tag done in one undo step."
  (toko-archive-test--with-board
    (toko-archive-done)
    (should (equal (car toko-archive-test--toast) "No card with the tag done on this board"))
    (let ((d1 (toko-place-card (toko-card-create :title "D1" :tags '("done"))))
          (d2 (toko-place-card (toko-card-create :title "D2" :tags '("x" "done")))))
      (should (lookup-key (rary-context-menu nil 0 0) [toko-menu-more toko-archive-done]))
      (toko-archive-done)
      (should-not (rary-node d1))
      (should-not (rary-node d2))
      (should (rary-node one))
      (should (equal (car toko-archive-test--toast) "2 cards archived"))
      (rary-undo)
      (should (rary-node d1))
      (should (rary-node d2))
      (should-not (toko-archive-test--archived-p d1)))))

(ert-deftest toko-archive-test-empty-hint ()
  "A board with only archived cards says so in its empty hint."
  (toko-archive-test--with-board
    (should (equal (car rary-panel--hint) "This board is empty"))
    (rary-select (list one two))
    (toko-archive)
    (should (equal (car rary-panel--hint) "All cards are archived"))
    (should (equal (butlast rary-panel--title) '("A" "0 cards")))
    (rary-undo)
    (should (equal (car rary-panel--hint) "This board is empty"))))

(ert-deftest toko-archive-test-boards-and-library ()
  "An archive from the library or a board hides the card on the other boards."
  (toko-archive-test--with-board
    (let* ((card (toko-archive-test--card one))
           (a (current-buffer))
           (b (toko-test--open "B")))
      (with-current-buffer b
        (toko-place-card card)
        (toko-flush))
      (with-temp-buffer
        (toko-library-archive card))
      (should-not (rary-node one))
      (with-current-buffer b
        (should-not (toko--card-node card)))
      (with-temp-buffer
        (toko-library-archive card))
      (should (rary-node one))
      (with-current-buffer b
        (should (toko--card-node card)))
      ;; An archive and its undo on board A show on board B.
      (set-buffer a)
      (rary-select (list one))
      (toko-archive)
      (with-current-buffer b
        (should-not (toko--card-node card)))
      (rary-undo)
      (with-current-buffer b
        (should (toko--card-node card)))
      ;; A place of an archived card from the library brings it back.
      (toko-archive)
      (with-current-buffer b
        (toko-place-card card)
        (should (toko--card-node card)))
      (should-not (plist-get (toko-card card) :archived))
      (should (rary-node one)))))

(ert-deftest toko-archive-test-stack ()
  "DEL on a stack archives its cards."
  (toko-archive-test--with-board
    (let ((e (rary-add-edge one two)))
      (ignore e)
      (let ((stack (toko-stack-collapse one)))
        (rary-select (list stack))
        (toko-archive)
        (should-not (toko-stack--row stack))
        (should (toko-archive-test--archived-p one))
        (should (toko-archive-test--archived-p two))
        (should (equal (car toko-archive-test--toast) "2 cards archived"))
        (should-not (rary-nodes))))))

(ert-deftest toko-archive-test-chain-context ()
  "Whole chain does not send an archived card of the thread."
  (toko-test--with-db
    (let* ((q (toko-card-create :title "Question" :body "Q text."))
           (a (toko-card-create :title "Answer" :body "A text."))
           (f (toko-card-create :title "Follow-up" :body "F text.")))
      (toko-thread-add q nil "question")
      (toko-thread-add a q "answer" "fake")
      (toko-thread-add f a "question")
      (should (equal (toko-agent--context-cards f 'chain) (list q a f)))
      (toko-card-update a :archived t)
      (should (equal (toko-agent--context-cards f 'chain) (list q f)))
      (should-not (string-match-p "A text" (toko-agent-context-prompt f 'chain))))))

(provide 'toko-archive-test)
;;; toko-archive-test.el ends here
