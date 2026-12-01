;;; shots.el --- Screenshots and a video of toko on a private X server  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; scripts/shots.sh loads this file in a clean Emacs on Xvfb.  It opens
;; the demo, plays the steps of `shots--steps' with real keys
;; (xdotool), writes PNG files and one video in $SHOTS_DIR, then exits.

;;; Code:

(require 'toko-demo)

;; Never the real agents: claude and pi are links to the fake agent.
(let ((bin (make-temp-file "shots-bin-" t))
      (fake (expand-file-name "scripts/fake-agent.sh")))
  (make-symbolic-link fake (expand-file-name "claude" bin))
  (make-symbolic-link fake (expand-file-name "pi" bin))
  (push bin exec-path)
  (setenv "PATH" (concat bin path-separator (getenv "PATH"))))
(unless (string-suffix-p "fake-agent.sh" (file-truename (or (executable-find "claude") "")))
  (message "shots: claude is not the fake agent")
  (kill-emacs 1))

(defvar shots--dir (file-name-as-directory (getenv "SHOTS_DIR")) "Output directory.")
(defvar shots--ffmpeg nil "The ffmpeg process of the video, or nil.")

(defun shots--board ()
  "Return the board buffer of toko."
  (car (toko--boards)))

(defun shots--shot (name)
  "Write the screen to NAME.png."
  (redisplay t)
  (call-process "import" nil nil nil "-window" "root" (concat shots--dir name ".png"))
  (let ((inhibit-message t))
    (message "shot %s" name)))

(defun shots--run (&rest args)
  "Run xdotool with ARGS and wait for it."
  (apply #'call-process "xdotool" nil nil nil args))

(defun shots--node-xy (id)
  "Return the screen pixel (X Y) of the center of node ID of the board."
  (with-current-buffer (shots--board)
    (let* ((n (rary-node id))
           (v (rary-view))
           (win (get-buffer-window (current-buffer)))
           (in (window-inside-pixel-edges win))
           (fe (frame-edges nil 'inner-edges)))
      (list (+ (nth 0 fe) (nth 0 in)
               (round (* (- (+ (rary-node-x n) (/ (rary-node-w n) 2.0)) (nth 0 v)) (nth 2 v))))
            (+ (nth 1 fe) (nth 1 in)
               (round (* (- (+ (rary-node-y n) 20) (nth 1 v)) (nth 2 v))))))))

(defun shots--point-at (id)
  "Move the pointer to the top of node ID."
  (apply #'shots--run "mousemove" (mapcar #'number-to-string (shots--node-xy id))))

(defun shots--select (id)
  "Select node ID on the board and select the board window."
  (select-window (get-buffer-window (shots--board)))
  (with-current-buffer (shots--board)
    (rary-select (list id))))

(defun shots--video-start (name)
  "Start the video NAME.mp4 of the screen."
  (setq shots--ffmpeg
        (make-process :name "ffmpeg" :buffer " *ffmpeg*" :connection-type 'pipe
                      :command (list "ffmpeg" "-y" "-loglevel" "error" "-f" "x11grab"
                                     "-framerate" "30" "-video_size" "1920x1080"
                                     "-i" (getenv "DISPLAY") "-c:v" "libx264" "-preset" "veryfast"
                                     "-pix_fmt" "yuv420p" (concat shots--dir name ".mp4")))))

(defun shots--video-stop ()
  "Stop the video and wait for the file."
  (when (process-live-p shots--ffmpeg)
    (process-send-string shots--ffmpeg "q")
    (while (process-live-p shots--ffmpeg)
      (accept-process-output shots--ffmpeg 0.1))))

(defun shots--library (text)
  "Show the library with the search TEXT."
  (with-current-buffer (toko-library)
    (toko-library-search text)))

(defun shots--close-library ()
  "Close the library window."
  (when-let* ((w (get-buffer-window "*toko library*")))
    (delete-window w)))

(defvar shots--reply nil "Node ID of the reply card.")

(defun shots--abort-editor ()
  "Close the open card editor without a change."
  (when-let* ((b (cl-find-if (lambda (b) (string-prefix-p "*rary-edit" (buffer-name b)))
                             (buffer-list))))
    (with-current-buffer b (rary-text-edit-abort))))

(defconst shots--steps
  `((1.5 ,(lambda () (toko-demo)))
    (1.5 ,(lambda () (shots--shot "01-board")))
    (0.3 ,(lambda () (shots--point-at "parser")))
    (1.0 ,(lambda () (shots--shot "02-action-bar")))
    (0.3 ,(lambda () (shots--run "mousemove" "960" "1000")
            (toko-library)))
    (0.5 ,(lambda () (shots--run "key" "s")))
    (0.5 ,(lambda () (shots--run "type" "--delay" "180" "pro")))
    (1.0 ,(lambda () (shots--shot "03-library-search")))
    (0.2 ,(lambda () (shots--run "key" "Return")))
    (0.5 ,(lambda () (shots--close-library)
            (shots--select "release")))
    (0.5 ,(lambda () (shots--run "key" "t")))
    (0.8 ,(lambda () (shots--shot "04-tags")))
    (0.2 ,(lambda () (shots--run "key" "Escape" "Escape" "Escape")))
    ;; The agent flow, in a video.
    (0.5 ,(lambda () (shots--video-start "agent-flow")
            (shots--select "parser")
            (shots--point-at "parser")))
    (1.2 ,(lambda () (shots--run "mousemove" "960" "1000")
            (shots--run "key" "a")))
    (1.2 ,(lambda () (shots--run "key" "Return")))
    (1.5 ,(lambda () (shots--shot "05-agent-confirm")
            (shots--run "type" "--delay" "120" "yes")))
    (0.5 ,(lambda () (shots--run "key" "Return")))
    (1.2 ,(lambda () (shots--shot "06-agent-running")))
    (3.0 ,(lambda () (shots--shot "07-agent-answer")))
    (1.5 ,(lambda () (shots--video-stop)))
    ;; A reply continues the conversation of the answer.
    (0.3 ,(lambda () (with-current-buffer (shots--board)
                       (let* ((answer (car (toko-thread-children (toko--node-card (rary-node "parser")))))
                              (reply (toko-agent-reply (rary-node-id (toko--card-node answer)))))
                         (setq shots--reply reply)))))
    (0.8 ,(lambda () (shots--abort-editor)
            (with-current-buffer (shots--board)
              (rary-update-node shots--reply :title "Which test comes first?"
                                :text "Start with the headings or the tables?")
              (rary-node-fit-height shots--reply)
              (toko-flush)
              ;; Show the question, its answer and the reply.
              (rary-select (list "parser" (rary-edge-from (car (rary-node-edges shots--reply)))
                                 shots--reply))
              (rary-zoom-to-selection))))
    (1.0 ,(lambda () (shots--select shots--reply)
            (shots--shot "08-reply")
            (shots--run "key" "a")))
    (1.0 ,(lambda () (shots--run "key" "Return")))
    (1.2 ,(lambda () (shots--shot "09-reply-running")))
    (3.0 ,(lambda () (shots--shot "10-reply-answer")))
    ;; A failure keeps the live node.
    (0.2 ,(lambda () (setenv "FAKE_AGENT_FAIL" "1")
            (shots--select "ideas")
            (shots--run "key" "a")))
    (1.0 ,(lambda () (shots--run "key" "Return")))
    (3.5 ,(lambda () (setenv "FAKE_AGENT_FAIL" nil)
            (shots--shot "11-agent-failed")))
    (0.3 ,(lambda () (with-current-buffer (shots--board)
                       (rary-text-edit "logo"))))
    (1.0 ,(lambda () (shots--shot "12-editor")))
    (0.3 ,(lambda () (shots--abort-editor)
            (toko-switch-board (car (cl-find "Research" (toko-boards) :key #'cadr :test #'equal)))))
    (1.0 ,(lambda () (shots--shot "13-research")))
    (0.3 ,(lambda () (load-theme 'modus-vivendi t)
            (with-current-buffer (shots--board) (rary-set-appearance 'dark))))
    (1.5 ,(lambda () (shots--shot "14-research-dark")))
    (0.3 ,(lambda () (toko-switch-board (car (cl-find "Inbox" (toko-boards) :key #'cadr
                                                         :test #'equal)))))
    (0.2 ,(lambda () (with-current-buffer (shots--board) (rary-set-appearance 'dark))))
    (1.0 ,(lambda () (shots--shot "15-board-dark")
            (shots--library "plan")))
    (1.0 ,(lambda () (shots--shot "16-library-dark")))
    (0.5 ,(lambda () (with-current-buffer "*Messages*"
                       (write-region nil nil (concat shots--dir "messages.txt")))
            (kill-emacs 0))))
  "Steps: (SECONDS FUNCTION).  Each function runs SECONDS after the last one.")

(defun shots--play (steps)
  "Run the first of STEPS after its delay, then the others."
  (when steps
    (run-with-timer (caar steps) nil
                    (lambda ()
                      (shots--play (cdr steps))
                      (condition-case err
                          (funcall (cadar steps))
                        (error (message "shots: %S" err)))))))

(set-frame-size nil 1902 1026 t)
(shots--play shots--steps)

;;; shots.el ends here
