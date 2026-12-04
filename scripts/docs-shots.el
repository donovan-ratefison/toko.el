;;; docs-shots.el --- The screenshots of the manual (docs/manual.md) on a private X server  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Load this file with `SHOTS_EL=scripts/docs-shots.el make shots'.
;; It puts links claude and pi to the fake agent first on the PATH,
;; opens the demo and writes the full screen to $SHOTS_DIR (out/):
;; board.png, welcome.png (the help panel), send-short.png (the short
;; Send dialog), send-options.png (the Send dialog of one card with all
;; options), send-dialog.png (the Send dialog of 3 cards), legend.png,
;; stack.png, library.png, palette.png, tag-list.png, tag-panel.png,
;; tag-styles.png, history.png, history-diff.png, agent-reply.png,
;; tidy-chain.png, thread.png (with the composer of a reply),
;; agent-failed.png, board-look.png and dark.png (a board and its
;; thread after a click on the moon button).
;; The frame is the clean frame of `make run' (`toko-demo-frame') at
;; the top left of the screen.  Each shot is cropped: the dialogs and
;; the panels to their box, the other shots to the frame without the
;; echo area.  The files go to docs/ as they are.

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

(defun docs-shots--frame ()
  "Return the crop of a full shot: the frame without its border and the echo area."
  (let ((b (frame-internal-border-width)))
    (format "%dx%d+%d+%d" (- (frame-pixel-width) (* 2 b))
            (- (nth 1 (window-pixel-edges (minibuffer-window))) b) b b)))

(defun docs-shots--shot (name &optional crop)
  "Write the screen to NAME.png, cut to CROP (WxH+X+Y, default the frame)."
  (redisplay t)
  (let ((file (concat docs-shots--dir name ".png")))
    (call-process "import" nil nil nil "-window" "root" "-crop" (or crop (docs-shots--frame)) file)
    ;; import keeps the offset of the crop in the file.
    (call-process "mogrify" nil nil nil "+repage" file)))

