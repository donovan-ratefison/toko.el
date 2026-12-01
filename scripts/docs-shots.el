;;; docs-shots.el --- The screenshots of the README on a private X server  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Load this file with `SHOTS_EL=scripts/docs-shots.el make shots'.
;; It puts links claude and pi to the fake agent first on the PATH,
;; opens the demo and writes the full screen to $SHOTS_DIR (out/):
;; board.png, welcome.png (the help panel), send-options.png (the Send dialog of one card),
;; send-dialog.png (the Send dialog of 3 cards), legend.png, stack.png,
;; library.png, tag-styles.png, history.png, history-diff.png,
;; agent-reply.png, thread.png, agent-failed.png and board-look.png.
;; Each shot is cropped: the dialogs and the panels to their box, the
;; other shots to the frame without the echo area.  The files go to
;; docs/ as they are.

;;; Code:

(require 'toko-demo)

(defvar docs-shots--dir (file-name-as-directory (getenv "SHOTS_DIR")) "Output directory.")

;; Never the real agents: claude and pi are links to the fake agent.
(let ((bin (make-temp-file "docs-shots-bin-" t))
      (fake (expand-file-name "scripts/fake-agent.sh")))
  (make-symbolic-link fake (expand-file-name "claude" bin))
  (make-symbolic-link fake (expand-file-name "pi" bin))
  (push bin exec-path)
  (setenv "PATH" (concat bin path-separator (getenv "PATH"))))
(unless (string-suffix-p "fake-agent.sh" (file-truename (or (executable-find "claude") "")))
  (message "docs-shots: claude is not the fake agent")
  (kill-emacs 1))

(defconst docs-shots--frame "1912x1008+0+0"
  "The crop of a full shot: the frame without the echo area.")

(defun docs-shots--shot (name &optional crop)
  "Write the screen to NAME.png, cut to CROP (WxH+X+Y, default the frame)."
  (redisplay t)
  (let ((file (concat docs-shots--dir name ".png")))
    (call-process "import" nil nil nil "-window" "root" "-crop" (or crop docs-shots--frame) file)
    ;; import keeps the offset of the crop in the file.
    (call-process "mogrify" nil nil nil "+repage" file)))

(defun docs-shots--quiet ()
  "Hide the toast of the board and empty the echo area."
  (docs-shots--on-board (rary-hide-toast))
  (message nil))

(defun docs-shots--key (&rest keys)
  "Press KEYS with xdotool."
  (apply #'call-process "xdotool" nil nil nil "key" "--delay" "80" keys))

(defun docs-shots--board-only ()
  "Show the board alone in the frame."
  (delete-other-windows (frame-first-window))
  (set-window-buffer (frame-first-window) (car (toko--boards))))

(defmacro docs-shots--on-board (&rest body)
  "Run BODY in the board buffer, with its window selected."
  `(let ((board (car (toko--boards))))
     (select-window (get-buffer-window board))
     (with-current-buffer board ,@body)))

(defvar docs-shots--stack nil "The ID of the stack of the stack shot.")
(defvar docs-shots--reply nil "The node ID of the reply card.")

