;;; toko-thread-test.el --- Tests of toko-thread  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The tests use the macros of
;; toko-test.el: each test has a new database in a temporary directory.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-thread)

(defmacro toko-thread-test--with-db (&rest body)
  "Run BODY with a new database, then kill the thread and reply buffers."
  (declare (indent 0) (debug t))
  `(toko-test--with-db
     (unwind-protect
         (progn ,@body)
       (dolist (b (buffer-list))
         (when (or (memq (buffer-local-value 'major-mode b) '(toko-thread-mode toko-threads-mode))
                   (equal (buffer-name b) "*toko reply*"))
           (let ((kill-buffer-query-functions nil))
             (kill-buffer b)))))))

(defun toko-thread-test--chain ()
  "Make the thread: a question, an answer, a reply, an answer.
Return the card IDs in this order."
  (let* ((q1 (toko-card-create :title "Refactor the parser" :body "Split *it*." :format 'org))
         (a1 (toko-card-create :title "Answer: Refactor the parser" :body "## Plan\n\n- One step."
                               :format 'markdown))
         (q2 (toko-card-create :title "And the tests?" :body "" :format 'org))
         (a2 (toko-card-create :title "Answer: And the tests?" :body "Use ERT." :format 'markdown)))
    (toko-thread-add q1 nil "question")
    (toko-thread-add a1 q1 "answer" "claude" "c3039ab9-3e40")
    (toko-thread-add q2 a1 "question")
    (toko-thread-add a2 q2 "answer" "claude" "c3039ab9-3e40")
    (list q1 a1 q2 a2)))

(defun toko-thread-test--headings ()
  "Return the first word of the heading lines of the current thread buffer."
  (mapcar (lambda (p)
            (save-excursion
              (goto-char (cdr p))
              (car (split-string (buffer-substring-no-properties (point) (line-end-position))))))
          toko-thread--positions))

(defun toko-thread-test--count (buf)
  "Return the number of messages of the thread buffer BUF."
  (length (buffer-local-value 'toko-thread--positions buf)))

(defun toko-thread-test--logged (log line)
  "Wait until LINE is the last line of the fake agent LOG."
  (toko-test--wait (lambda () (and (file-exists-p log) (equal (car (last (toko-test--log log))) line)))))

(defun toko-thread-test--compose (text)
  "Write TEXT in the reply buffer and send it."
  (with-current-buffer "*toko reply*"
    (insert text)
    (toko-thread-send)))

(ert-deftest toko-thread-test-chain ()
  "A question, an answer, a reply and an answer show as 4 messages in order."
  (toko-thread-test--with-db
    (pcase-let* ((`(,q1 ,a1 ,q2 ,a2) (toko-thread-test--chain))
                 (buf (toko-thread q1)))
      (with-current-buffer buf
        (should (derived-mode-p 'toko-thread-mode))
        (should (equal (buffer-name) "*toko thread: Refactor the parser*"))
        (should (equal (mapcar #'car toko-thread--positions) (list q1 a1 q2 a2)))
        (should (equal (toko-thread-test--headings) '("You" "claude" "You" "claude")))
        (let ((text (buffer-substring-no-properties (point-min) (point-max))))
          ;; The short session of the answers, the title of the reply, no default title.
          (should (string-match-p "^claude   [^\n]*[0-9]:[0-9][0-9] · c3039ab9$" text))
          (should (string-match-p "^And the tests\\?$" text))
          (should-not (string-match-p "Answer: " text))
          ;; The Markdown heading shows without its markup.
          (should (string-match-p "^Plan$" text))
          (should-not (string-match-p "## Plan" text)))
        ;; The answers have the answer face, the questions do not.
        (cl-flet ((faces () (ensure-list (get-text-property (point) 'font-lock-face))))
          (goto-char (cdr (assoc a1 toko-thread--positions)))
          (should (memq 'toko-thread-answer (faces)))
          (goto-char (cdr (assoc q2 toko-thread--positions)))
          (should-not (memq 'toko-thread-answer (faces))))
        ;; n and p go from message to message.
        (goto-char (point-min))
        (toko-thread-next)
        (should (equal (toko-thread--card-at) q1))
        (toko-thread-next)
        (toko-thread-next)
        (should (equal (toko-thread--card-at) q2))
        (toko-thread-previous)
        (should (equal (toko-thread--card-at) a1))))))

(defun toko-thread-test--prose (beg end)
  "Return the text from BEG to END of the current buffer without its code blocks."
  (cl-loop for pos from beg below end
           unless (memq 'toko-thread-code (ensure-list (get-text-property pos 'font-lock-face)))
           concat (string (char-after pos))))

(ert-deftest toko-thread-test-render ()
  "A message shows its Markdown and Org without markup; a code block keeps its text."
  (toko-thread-test--with-db
    (let* ((q (toko-card-create :title "Plan" :format 'org
                                :body "* Steps\nRead *this* and =toko.el= in [[https://example.com][the site]].\n#+begin_src emacs-lisp\n(setq x \"**y**\")\n#+end_src"))
           (a (toko-card-create :title "Answer: Plan" :format 'markdown
                                :body "## Findings\n\n- **Two** boards\n- An *undo* of `toko-flush`\n\nSee [the docs](https://example.com/docs).\n\n```elisp\n(defun toko-x ()\n  \"## Not a heading.\"\n  (* 2 3))\n```\n\nDone.")))
      (toko-thread-add q nil "question")
      (toko-thread-add a q "answer" "claude" "s1")
      (with-current-buffer (toko-thread q)
        (pcase-let* ((`(,qpos ,apos) (mapcar #'cdr toko-thread--positions))
                     (question (buffer-substring-no-properties qpos apos))
                     (answer (buffer-substring-no-properties apos (point-max))))
          ;; The prose: no markup characters.
          (should (string-match-p "^Steps$" question))
          (should (string-match-p "^Read this and toko\\.el in the site\\.$" question))
          (should (string-match-p "^Findings$" answer))
          (should (string-match-p "^• Two boards$" answer))
          (should (string-match-p "^• An undo of toko-flush$" answer))
          (should (string-match-p "^See the docs\\.$" answer))
          (should (string-match-p "^Done\\.$" answer))
          (let ((prose (toko-thread-test--prose qpos (point-max))))
            (dolist (mark '("##" "**" "`" "[[" "](" "#+begin_src" "=toko"))
              (should-not (string-search mark prose))))
          ;; The code blocks keep their text, their markup characters and their language.
          (should (string-search "  (setq x \"**y**\")\n" question))
          (should (string-search "  (defun toko-x ()\n    \"## Not a heading.\"\n    (* 2 3))\n" answer))
          (should (string-match-p "^  elisp$" answer)))
        (goto-char (point-min))
        (cl-flet ((faces () (ensure-list (get-text-property (match-beginning 0) 'font-lock-face))))
          (search-forward "defun")
          (should (memq 'toko-thread-code (faces)))
          (should (memq 'font-lock-keyword-face (faces)))
          (should (memq 'toko-thread-answer (faces)))
          ;; The heading is large and bold; the inline code is monospace.
          (goto-char (point-min))
          (search-forward "Findings")
          (should (member '(:height 1.15) (faces)))
          (should (memq 'bold (faces)))
          (search-forward "toko-flush")
          (should (memq 'toko-thread-inline-code (faces)))
          ;; A link opens its target.
          (search-forward "the docs")
          (let (url)
            (cl-letf (((symbol-function 'browse-url) (lambda (u &rest _) (setq url u))))
              (push-button (1- (point))))
            (should (equal url "https://example.com/docs"))))))))

(ert-deftest toko-thread-test-from-middle ()
  "The thread of a middle card shows the whole chain, and it has one buffer."
  (toko-thread-test--with-db
    (pcase-let* ((`(,q1 ,a1 ,q2 ,a2) (toko-thread-test--chain))
                 (buf (toko-thread a1)))
      (with-current-buffer buf
        (should (equal (mapcar #'car toko-thread--positions) (list q1 a1 q2 a2)))
        (should (equal (toko-thread--card-at) a1)))
      (should (eq (toko-thread q2) buf))
      (should (eq (toko-thread q1) buf))
      (should (= (length (cl-remove-if-not
                          (lambda (b) (eq (buffer-local-value 'major-mode b) 'toko-thread-mode))
                          (buffer-list)))
                 1)))))

(ert-deftest toko-thread-test-branches ()
  "A fork point shows \"2 branches\" and the switch shows the other branch."
  (toko-thread-test--with-db
    (pcase-let* ((`(,q1 ,a1 ,q2 ,a2) (toko-thread-test--chain))
                 (fork (toko-card-create :title "Another way?" :body "")))
      (toko-thread-add fork a1 "question")
      (toko--exec "UPDATE threads SET created = created + 10 WHERE card = ?" (list fork))
      (with-current-buffer (toko-thread q1)
        ;; The newest branch shows.
        (should (equal (mapcar #'car toko-thread--positions) (list q1 a1 fork)))
        (goto-char (point-min))
        (should (search-forward "2 branches" nil t))
        (should (search-forward "branch 2 is shown" (line-end-position) t))
        (let (labels)
          (cl-letf (((symbol-function 'completing-read)
                     (lambda (_prompt choices &rest _)
                       (setq labels (mapcar #'car choices))
                       (car labels))))
            (push-button (save-excursion (goto-char (point-min))
                                         (search-forward "2 branches")
                                         (match-beginning 0))))
          (should (equal labels '("1. And the tests?" "2. Another way?"))))
        (should (equal (mapcar #'car toko-thread--positions) (list q1 a1 q2 a2)))
        (should (equal toko-thread--anchor q2))))))

(ert-deftest toko-thread-test-reply ()
  "A reply from the thread buffer: card, board, edge, session, then the answer."
  (toko-thread-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (let* ((a1 (with-current-buffer buf (toko-test--send q)))
               (thread (toko-thread a1)))
          (should (= (toko-thread-test--count thread) 2))
          (with-current-buffer thread (toko-thread-reply))
          (should (eq (window-buffer (selected-window)) (get-buffer "*toko reply*")))
          (should (string-match-p "Reply to fake" (with-current-buffer "*toko reply*"
                                                    (format "%s" header-line-format))))
          (toko-thread-test--compose "And the tests?\nWith ERT.")
          (should-not (get-buffer "*toko reply*"))
          (should (string-match-p "fake is answering\\.\\.\\."
                                  (with-current-buffer thread (buffer-string))))
          (should (toko-test--wait (lambda () (= (toko-thread-test--count thread) 4))))
          (with-current-buffer thread
            (should-not (string-match-p "answering" (buffer-string)))
            ;; Point was at the end: it goes to the new answer.
            (should (= (point) (cdar (last toko-thread--positions)))))
          ;; A second reply: 6 messages without a refresh.
          (with-current-buffer thread (toko-thread-reply))
          (toko-thread-test--compose "And the docs?")
          (let* ((path (with-current-buffer thread (mapcar #'car toko-thread--positions)))
                 (a2 (nth 3 path))
                 (r2 (nth 4 path)))
            (should (equal (toko-thread-parent r2) a2))
            (should (equal (plist-get (toko-card r2) :title) "And the docs?"))
            (should (equal (plist-get (toko-card r2) :body) ""))
            (should (equal (plist-get (toko-card r2) :tags) ":reply:"))
            (should (equal (toko-card-boards r2) (toko-card-boards a2)))
            (with-current-buffer buf
              (let ((from (rary-node-id (toko--card-node a2)))
                    (to (rary-node-id (toko--card-node r2))))
                (should (cl-find-if (lambda (e) (and (equal (rary-edge-from e) from)
                                                     (equal (rary-edge-to e) to)))
                                    (rary-node-edges to))))))
          (should (toko-thread-test--logged log "-p --output-format stream-json --verbose --include-partial-messages --resume fake-session-1"))
          (should (toko-test--wait (lambda () (= (toko-thread-test--count thread) 6))))
          (with-current-buffer thread
            (should (equal (toko-thread-test--headings) '("You" "fake" "You" "fake" "You" "fake")))))))))

(ert-deftest toko-thread-test-fork ()
  "A fork from an answer with a follow-up forks its session.
A fork from the first question starts a new thread with a clear context."
  (toko-thread-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (let* ((a1 (with-current-buffer buf (toko-test--send q)))
               (thread (toko-thread a1)))
          (with-current-buffer thread (toko-thread-reply))
          (toko-thread-test--compose "And the tests?")
          (should (toko-test--wait (lambda () (= (toko-thread-test--count thread) 4))))
          ;; The fork at the first answer: it has a follow-up, so its session forks.
          (with-current-buffer thread (toko-thread-fork a1))
          (should (string-match-p "Fork of" (with-current-buffer "*toko reply*"
                                              (format "%s" header-line-format))))
          (toko-thread-test--compose "Another way?")
          (should (toko-thread-test--logged log "-p --output-format stream-json --verbose --include-partial-messages --resume fake-session-1 --fork-session"))
          (should (toko-test--wait (lambda () (= (toko-thread-test--count thread) 4))))
          (should (toko-test--wait
                   (lambda () (= (length (toko-thread-children
                                          (nth 2 (mapcar #'car (buffer-local-value
                                                                'toko-thread--positions thread)))))
                                 1))))
          (let* ((path (with-current-buffer thread (mapcar #'car toko-thread--positions)))
                 (fork (nth 2 path)))
            (should (equal (plist-get (toko-card fork) :title) "Another way?"))
            (should (equal (toko-thread-parent fork) a1))
            (should (equal (plist-get (toko-thread-row (nth 3 path)) :session) "fake-session-2"))
            (should (string-match-p "2 branches" (with-current-buffer thread (buffer-string)))))
          ;; The fork at the first question: a new thread and a new conversation.
          (with-current-buffer thread
            (toko-thread-fork (toko--node-card (with-current-buffer buf (rary-node q)))))
          (toko-thread-test--compose "From the start")
          (should (toko-thread-test--logged log "-p --output-format stream-json --verbose --include-partial-messages"))
          (let ((new (window-buffer (selected-window))))
            (should-not (eq new thread))
            (should (eq (buffer-local-value 'major-mode new) 'toko-thread-mode))
            (should (toko-test--wait (lambda () (= (toko-thread-test--count new) 2))))
            (should-not (toko-thread-parent (caar (buffer-local-value 'toko-thread--positions new))))))))))

(ert-deftest toko-thread-test-fork-rule ()
  "The parent, the agent and the clear choice of a fork, and the fork test of a send."
  (toko-thread-test--with-db
    (pcase-let* ((`(,q1 ,a1 ,q2 ,a2) (toko-thread-test--chain))
                 (toko-agents '(("claude" :kind claude)))
                 (calls nil))
      (cl-letf (((symbol-function 'toko-thread--compose)
                 (lambda (&rest args) (push (butlast args) calls))))
        (toko-thread-fork a1)
        (toko-thread-fork q2)
        (toko-thread-fork q1))
      ;; (NODE-CARD PARENT AGENT CLEAR)
      (should (equal (reverse calls)
                     (list (list a1 a1 "claude" nil)
                           (list a1 a1 "claude" nil)
                           (list q1 nil "claude" t))))
      ;; A send forks the session only when the answer has an older follow-up.
      (let ((fork (toko-card-create :title "Fork")))
        (toko-thread-add fork a1 "question")
        (should (toko-agent--fork-p "claude" fork))
        (should-not (toko-agent--fork-p "claude" q2))
        (should-not (toko-agent--fork-p "pi" fork))
        (let ((next (toko-card-create :title "Next")))
          (toko-thread-add next a2 "question")
          (should-not (toko-agent--fork-p "claude" next)))))))

(ert-deftest toko-thread-test-fork-command ()
  "The fork arguments of claude and pi."
  (should (equal (toko-agent-command '(:kind claude) "s1" t)
                 '("-p" "--output-format" "stream-json" "--verbose" "--include-partial-messages" "--resume" "s1" "--fork-session")))
  (should (equal (toko-agent-command '(:kind pi :args ("--thinking" "low")) "s1" t)
                 '("-p" "--mode" "json" "--fork" "s1" "--thinking" "low")))
  (should (equal (toko-agent-command '(:kind pi) "s1" nil) '("-p" "--mode" "json" "--session-id" "s1")))
  (should (equal (toko-agent-command '(:kind claude) nil t) '("-p" "--output-format" "stream-json" "--verbose" "--include-partial-messages")))
  (should (equal (toko-agent-command '(:kind plain :args ("x")) "s1" t) '("x"))))

(ert-deftest toko-thread-test-export-text ()
  "The Markdown and Org texts of a thread with Org and Markdown bodies."
  (let* ((t1 1795000000) (t2 1795000060) (t3 1795000120)
         (d1 (format-time-string "%Y-%m-%d %H:%M" t1))
         (d2 (format-time-string "%Y-%m-%d %H:%M" t2))
         (d3 (format-time-string "%Y-%m-%d %H:%M" t3))
         (msgs (list (list :id "q1" :title "Plan" :body "Split *it*." :format 'org
                           :created t1 :role "question")
                     (list :id "a1" :title "Answer: Plan" :format 'markdown :created t2
                           :role "answer" :agent "claude" :session "s1"
                           :body "## Steps\n\n* Read\n\n```sh\nmake\n```\n")
                     (list :id "q2" :title "And tests?" :body "See ```code```." :format 'org
                           :created t3 :role "question"))))
    (should (equal (toko-thread-export-text msgs 'markdown)
                   (concat "# Plan\n\n"
                           "## You, " d1 "\n\n```org\nSplit *it*.\n```\n\n"
                           "## claude, " d2 "\n\n## Steps\n\n* Read\n\n```sh\nmake\n```\n\n"
                           "## You, " d3 "\n\n**And tests?**\n\n````org\nSee ```code```.\n````\n")))
    (should (equal (toko-thread-export-text msgs 'org)
                   (concat "* Plan\n\n"
                           "** You, " d1 "\n\nSplit *it*.\n\n"
                           "** claude, " d2 "\n\n#+begin_src markdown\n## Steps\n\n,* Read\n\n"
                           "```sh\nmake\n```\n#+end_src\n\n"
                           "** You, " d3 "\n\n*And tests?*\n\nSee ```code```.\n")))))

(ert-deftest toko-thread-test-export-file ()
  "The export writes a file, and with no file it makes a buffer."
  (toko-thread-test--with-db
    (pcase-let* ((`(,q1 . ,_) (toko-thread-test--chain))
                 (file (expand-file-name "thread.md" toko-directory)))
      (with-current-buffer (toko-thread q1)
        (should (equal (toko-thread--file-name 'org) "Refactor the parser.org"))
        (toko-thread-export 'markdown file)
        (should (string-prefix-p "# Refactor the parser\n\n## You, "
                                 (with-temp-buffer (insert-file-contents file) (buffer-string))))
        (let ((out (toko-thread-export 'org)))
          (should (string-prefix-p "* Refactor the parser\n" (with-current-buffer out (buffer-string))))
          (kill-buffer out))))))

(ert-deftest toko-thread-test-list ()
  "The list has one row per first question with an answer, the newest first."
  (toko-thread-test--with-db
    (pcase-let* ((`(,q1 . ,_) (toko-thread-test--chain))
                 (q3 (toko-card-create :title "Release notes"))
                 (a3 (toko-card-create :title "Answer: Release notes"))
                 (alone (toko-card-create :title "No answer yet")))
      (toko-thread-add q3 nil "question")
      (toko-thread-add a3 q3 "answer" "pi" "p1")
      (toko-thread-add alone nil "question")
      (toko--exec "UPDATE threads SET created = created - 100 WHERE card IN (?, ?)" (list q3 a3))
      (with-current-buffer (toko-threads)
        (should (equal (mapcar #'car tabulated-list-entries) (list q1 q3)))
        (should (equal (mapcar (lambda (e) (aref (cadr e) 1)) tabulated-list-entries) '("claude" "pi")))
        (should (equal (mapcar (lambda (e) (aref (cadr e) 2)) tabulated-list-entries) '("4" "2")))
        (goto-char (point-min))
        (while (and (not (equal (tabulated-list-get-id) q3)) (not (eobp))) (forward-line 1))
        (let ((buf (toko-threads-open)))
          (should (equal (buffer-local-value 'toko-thread--root buf) q3)))))))

(ert-deftest toko-thread-test-fit-other-buffer ()
  "The margins of a thread go when its window shows another buffer."
  (toko-thread-test--with-db
    (let ((q1 (car (toko-thread-test--chain)))
          (win (selected-window)))
      (set-window-buffer win (toko-thread q1))
      (toko-thread--fit win)
      (should (car (window-margins win)))
      (set-window-buffer win (get-buffer-create " *toko-thread-test*"))
      (toko-thread--fit win)
      (should-not (car (window-margins win))))))

(ert-deftest toko-thread-test-list-header-click ()
  "A header button of the list runs its command on mouse-2 too.
The list binds `follow-link', so a mouse-1 click on a button becomes mouse-2."
  (toko-thread-test--with-db
    (let ((q1 (car (toko-thread-test--chain))))
      (with-current-buffer (toko-threads)
        (should (key-binding [follow-link]))
        (should-not mode-line-format)
        (let* ((header (car (cl-find "Open" (cadr (nth 3 (cadr header-line-format))) :key #'car
                                     :test (lambda (k s) (string-search k s)))))
               (map (get-text-property 0 'keymap header))
               (event `(mouse-2 (,(selected-window) header-line (0 . 0) 0))))
          (should (eq (keymap-lookup map "<header-line> <mouse-1>")
                      (keymap-lookup map "<header-line> <mouse-2>")))
          (goto-char (point-min))
          (while (and (not (equal (tabulated-list-get-id) q1)) (not (eobp))) (forward-line 1))
          (funcall (keymap-lookup map "<header-line> <mouse-2>") event)
          (should (equal toko-thread--root q1))
          (should (derived-mode-p 'toko-thread-mode)))))))

(ert-deftest toko-thread-test-header-fit ()
  "A narrow window shows the first actions of the header that fit, a wide one all."
  (let ((actions (mapcar (lambda (s) (cons s 50)) '("A" "B" "C"))))
    (cl-flet ((shown (width)
                (cl-letf (((symbol-function 'window-pixel-width) (lambda (&rest _) width)))
                  (cl-remove-if-not (lambda (s) (string-search s (toko-thread--header-fit "T" 100 actions)))
                                    '("A" "B" "C")))))
      (should (equal (shown 1000) '("A" "B" "C")))
      (should (equal (shown 280) '("A" "B")))
      (should (equal (shown 100) nil)))))

(ert-deftest toko-thread-test-failed ()
  "A failed run shows its error line in the thread buffer."
  (toko-thread-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (let* ((a1 (with-current-buffer buf (toko-test--send q)))
               (thread (toko-thread a1)))
          (with-current-buffer thread (toko-thread-reply))
          (let ((process-environment (cons "FAKE_AGENT_FAIL=1" process-environment)))
            (toko-thread-test--compose "And the tests?"))
          (should (toko-test--wait
                   (lambda () (string-match-p "fake failed: exit 3\\. Run again from the board\\."
                                              (with-current-buffer thread (buffer-string))))))
          (with-current-buffer thread
            (should-not (string-match-p "answering" (buffer-string)))
            (should (= (toko-thread-test--count thread) 3))))))))

(ert-deftest toko-thread-test-board ()
  "The View thread button, the menu item, and Show on board."
  (toko-thread-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (should (equal (mapcar (lambda (b) (plist-get b :key)) (rary-actions--buttons (rary-node q)))
                         '(edit toko-send toko-copy-text toko-more)))
          (should-not (lookup-key (rary-context-menu (list 'node q) 0 0) [toko-thread]))
          (let* ((a1 (toko-test--send q))
                 (a1-node (rary-node-id (toko--card-node a1))))
            (should (equal (mapcar (lambda (b) (plist-get b :key)) (rary-actions--buttons (rary-node q)))
                           ;; View thread comes before Collapse chain: one contextual button.
                           '(edit toko-send toko-copy-text toko-thread toko-more)))
            (should (equal (mapcar (lambda (b) (plist-get b :key))
                                   (rary-actions--buttons (rary-node a1-node)))
                           '(edit toko-send toko-copy-text toko-reply toko-more)))
            (should (lookup-key (rary-context-menu (list 'node q) 0 0) [toko-thread]))
            (should (eq (lookup-key toko-board-mode-map "v") #'toko-thread))
            (rary-select (list a1-node))
            (let ((thread (call-interactively #'toko-thread)))
              (should (equal (buffer-local-value 'toko-thread--anchor thread) a1))
              (with-current-buffer buf (rary-select nil))
              (with-current-buffer thread
                (should (equal (toko-thread-show-card a1) a1-node))))
            (should (equal (with-current-buffer buf (rary-selected-nodes)) (list a1-node)))))))))

(provide 'toko-thread-test)
;;; toko-thread-test.el ends here
