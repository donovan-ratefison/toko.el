;;; toko-thread-test.el --- Tests of toko-thread  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The tests use the macros of
;; toko-test.el: each test has a new database in a temporary directory.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-thread)
(defvar goto-address-mode)
(defvar yank-media--registered-handlers)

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

(defun toko-thread-test--header ()
  "Return the header line of the composer as text.
`format-mode-line' gives an empty text in batch: call the form."
  (with-current-buffer "*toko reply*"
    (should (equal header-line-format '(:eval (toko-thread--compose-header))))
    (substring-no-properties (toko-thread--compose-header))))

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
          ;; The word count of an answer comes after its statistics.
          (should (string-match-p "^claude   [^\n]*[0-9]:[0-9][0-9] · 3 words · c3039ab9$" text))
          (should (string-match-p "^claude   [^\n]*[0-9]:[0-9][0-9] · 2 words · c3039ab9$" text))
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
          (should (string-match-p "Reply to fake" (toko-thread-test--header)))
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
          (should (string-match-p "Fork of" (toko-thread-test--header)))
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
  "A narrow text area shows the first actions of the header that fit, a wide one all.
The window margins of a thread are not room for the actions."
  (let ((actions (mapcar (lambda (s) (cons s 50)) '("A" "B" "C"))))
    (cl-flet ((shown (width)
                (cl-letf (((symbol-function 'window-text-width) (lambda (&rest _) width)))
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
                         '(edit toko-send toko-copy-text toko-format toko-more)))
          (should-not (lookup-key (rary-context-menu (list 'node q) 0 0) [toko-thread]))
          (let* ((a1 (toko-test--send q))
                 (a1-node (rary-node-id (toko--card-node a1))))
            (should (equal (mapcar (lambda (b) (plist-get b :key)) (rary-actions--buttons (rary-node q)))
                           ;; View thread comes before Collapse chain: one contextual button.
                           '(edit toko-send toko-copy-text toko-thread toko-format toko-more)))
            (should (equal (mapcar (lambda (b) (plist-get b :key))
                                   (rary-actions--buttons (rary-node a1-node)))
                           '(edit toko-send toko-copy-text toko-reply toko-format toko-more)))
            (should (lookup-key (rary-context-menu (list 'node q) 0 0) [toko-thread]))
            (should (eq (lookup-key toko-board-mode-map "v") #'toko-thread))
            (rary-select (list a1-node))
            (let ((thread (call-interactively #'toko-thread)))
              (should (equal (buffer-local-value 'toko-thread--anchor thread) a1))
              (with-current-buffer buf (rary-select nil))
              (with-current-buffer thread
                (should (equal (toko-thread-show-card a1) a1-node))))
            (should (equal (with-current-buffer buf (rary-selected-nodes)) (list a1-node)))))))))

(ert-deftest toko-thread-test-counts ()
  "The counts of the composer follow its text; an answer shows its word count."
  (should (equal (toko-thread--counts 1 1) "1 word · 1 char"))
  (should (equal (toko-thread--counts 0) "0 words"))
  (should (equal (toko-thread--words "## Plan\n\n- One *step*.") 3))
  (toko-thread-test--with-db
    (pcase-let* ((`(,q1 . ,_) (toko-thread-test--chain))
                 (toko-agents '(("claude" :kind claude))))
      (with-current-buffer (toko-thread q1)
        (toko-thread-reply))
      (should (string-match-p "0 words · 0 chars" (toko-thread-test--header)))
      (with-current-buffer "*toko reply*"
        (insert "And the tests?\nWith ERT."))
      (should (string-match-p "5 words · 24 chars" (toko-thread-test--header))))))