(defun docs-shots--send (node)
  "Send the card of NODE to the agent claude (the fake agent), with no question."
  (cl-letf (((symbol-function 'yes-or-no-p) #'always))
    (toko-agent-send (rary-node node) "claude")))

(defun docs-shots--show (nodes)
  "Zoom the board to NODES, then select the last one."
  (rary-select nodes)
  (rary-zoom-to-selection)
  (rary-select (last nodes)))

(defun docs-shots--answer (node)
  "Return the node ID of the first answer to the card of NODE, or nil."
  (when-let* ((answer (car (toko-thread-children (toko--node-card (rary-node node))))))
    (rary-node-id (toko--card-node answer))))

(defun docs-shots--wait (pred)
  "Wait until PRED returns non-nil, 20 seconds at most.  Return its value.
A loaded machine makes the fake agent slow: a fixed delay is not enough."
  (let ((end (+ (float-time) 20)))
    (while (and (not (funcall pred)) (< (float-time) end))
      (accept-process-output nil 0.1))
    (funcall pred)))

(defun docs-shots--release-history ()
  "Save 3 new versions of the card Release checklist."
  (let* ((card (toko--node-card (rary-node "release")))
         (b0 (plist-get (toko-card card) :body))
         (b1 (concat b0 "\n- [ ] Write the notes"))
         (b2 (string-replace "- [ ] Tag the commit" "- [X] Tag the commit" b1)))
    (toko-card-update card :body b1)
    (toko-card-update card :body b2)
    (toko-card-update card :body (concat b2 "\n- [ ] Push the tag"))
    (toko--show-card card)
    (rary-node-fit-height "release")
    card))

(defconst docs-shots--steps
  `((0.5 ,(lambda () (toko-demo)))
    (1.5 ,(lambda () (x-focus-frame nil)
            (call-process "xdotool" nil nil nil "mousemove" "1900" "1060")))
    (0.2 ,(lambda () (docs-shots--quiet)))
    (0.5 ,(lambda () (docs-shots--shot "board")))
    ;; The welcome panel, as `?' shows it.
    (0.2 ,(lambda () (docs-shots--on-board (toko-help))))
    (1.0 ,(lambda () (docs-shots--shot "welcome" "640x600+637+204")
            (docs-shots--on-board (rary-hide-panel))))
    ;; The Send dialog of one card, with the agent claude.
    (0.2 ,(lambda () (docs-shots--on-board (rary-select '("parser"))
                                           (toko-send-dialog (rary-node "parser")))))
    (1.0 ,(lambda () (docs-shots--key "Down")))
    (1.0 ,(lambda () (docs-shots--shot "send-options" "818x856+548+76")
            (docs-shots--key "Escape")))
    ;; The Send dialog of 3 cards: the row Cards.
    (0.8 ,(lambda () (docs-shots--on-board (rary-select '("parser" "release" "ideas"))
                                           (call-interactively #'toko-send-to-agent))))
    (1.0 ,(lambda () (docs-shots--key "Down")))
    (1.0 ,(lambda () (docs-shots--shot "send-dialog" "818x856+548+76")
            (docs-shots--key "Escape")))
    ;; The legend: a dot of the tag color.
    (0.8 ,(lambda () (docs-shots--on-board (rary-select nil) (toko-legend))))
    (1.0 ,(lambda () (docs-shots--shot "legend" "468x429+723+290")
            (docs-shots--on-board (rary-hide-panel))))
    ;; A stack and the list of its cards.
    (0.8 ,(lambda () (docs-shots--on-board
                      (let ((stack (toko-stack-collapse "review")))
                        (rary-select (list stack))
                        (toko-stack-list stack)))))
    (1.2 ,(lambda () (docs-shots--shot "stack" "1480x560+220+140")
            (docs-shots--on-board (rary-hide-panel)
                                  (setq docs-shots--stack (toko-stack--id (car (rary-selected-nodes))))
                                  (toko-stack-expand docs-shots--stack)
                                  (rary-select nil))))
    ;; The library with a search.
    (0.8 ,(lambda () (with-current-buffer (toko-library) (toko-library-search "pro"))))
    (1.0 ,(lambda () (docs-shots--shot "library")
            (delete-window (get-buffer-window "*toko library*"))))
    ;; The tag list with the style preview of the tag urgent.
    (0.5 ,(lambda () (with-current-buffer (docs-shots--on-board (toko-tags))
                       (toko-tags--goto "urgent")
                       (toko-tags--preview))))
    (1.0 ,(lambda () (docs-shots--shot "tag-styles")
            (with-current-buffer "*toko tags*" (toko-tags-quit))))
    ;; The history of a card, then a diff of the version -2.
    (0.5 ,(lambda () (docs-shots--on-board (toko-history (docs-shots--release-history)))))
    (1.0 ,(lambda () (docs-shots--shot "history")
            (let ((history (cl-find-if (lambda (b) (string-prefix-p "*toko history" (buffer-name b)))
                                       (buffer-list))))
              (select-window (get-buffer-window history))
              (with-current-buffer history
                (goto-char (point-min))
                (search-forward " -2 ")
                (toko-history-diff)))))
    (1.0 ,(lambda () (docs-shots--shot "history-diff")
            (docs-shots--board-only)))
    ;; An answer, a reply card and its send that continues the conversation.
    (0.5 ,(lambda () (docs-shots--on-board (docs-shots--send "parser"))))
    (0.5 ,(lambda () (docs-shots--on-board
                      (let ((answer (docs-shots--wait (lambda () (docs-shots--answer "parser")))))
                        (setq docs-shots--reply
                              (toko-agent-follow-up answer (toko--node-card (rary-node answer))
                                                    "Which test comes first?"
                                                    "Start with the headings or the tables?"))
                        (toko-flush)
                        (docs-shots--show (list answer docs-shots--reply
                                                (docs-shots--send docs-shots--reply)))))))
    (1.2 ,(lambda () (docs-shots--shot "agent-reply")))
    ;; The thread of the card, with a reply buffer.
    (0.5 ,(lambda () (with-current-buffer (docs-shots--on-board
                                            (docs-shots--wait
                                             (lambda () (docs-shots--answer docs-shots--reply)))
                                            (rary-select nil)
                                            (rary-hide-toast)
                                            (toko-thread (toko--node-card (rary-node "parser"))))
                       (with-current-buffer (toko-thread-reply)
                         (insert "Add the pi error case\nUse the output of a real pi run with stopReason error.")))))
    (1.0 ,(lambda () (docs-shots--shot "thread")
            (let ((kill-buffer-query-functions nil))
              (kill-buffer "*toko reply*"))
            (docs-shots--board-only)))
    ;; A failed run keeps its live node.
    (0.5 ,(lambda () (setenv "FAKE_AGENT_FAIL" "1")
            (docs-shots--on-board
             (let ((live (docs-shots--send "ideas")))
               ;; A failed run is not in the running sends any more.
               (docs-shots--wait (lambda () (null (toko-agent-runs))))
               (docs-shots--show (list "ideas" live))))
            (setenv "FAKE_AGENT_FAIL" nil)))
    (1.0 ,(lambda () (docs-shots--shot "agent-failed")))
    ;; The look panel on the board Research, in a smaller frame.
    (0.5 ,(lambda () (set-frame-size nil 1294 728 t)
            (message nil)
            (toko-switch-board (car (cl-find "Research" (toko-boards) :key #'cadr :test #'equal)))))
    (1.0 ,(lambda () (docs-shots--on-board (toko-look)
                                           (rary-panel--set 'appearance 'light)
                                           (rary-panel--set 'color "Sage")
                                           (rary-panel--set 'pattern 'grid))))
    (1.2 ,(lambda () (docs-shots--shot "board-look" "1300x700+0+0")
            (with-current-buffer "*Messages*"
              (write-region nil nil (concat docs-shots--dir "messages.txt")))
            (kill-emacs 0))))
  "Steps: (SECONDS FUNCTION).  Each function runs SECONDS after the last one ends.")

(defun docs-shots--play (steps)
  "Run the first of STEPS after its delay, then the others.
The delay of a step starts when the step before it ends: a step can
wait for an agent (`docs-shots--wait')."
  (when steps
    (run-with-timer (caar steps) nil
                    (lambda ()
                      (condition-case err
                          (funcall (cadar steps))
                        (error (message "docs-shots: %S" err)))
                      (docs-shots--play (cdr steps))))))

(set-frame-size nil 1902 1026 t)
(docs-shots--play docs-shots--steps)

;;; docs-shots.el ends here
