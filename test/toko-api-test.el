;;; toko-api-test.el --- Tests of toko-api, toko-card and Send each  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  `toko-api' (the verbs of the
;; agents), the script skills/toko-board/toko-card with a fake
;; emacsclient and with the real one, the variables of an agent run and
;; `toko-send-each'.  Each test has a new database in a temporary
;; directory (the macros of toko-test.el).  A test that needs an Emacs
;; server starts it with a temporary socket folder and stops it.

;;; Code:

(require 'ert)
(require 'server)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-api)
(require 'toko-queue)

(defconst toko-api-test--script
  (expand-file-name "../skills/toko-board/toko-card" (file-name-directory (macroexp-file-name)))
  "The script toko-card.")

(defmacro toko-api-test--with-server (&rest body)
  "Run BODY with an Emacs server in a temporary socket folder, then stop it."
  (declare (indent 0) (debug t))
  `(let ((server-socket-dir (make-temp-file "toko-server-" t)))
     (unwind-protect
         (progn ,@body)
       (when (process-live-p server-process)
         (server-start t t))
       (delete-directory server-socket-dir t))))

(defun toko-api-test--node (title tags x y)
  "Add a card TITLE with TAGS on the current board at X, Y.  Return its node."
  (let ((id (toko-place-card (toko-card-create :title title :tags tags))))
    (rary-move-node id x y)
    (rary-node id)))

(ert-deftest toko-api-test-card-add ()
  "card-add: the card, its tags, the edge plan, a column of cards under FROM."
  (toko-test--with-db
    (pcase-let* ((`(,buf ,q) (toko-test--agent-board))
                 (from (with-current-buffer buf (toko--node-card (rary-node q))))
                 (c1 (toko-api "card-add" from from " Step 1 " "Body one." "Agent-Pi, test,test"))
                 (c2 (toko-api "card-add" from from "Step 2" "" "")))
      (should (equal (plist-get (toko-card c1) :title) "Step 1"))
      (should (equal (plist-get (toko-card c1) :body) "Body one."))
      (should (equal (plist-get (toko-card c1) :tags) ":agent-pi:test:"))
      (should (eq (plist-get (toko-card c1) :format) toko-default-format))
      (with-current-buffer buf
        (let ((qn (rary-node q))
              (n1 (toko--card-node c1))
              (n2 (toko--card-node c2)))
          (should (cl-find-if (lambda (e) (and (equal (rary-edge-from e) q) (equal (rary-edge-label e) "plan")))
                              (rary-node-edges (rary-node-id n1))))
          ;; The first card under FROM, at its left; the second under the first:
          ;; the answer of a step has room at its right.
          (should (= (rary-node-x n1) (rary-node-x qn)))
          (should (>= (rary-node-y n1) (+ (rary-node-y qn) (rary-node-h qn) toko-agent--row-gap)))
          (should (= (rary-node-x n2) (rary-node-x n1)))
          (should (>= (rary-node-y n2) (+ (rary-node-y n1) (rary-node-h n1) toko-agent--row-gap)))
          ;; The board saved them.
          (should (equal (toko-card-boards c2) (list toko--board))))))))

