;;; toko-tidy-test.el --- Tests of the edge states and of Tidy board  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The colors of the edges of the
;; sends (`toko-agent--color-edges') and `toko-tidy-board'.  Each test
;; has a new database in a temporary directory (the macros of
;; toko-test.el).

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-send-test (expand-file-name "toko-send-test" (file-name-directory (macroexp-file-name))))
(require 'toko-stack)

;;; The state of a send on its edge

(defun toko-tidy-test--color (state)
  "Return the color of STATE in the current look."
  (toko-agent--status-color (nth 2 (assq state toko-agent--status-looks)) (toko-dark-p)))

(defun toko-tidy-test--edge-to (node)
  "Return the first edge to NODE."
  (cl-find node (rary-edges) :key #'rary-edge-to :test #'equal))

(ert-deftest toko-tidy-test-answered-color ()
  "A running send has the accent on its flow edge; the answer edge is green, also in the database."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((live (toko-send-to-agent (rary-node q) "fake"))
                 (edge (toko-tidy-test--edge-to live)))
            (should (eq (rary-edge-kind edge) 'flow))
            (should (eql (rary-edge-color edge) (toko-tidy-test--color 'running)))
            (should (toko-test--wait (lambda () (null (rary-node live)))))
            (let ((edge (toko-tidy-test--edge-to (rary-node-id (toko-test--answer-node q)))))
              (should (eql (rary-edge-color edge) (toko-tidy-test--color 'answered)))
              (should (eql (plist-get (rary-edge-data edge) :toko-color) (rary-edge-color edge)))
              (toko-flush)
              (should (eql (caar (toko--select "SELECT color FROM edges")) (rary-edge-color edge))))))))))

(ert-deftest toko-tidy-test-choose-color ()
  "An answer with choices is amber; it is green after a choice."
  (toko-send-test--with-choice-answer
    (let ((edge (toko-tidy-test--edge-to answer)))
      (should (eql (rary-edge-color edge) (toko-tidy-test--color 'choose)))
      (let ((reply (toko-agent-choose answer 1)))
        (should (eql (rary-edge-color edge) (toko-tidy-test--color 'answered)))
        (should (toko-send-test--wait-answers reply 1))))))

(ert-deftest toko-tidy-test-reply-status-color ()
  "Status needs-input is amber without choices; status failed has the failed look, also after a reopen."
  (toko-send-test--with-reply "---\nstatus: needs-input\n---\nWhich folder?"
    (let ((edge (toko-tidy-test--edge-to answer)))
      (should (equal (plist-get (toko-card (toko--node-card (rary-node answer))) :title)
                     "Answer: Refactor the parser"))
      (should (eql (rary-edge-color edge) (toko-tidy-test--color 'choose)))
      (should (eq (plist-get (toko--context-button (rary-node answer)) :key) 'toko-reply))))
  (toko-send-test--with-reply "---\ntitle: No tests\nstatus: failed\n---\nThe tests do not run."
    (let ((edge (toko-tidy-test--edge-to answer))
          (card (toko--node-card (rary-node answer)))
          (board toko--board))
      (should (eq (toko-agent-card-status card) 'failed))
      (should (eql (rary-edge-color edge) (toko-tidy-test--color 'failed)))
      (should (eq (rary-edge-kind edge) 'dashed))
      (toko-flush)
      (kill-buffer)
      (with-current-buffer (toko-open-board board)
        (should (eql (rary-edge-color (toko-tidy-test--edge-to (rary-node-id (toko--card-node card))))
                     (toko-tidy-test--color 'failed)))))))

(ert-deftest toko-tidy-test-failed-color ()
  "A failed send has a red dashed edge."
  (toko-test--with-db
    (pcase-let* ((`(,buf ,q) (toko-test--agent-board))
                 (toko-agents `(("fake" :kind plain :program ,toko-test--fake-agent)))
                 (toko-agent--confirmed nil)
                 (process-environment (append '("FAKE_AGENT_DELAY=0" "FAKE_AGENT_FAIL=1")
                                              process-environment)))
      (with-current-buffer buf
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
          (let* ((live (toko-send-to-agent (rary-node q) "fake"))
                 (run (gethash live toko-agent--runs))
                 (edge (toko-tidy-test--edge-to live)))
            (should (toko-test--wait (lambda () (eq (rary-edge-kind edge) 'dashed))))
            (should-not (process-live-p (plist-get run :process)))
            (should (eql (rary-edge-color edge) (toko-tidy-test--color 'failed)))
            (toko-agent-stop live)))))))

(ert-deftest toko-tidy-test-user-color ()
  "A color of the user stays; a toko color follows the light or dark look."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((a (toko--card-node (toko-test--send q)))
                 (edge (toko-tidy-test--edge-to (rary-node-id a))))
            (toko-set-appearance 'dark)
            (should (eql (rary-edge-color edge) (toko-agent--status-color "emerald" t)))
            (toko-set-appearance 'light)
            (should (eql (rary-edge-color edge) (toko-agent--status-color "emerald" nil)))
            (rary-update-edge (rary-edge-id edge) :color #x123456)
            (toko-agent--color-edges)
            (toko-set-appearance 'dark)
            (should (eql (rary-edge-color edge) #x123456))
            (let ((toko-agent-status-colors nil))
              (toko-agent--color-edges))
            (should (eql (rary-edge-color edge) #x123456))))))))

(ert-deftest toko-tidy-test-option-and-reopen ()
  "With `toko-agent-status-colors' nil an answer edge has no color; a board that opens gets the colors."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (let ((board (buffer-local-value 'toko--board buf))
              (a nil))
          (with-current-buffer buf
            (let ((toko-agent-status-colors nil))
              (setq a (toko-test--send q))
              (should-not (rary-edge-color (toko-tidy-test--edge-to (rary-node-id (toko--card-node a)))))))
          (let ((kill-buffer-query-functions nil))
            (kill-buffer buf))
          (should-not (caar (toko--select "SELECT color FROM edges")))
          (with-current-buffer (toko-open-board board)
            (should (eql (rary-edge-color (toko-tidy-test--edge-to (rary-node-id (toko--card-node a))))
                         (toko-tidy-test--color 'answered)))))))))

;;; Tidy board

(defun toko-tidy-test--card (title x y &optional h)
  "Place a new card TITLE at X, Y (height H) and return its node."
  (let ((id (toko-place-card (toko-card-create :title title))))
    (rary-move-node id x y)
    (when h
      (rary-update-node id :h h))
    id))

(defun toko-tidy-test--places ()
  "Return an alist (ID X Y) of all nodes."
  (mapcar (lambda (n) (list (rary-node-id n) (rary-node-x n) (rary-node-y n))) (rary-nodes)))

(defun toko-tidy-test--before-p (a b)
  "Return non-nil when node A comes before node B in reading order."
  (toko-agent--read-before-p (take 2 (toko-test--box a)) (take 2 (toko-test--box b))))

(ert-deftest toko-tidy-test-board ()
  "Tidy board: blocks in rows, a chain in a column, plans under it, a group kept, one undo step."
  (toko-test--with-db
    (let ((buf (toko-test--open "A"))
          (rary-animate nil))
      (with-current-buffer buf
        (let* ((q (toko-tidy-test--card "Q" 0 0 133))
               (a (toko-tidy-test--card "A" 900 400 150))
               (r (toko-tidy-test--card "R" 100 700))
               (p (toko-tidy-test--card "Plan" 50 1500))
               (pa (toko-tidy-test--card "Plan answer" 700 1800))
               (s1 (toko-tidy-test--card "S1" 1500 0))
               (g1 (toko-tidy-test--card "G1" 2000 300))
               (g2 (toko-tidy-test--card "G2" 2300 500))
               (s2 (toko-tidy-test--card "S2" 300 2600))
               (e-qa (rary-add-edge q a :data '(:from-side "left" :to-side "top")))
               (e-ar (rary-add-edge a r :data '(:from-side "right")))
               (e-qp (rary-add-edge q p :label "plan"))
               (_ (rary-add-edge p pa))
               (group (rary-group (list g1 g2)))
               (before (toko-tidy-test--places))
               (inside (mapcar (lambda (id) (list (- (rary-node-x (rary-node id)) (rary-node-x (rary-node g1)))
                                                  (- (rary-node-y (rary-node id)) (rary-node-y (rary-node g1)))))
                               (list group g2))))
          (should (= (toko-tidy-board) 4))
          ;; No two nodes overlap, but a group and its members.
          (dolist (m (rary-nodes))
            (dolist (n (rary-nodes))
              (let ((a (rary-node-id m)) (b (rary-node-id n)))
                (unless (or (equal a b) (member group (list a b)))
                  (should-not (toko-test--overlap-p a b))))))
          (dolist (id (list q a r p pa s1 s2))
            (should (= 0 (% (rary-node-x (rary-node id)) 20)))
            (should (= 0 (% (rary-node-y (rary-node id)) 20))))
          ;; The top left corner stays.
          (should (equal (take 2 (toko-test--box q)) '(0 0)))
          (pcase-let ((`(,qx ,qy ,qr ,qb) (toko-test--box q)))
            ;; The chain: a column at the right of its question.
            (should (equal (take 2 (toko-test--box a)) (list (+ qr 120) qy)))
            (should (= (rary-node-x (rary-node r)) (+ qr 120)))
            (should (>= (rary-node-y (rary-node r)) (+ (nth 3 (toko-test--box a)) 60)))
            ;; The plan: under the chain, with its answer at its right.
            (should (= (rary-node-x (rary-node p)) qx))
            (should (>= (rary-node-y (rary-node p)) (+ (max qb (nth 3 (toko-test--box r))) 60)))
            (should (equal (take 2 (toko-test--box pa))
                           (list (+ (nth 2 (toko-test--box p)) 120) (rary-node-y (rary-node p))))))
          ;; The edges start at the right side, a plan at the bottom.
          (should (equal (plist-get (rary-edge-data (rary-edge e-qa)) :from-side) "right"))
          (should-not (plist-member (rary-edge-data (rary-edge e-qa)) :to-side))
          (should-not (plist-get (rary-edge-data (rary-edge e-ar)) :from-side))
          (should (equal (plist-get (rary-edge-data (rary-edge e-qp)) :from-side) "bottom"))
          ;; The group keeps its inside.
          (should (equal inside (mapcar (lambda (id) (list (- (rary-node-x (rary-node id)) (rary-node-x (rary-node g1)))
                                                           (- (rary-node-y (rary-node id)) (rary-node-y (rary-node g1)))))
                                        (list group g2))))
          ;; The reading order stays: Q, S1, the group, S2.
          (should (toko-tidy-test--before-p q s1))
          (should (toko-tidy-test--before-p s1 group))
          (should (toko-tidy-test--before-p group s2))
          ;; One undo step brings all back.
          (rary-undo)
          (should (equal (toko-tidy-test--places) before))
          (should (equal (rary-edge-data (rary-edge e-qa)) '(:from-side "left" :to-side "top"))))))))

(ert-deftest toko-tidy-test-rows ()
  "The blocks go in rows as wide as the window at zoom 1, in reading order."
  (toko-test--with-db
    (let ((buf (toko-test--open "A"))
          (rary-animate nil))
      (with-current-buffer buf
        (let* ((ids (cl-loop for i below 5
                             collect (toko-tidy-test--card (format "C%d" i) 0 (* i 300))))
               (w (rary-node-w (rary-node (car ids))))
               (h (rary-node-h (rary-node (car ids))))
               (row2 (* 20 (ceiling (+ h 120) 20))))
          (should (< (+ w 120 w 120 w) 1000 (+ w 120 w 120 w 120 w)))
          (should (= (toko-tidy-board) 5))
          (should (equal (mapcar (lambda (id) (take 2 (toko-test--box id))) ids)
                         (list (list 0 0) (list (+ w 120) 0) (list (* 2 (+ w 120)) 0)
                               (list 0 row2) (list (+ w 120) row2)))))))))

(ert-deftest toko-tidy-test-selection ()
  "With two or more selected nodes, only they move; a collapsed stack is one block."
  (toko-test--with-db
    (let ((buf (toko-test--open "A"))
          (rary-animate nil))
      (with-current-buffer buf
        (let* ((s1 (toko-tidy-test--card "S1" 400 500))
               (s2 (toko-tidy-test--card "S2" 2000 1500))
               (k1 (toko-tidy-test--card "K1" 3000 100))
               (k2 (toko-tidy-test--card "K2" 3400 100))
               (other (toko-tidy-test--card "Other" 1000 900))
               (_ (rary-add-edge k1 k2))
               (stack (toko-stack-collapse k1))
               (face (car (toko-stack--row stack)))
               (kept (toko-test--box other))
               (corner (lambda () (cl-loop for id in (list s1 s2 face)
                                           minimize (rary-node-x (rary-node id)) into x
                                           minimize (rary-node-y (rary-node id)) into y
                                           finally return (list x y))))
               (start (mapcar (lambda (v) (* 20 (ceiling v 20))) (funcall corner))))
          (rary-select (list s1 s2 face))
          (should (= (call-interactively #'toko-tidy-board) 3))
          (should (equal (toko-test--box other) kept))
          (should (equal (funcall corner) start))
          (should (toko-tidy-test--before-p face s1))
          (should (toko-tidy-test--before-p s1 s2))
          (dolist (pair (list (cons s1 s2) (cons s1 face) (cons s2 face) (cons s1 other) (cons s2 other)))
            (should-not (toko-test--overlap-p (car pair) (cdr pair)))))))))

(provide 'toko-tidy-test)
;;; toko-tidy-test.el ends here