(defun docs-shots--crop (&rest nodes)
  "Return the crop (WxH+X+Y) of the panel of the board and of NODES.
The board is the one of the first window.  The crop is their box with
a margin of 24 pixels for the shadow.  The frame is at the top left of
the screen."
  (with-selected-window (frame-first-window)
   (pcase-let* ((`(,wx ,wy ,ww ,wh) (window-inside-pixel-edges))
                (x0 most-positive-fixnum) (y0 most-positive-fixnum) (x1 0) (y1 0)
                (add (lambda (ax ay bx by)
                       (setq x0 (min x0 ax) y0 (min y0 ay) x1 (max x1 bx) y1 (max y1 by))))
                (v (rary-view)))
     ;; The panel: the canvas pixels where `rary-hit' finds it, 4 by 4.
     (cl-loop for py from 0 below (- wh wy) by 4
              do (cl-loop for px from 0 below (- ww wx) by 4
                          when (eq (car (rary-hit px py)) 'panel)
                          do (funcall add px py (+ px 4) (+ py 4))))
     (dolist (id nodes)
       (let ((n (rary-node id)) (z (* (nth 2 v) rary--scale)))
         (funcall add (* z (- (rary-node-x n) (nth 0 v))) (* z (- (rary-node-y n) (nth 1 v)))
                  (* z (- (+ (rary-node-x n) (rary-node-w n)) (nth 0 v)))
                  (* z (- (+ (rary-node-y n) (rary-node-h n)) (nth 1 v))))))
     (let ((x (max wx (round (- (+ wx x0) 24)))) (y (max wy (round (- (+ wy y0) 24)))))
       (format "%dx%d+%d+%d" (- (min ww (round (+ wx x1 24))) x) (- (min wh (round (+ wy y1 24))) y) x y)))))

(defun docs-shots--size (width height)
  "Give the frame the outer size WIDTH x HEIGHT pixels, its border included."
  (set-frame-size nil (- width (- (frame-pixel-width) (frame-text-width)))
                  (- height (- (frame-pixel-height) (frame-text-height))) t))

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
(defvar docs-shots--chain nil "The node ID of the reply card of the Tidy chain shot.")
(defvar docs-shots--inbox nil "The buffer of the board Inbox.")
(defvar docs-shots--tag-node nil "The node ID of the card of the tag panel shot.")

(defun docs-shots--thread ()
  "Add a thread of 3 Markdown cards with a heading, a list, code and a code block.
Show it in the window of the board and return its buffer."
  (let* ((q (toko-card-create :title "Speed up the board load" :format 'markdown
                              :body "The board **Launch** takes 2 s to open. Find the slow part of `toko--load` and propose a fix."))
         (a (toko-card-create :title "Answer: Speed up the board load" :format 'markdown
                              :body "## Findings

The load runs one query per card. On a board with 300 cards, that is **300 round trips**.

- `toko--placement-nodes` reads the placements.
- Each card then reads its tags with a *second* query.

## Fix

Read the cards and their tags in one join:

```elisp
(defun toko--load-cards (board)
  \"Return the cards of BOARD with their tags.\"
  (toko--select \"SELECT c.id, c.title, c.tags
                   FROM cards c JOIN placements p ON p.card = c.id
                  WHERE p.board = ?\" (list board)))
```

The load then takes about 40 ms."))
         (q2 (toko-card-create :title "Add a test for it" :format 'markdown
                               :body "Good. Add an ERT test that loads 300 cards.")))
    (toko-thread-add q nil "question")
    (toko-thread-add a q "answer" "claude" "c3039ab9-3e40-4f")
    (toko--exec "UPDATE threads SET stats = ? WHERE card = ?"
                (list "{\"model\":\"opus\",\"duration-ms\":38000,\"input-tokens\":9000,\"output-tokens\":3000,\"cost-usd\":0.04}" a))
    (toko-thread-add q2 a "question")
    (toko-thread q)))

(defun docs-shots--send (node)
  "Send the card of NODE to the agent claude (the fake agent), with no question."
  (cl-letf (((symbol-function 'yes-or-no-p) #'always))
    (toko-agent-send (rary-node node) "claude")))

(defun docs-shots--show (nodes)
  "Zoom the board to NODES, then select the last one."
  (rary-select nodes)
  (rary-zoom-to-selection)
  (rary-select (last nodes)))

(defun docs-shots--view (nodes &optional max-zoom)
  "Show NODES on the board with a margin, at the zoom MAX-ZOOM at most (default 1.2)."
  (let* ((ns (mapcar #'rary-node nodes))
         (x0 (apply #'min (mapcar #'rary-node-x ns)))
         (y0 (apply #'min (mapcar #'rary-node-y ns)))
         (x1 (apply #'max (mapcar (lambda (n) (+ (rary-node-x n) (rary-node-w n))) ns)))
         (y1 (apply #'max (mapcar (lambda (n) (+ (rary-node-y n) (rary-node-h n))) ns))))
    (apply #'rary-set-view (rary-fit-target 80 (or max-zoom 1.2) (vector x0 y0 (- x1 x0) (- y1 y0))))))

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
            (call-process "xdotool" nil nil nil "mousemove" "1900" "1075")))
    (0.2 ,(lambda () (docs-shots--quiet)))
    (0.5 ,(lambda () (docs-shots--shot "board")))
    ;; The welcome panel, as `?' shows it.
    (0.2 ,(lambda () (docs-shots--on-board (toko-help))))
    (1.0 ,(lambda () (docs-shots--shot "welcome" (docs-shots--crop))
            (docs-shots--on-board (rary-hide-panel))))
    ;; The short Send dialog of one card, as a new Emacs session shows it.
    (0.2 ,(lambda () (setq toko-ui--send-more nil)
            (docs-shots--on-board (rary-select '("parser"))
                                  (toko-send-dialog (rary-node "parser")))))
    (1.0 ,(lambda () (docs-shots--shot "send-short" (docs-shots--crop))
            (docs-shots--key "Escape")))
    ;; The Send dialog of one card with all options (More options).
    (0.8 ,(lambda () (setq toko-ui--send-more t)
            (docs-shots--on-board (toko-send-dialog (rary-node "parser")))))
    (1.0 ,(lambda () (docs-shots--key "Down")))
    (1.0 ,(lambda () (docs-shots--shot "send-options" (docs-shots--crop))
            (docs-shots--key "Escape")))
    ;; The Send dialog of 3 cards: the row Cards.
    (0.8 ,(lambda () (docs-shots--on-board (rary-select '("parser" "release" "ideas"))
                                           (call-interactively #'toko-send-to-agent))))
    (1.0 ,(lambda () (docs-shots--key "Down")))
    (1.0 ,(lambda () (docs-shots--shot "send-dialog" (docs-shots--crop))
            (docs-shots--key "Escape")
            (setq toko-ui--send-more nil)))
    ;; The legend: a dot of the tag color.
    (0.8 ,(lambda () (docs-shots--on-board (rary-select nil) (toko-legend))))
    (1.0 ,(lambda () (docs-shots--shot "legend" (docs-shots--crop))
            (docs-shots--on-board (rary-hide-panel))))
    ;; A stack and the list of its cards.  Ideas goes out of the column
    ;; of the answers during the shot: the crop takes the answer.
    (0.8 ,(lambda () (docs-shots--on-board
                      (rary-move-node "ideas" 1360 330)
                      (let ((stack (toko-stack-collapse "review")))
                        (rary-select (list stack))
                        (toko-stack-list stack)))))
    (1.2 ,(lambda () (docs-shots--shot "stack" (docs-shots--on-board
                                       (docs-shots--crop (car (rary-selected-nodes)) "answer")))
            (docs-shots--on-board (rary-hide-panel)
                                  (setq docs-shots--stack (toko-stack--id (car (rary-selected-nodes))))
                                  (toko-stack-expand docs-shots--stack)
                                  (rary-move-node "ideas" 900 330)
                                  (rary-select nil))))
    ;; The library panel with a search.
    (0.8 ,(lambda () (docs-shots--on-board (toko-library))))
    (0.5 ,(lambda () (docs-shots--on-board (rary-panel--set 'search "pro"))))
    (1.0 ,(lambda () (docs-shots--shot "library" (docs-shots--crop))
            (docs-shots--key "Escape")))
    ;; The command palette (C-k) with a query.
    (0.8 ,(lambda () (docs-shots--key "ctrl+k")))
    (0.8 ,(lambda () (apply #'call-process "xdotool" nil nil nil '("type" "--delay" "90" "re"))))
    (1.0 ,(lambda () (docs-shots--shot "palette" (docs-shots--crop))
            (docs-shots--key "Escape")))
    ;; The tag list panel (#), with a search: its field takes the keys.
    (0.8 ,(lambda () (docs-shots--on-board (rary-select nil)) (docs-shots--key "numbersign")))
    (0.8 ,(lambda () (apply #'call-process "xdotool" nil nil nil '("type" "--delay" "90" "r"))))
    (1.0 ,(lambda () (docs-shots--shot "tag-list" (docs-shots--crop))
            (docs-shots--key "Escape")))
    ;; The panel of the tag urgent, next to its card.
    (0.8 ,(lambda () (docs-shots--on-board (toko-tags--show-tag "urgent"))))
    (1.0 ,(lambda () (docs-shots--shot "tag-styles")
            (docs-shots--on-board (rary-hide-panel))))
    ;; The same panel next to its card alone, on a new board.
    (0.5 ,(lambda () (let ((card (docs-shots--on-board (toko--node-card (rary-node "release")))))
                       (setq docs-shots--inbox (car (toko--boards)))
                       (with-current-buffer (toko-open-board (toko-board-create "Release"))
                         (setq docs-shots--tag-node (toko-place-card card))
                         (rary-select nil)
                         (toko-tags--show-tag "urgent")))))
    (1.0 ,(lambda () (docs-shots--shot "tag-panel" (docs-shots--crop docs-shots--tag-node))
            (let ((board (window-buffer (frame-first-window))))
              (set-window-buffer (frame-first-window) docs-shots--inbox)
              (select-window (frame-first-window))
              (kill-buffer board))))
    ;; The history of a card, then a diff of the version -2.
    (0.5 ,(lambda () (docs-shots--on-board (toko-history (docs-shots--release-history)))))
    (1.0 ,(lambda () (docs-shots--shot "history")
            (let ((history (cl-find-if (lambda (b) (string-prefix-p "*toko history" (buffer-name b)))
                                       (buffer-list))))
              (select-window (get-buffer-window history))
              (with-current-buffer history
                (toko-history--goto (nth 2 toko-history--versions))
                (hl-line-highlight)
                (toko-history-diff)))))
    (1.0 ,(lambda () (docs-shots--shot "history-diff")
            (docs-shots--board-only)))
    ;; Tidy chain: a reply out of place and its answer, then the chain in a column.
    (0.5 ,(lambda () (docs-shots--on-board
                      (rary-move-node "ideas" 1360 330)
                      (setq docs-shots--chain
                            (toko-agent-follow-up "answer" (toko--node-card (rary-node "answer"))
                                                  "Which case first?" "Start with the paste on another board."))
                      (rary-move-node docs-shots--chain 1360 560)
                      (toko-flush)
                      (docs-shots--send docs-shots--chain))))
    (0.5 ,(lambda () (docs-shots--on-board
                      (docs-shots--wait (lambda () (docs-shots--answer docs-shots--chain)))
                      (rary-hide-toast)
                      (rary-select nil)
                      (toko-tidy-chain "review"))))
    (1.0 ,(lambda () (docs-shots--on-board
                      (docs-shots--view (list "review" "answer" docs-shots--chain
                                              (docs-shots--answer docs-shots--chain))
                                        1.0))))
    (0.8 ,(lambda () (message nil) (docs-shots--shot "tidy-chain")))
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
    ;; A thread as a chat: a heading, a list, inline code and a code block.
    (0.5 ,(lambda () (docs-shots--on-board
                      (docs-shots--wait (lambda () (docs-shots--answer docs-shots--reply)))
                      (rary-select nil)
                      (rary-hide-toast))
            (delete-other-windows (get-buffer-window (docs-shots--thread)))))
    ;; The composer under the thread, with its counts.
    (0.5 ,(lambda () (with-current-buffer (window-buffer (frame-first-window))
                       (toko-thread-reply))
            (with-current-buffer "*toko reply*"
              (insert "Use the demo board\nLoad its cards and count the queries of the load."))))
    (1.0 ,(lambda () (docs-shots--shot "thread")
            (with-current-buffer "*toko reply*"
              (erase-buffer)
              (toko-thread-cancel))
            (docs-shots--board-only)))
    ;; A failed run keeps its live node.
    (0.5 ,(lambda () (setenv "FAKE_AGENT_FAIL" "1")
            (docs-shots--on-board
             (let ((live (docs-shots--send "ideas")))
               ;; A failed run is not in the running sends any more.
               (docs-shots--wait (lambda () (null (toko-agent-runs))))
               (docs-shots--view (list "ideas" live) 2.0)))
            (setenv "FAKE_AGENT_FAIL" nil)))
    (1.0 ,(lambda () (docs-shots--shot "agent-failed")))
    ;; The look panel on the board Research, in a smaller frame.
    (0.5 ,(lambda () (docs-shots--size 1300 724)
            (message nil)
            (toko-switch-board (car (cl-find "Research" (toko-boards) :key #'cadr :test #'equal)))))
    (1.0 ,(lambda () (docs-shots--on-board (toko-look)
                                           (rary-panel--set 'appearance 'light)
                                           (rary-panel--set 'color "Sage")
                                           (rary-panel--set 'pattern 'grid))))
    (1.2 ,(lambda () (docs-shots--shot "board-look")
            (docs-shots--key "Return")))
    ;; Light and dark: the board Inbox and its thread, then one click
    ;; on the moon button of the board (its action, `rary-toggle-appearance').
    (0.5 ,(lambda () (docs-shots--size 1920 1064)
            (toko-switch-board (car (cl-find "Inbox" (toko-boards) :key #'cadr :test #'equal)))
            (docs-shots--board-only)
            (let* ((board (car (toko--boards)))
                   (thread (with-current-buffer board
                             (toko-thread (toko--node-card (rary-node "answer"))))))
              (delete-other-windows (get-buffer-window board))
              (set-window-buffer (split-window (get-buffer-window board) nil 'right) thread))
            (docs-shots--on-board (rary-select nil)
                                  (rary-set-view 0 0 0.8)
                                  (rary-toggle-appearance))))
    (1.5 ,(lambda () (docs-shots--quiet)
            (docs-shots--shot "dark")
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

(toko-demo-frame)
(set-frame-position nil 0 0)
(docs-shots--size 1920 1064)
(docs-shots--play docs-shots--steps)

;;; docs-shots.el ends here