(ert-deftest toko-thread-test-single-composer ()
  "The composer is the only input: the reply line goes while it is open.
It has the column of the thread, and a placeholder when it is empty.
Cancel gives the reply line back and selects the thread."
  (toko-thread-test--with-db
    (pcase-let* ((`(,q1 . ,_) (toko-thread-test--chain))
                 (toko-agents '(("claude" :kind claude)))
                 (thread (toko-thread q1)))
      (cl-flet ((reply-line-p () (string-search "Reply to claude..."
                                                (with-current-buffer thread (buffer-string)))))
        (should (reply-line-p))
        (with-current-buffer thread (toko-thread-reply))
        (should-not (reply-line-p))
        (with-current-buffer "*toko reply*"
          (should (eq toko-thread--thread thread))
          (let ((ov (cl-find-if (lambda (o) (overlay-get o 'toko-placeholder))
                                (overlays-in (point-min) (point-min)))))
            (should (equal (substring-no-properties (overlay-get ov 'before-string))
                           "Reply to claude..."))
            (insert "Hi")
            (should-not (overlay-get ov 'before-string))
            (erase-buffer)
            (should (overlay-get ov 'before-string)))
          ;; Send and Cancel are in the mode line, with a click.
          (let* ((line mode-line-format)
                 (send (string-search "Send" line)))
            (should (string-search "Cancel" line))
            (should (functionp (keymap-lookup (get-text-property send 'keymap line)
                                              "<mode-line> <mouse-1>"))))
          ;; The same column as the thread: the margins and no fringes.
          (should (equal (window-margins) (window-margins (get-buffer-window thread))))
          (should (equal (window-fringes) '(0 0 nil nil)))
          (toko-thread-cancel))
        (should-not (get-buffer "*toko reply*"))
        (should (reply-line-p))
        (should (eq (window-buffer (selected-window)) thread))))))

;;; Images

(defconst toko-thread-test--png
  (expand-file-name "../docs/board.png" (file-name-directory (macroexp-file-name)))
  "A PNG file of the repository.")

(ert-deftest toko-thread-test-yank-image ()
  "C-y in the composer: the clipboard image goes to the assets and its link at point.
The reply card has the link and no title, and the agent gets the
absolute name of the image."
  (toko-thread-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (let* ((bytes (toko--file-bytes toko-thread-test--png))
               (a1 (with-current-buffer buf (toko-test--send q)))
               (thread (toko-thread a1))
               (clip (cons 'png bytes)))
          (with-current-buffer thread (toko-thread-reply))
          (cl-letf (((symbol-function 'rary-image--clipboard) (lambda () clip)))
            (with-current-buffer "*toko reply*"
              (should (eq (key-binding (kbd "C-y")) #'toko-thread-yank))
              (should (eq (key-binding (kbd "C-c C-x i")) #'toko-thread-insert-image))
              (call-interactively #'toko-thread-yank)
              (should (string-match "\\`\\[\\[file:\\(assets/pasted-[0-9-]+\\.png\\)\\]\\]\n\\'"
                                    (buffer-string)))
              (let ((name (match-string 1 (buffer-string))))
                (should (equal (toko--file-bytes (expand-file-name name toko-directory)) bytes))
                (insert "Look at it.")
                ;; No image on the clipboard: C-y pastes the text of the kill ring.
                (setq clip nil)
                (kill-new " Thanks.")
                (call-interactively #'toko-thread-yank)
                (should (string-suffix-p "Look at it. Thanks." (buffer-string)))
                (toko-test--with-prompts
                  (toko-thread-send)
                  (should (toko-test--wait (lambda () prompts)))
                  (should (string-search (format "[[file:%s%s]]" toko-directory name) (car prompts))))
                (should (toko-test--wait (lambda () (= (toko-thread-test--count thread) 4))))
                (let ((r (nth 2 (with-current-buffer thread (mapcar #'car toko-thread--positions)))))
                  (should (equal (plist-get (toko-card r) :title) ""))
                  (should (equal (plist-get (toko-card r) :body)
                                 (format "[[file:%s]]\nLook at it. Thanks." name))))))))))))

(ert-deftest toko-thread-test-insert-image ()
  "C-c C-x i and `yank-media' insert a link at point; the Image button is in the mode line.
A first line with only an image gives no title."
  (toko-thread-test--with-db
    (pcase-let* ((`(,q1 . ,_) (toko-thread-test--chain))
                 (toko-agents '(("claude" :kind claude)))
                 (thread (toko-thread q1)))
      (with-current-buffer thread (toko-thread-reply))
      (with-current-buffer "*toko reply*"
        (let ((image (string-search "Image" mode-line-format)))
          (should (functionp (keymap-lookup (get-text-property image 'keymap mode-line-format)
                                            "<mode-line> <mouse-1>")))
          (should (string-search "C-y" (get-text-property image 'help-echo mode-line-format))))
        (insert "Look\n")
        (cl-letf (((symbol-function 'rary-image--read-file) (lambda (_) toko-thread-test--png)))
          (call-interactively #'toko-thread-insert-image))
        (should (equal (buffer-string) "Look\n[[file:assets/board.png]]\n"))
        (should (file-exists-p (expand-file-name "assets/board.png" toko-directory)))
        ;; yank-media writes to the assets too, not with the handler of Org.
        (should (eq (alist-get "image/.*" yank-media--registered-handlers nil nil #'equal)
                    #'toko-thread--yank-media))
        (toko-thread--yank-media 'image/png (toko--file-bytes toko-thread-test--png))
        (should (string-match-p "\\[\\[file:assets/pasted-[0-9-]+\\.png\\]\\]\n\\'" (buffer-string)))))
    ;; Markdown: the link of a card, with the alt text.  The file of the
    ;; Org link above keeps its name: the new copy gets a free name.
    (with-temp-buffer
      (let ((toko-default-format 'markdown))
        (toko-thread--insert-images (list 'files toko-thread-test--png))
        (should (equal (buffer-string) "![board](assets/board-1.png)\n"))))
    ;; The title rule.
    (should (equal (toko-thread--split "\n[[file:assets/a.png]]\nHi\n" 'org)
                   '("" . "[[file:assets/a.png]]\nHi")))
    (should (equal (toko-thread--split "![a](assets/a.png)" 'markdown) '("" . "![a](assets/a.png)")))
    (should (equal (toko-thread--split "Look\n[[file:assets/a.png]]" 'org)
                   '("Look" . "[[file:assets/a.png]]")))
    (should (equal (car (toko-thread--split "See [[file:assets/a.png]]" 'org))
                   "See [[file:assets/a.png]]"))))

(ert-deftest toko-thread-test-image-display ()
  "An image of a message shows in the thread; its alt text stays the text.
A missing file, or a display without images, shows the alt text only."
  (toko-thread-test--with-db
    (let* ((file (expand-file-name "assets/board.png" toko-directory))
           (q (toko-card-create :title "Look" :body "![board](assets/board.png)\n\n![gone](assets/gone.png)"
                                :format 'markdown)))
      (make-directory (file-name-directory file) t)
      (copy-file toko-thread-test--png file)
      (toko-thread-add q nil "question")
      (cl-flet ((display-at (text)
                  (save-excursion
                    (goto-char (point-min))
                    (search-forward text)
                    (get-text-property (match-beginning 0) 'display))))
        (cl-letf (((symbol-function 'display-images-p) (lambda (&rest _) t)))
          (with-current-buffer (toko-thread q)
            (let ((image (display-at "board")))
              (should (eq (car image) 'image))
              (should (equal (plist-get (cdr image) :file) file))
              (should (equal (plist-get (cdr image) :max-width) 480)))
            (should-not (display-at "gone"))
            (kill-buffer)))
        (cl-letf (((symbol-function 'display-images-p) (lambda (&rest _) nil)))
          (with-current-buffer (toko-thread q)
            (should-not (display-at "board"))))))))

(ert-deftest toko-thread-test-close ()
  "Close kills the thread and its composer and gives the window back.
It asks first when the composer has text.  The list closes the same way."
  (toko-thread-test--with-db
    (pcase-let* ((`(,q1 . ,_) (toko-thread-test--chain))
                 (toko-agents '(("claude" :kind claude)))
                 (board (get-buffer-create " *toko-thread-test board*")))
      (delete-other-windows)
      (switch-to-buffer board)
      ;; The thread opens in a new window: Close deletes it.
      (let ((thread (toko-thread q1)))
        (should (= (length (window-list)) 2))
        (with-current-buffer thread (toko-thread-reply))
        (with-current-buffer "*toko reply*" (insert "Draft"))
        (select-window (get-buffer-window thread))
        (cl-letf (((symbol-function 'yes-or-no-p) #'ignore))
          (should-error (toko-thread-close) :type 'user-error))
        (should (buffer-live-p thread))
        (should (get-buffer "*toko reply*"))
        (cl-letf (((symbol-function 'yes-or-no-p) #'always))
          (toko-thread-close))
        (should-not (buffer-live-p thread))
        (should-not (get-buffer "*toko reply*"))
        (should (equal (window-list) (list (get-buffer-window board)))))
      ;; The thread opens in the window of the board: Close shows the board again.
      (let ((thread (let ((display-buffer-overriding-action '(display-buffer-same-window)))
                      (toko-thread q1))))
        (should (eq (window-buffer (selected-window)) thread))
        (with-current-buffer thread (toko-thread-close))
        (should-not (buffer-live-p thread))
        (should (eq (window-buffer (selected-window)) board)))
      ;; The list of the threads: q kills it too.
      (let ((list (toko-threads)))
        (should (eq (keymap-lookup toko-threads-mode-map "q") #'toko-thread-close))
        (should (eq (keymap-lookup toko-thread-mode-map "q") #'toko-thread-close))
        (select-window (get-buffer-window list))
        (toko-thread-close)
        (should-not (buffer-live-p list))
        (should (equal (window-list) (list (get-buffer-window board)))))
      (kill-buffer board))))

(ert-deftest toko-thread-test-choices ()
  "The choices of the last answer show as a line of chips; the key 1 sends the first."
  (toko-thread-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (let* ((a1 (with-current-buffer buf (toko-test--send q)))
               (thread (progn (toko--exec "UPDATE threads SET choices = ? WHERE card = ?"
                                          (list "[\"Fast fix\",\"Stop\"]" a1))
                              (toko-thread a1))))
          (with-current-buffer thread
            (should (equal toko-thread--choices (list a1 "Fast fix" "Stop")))
            (should (string-match-p "\\[1\\] Fast fix   \\[2\\] Stop" (buffer-string)))
            (should (eq (keymap-lookup toko-thread-mode-map "1") #'toko-thread-choose))
            (should-error (toko-thread-choose 3) :type 'user-error)
            (let ((last-command-event ?1))
              (call-interactively #'toko-thread-choose)))
          (should (toko-test--wait (lambda () (= (toko-thread-test--count thread) 4))))
          (with-current-buffer thread
            (let ((r (nth 2 (mapcar #'car toko-thread--positions))))
              (should (equal (plist-get (toko-card r) :title) "Fast fix"))
              (should (equal (toko-thread-parent r) a1)))
            ;; The answer has a reply: its choices go.
            (should-not toko-thread--choices)
            (should-not (string-match-p "\\[1\\] Fast fix" (buffer-string))))
          (should (toko-thread-test--logged log "-p --output-format stream-json --verbose --include-partial-messages --resume fake-session-1")))))))

(ert-deftest toko-thread-test-imenu ()
  "The imenu index has one entry per message: its name and its title."
  (toko-thread-test--with-db
    (pcase-let ((`(,q1 . ,_) (toko-thread-test--chain)))
      (with-current-buffer (toko-thread q1)
        (should (eq imenu-create-index-function #'toko-thread--imenu-index))
        (should-not imenu-space-replacement)
        (should (equal (funcall imenu-create-index-function)
                       (cl-mapcar #'cons
                                  '("You: Refactor the parser" "claude: ## Plan"
                                    "You: And the tests?" "claude: Use ERT.")
                                  (mapcar #'cdr toko-thread--positions))))
        ;; A render clears the cache of imenu.
        (setq imenu--index-alist '(("old" . 1)))
        (toko-thread-refresh)
        (should-not imenu--index-alist)))))

(ert-deftest toko-thread-test-outline ()
  "The heading lines of the messages are the outline headings.
A fold hides the body of a message, not the next heading, the choices
or the reply line.  TAB folds on a heading line only."
  (toko-thread-test--with-db
    (pcase-let* ((`(,q1 ,a1 ,q2 ,a2) (toko-thread-test--chain))
                 (toko-agents '(("claude" :kind claude))))
      (toko--exec "UPDATE threads SET choices = ? WHERE card = ?" (list "[\"Fast fix\"]" a2))
      (with-current-buffer (toko-thread q1)
        (should outline-minor-mode)
        (should goto-address-mode)
        (cl-flet ((pos (card) (cdr (assoc card toko-thread--positions)))
                  (hidden (text) (save-excursion (goto-char (point-min))
                                                 (search-forward text)
                                                 (invisible-p (match-beginning 0)))))
          ;; The search function finds each heading, then the lines after the messages.
          (goto-char (point-min))
          (let ((found (cl-loop while (outline-next-heading) until (eobp) collect (point))))
            (should (equal (seq-take found 4) (mapcar #'pos (list q1 a1 q2 a2))))
            (should (cl-every (lambda (p) (>= p toko-thread--tail)) (nthcdr 4 found))))
          (goto-char (pos a1))
          (should (outline-on-heading-p))
          (should (eq (key-binding (kbd "TAB")) #'outline-cycle))
          (should (eq (key-binding [backtab]) #'toko-thread-fold-all))
          (forward-line 2)
          (should-not (outline-on-heading-p))
          (should-not (eq (key-binding (kbd "TAB")) #'outline-cycle))
          ;; A fold of a message hides its body only.
          (goto-char (pos a1))
          (outline-cycle)
          (should (hidden "Plan"))
          (should-not (invisible-p (pos a1)))
          (should-not (invisible-p (pos q2)))
          ;; A fold of the last message: the choices and the reply line stay.
          (goto-char (pos a2))
          (outline-cycle)
          (should (hidden "Use ERT."))
          (should-not (hidden "[1] Fast fix"))
          (should-not (hidden "Reply to claude..."))
          (goto-char (point-max))
          (should-not (eq (key-binding (kbd "TAB")) #'outline-cycle))
          ;; One message folded: S-TAB folds all.  The headings, the
          ;; choices and the reply line stay.
          (outline-show-all)
          (goto-char (pos a1))
          (outline-cycle)
          (goto-char (pos q1))
          (toko-thread-fold-all)
          (should (hidden "Split it."))
          (should (hidden "Plan"))
          (should-not (cl-some #'invisible-p (mapcar #'cdr toko-thread--positions)))
          (should-not (hidden "[1] Fast fix"))
          (should-not (hidden "Reply to claude..."))
          ;; S-TAB again shows all the messages, also with point at the
          ;; end of the heading line.
          (goto-char (pos q1))
          (end-of-line)
          (should (eq (key-binding [backtab]) #'toko-thread-fold-all))
          (toko-thread-fold-all)
          (should-not (hidden "Split it."))
          (should-not (hidden "Plan"))
          ;; n and p still go from message to message.
          (goto-char (point-min))
          (toko-thread-next)
          (toko-thread-next)
          (should (equal (toko-thread--card-at) a1))
          (toko-thread-previous)
          (should (equal (toko-thread--card-at) q1)))))))

(defmacro toko-thread-test--with-folder (&rest body)
  "Run BODY with a thread whose agent runs in a temporary folder `dir'.
The folder has the file src/app.py with three lines.  `q' and `a' are
the question and its answer: the body of `a' is the variable `text'."
  (declare (indent 0) (debug t))
  `(toko-thread-test--with-db
     (let* ((dir (make-temp-file "toko-folder-" t))
            (toko-agents `(("claude" :kind claude :directory ,dir)))
            (q (toko-card-create :title "Where?" :body "" :format 'org))
            (a (toko-card-create :title "Answer: Where?" :body text :format 'markdown)))
       (make-directory (expand-file-name "src" dir))
       (with-temp-file (expand-file-name "src/app.py" dir)
         (insert "one\ntwo two\nthree\n"))
       (toko-thread-add q nil "question")
       (toko-thread-add a q "answer" "claude" "s1")
       (unwind-protect
           (progn ,@body)
         (when-let* ((b (find-buffer-visiting (expand-file-name "src/app.py" dir))))
           (kill-buffer b))
         (delete-directory dir t)))))

(ert-deftest toko-thread-test-file-references ()
  "A reference to an existing file is a button that opens it at its line.
A missing file, a URL and a link are not file buttons."
  (let ((text "Edit src/app.py:2:5 and missing/nope.py:4, not https://example.com/src/app.py.\n\n```sh\nless src/app.py\n```"))
    (toko-thread-test--with-folder
      (should (equal (toko-thread--folder a) (file-name-as-directory dir)))
      (should (equal (toko-thread--folder q) (file-name-as-directory dir)))
      (with-current-buffer (toko-thread q)
        (cl-flet ((at (s) (save-excursion (goto-char (point-min)) (search-forward s)
                                          (match-beginning 0))))
          (should (button-at (at "src/app.py:2:5")))
          (should (equal (button-get (button-at (at "src/app.py:2:5")) 'help-echo)
                         (format "mouse-1: open %s at line 2"
                                 (abbreviate-file-name (expand-file-name "src/app.py" dir)))))
          (should (memq 'link (ensure-list (get-text-property (at "src/app.py:2:5") 'font-lock-face))))
          (should (button-at (+ 5 (at "less src/app.py"))))
          (should-not (button-at (at "missing/nope.py")))
          ;; The URL is a link of the text, not a file button.
          (should (equal (get-text-property (at "example.com/src") 'help-echo)
                         "https://example.com/src/app.py"))
          (push-button (at "src/app.py:2:5"))
          (should (equal buffer-file-name (expand-file-name "src/app.py" dir)))
          (should (= (line-number-at-pos) 2))
          (should (= (current-column) 4)))))))

(ert-deftest toko-thread-test-links ()
  "A link of a message opens as in the cards, in the folder of the run.
A URL in a code block gets the button of `goto-address-mode'; a URL
that is a link already does not get a second button."
  (let ((text "See [the app](src/app.py) and https://example.com/a.\n\n```sh\ncurl https://example.com/b\n```"))
    (toko-thread-test--with-folder
      (with-current-buffer (toko-thread q)
        (cl-flet ((at (s) (save-excursion (goto-char (point-min)) (search-forward s)
                                          (match-beginning 0))))
          (let (calls)
            (cl-letf (((symbol-function 'rary-text-follow)
                       (lambda (target &optional node)
                         (push (list target (rary-node-format node) default-directory) calls))))
              (push-button (at "the app"))
              (push-button (at "https://example.com/a")))
            (should (equal (reverse calls)
                           (list (list "src/app.py" 'markdown (file-name-as-directory dir))
                                 (list "https://example.com/a" 'markdown (file-name-as-directory dir))))))
          ;; The real rary-text-follow opens the relative file of a Markdown link.
          (save-window-excursion
            (push-button (at "the app"))
            (should (equal buffer-file-name (expand-file-name "src/app.py" dir))))
          (run-hook-with-args 'jit-lock-functions (point-min) (point-max))
          (cl-flet ((url-button-p (s) (cl-some (lambda (ov) (overlay-get ov 'goto-address))
                                               (overlays-at (at s)))))
            (should (url-button-p "https://example.com/b"))
            (should-not (url-button-p "https://example.com/a"))))))))

(provide 'toko-thread-test)
;;; toko-thread-test.el ends here
