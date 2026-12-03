;;; showcase.el --- A live tour of the herdr-core agents  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `make showcase' loads this file in a clean Emacs.  It needs hc and
;; claude, and it uses a few cents of tokens.  It makes a temporary
;; toko directory and a small git project in out/showcase/project,
;; starts a claude session in hc (model $SHOWCASE_MODEL, default
;; haiku), then plays four steps on a board.  A caption card tells what
;; happens:
;;
;; 1. A card goes to the live session.  claude writes reply.md, and
;;    toko makes the answer card with its title and its choices.
;; 2. claude asks before a git commit: the live node shows the question.
;; 3. A When idle send waits in the section Planned of Tasks.
;; 4. toko answers [1] from the board, then the two answers come.
;;
;; The session stays in hc while Emacs runs: `hc attach NAME' shows it.
;; The end of Emacs ends it.  With SHOWCASE_SHOTS=DIR, the tour saves a
;; screenshot after each step in DIR and quits at the end (for Xvfb).

;;; Code:

(require 'toko)
(require 'toko-herdr-agent)

(defvar showcase--root
  (expand-file-name ".." (file-name-directory (or load-file-name buffer-file-name)))
  "The folder of toko.el.")

(defvar showcase--model (or (getenv "SHOWCASE_MODEL") "haiku") "The model of the session.")
(defvar showcase--shots (getenv "SHOWCASE_SHOTS") "The folder of the screenshots, or nil.")
(defvar showcase--name (format-time-string "toko-showcase-%H%M%S") "The name of the hc terminal.")
(defvar showcase--address nil "The address of the hc terminal.")
(defvar showcase--status nil "The last status of the terminal that hc gave.")
(defvar showcase--trusted 0 "The time of the last check of the trust question of claude.")
(defvar showcase--board nil "The buffer of the showcase board.")
(defvar showcase--nodes nil "The node IDs of the cards: an alist (KEY . ID).")
(defvar showcase--live nil "The live node IDs of the sends: an alist (KEY . ID).")
(defvar showcase--step 0 "The number of the step that runs.")
(defvar showcase--since nil "The time when the step started.")
(defvar showcase--timer nil "The timer of the tour.")

(defconst showcase--captions
  '("Start a claude session in Herdr (hc run)."
    "Send: the card goes to the live session (hc send). claude writes reply.md; toko reads it when the session is idle."
    "Needs you: claude asks before a git commit. The live node shows the question, the Tasks button turns amber."
    "Planned: a When idle send waits for the session, in the section Planned of Tasks (i)."
    "Answer from the board: the key 1 on the live node presses [1] in the session (hc keys).")
  "The steps of the tour.")

(defconst showcase--cards
  '((caption "herdr-core showcase" "" 60 60 380)
    (hello "What is in this folder?"
           "Tell me in two sentences what this folder contains. Then offer two choices: add a README, or stop here."
           500 60 340)
    (commit "Commit the files"
            "Commit all the files of this folder with git, with the message \"First commit\". Then give me the short hash."
            500 420 340)
    (haiku "A haiku about Emacs" "Write a haiku about Emacs and a canvas of cards." 500 700 340))
  "The cards: (KEY TITLE BODY X Y W).")

(defun showcase--node (key)
  "Return the node ID of the card KEY."
  (alist-get key showcase--nodes))

(defun showcase--card (key)
  "Return the card ID of the card KEY."
  (with-current-buffer showcase--board
    (toko--node-card (rary-node (showcase--node key)))))

