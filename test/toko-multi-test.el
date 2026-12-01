;;; toko-multi-test.el --- Tests of a send of several cards  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The selection in reading order, the
;; prompt and the answer of a send of several cards (Together), One per
;; card, the Send dialog of a selection, C-u a and Send later.  Each test
;; has a new database in a temporary directory (the macros of
;; toko-test.el).

;;; Code:

(require 'ert)
(require 'ert-x)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-ui-test (expand-file-name "toko-ui-test" (file-name-directory (macroexp-file-name))))
(require 'toko-stack)

(defun toko-multi-test--cards ()
  "Add three cards to the current board and return their node IDs.
The reading order is C (top), A (middle, left), B (middle, right): the
list is (A B C)."
  (let ((a (toko-place-card (toko-card-create :title "A title" :body "A body")))
        (b (toko-place-card (toko-card-create :title "B title" :body "B body")))
        (c (toko-place-card (toko-card-create :title "C title" :body "C body"))))
    (rary-move-node a 100 500)
    (rary-move-node b 600 500)
    (rary-move-node c 900 100)
    (toko-flush)
    (list a b c)))

(defun toko-multi-test--answers (node)
  "Return the answer cards of the card of NODE, the oldest first."
  (cl-remove-if-not (lambda (c) (equal (plist-get (toko-thread-row c) :role) "answer"))
                    (toko-thread-children (toko--node-card (rary-node node)))))

(defun toko-multi-test--sources (answer)
  "Return the node IDs of the edges that go to the node of the card ANSWER, sorted."
  (let ((id (rary-node-id (toko--card-node answer))))
    (sort (mapcar #'rary-edge-from
                  (cl-remove-if-not (lambda (e) (equal (rary-edge-to e) id)) (rary-node-edges id)))
          #'string<)))

(defconst toko-multi-test--prompt
  "## Question\n\nC title\n\nC body\n\n## Question\n\nA title\n\nA body\n\n## Question\n\nB title\n\nB body"
  "The prompt of the cards of `toko-multi-test--cards', Together.")

(ert-deftest toko-multi-test-together ()
  "Together: the prompt in reading order, one run, an edge from each card."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (pcase-let* ((`(,a ,b ,c) (toko-multi-test--cards))
                       (frame (progn (rary-group (list q) "Group")
                                     (rary-node-id (cl-find 'frame (rary-nodes) :key #'rary-node-kind))))
                       (toko-agent-notify 'never))
            ;; The selection: in reading order, without the group.
            (rary-select (list b frame a c))
            (should (equal (mapcar #'rary-node-id (toko-agent-selected-cards)) (list c a b)))
            (should (equal (toko-agent-context-prompt (toko--node-card (rary-node c)) 'chain
                                                      (mapcar (lambda (n) (toko--node-card (rary-node n)))
                                                              (list c a b)))
                           toko-multi-test--prompt))
            ;; One card: as before.
            (rary-select (list frame a))
            (should (equal (rary-node-id (toko-agent--selection)) a))
            (rary-select (list b frame a c))
            (let* ((live (toko-agent-send (toko-agent--selection) "fake"))
                   (run (gethash live toko-agent--runs)))
              (should (equal (plist-get run :question) c))
              (should (= (length (plist-get run :cards)) 3))
              (should (= (length (toko-agent-runs)) 1))
              (should (toko-test--wait (lambda () (toko-multi-test--answers c)) 20)))
            (let ((answer (car (toko-multi-test--answers c))))
              ;; The first card is the question of the thread.
              (should (equal (plist-get (toko-thread-row answer) :parent) (toko--node-card (rary-node c))))
              (should-not (toko-multi-test--answers a))
              (should (equal (toko-multi-test--sources answer) (sort (list a b c) #'string<)))
              ;; The fake agent got the whole prompt on its input.
              (should (string-match-p (format "The prompt has %d characters"
                                              (length toko-multi-test--prompt))
                                      (plist-get (toko-card answer) :body))))))))))

(ert-deftest toko-multi-test-dialog ()
  "The Send dialog of 3 cards: Together by default, One per card, C-u a."
  (toko-test--with-db
    (pcase-let ((`(,buf ,_q) (toko-test--agent-board)))
      (toko-ui-test--with-agents
        (with-current-buffer buf
          (pcase-let ((`(,a ,b ,c) (toko-multi-test--cards)))
            (rary-select (list a b c))
            (call-interactively #'toko-send-to-agent)
            (should (equal (plist-get (rary-panel) :title) "Send 3 cards"))
            (should (equal (toko-ui-test--labels 'cards) '("Together" "One per card")))
            (should (eq (toko-ui-test--value 'cards) 'together))
            ;; Together: no Context row; the size and the preview of the cards.
            (should-not (toko-ui-test--item 'context))
            (should (equal (plist-get (car (last (plist-get (rary-panel) :sections))) :label)
                           (format "Cards · 3 in one prompt · ~%d tokens"
                                   (round (length toko-multi-test--prompt) 4.0))))
            (should (equal (plist-get (cl-find 'code (plist-get (car (last (plist-get (rary-panel) :sections)))
                                                                :items)
                                               :key (lambda (i) (plist-get i :face)))
                                      :text)
                           "## Question\nC title"))
            (should (equal (toko-ui-test--command) (concat toko-test--fake-agent " -p --output-format stream-json --verbose --include-partial-messages")))
            ;; One per card: the Context row, no preview, 3 sends.
            (rary-panel--set 'cards 'each)
            (should (toko-ui-test--item 'context))
            (should (string-prefix-p "Cards · 3 sends · "
                                     (plist-get (car (last (plist-get (rary-panel) :sections))) :label)))
            (should-not (cl-find 'code (plist-get (car (last (plist-get (rary-panel) :sections))) :items)
                                 :key (lambda (i) (plist-get i :face))))
            ;; The first send runs 1 s: it must still run when the test reads the queue.
            (let ((process-environment (cons "FAKE_AGENT_DELAY=1" process-environment)))
              (rary-panel-accept))
            (should-not (rary-panel))
            (should (equal (mapcar (lambda (r) (list (plist-get r :card) (plist-get r :queued)))
                                   (toko-agent-runs))
                           (list (list (toko--node-card (rary-node c)) nil)
                                 (list (toko--node-card (rary-node a)) 1)
                                 (list (toko--node-card (rary-node b)) 2))))
            (should (toko-test--wait (lambda () (toko-multi-test--answers b)) 20))
            (let ((times (mapcar (lambda (n) (plist-get (toko-thread-row (car (toko-multi-test--answers n)))
                                                        :created))
                                 (list c a b))))
              (should (equal times (sort (copy-sequence times) #'<))))
            ;; C-u a with a selection: Together.  The send runs 1 s: it
            ;; must still run when the test reads it.
            (rary-select (list a b))
            (let ((current-prefix-arg '(4))
                  (process-environment (cons "FAKE_AGENT_DELAY=1" process-environment)))
              (call-interactively #'toko-send-to-agent))
            (should-not (rary-panel))
            (should (= (length (plist-get (gethash (plist-get (car (toko-agent-runs)) :live) toko-agent--runs)
                                          :cards))
                       2))
            (should (toko-test--wait (lambda () (= (length (toko-multi-test--answers a)) 2)) 20))
            (should (equal (toko-multi-test--sources (car (last (toko-multi-test--answers a))))
                           (sort (list a b) #'string<)))
            ;; The Send button of the action bar keeps a selection of cards.
            (rary-select (list a b))
            (cl-letf (((symbol-function 'toko-send-dialog) (lambda (node &rest _) node)))
              (should (equal (mapcar #'rary-node-id (toko-agent-send-button b)) (list a b)))
              (should (equal (rary-node-id (toko-agent-send-button c)) c))
              (should (equal (rary-selected-nodes) (list c))))))))))

(ert-deftest toko-multi-test-later ()
  "Send later: Together is one scheduled send with its cards; One per card is one per card."
  (toko-test--with-db
    (pcase-let ((`(,buf ,_q) (toko-test--agent-board)))
      (toko-ui-test--with-agents
        (with-current-buffer buf
          (pcase-let* ((`(,a ,b ,c) (toko-multi-test--cards))
                       (cards (mapcar (lambda (n) (toko--node-card (rary-node n))) (list c a b))))
            (rary-select (list a b c))
            (call-interactively #'toko-send-to-agent)
            (rary-panel--set 'when 'hour)
            (should (string-prefix-p "Sends " (plist-get (rary-panel) :footer)))
            (rary-panel-accept)
            (should (equal (toko--select "SELECT card, cards FROM scheduled")
                           `((,(car cards) ,(json-serialize (vconcat cards))))))
            (toko-queue-cancel (caar (toko--select "SELECT id FROM scheduled")))
            ;; One per card: one row per card, in reading order.
            (rary-select (list a b c))
            (call-interactively #'toko-send-to-agent)
            (rary-panel--set 'cards 'each)
            (rary-panel--set 'when 'hour)
            (rary-panel-accept)
            (should (equal (toko--select "SELECT card, cards FROM scheduled ORDER BY id")
                           (mapcar (lambda (c) (list c nil)) cards)))
            (dolist (row (toko--select "SELECT id FROM scheduled"))
              (toko-queue-cancel (car row)))
            ;; At its time, the Together send runs with its cards.
            (toko-agent-send (mapcar #'rary-node (list c a b)) "fake" :when (+ (float-time) 1))
            (should (toko-test--wait (lambda () (toko-multi-test--answers c)) 20))
            (should (equal (toko-multi-test--sources (car (toko-multi-test--answers c)))
                           (sort (list a b c) #'string<)))
            (should-not (toko--select "SELECT 1 FROM scheduled"))))))))

;;; Sends of cards that a stack hides

(defun toko-multi-test--card (node)
  "Return the card of NODE, a node ID of the current board."
  (toko--node-card (rary-node node)))

(defun toko-multi-test--stack (show &rest nodes)
  "Collapse the cards of NODES into a stack with SHOW.  Return its ID."
  (toko-stack--make (list :id (toko--new-id "s") :show show
                          :members (mapcar #'toko-multi-test--card nodes))))

(defmacro toko-multi-test--with-prompts (&rest body)
  "Run BODY; the variable `prompts' gets the prompts that the sends write."
  (declare (indent 0) (debug t))
  `(let ((prompts nil)
         (real (symbol-function 'process-send-string)))
     (cl-letf (((symbol-function 'process-send-string)
                (lambda (proc string)
                  (push string prompts)
                  (funcall real proc string))))
       ,@body)))

(ert-deftest toko-multi-test-together-hidden ()
  "A Together send of cards that one stack or two stacks hide runs.
The prompt has the cards in reading order, each stack collapses again,
and the answer is on the board."
  (dolist (two '(nil t))
    (toko-test--with-db
      (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
        (toko-test--with-fake-claude
          (with-current-buffer buf
            (pcase-let* ((`(,a ,b ,c) (toko-multi-test--cards))
                         (toko-agent-notify 'never))
              (toko-multi-test--with-prompts
                ;; A scheduled send of C A B; then stacks hide A and B.
                (toko-agent-send (mapcar #'rary-node (list c a b)) "fake" :when (+ (float-time) 1))
                (let ((stacks (if two
                                  (list (toko-multi-test--stack 'none a q)
                                        ;; Show: First shows D and hides B.
                                        (toko-multi-test--stack
                                         'first (toko-place-card (toko-card-create :title "D")) b))
                                (list (toko-multi-test--stack 'none a b)))))
                  (should-not (rary-node a))
                  (should-not (rary-node b))
                  (should (toko-test--wait (lambda () (toko-multi-test--answers c)) 20))
                  (should (equal prompts (list toko-multi-test--prompt)))
                  ;; The stacks hide their cards again.
                  (should-not (rary-node a))
                  (should-not (rary-node b))
                  (should (equal (toko-stack-hiding (toko-multi-test--card-id a)) (car stacks)))
                  (should (equal (toko-stack-hiding (toko-multi-test--card-id b)) (car (last stacks))))
                  (should (toko--card-node (car (toko-multi-test--answers c)))))))))))))

(defun toko-multi-test--card-id (node)
  "Return the card of the placement NODE of the current board, also a hidden one."
  (caar (toko--select "SELECT card FROM placements WHERE board = ? AND node = ?"
                      (list toko--board node))))

(ert-deftest toko-multi-test-queued-hidden ()
  "A queued Together send whose cards went into a stack runs."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (pcase-let* ((`(,a ,b ,c) (toko-multi-test--cards))
                       (toko-agent-notify 'never))
            (toko-multi-test--with-prompts
              (let ((process-environment (cons "FAKE_AGENT_DELAY=1" process-environment)))
                (toko-agent-send (rary-node q) "fake"))
              (let* ((live (toko-agent-send (mapcar #'rary-node (list c a b)) "fake"))
                     (_ (should (plist-get (gethash live toko-agent--runs) :queued)))
                     ;; Show: First shows C (the question) and hides A and B.
                     (stack (toko-multi-test--stack 'first c a b)))
                (should (rary-node c))
                (should (toko-test--wait (lambda () (toko-multi-test--answers c)) 20))
                (should (member toko-multi-test--prompt prompts))
                (should-not (rary-node a))
                (should-not (rary-node b))
                (should (equal (toko-stack-hiding (toko-multi-test--card-id a)) stack))
                (should (toko--card-node (car (toko-multi-test--answers c))))))))))))

(defun toko-multi-test--answers-of (card)
  "Return the answer cards of CARD, the oldest first."
  (cl-remove-if-not (lambda (c) (equal (plist-get (toko-thread-row c) :role) "answer"))
                    (toko-thread-children card)))

(ert-deftest toko-multi-test-run-again-hidden ()
  "Run again of a failed send whose question card went into a stack runs at the same place."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((toko-agent-notify 'never)
                 (card (toko-multi-test--card q))
                 (live (let ((process-environment (cons "FAKE_AGENT_FAIL=1" process-environment)))
                         (toko-agent-send (rary-node q) "fake")))
                 (other (toko-place-card (toko-card-create :title "Other"))))
            (should (toko-test--wait
                     (lambda () (not (process-live-p (plist-get (gethash live toko-agent--runs) :process))))))
            (let* ((x (rary-node-x (rary-node live)))
                   (y (rary-node-y (rary-node live)))
                   (stack (toko-multi-test--stack 'last q other))
                   (again (progn (should-not (rary-node q))
                                 (toko-agent-run-again live))))
              (should (equal (list (rary-node-x (rary-node again)) (rary-node-y (rary-node again)))
                             (list x y)))
              (should-not (rary-node q))
              (should (toko-test--wait (lambda () (toko-multi-test--answers-of card))))
              (should (equal (car (last (toko-stack-members stack)))
                             (car (toko-multi-test--answers-of card)))))))))))

(ert-deftest toko-multi-test-answer-hidden ()
  "The answer of a Together send gets an edge from a card that a stack hides."
  (toko-test--with-db
    (pcase-let ((`(,buf ,_q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (pcase-let* ((`(,a ,b ,c) (toko-multi-test--cards))
                       (toko-agent-notify 'never)
                       (live (let ((process-environment (cons "FAKE_AGENT_DELAY=1" process-environment)))
                               (toko-agent-send (mapcar #'rary-node (list c a b)) "fake")))
                       ;; The 2nd and the 3rd card go into a stack while the send runs.
                       (stack (toko-multi-test--stack 'none a b)))
            (should (rary-node live))
            (should (toko-test--wait (lambda () (toko-multi-test--answers c)) 20))
            (let ((answer (rary-node-id (toko--card-node (car (toko-multi-test--answers c))))))
              (toko-flush)
              (should (equal (sort (mapcar #'car (toko--select "SELECT src FROM edges WHERE dst = ?"
                                                               (list answer)))
                                   #'string<)
                             (sort (list a b c) #'string<)))
              ;; The stack node shows the edges of its cards.
              (should-not (rary-node a))
              (should (cl-find-if (lambda (e) (and (equal (rary-edge-from e) stack)
                                                   (equal (rary-edge-to e) answer)))
                                  (rary-edges)))
              ;; After an expand, the edges go from the cards.
              (toko-stack-expand stack)
              (should (equal (toko-multi-test--sources (toko--node-card (rary-node answer)))
                             (sort (list a b c) #'string<))))))))))

(provide 'toko-multi-test)
;;; toko-multi-test.el ends here
