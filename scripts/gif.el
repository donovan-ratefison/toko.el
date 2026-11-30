;;; gif.el --- The GIF of the core loop of toko on a private X server  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; scripts/gif.sh loads this file in a clean Emacs on Xvfb, with HOME in
;; a temporary directory and the fake agent as claude.  It makes a small
;; project and a board, records the screen with ffmpeg while it plays
;; the core loop with real keys (xdotool): capture a region, send it,
;; the queued then running live node, the answer, a reply, an archive
;; with its toast.  Then it writes $GIF_OUT.mp4 and exits.

;;; Code:

(require 'toko)
(require 'toko-agent)
(require 'toko-capture)
(require 'toko-ui)

(defvar gif--out (getenv "GIF_OUT") "Path of the video, without the extension.")
(defvar gif--ffmpeg nil "The ffmpeg process.")
(defvar gif--ids nil "Alist (KEY . NODE-ID) of the cards of the board.")
(defvar gif--reply nil "Node ID of the reply card.")

;; Never the real agents: claude must be the fake agent.
(unless (string-suffix-p "fake-agent.sh" (file-truename (or (executable-find "claude") "")))
  (message "gif: claude is not the fake agent")
  (kill-emacs 1))

;; The first run of a command asks a question.  The GIF does not show it.
(advice-add 'yes-or-no-p :override (lambda (&rest _) t))

(defun gif--run (&rest args)
  "Run xdotool with ARGS and wait for it."
  (apply #'call-process "xdotool" nil nil nil args))

(defun gif--board ()
  "Return the board buffer."
  (car (toko--boards)))

(defun gif--select (&rest keys)
  "Select the board window and the cards of KEYS (symbols or node IDs)."
  (select-window (get-buffer-window (gif--board)))
  (with-current-buffer (gif--board)
    (rary-select (mapcar (lambda (k) (if (symbolp k) (alist-get k gif--ids) k)) keys))))

(defun gif--node-xy (id)
  "Return the screen pixel (X Y) near the top of node ID."
  (with-current-buffer (gif--board)
    (let* ((n (rary-node id))
           (v (rary-view))
           (in (window-inside-pixel-edges (get-buffer-window (current-buffer))))
           (fe (frame-edges nil 'inner-edges)))
      (list (+ (nth 0 fe) (nth 0 in)
               (round (* (- (+ (rary-node-x n) (* 0.6 (rary-node-w n))) (nth 0 v)) (nth 2 v))))
            (+ (nth 1 fe) (nth 1 in)
               (round (* (- (+ (rary-node-y n) 30) (nth 1 v)) (nth 2 v))))))))

(defun gif--point-at (id)
  "Move the pointer onto node ID."
  (apply #'gif--run "mousemove" (mapcar #'number-to-string (gif--node-xy id))))

(defun gif--jump (fn &rest args)
  "Call FN with ARGS without the view animation.
A view animation changes all pixels of many frames: the GIF gets big."
  (let ((rary-animate nil))
    (apply fn args)))

(defun gif--answer-of (key)
  "Return the node ID of the answer card of the card KEY, or nil."
  (with-current-buffer (gif--board)
    (when-let* ((card (car (toko-thread-children (toko--node-card (rary-node (alist-get key gif--ids)))))))
      (rary-node-id (toko--card-node card)))))

(defconst gif--notes "#+title: Invoice app

* Refunds count twice in the monthly total
A refund of 40 EUR on invoice 1042 lowers the total by 80 EUR.
The report of March is wrong by the sum of all refunds.
Look at =monthly_total= in =report.py=.

* Ideas
- Export the report as CSV.
"
  "The notes file of the project.")

(defconst gif--cards
  '((plan "Plan: release 0.3" org ("todo")
          "- [X] Fix the date filter
- [ ] Refunds in the report
- [ ] Update the changelog")
    (csv "CSV export" markdown ("idea")
         "One row per invoice: number, date, customer, total.

Use `;` as the separator for the accounting tool."))
  "Cards of the board: (KEY TITLE FORMAT TAGS BODY).")

(defun gif--setup ()
  "Make the project, the database and the board.  Show the notes and the board."
  (let* ((project (expand-file-name "~/invoice-app/"))
         (notes (expand-file-name "notes.org" project)))
    (make-directory project t)
    (with-temp-file notes (insert gif--notes))
    (setq toko-directory (expand-file-name "~/toko-data/"))
    (toko-close)
    (toko-tag-set "todo" :color "teal" :style (nth 2 (assoc "todo" toko-tag-presets)))
    (toko-tag-set "idea" :color "violet" :style (nth 2 (assoc "idea" toko-tag-presets)))
    (toko-set-setting "welcome-seen" t)
    (with-current-buffer (toko-open-board (toko-board-create "Inbox"))
      (toko-set-board-directory project)
      (pcase-dolist (`(,key ,title ,format ,tags ,body) gif--cards)
        (let ((id (toko-place-card (toko-card-create :title title :format format
                                                     :tags tags :body body))))
          (push (cons key id) gif--ids)))
      (pcase-dolist (`(,key ,x ,y) '((plan 0 420) (csv 960 0)))
        (rary-move-node (alist-get key gif--ids) x y)
        (rary-node-fit-height (alist-get key gif--ids)))
      (toko-flush))
    (delete-other-windows)
    (find-file notes)
    (let ((board-window (split-window-right (floor (* 0.42 (window-total-width))))))
      (set-window-buffer board-window (gif--board)))
    (goto-char (point-min))
    (search-forward "* Refunds")
    (beginning-of-line)
    (message nil)))

(defun gif--video-start ()
  "Start the video of the screen."
  (setq gif--ffmpeg
        (make-process :name "ffmpeg" :buffer " *ffmpeg*" :connection-type 'pipe
                      :command (list "ffmpeg" "-y" "-loglevel" "error" "-f" "x11grab"
                                     "-framerate" "25" "-video_size"
                                     (format "%dx%d" (x-display-pixel-width) (x-display-pixel-height))
                                     "-i" (getenv "DISPLAY") "-c:v" "libx264" "-preset" "veryfast"
                                     "-pix_fmt" "yuv420p" (concat gif--out ".mp4")))))

(defun gif--video-stop ()
  "Stop the video and wait for the file."
  (when (process-live-p gif--ffmpeg)
    (process-send-string gif--ffmpeg "q")
    (while (process-live-p gif--ffmpeg)
      (accept-process-output gif--ffmpeg 0.1))))

(defconst gif--steps
  `((0.5 ,#'gif--setup)
    (0.8 ,(lambda () (gif--run "mousemove" "1270" "790")
            ;; Without a window manager, the keys go where the focus is.
            (x-focus-frame nil)
            (with-selected-window (get-buffer-window (gif--board))
              (gif--jump #'rary-fit-view 1.0))))
    (0.8 ,#'gif--video-start)
    ;; Capture: the region of the bug report becomes a card.
    (0.7 ,(lambda () (gif--run "key" "ctrl+space")
            (gif--run "key" "--delay" "150" "Down" "Down" "Down" "Down")))
    (0.9 ,(lambda () (gif--run "key" "ctrl+c" "n")))
    (0.6 ,(lambda () (with-current-buffer (gif--board)
                       (push (cons 'bug (rary-node-id (cl-find "Refunds count twice in the monthly total"
                                                               (rary-nodes) :key #'rary-node-title
                                                               :test #'equal)))
                             gif--ids)
                       (gif--select 'bug))))
    (1.3 ,(lambda () (gif--select 'bug)
            (delete-other-windows)))
    (0.1 ,(lambda () (with-current-buffer (gif--board) (gif--jump #'rary-fit-view 1.0))))
    ;; The plan goes to claude at once (C-u a): claude runs.
    (1.0 ,(lambda () (gif--select 'plan)
            (gif--run "key" "ctrl+u" "a")))
    ;; The Send dialog of the bug card: the send waits in the queue.
    (0.6 ,(lambda () (gif--select 'bug)
            (gif--run "key" "a")))
    (1.2 ,(lambda () (gif--run "key" "Return")))
    ;; Answer of the plan, then the bug card runs and gets its answer.
    ;; Show the bug card and its answer large.
    (5.5 ,(lambda () (gif--select 'bug (gif--answer-of 'bug))
            (with-current-buffer (gif--board) (gif--jump #'rary-zoom-to-selection))))
    ;; Reply on the answer of the bug card.
    (1.0 ,(lambda () (gif--point-at (gif--answer-of 'bug))))
    (1.0 ,(lambda () (gif--select (gif--answer-of 'bug))
            (setq gif--reply (toko-agent-reply (gif--answer-of 'bug)))))
    (0.8 ,(lambda () (gif--run "type" "--delay" "45" "Add a test for invoice 1042 first.")))
    (2.0 ,(lambda () (gif--run "key" "ctrl+c" "ctrl+c")))
    ;; r (rary) renames the reply card.
    (0.8 ,(lambda () (gif--select gif--reply)
            (gif--run "key" "r")))
    (0.5 ,(lambda () (gif--run "key" "ctrl+a" "ctrl+k")
            (gif--run "type" "--delay" "45" "Test first")))
    (1.0 ,(lambda () (gif--run "key" "Return")))
    ;; Archive the plan and its answer: the toast offers Undo.
    (1.0 ,(lambda () (gif--run "mousemove" "1270" "790")
            (with-current-buffer (gif--board) (gif--jump #'rary-fit-view 1.0))))
    (0.8 ,(lambda () (gif--select 'plan (gif--answer-of 'plan))))
    (0.8 ,(lambda () (gif--run "key" "Delete")))
    (2.5 ,(lambda () (gif--video-stop)
            (with-current-buffer "*Messages*"
              (write-region nil nil (concat gif--out "-messages.txt")))
            (kill-emacs 0))))
  "Steps: (SECONDS FUNCTION).  Each function runs SECONDS after the last one.")

(defun gif--play (steps)
  "Run the first of STEPS after its delay, then the others."
  (when steps
    (run-with-timer (caar steps) nil
                    (lambda ()
                      (gif--play (cdr steps))
                      (condition-case err
                          (funcall (cadar steps))
                        (error (message "gif: %S" err)))))))

(keymap-global-set "C-c n" #'toko-capture)
(blink-cursor-mode -1)
(setq frame-resize-pixelwise t)
(set-frame-position nil 0 0)
(set-frame-size nil (x-display-pixel-width) (x-display-pixel-height) t)
(gif--play gif--steps)

;;; gif.el ends here