(defun showcase--caption (&optional note)
  "Show NOTE, then the steps in the caption card: the current one in bold."
  (let ((body (concat
               (if note (concat note "\n\n") "")
               (mapconcat (lambda (i)
                            (let ((text (format "%d. %s" i (nth i showcase--captions))))
                              (cond ((= i showcase--step) (concat "**" text "**"))
                                    ((< i showcase--step) (concat "✓ " text))
                                    (t text))))
                          (number-sequence 1 4) "\n\n")
               (format "\n\n*Session `%s` (%s), terminal %s.*"
                       showcase--name showcase--model (or showcase--address "starting")))))
    (when note
      (message "showcase: %s" (replace-regexp-in-string "[*`]" "" note)))
    (toko-card-update (showcase--card 'caption) :body body)
    (toko--show-card (showcase--card 'caption))
    (with-current-buffer showcase--board
      (rary-node-fit-height (showcase--node 'caption)))))

(defun showcase--shot (name)
  "Save a screenshot NAME.png in `showcase--shots', when it is set."
  (when showcase--shots
    ;; The canvas draws on a timer: let it draw first.
    (sit-for 1.5)
    (make-directory showcase--shots t)
    (call-process "import" nil nil nil "-window" "root"
                  (expand-file-name (concat name ".png") showcase--shots))))

(defun showcase--project ()
  "Make the git project of the session in out/showcase/project and return it."
  (let ((dir (expand-file-name "out/showcase/project/" showcase--root)))
    (when (file-directory-p dir)
      (delete-directory dir t))
    (make-directory dir t)
    (with-temp-file (expand-file-name "notes.md" dir)
      (insert "# Notes\n\nA small project for the toko.el showcase: a list of ideas for a prompt board.\n"))
    (with-temp-file (expand-file-name "ideas.txt" dir)
      (insert "- Send a card to an agent\n- Read its reply on the board\n- Answer its questions\n"))
    (let ((default-directory dir))
      (call-process "git" nil nil nil "init" "-q"))
    dir))

(defun showcase--board-setup ()
  "Make the board of the tour with its cards and show it."
  (let ((board (toko-board-create "herdr-core showcase")))
    (setq showcase--board (toko-open-board board))
    (with-current-buffer showcase--board
      (pcase-dolist (`(,key ,title ,body ,x ,y ,w) showcase--cards)
        (let ((card (toko-card-create :title title :body body :format 'markdown)))
          (apply #'rary-add-node :id (symbol-name key) :x x :y y :w w :h 120
                 :data (list :card card)
                 (toko--node-plist (toko-card card)))
          (rary-node-fit-height (symbol-name key))
          (push (cons key (symbol-name key)) showcase--nodes)))
      (toko-flush))
    (showcase--caption)
    (with-current-buffer showcase--board
      (rary-set-view 20 0 0.8))))

(defun showcase--poll-status ()
  "Ask hc the status of the terminal, into `showcase--status'."
  (when showcase--address
    (toko-herdr-get showcase--address
                    (lambda (term)
                      (unless (toko-herdr-error-p term)
                        (setq showcase--status (plist-get term :status)))))))

(defun showcase--answered-p (key)
  "Return non-nil when the card KEY has its answer card."
  (toko-thread-children (showcase--card key)))

(defun showcase--run (key)
  "Return the run of the send of the card KEY, or nil."
  (when-let* ((live (alist-get key showcase--live)))
    (with-current-buffer showcase--board
      (toko-herdr-agent--run live))))

(defun showcase--send (key &optional when)
  "Send the card KEY to the session, now or WHEN (see `toko-herdr-agent-send')."
  (with-current-buffer showcase--board
    (push (cons key (toko-herdr-agent-send (rary-node (showcase--node key))
                                           (toko-herdr-agent-key showcase--address)
                                           :when when))
          showcase--live)))

(defconst showcase--steps
  `((0 :do ,(lambda ()
              (toko-herdr-start showcase--name (showcase--project)
                                (list "claude" "--model" showcase--model
                                      "--permission-mode" "acceptEdits"
                                      "--add-dir" (expand-file-name "~/.cache/toko/herdr"))
                                nil
                                (lambda (address)
                                  (if (toko-herdr-error-p address)
                                      (showcase--caption (format "hc run failed: %s"
                                                                 (plist-get address :error)))
                                    (setq showcase--address address)
                                    (showcase--caption)))))
       :until ,(lambda ()
                 ;; claude asks first if you trust a new folder: Yes.
                 ;; hc gives no status during this question.
                 (when (and showcase--address (not showcase--status)
                            (> (- (float-time) showcase--trusted) 4))
                   (setq showcase--trusted (float-time))
                   (toko-herdr-read showcase--address 20
                                    (lambda (screen)
                                      (when (and (stringp screen)
                                                 (string-match-p "Enter to confirm" screen))
                                        (toko-herdr-keys showcase--address '("down" "enter") #'ignore)))))
                 (and (eq showcase--status 'idle)
                      (> (- (float-time) showcase--since) 8)))
       :timeout 90 :shot "1-session")
    (1 :do ,(lambda () (toko-herdr-agent-refresh) (showcase--send 'hello))
       :until ,(lambda () (showcase--answered-p 'hello))
       :timeout 240 :shot "2-answer")
    (2 :do ,(lambda () (showcase--send 'commit))
       :until ,(lambda () (plist-get (showcase--run 'commit) :needs-you))
       :timeout 240 :shot "3-needs-you")
    (3 :do ,(lambda ()
              (showcase--send 'haiku 'idle)
              (with-current-buffer showcase--board (toko-tasks)))
       :until ,(lambda () (> (- (float-time) showcase--since) 6))
       :timeout 30 :shot "4-planned")
    (4 :do ,(lambda ()
              (with-current-buffer showcase--board
                (when (rary-panel) (rary-panel-cancel))
                (rary-select (list (alist-get 'commit showcase--live)))
                (let ((last-command-event ?1))
                  (call-interactively #'toko-herdr-agent-digit))))
       :until ,(lambda () (and (showcase--answered-p 'commit) (showcase--answered-p 'haiku)))
       :timeout 300 :shot "5-answers"))
  "The steps: (CAPTION :do FN :until FN :timeout SECONDS :shot NAME).")

(defvar showcase--todo nil "The steps that did not start yet.")
(defvar showcase--current nil "The step that runs, or nil.")

(defun showcase--end (note)
  "End the tour with NOTE in the caption."
  (cancel-timer showcase--timer)
  (setq showcase--step 5)
  (showcase--caption note)
  (with-current-buffer showcase--board
    (rary-set-view 20 0 0.6))
  (showcase--shot "6-end")
  (when showcase--shots
    (kill-emacs 0)))

(defun showcase--tick ()
  "Play the tour: start the next step when the current one is done."
  (with-demoted-errors "showcase: %S"
    (showcase--poll-status)
    (cond
     ((and showcase--current (funcall (plist-get (cdr showcase--current) :until)))
      (showcase--shot (plist-get (cdr showcase--current) :shot))
      (setq showcase--current nil))
     ((and showcase--current
           (> (- (float-time) showcase--since) (plist-get (cdr showcase--current) :timeout)))
      (showcase--shot "timeout")
      (showcase--end (format "**Step %d timed out.** See the session: `hc attach %s`."
                             showcase--step showcase--name))))
    (unless showcase--current
      (if-let* ((step (pop showcase--todo)))
          (progn (setq showcase--current step
                       showcase--step (car step)
                       showcase--since (float-time))
                 (showcase--caption)
                 (funcall (plist-get (cdr step) :do)))
        (showcase--end (format "**Done.** The session stays in Herdr while Emacs runs: `hc attach %s`. Click the answers, or send more cards with `a` (tab herdr-core)."
                               showcase--name))))))

(defun showcase--kill-session ()
  "End the hc terminal of the tour."
  (when showcase--address
    (call-process-shell-command
     (format "%s kill -- %s; %s rm -- %s" toko-herdr-program showcase--address
             toko-herdr-program showcase--address)
     nil 0)))

(defun showcase ()
  "Start the tour in a temporary toko directory."
  (unless (executable-find toko-herdr-program)
    (user-error "The showcase needs hc"))
  (unless (executable-find "claude")
    (user-error "The showcase needs claude"))
  (setq toko-directory (file-name-as-directory (make-temp-file "toko-showcase-" t)))
  (toko-close)
  (add-hook 'kill-emacs-hook #'showcase--kill-session)
  (showcase--board-setup)
  (setq showcase--todo (copy-sequence showcase--steps)
        showcase--timer (run-at-time 1 1 #'showcase--tick)))

(run-with-timer 0.5 nil #'showcase)

;;; showcase.el ends here