(ert-deftest toko-api-test-errors ()
  "The bad calls of toko-api are user errors."
  (toko-test--with-db
    (pcase-let* ((`(,buf ,q) (toko-test--agent-board))
                 (from (with-current-buffer buf (toko--node-card (rary-node q))))
                 (away (toko-card-create :title "Not on a board")))
      (dolist (args `((card-add ,from ,from "T" "" "")
                      ("card-add" ,from ,from "T" "" nil)
                      ("card-add" ,from ,from "T" 1 "")
                      ("rm" ,from)
                      ("card-add" ,from "T" "" "")
                      ("card-add" ,from "x y" "T" "" "")
                      ("card-add" "c(1)" ,from "T" "" "")
                      ("card-add" ,away ,away "T" "" "")
                      ("card-add" ,from ,from "  " "" "")
                      ("card-add" ,from ,from ,(make-string 201 ?a) "" "")
                      ("card-add" ,from ,from "T" ,(make-string 20001 ?a) "")
                      ("card-add" ,from ,from "T" "" "a,b,c,d,e,f")
                      ("card-link" ,from ,from ,away)
                      ("card-link" ,from ,from)
                      ("agents" "x")))
        (should-error (apply #'toko-api args) :type 'user-error))
      (should (equal (cadr (should-error (toko-api "card-add" away away "T" "" "") :type 'user-error))
                     (format "No open board has the card %s of the run and %s" away away)))
      ;; Nothing was added.
      (should (= (caar (toko--select "SELECT count(*) FROM cards")) 2)))))

(ert-deftest toko-api-test-board-of-run ()
  "card-add and card-link change only the board of the card of the run."
  (toko-test--with-db
    (pcase-let* ((`(,buf ,q) (toko-test--agent-board))
                 (run (with-current-buffer buf (toko--node-card (rary-node q))))
                 (other (toko-card-create :title "On board B")))
      (with-current-buffer (toko-test--open "B")
        (toko-place-card other))
      (should (equal (cadr (should-error (toko-api "card-add" run other "T" "" "") :type 'user-error))
                     (format "No open board has the card %s of the run and %s" run other)))
      (should-error (toko-api "card-link" run run other) :type 'user-error)
      (should-error (toko-api "card-link" run other run) :type 'user-error)
      (should (= (caar (toko--select "SELECT count(*) FROM cards")) 2))
      ;; The card is on the two boards: the link goes on the board of the run.
      (with-current-buffer buf
        (toko-place-card other))
      (should (equal (toko-api "card-link" run run other) "ok"))
      (with-current-buffer buf
        (should (rary-node-edges (rary-node-id (toko--card-node other))))))))

(ert-deftest toko-api-test-link-agents ()
  "card-link adds one edge; agents gives the names."
  (toko-test--with-db
    (pcase-let* ((`(,buf ,q) (toko-test--agent-board))
                 (from (with-current-buffer buf (toko--node-card (rary-node q))))
                 (c1 (toko-api "card-add" from from "Step 1" "" ""))
                 (c2 (toko-api "card-add" from from "Step 2" "" "")))
      (should (equal (toko-api "card-link" from c1 c2) "ok"))
      (should (equal (toko-api "card-link" from c1 c2) "ok"))
      (with-current-buffer buf
        (let ((n1 (rary-node-id (toko--card-node c1)))
              (n2 (rary-node-id (toko--card-node c2))))
          (should (= 1 (cl-count-if (lambda (e) (and (equal (rary-edge-from e) n1) (equal (rary-edge-to e) n2)))
                                    (rary-node-edges n1))))))
      (let ((toko-agents '(("pi" :kind pi) ("My agent" :kind claude))))
        (should (equal (toko-api "agents") "pi\nMy agent"))))))

(defun toko-api-test--script (args &optional env stdin)
  "Run the script toko-card with ARGS, with ENV and the file STDIN.
Return (EXIT OUTPUT)."
  (let ((process-environment (append env process-environment)))
    (with-temp-buffer
      (list (apply #'call-process toko-api-test--script stdin t nil args)
            (buffer-string)))))

(ert-deftest toko-api-test-script ()
  "toko-card quotes each argument as a Lisp string, and decodes the value."
  (let* ((dir (make-temp-file "toko-card-" t))
         (log (expand-file-name "eval" dir))
         (fake (expand-file-name "emacsclient" dir))
         (body (expand-file-name "body" dir))
         (title "a \"q\" \\ b $(x) `tick` 'quote'")
         (text "Line 1 with \"q\" and \\n.\n$(rm -rf /tmp/x) `id`\nIt's the end"))
    (unwind-protect
        (progn
          (with-temp-file fake
            (insert "#!/bin/sh\n"
                    "printf '%s\\n' \"$1\" > " log ".socket\n"
                    "for a; do last=$a; done\n"
                    "printf '%s' \"$last\" > " log "\n"
                    "if [ -n \"${FAKE_FAIL:-}\" ]; then echo '*ERROR*: no' >&2; exit 1; fi\n"
                    "printf '%s\\n' \"${FAKE_OUT:-\\\"c1\\\"}\"\n"))
          (set-file-modes fake #o755)
          (write-region text nil body nil 'silent)
          (let ((env (list "TOKO_CARD=c0" "EMACS_SOCKET_NAME=/tmp/sock" (concat "TOKO_EMACSCLIENT=" fake))))
            (should (equal (toko-api-test--script (list "add" "--title" title "--tags" "agent-pi") env body)
                           '(0 "c1\n")))
            (should (equal (car (read-from-string (with-temp-buffer (insert-file-contents log) (buffer-string))))
                           `(toko-api "card-add" "c0" "c0" ,title ,text "agent-pi")))
            (should (equal (with-temp-buffer (insert-file-contents (concat log ".socket")) (buffer-string))
                           "--socket-name=/tmp/sock\n"))
            ;; --from, and a value with \" and \\ in it.
            (should (equal (toko-api-test--script '("add" "--title" "T" "--from" "c9") env "/dev/null")
                           '(0 "c1\n")))
            (should (equal (car (read-from-string (with-temp-buffer (insert-file-contents log) (buffer-string))))
                           '(toko-api "card-add" "c0" "c9" "T" "" "")))
            (should (equal (toko-api-test--script '("agents") (cons "FAKE_OUT=\"a\\\"b\\\\c\nd\"" env))
                           '(0 "a\"b\\c\nd\n")))
            (should (equal (toko-api-test--script '("link" "c1" "c2") env)
                           '(0 "c1\n")))
            (should (equal (car (read-from-string (with-temp-buffer (insert-file-contents log) (buffer-string))))
                           '(toko-api "card-link" "c0" "c1" "c2")))
            ;; An error of emacsclient: its message, exit 1.
            (should (equal (toko-api-test--script '("agents") (cons "FAKE_FAIL=1" env))
                           '(1 "*ERROR*: no\n"))))
          ;; Out of an agent run.
          (should (equal (toko-api-test--script '("agents") '("TOKO_CARD" "EMACS_SOCKET_NAME" "EMACS_SERVER_FILE"))
                         '(2 "toko-card: toko-card works only in an agent run of toko.el\n"))))
      (delete-directory dir t))))

(ert-deftest toko-api-test-emacsclient ()
  "A real round trip: toko-card, emacsclient, the server of this Emacs, toko-api."
  (toko-test--with-db
    (toko-api-test--with-server
      (pcase-let* ((`(,buf ,q) (toko-test--agent-board))
                   (from (with-current-buffer buf (toko--node-card (rary-node q))))
                   (server-name "toko-test")
                   (_ (server-start nil t))
                   (out (generate-new-buffer " *toko-card*"))
                   (process-environment
                    (append (list (concat "TOKO_CARD=" from)
                                  (concat "EMACS_SOCKET_NAME=" (process-get server-process :server-file))
                                  (concat "TOKO_EMACSCLIENT=" (expand-file-name "emacsclient" invocation-directory)))
                            process-environment))
                   (proc (make-process :name "toko-card" :buffer out :connection-type 'pipe :sentinel #'ignore
                                       :command (list toko-api-test--script "add" "--title" "From \"emacsclient\""
                                                      "--tags" "agent-pi"))))
        (process-send-string proc "The body.\n")
        (process-send-eof proc)
        (should (toko-test--wait (lambda () (not (process-live-p proc))) 20))
        (let ((id (string-trim (with-current-buffer out (buffer-string)))))
          (kill-buffer out)
          (should (string-match-p "\\`c[0-9a-f]+\\'" id))
          (should (equal (plist-get (toko-card id) :title) "From \"emacsclient\""))
          (should (equal (plist-get (toko-card id) :body) "The body."))
          (with-current-buffer buf
            (should (toko--card-node id))))))))

(ert-deftest toko-api-test-environment ()
  "A local run gets the variables of the board; with nil, only TOKO_DB."
  (toko-test--with-db
    (toko-api-test--with-server
      (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
        (toko-test--with-fake-claude
          (let ((toko-agents '(("env" :kind plain :program "sh"
                                :args ("-c" "cat >/dev/null; printf '%s|%s|%s|%s|%s|%s' \"$TOKO_CARD\" \"$TOKO_AGENT\" \"$TOKO_AGENTS\" \"${EMACS_SOCKET_NAME:+socket}\" \"${TOKO_EMACSCLIENT:+client}\" \"${TOKO_DB:+db}\""))
                               ("x" :kind plain :program "cat")))
                (toko-agent-notify 'never)
                (card (with-current-buffer buf (toko--node-card (rary-node q)))))
            (with-current-buffer buf
              (let ((toko-agent-board-access t))
                (toko-send-to-agent (rary-node q) "env")
                (should (toko-test--wait (lambda () (toko-thread-children card)))))
              (should (process-live-p server-process))
              (should (equal (process-get server-process :server-file)
                             (expand-file-name (format "toko-%d" (emacs-pid)) server-socket-dir)))
              (should (equal (plist-get (toko-card (car (toko-thread-children card))) :body)
                             (format "%s|env|env,x|socket|client|db" card)))
              (let ((toko-agent-board-access nil))
                (toko-send-to-agent (rary-node q) "env")
                (should (toko-test--wait (lambda () (= 2 (length (toko-thread-children card)))))))
              (should (equal (plist-get (toko-card (cadr (toko-thread-children card))) :body)
                             "|||||db")))))))))

(ert-deftest toko-api-test-send-each ()
  "Send each: each card to the agent of its tag; one question for the others."
  (toko-test--with-db
    (pcase-let ((`(,buf ,_q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (let ((toko-agents `(("a" :kind plain :program ,toko-test--fake-agent)
                             ("B b" :kind plain :program ,toko-test--fake-agent)))
              (toko-agent-notify 'never)
              (asked nil)
              (read nil))
          (with-current-buffer buf
            (let* ((n1 (toko-api-test--node "One" '("agent-a") 0 1000))
                   (n2 (toko-api-test--node "Two" '("agent-b-b") 400 1000))
                   (n3 (toko-api-test--node "Three" nil 0 1400))
                   (bad (toko-api-test--node "Bad" '("agent-zzz") 400 1400)))
              (cl-letf (((symbol-function 'completing-read)
                         (lambda (prompt &rest _) (push prompt read) "a"))
                        ((symbol-function 'y-or-n-p) (lambda (prompt) (push prompt asked) t)))
                ;; An unknown agent tag: nothing goes.
                (should (equal (cadr (should-error (toko-send-each (list n1 bad)) :type 'user-error))
                               "The card \"Bad\" has the tag agent-zzz, but no agent has this name"))
                (should-not asked)
                (should (= 0 (hash-table-count (toko-agent--runs))))
                (rary-select (mapcar #'rary-node-id (list n3 n2 n1)))
                (let ((lives (toko-send-each (toko-agent-selected-cards))))
                  (should (equal read '("Agent of the 1 card without an agent tag: ")))
                  (should (equal asked '("Send 3 cards: 2 to a, 1 to B b? ")))
                  (should (equal (mapcar (lambda (live) (let ((run (gethash live (toko-agent--runs))))
                                                          (list (plist-get (toko-card (plist-get run :card)) :title)
                                                                (plist-get run :agent))))
                                         lives)
                                 '(("One" "a") ("Two" "B b") ("Three" "a")))))
                (dolist (n (list n1 n2 n3))
                  (should (toko-test--wait (lambda () (toko-thread-children (toko--node-card n))) 20))))
              ;; The entry points: the key E, the menu and the More panel of a
              ;; card with an agent tag or of several cards.
              (should (eq (keymap-lookup toko-board-mode-map "E") #'toko-send-each))
              (cl-flet ((entries (node selected)
                          (rary-select (mapcar #'rary-node-id selected))
                          (list (and (lookup-key (toko--context-menu (make-sparse-keymap)
                                                                     (list 'node (rary-node-id node)) 0 0)
                                                 [toko-send-each])
                                     t)
                                (and (assq 'toko-send-each (toko--card-actions node)) t))))
                (should (equal (entries n1 (list n1)) '(t t)))
                (should (equal (entries n3 (list n3)) '(nil nil)))
                (should (equal (entries n3 (list n3 n1)) '(t t)))))))))))

(provide 'toko-api-test)
;;; toko-api-test.el ends here
