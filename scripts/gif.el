;;; gif.el --- The GIF of toko on a private X server  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; scripts/gif.sh loads this file in a clean Emacs on Xvfb, with HOME in
;; a temporary directory and the fake agent as claude.  It makes the
;; board Launch (colors, tag styles, Org and Markdown, an image, arrows
;; and a group), records the screen with ffmpeg and plays this with the
;; pointer and real keys (xdotool): the camera moves in, the action bar
;; of a card, the Send dialog with the model opus, the live node with the
;; answer as it comes (two tool lines, then the text), the answer card
;; with its cost footer, the thread of the card with a reply and its
;; answer, the chain
;; of 4 cards collapsed into a stack, the command palette (C-k, a search,
;; RET shows the card), the tag panel (#, "urg" in the search field of
;; the tag list, RET, a new color and a new outline on the preview and
;; the card), and a wide view of the board.
;; Then it writes $GIF_OUT.mp4 and exits.  The frame has the look of the
;; clean frame of `make run' (`toko-demo-frame'), at the size of the
;; screen.
;;
;; Each step waits for a condition: a loaded machine makes the fake
;; agent and the redraws slow.  The pointer moves and the keys come from
;; xdotool processes that run while Emacs reads its events, so the hover
;; and the typed text show as they come.

;;; Code:

(require 'toko)
(require 'toko-agent)
(require 'toko-ui)
(require 'toko-thread)
(require 'toko-stack)
(require 'toko-demo)
(require 'toko-palette)
(require 'toko-tags)

(defvar gif--out (getenv "GIF_OUT") "Path of the video, without the extension.")
(defvar gif--ffmpeg nil "The ffmpeg process.")
(defvar gif--xdo nil "The last xdotool process.")
(defvar gif--pointer nil "The screen pixel (X Y) of the pointer after the last move.")
(defvar gif--errors nil "Errors of the steps, newest first.")
(defvar gif--stack nil "Node ID of the stack.")
(defvar gif--ids nil "Node IDs of the chain, before the collapse.")
(defvar gif--goal nil "The view (X Y ZOOM) of the last `gif--frame'.")
(defvar gif--last nil "The last place that `gif--settled' found.")

(defun gif--settled (hit)
  "Return the screen pixel of HIT when it is at the same place as at the last call.
A panel that opens moves: a click must wait until it stays."
  (let ((xy (gif--find-one hit)))
    (prog1 (and xy (equal xy gif--last) xy)
      (setq gif--last xy))))

;; Never the real agents: claude must be the fake agent.
(unless (string-suffix-p "fake-agent.sh" (file-truename (or (executable-find "claude") "")))
  (message "gif: claude is not the fake agent")
  (kill-emacs 1))

;; The first run of a command asks a question.  The GIF does not show it.
(advice-add 'yes-or-no-p :override #'always)

;;; Pointer and keys

(defun gif--xdo (&rest args)
  "Run xdotool with ARGS in the background.
Emacs reads each move and key while xdotool runs.  The step waits
for the end of the process (see `gif--idle')."
  (setq gif--xdo (make-process :name "xdotool" :command (cons "xdotool" args) :noquery t)))

(defun gif--idle ()
  "Return non-nil when the last xdotool process ended."
  (not (process-live-p gif--xdo)))

(defun gif--moves (xy &optional seconds)
  "Return the xdotool arguments of a pointer move to the screen pixel XY.
The move takes SECONDS (default 0.6) in small steps with an ease-in-out."
  (let* ((n (max 2 (round (* 40 (or seconds 0.6)))))
         (x0 (car gif--pointer))
         (y0 (cadr gif--pointer))
         args)
    (dotimes (i n)
      (let* ((u (/ (1+ i) (float n)))
             (e (* u u (- 3 (* 2 u)))))
        (setq args (nconc args (list "mousemove"
                                     (number-to-string (round (+ x0 (* e (- (car xy) x0)))))
                                     (number-to-string (round (+ y0 (* e (- (cadr xy) y0)))))
                                     "sleep" "0.025")))))
    (setq gif--pointer xy)
    args))

(defun gif--glide (xy &optional seconds &rest then)
  "Move the pointer to XY in SECONDS, then run the xdotool arguments THEN."
  (apply #'gif--xdo (append (gif--moves xy seconds) then)))

(defun gif--type (text)
  "Type TEXT at a human speed."
  (gif--xdo "type" "--delay" "75" text))

;;; Board

(defun gif--board ()
  "Return the board buffer."
  (car (toko--boards)))

(defmacro gif--on-board (&rest body)
  "Run BODY in the board buffer."
  `(with-current-buffer (gif--board) ,@body))

(defun gif--screen (px py)
  "Return the screen pixel (X Y) of the canvas pixel PX, PY of the board."
  ;; The edges of a window count from the native frame, which includes
  ;; the internal border.
  (let ((in (window-inside-pixel-edges (get-buffer-window (gif--board))))
        (fe (frame-edges nil 'native-edges)))
    (list (round (+ (nth 0 fe) (nth 0 in) px)) (round (+ (nth 1 fe) (nth 1 in) py)))))

(defun gif--world (x y)
  "Return the screen pixel of the world point X, Y of the board."
  (gif--on-board
   (pcase-let ((`(,vx ,vy ,z) (rary-view)))
     (gif--screen (* z (- x vx)) (* z (- y vy))))))

(defun gif--node-xy (id &optional fx fy)
  "Return the screen pixel of the point FX, FY of node ID.
FX and FY are parts of the width and the height (default 0.5 and 0.4)."
  (with-current-buffer (gif--board)
    (pcase-let ((n (rary-node id))
                (`(,vx ,vy ,z) (rary-view)))
      (gif--screen (* z (- (+ (rary-node-x n) (* (or fx 0.5) (rary-node-w n))) vx))
                   (* z (- (+ (rary-node-y n) (* (or fy 0.4) (rary-node-h n))) vy))))))

(defun gif--find (pred)
  "Return the screen pixels of the board where `rary-hit' satisfies PRED.
The value is an alist (HIT X Y) with the center of the pixels of each
HIT, from left to right.  It reads the last frame: call it when the
element shows."
  (with-current-buffer (gif--board)
    (let* ((win (get-buffer-window))
           (w (window-body-width win t))
           (h (window-body-height win t))
           (sums (make-hash-table :test #'equal))
           out)
      (cl-loop for py from 2 below h by 5 do
               (cl-loop for px from 2 below w by 5
                        for hit = (rary-hit px py)
                        when (and hit (funcall pred hit))
                        do (let ((s (gethash hit sums '(0 0 0))))
                             (puthash hit (list (+ (nth 0 s) px) (+ (nth 1 s) py) (1+ (nth 2 s))) sums))))
      (maphash (lambda (hit s)
                 (push (cons hit (gif--screen (/ (nth 0 s) (nth 2 s)) (/ (nth 1 s) (nth 2 s)))) out))
               sums)
      (sort out (lambda (a b) (< (cadr a) (cadr b)))))))

(defun gif--find-one (hit)
  "Return the screen pixel (X Y) of the center of HIT, or nil."
  (cdr (assoc hit (gif--find (lambda (h) (equal h hit))))))

(defun gif--bar (id)
  "Return the alist (KEY X Y) of the buttons of the action bar of node ID."
  (mapcar (lambda (b) (cons (nth 2 (car b)) (cdr b)))
          (gif--find (lambda (h) (and (eq (car h) 'actions) (equal (cadr h) id) (nth 2 h))))))

(defun gif--frame (ids &optional seconds margin)
  "Move the view to the nodes IDS (all nodes when nil) in SECONDS.
IDS can also be a world box [X Y W H].  MARGIN is in pixels (default
40).  The zoom is 1.0 at most."
  (with-current-buffer (gif--board)
    (let* ((nodes (and (listp ids) (mapcar #'rary-node (or ids (mapcar #'rary-node-id (rary-nodes))))))
           (x0 (and nodes (apply #'min (mapcar #'rary-node-x nodes))))
           (y0 (and nodes (apply #'min (mapcar #'rary-node-y nodes))))
           (x1 (and nodes (apply #'max (mapcar (lambda (n) (+ (rary-node-x n) (rary-node-w n))) nodes))))
           (y1 (and nodes (apply #'max (mapcar (lambda (n) (+ (rary-node-y n) (rary-node-h n))) nodes))))
           (box (if nodes (vector x0 y0 (- x1 x0) (- y1 y0)) ids))
           (m (or margin 40))
           (win (get-buffer-window))
           (w (window-body-width win t))
           (h (window-body-height win t))
           (z (min 1.0 (/ (- w m m) (float (aref box 2))) (/ (- h m m) (float (aref box 3)))))
           (view (list (- (+ (aref box 0) (/ (aref box 2) 2.0)) (/ w 2.0 z))
                       (- (+ (aref box 1) (/ (aref box 3) 2.0)) (/ h 2.0 z))
                       z)))
      (setq gif--goal view)
      (if seconds
          (rary-animate-view (nth 0 view) (nth 1 view) (nth 2 view) seconds)
        (apply #'rary-set-view view)))))

(defun gif--still ()
  "Return non-nil when the view of the board is at `gif--goal'."
  (gif--on-board (cl-every (lambda (a b) (< (abs (- a b)) 1e-3)) (rary-view) gif--goal)))

(defun gif--card (title)
  "Return the node ID of the card with TITLE on the board, or nil."
  (with-current-buffer (gif--board)
    (when-let* ((n (cl-find title (rary-nodes) :key #'rary-node-title :test #'equal)))
      (rary-node-id n))))

(defun gif--answer (id)
  "Return the node ID of the first answer to the card of node ID, or nil."
  (with-current-buffer (gif--board)
    (when-let* ((id)
                (card (car (toko-thread-children (toko--node-card (rary-node id)))))
                (node (toko--card-node card)))
      (rary-node-id node))))

(defun gif--chain ()
  "Return the node IDs of the post, its answer, the reply and its answer."
  (let* ((post (gif--card "Draft the launch post"))
         (a1 (gif--answer post))
         (reply (gif--answer a1)))
    (list post a1 reply (gif--answer reply))))

;;; The board Launch

(defconst gif--tag-styles
  '(("todo" "teal" "todo") ("urgent" "rose" "urgent") ("done" "emerald" "done")
    ("idea" "violet" "idea") ("note" "amber" "note") ("waiting" "orange" "waiting")
    ("ref" "blue" "ref") ("answer" "violet" nil) ("reply" "violet" "reply"))
  "Tag styles: (TAG COLOR PRESET).  PRESET nil keeps the default style.")

(defconst gif--cards
  '(("Launch plan" org ("todo") 0 0 300 #xfef3c7
     "- [X] Freeze the features
- [X] Write the release notes
- [ ] Record the demo
- [ ] Tag v2.0")
    ("Refunds count twice" org ("urgent") 0 250 300 nil
     "A refund of 40 EUR lowers the total by *80 EUR*.
Look at =monthly_total= in =report.py=.")
    ("Release notes" markdown ("note") 0 470 300 nil
     "## Version 2.0
- CSV export of the invoices
- Reports **3x faster**")
    ("Landing page" markdown ("idea") 380 0 300 #xfce7f3
     "**Invoices in one click.**

No setup. No spreadsheet.")
    ("The mark" org ("done") 380 190 300 nil
     "[[file:assets/logo.svg][The rary mark]]")
    ("Legal review" org ("waiting") 380 530 300 nil
     "Terms of use v2: the lawyer reads them this week.")
    ("Draft the launch post" markdown ("prompt") 760 0 320 #xdbeafe
     "Write a short post for the **2.0** release:

- the new CSV export
- the faster reports")
    ("Install guide" org ("ref") 780 310 280 #xdcfce7
     "#+begin_src sh
make install
#+end_src")
    ("API reference" markdown ("ref") 780 480 280 nil
     "`GET /invoices?month=3` returns the invoices of March."))
  "Cards of the board: (TITLE FORMAT TAGS X Y W COLOR BODY).")

(defun gif--setup ()
  "Make the project, the database and the board Launch, and show the board."
  (let ((project (expand-file-name "~/invoice-app/")))
    (make-directory project t)
    (setq toko-directory (expand-file-name "~/toko-data/"))
    (toko-close)
    (make-directory (expand-file-name "assets" toko-directory) t)
    (copy-file (expand-file-name "docs/logo.svg" (toko-rary-directory))
               (expand-file-name "assets/logo.svg" toko-directory) t)
    (pcase-dolist (`(,tag ,color ,preset) gif--tag-styles)
      (toko-tag-set tag :color color :style (or (nth 2 (assoc preset toko-tag-presets))
                                                (plist-get (toko-tag tag) :style))))
    (toko-set-setting "welcome-seen" t)
    (with-current-buffer (toko-open-board (toko-board-create "Launch"))
      (toko-set-board-directory project)
      (pcase-dolist (`(,title ,format ,tags ,x ,y ,w ,color ,body) gif--cards)
        (let* ((card (toko-card (toko-card-create :title title :format format :tags tags :body body)))
               (id (apply #'rary-add-node :x x :y y :w w :h 120
                          :data (list :card (plist-get card :id) :tags (plist-get card :tags))
                          (append (toko--node-plist card) (and color (list :color color))))))
          (rary-node-fit-height id)))
      (rary-add-edge (gif--card "Refunds count twice") (gif--card "Release notes") :label "fixed in")
      (rary-add-edge (gif--card "Landing page") (gif--card "The mark"))
      (rary-group (list (gif--card "Install guide") (gif--card "API reference")) "Docs")
      (toko-flush))
    (delete-other-windows)
    (switch-to-buffer (gif--board))))

;;; Video

(defvar gif--t0 nil "The time of the start of the video.")

(defun gif--video-start ()
  "Start the video of the screen, with the pointer."
  (setq gif--t0 (float-time))
  (setq gif--ffmpeg
        (make-process :name "ffmpeg" :buffer " *ffmpeg*" :connection-type 'pipe
                      :command (list "ffmpeg" "-y" "-loglevel" "error" "-f" "x11grab"
                                     "-draw_mouse" "1" "-framerate" "25" "-video_size"
                                     (format "%dx%d" (x-display-pixel-width) (x-display-pixel-height))
                                     "-i" (getenv "DISPLAY") "-c:v" "libx264" "-preset" "veryfast"
                                     "-crf" "18" "-pix_fmt" "yuv444p" (concat gif--out ".mp4")))))

(defun gif--end ()
  "Stop the video, write the messages and exit.  Exit 1 after an error."
  (when (process-live-p gif--ffmpeg)
    (process-send-string gif--ffmpeg "q")
    (while (process-live-p gif--ffmpeg)
      (accept-process-output gif--ffmpeg 0.1)))
  (with-current-buffer "*Messages*"
    (write-region nil nil (concat gif--out "-messages.txt")))
  (kill-emacs (if gif--errors 1 0)))

;;; Steps

(defun gif--log (format &rest args)
  "Keep the error FORMAT with ARGS in *Messages*, not in the echo area."
  (let ((inhibit-message t))
    (push (apply #'message format args) gif--errors)))

(defvar gif--steps
  `(;; 1. The board, wide, then the camera moves in to the post.
    (0.3 ,#'gif--setup)
    (0.8 ,(lambda ()
            ;; Without a window manager, the keys go where the focus is.
            (x-focus-frame nil)
            ;; The fit needs the size of the window: it shows now.  The
            ;; margin keeps the cards out of the title and the toolbar.
            (gif--frame nil nil 70)
            ;; The pointer starts on an empty place, below the answers.
            (setq gif--pointer (gif--world 1150 690))
            (apply #'call-process "xdotool" nil nil nil "mousemove"
                   (mapcar #'number-to-string gif--pointer))
            (let ((inhibit-message nil))
              (message nil))
            (gif--video-start)))
    ;; A world box: the post at the left, with room above it for the
    ;; tips of its action bar and at its right for the live node.
    (1.6 ,(lambda () (gif--frame [560 -150 1100 660] 0.75 0))
         ,#'gif--still)
    ;; 2. The action bar of the post: the pointer goes along its buttons.
    (0.6 ,(lambda () (gif--glide (gif--node-xy (gif--card "Draft the launch post") 0.45 0.55) 0.8))
         ,(lambda () (and (gif--idle) (gif--bar (gif--card "Draft the launch post")))))
    (0.3 ,(lambda ()
            (let ((bar (gif--bar (gif--card "Draft the launch post"))))
              (apply #'gif--xdo
                     (append (cl-loop for (_key . xy) in bar
                                      nconc (append (gif--moves xy 0.25) (list "sleep" "0.4")))
                             (gif--moves (cdr (assq 'toko-send bar)) 0.5)
                             (list "sleep" "0.3" "click" "1"))))))
    ;; 3. The Send dialog: the model opus, then Send.
    (0.5 ignore ,(lambda () (gif--find-one '(panel chips model "opus"))))
    (0.4 ,(lambda () (gif--glide (gif--find-one '(panel chips model "opus")) 0.6 "sleep" "0.2" "click" "1")))
    (0.5 ,(lambda () (gif--glide (gif--find-one '(panel button send)) 0.6 "sleep" "0.2" "click" "1")))
    ;; The live node shows the stream (FAKE_AGENT_DELAY=2: about 2.5 s),
    ;; then the answer card comes with its footer.
    (0.2 ,(lambda () (gif--glide (gif--node-xy (gif--card "Draft the launch post") 1.15 1.6) 0.5))
         ,(lambda () (gif--answer (gif--card "Draft the launch post"))))
    (1.4 ,(lambda () (gif--on-board (gif--frame (take 2 (gif--chain)) 0.6 60)))
         ,#'gif--still)
    ;; 4. The thread of the post: View thread on its action bar.
    (0.6 ,(lambda () (gif--glide (gif--node-xy (gif--card "Draft the launch post") 0.4 0.6) 0.7))
         ,(lambda () (and (gif--idle) (assq 'toko-thread (gif--bar (gif--card "Draft the launch post"))))))
    (0.5 ,(lambda () (gif--glide (cdr (assq 'toko-thread (gif--bar (gif--card "Draft the launch post"))))
                                 0.5 "sleep" "0.5" "click" "1"))
         ,(lambda () (with-current-buffer (window-buffer) (derived-mode-p 'toko-thread-mode))))
    ;; The pointer leaves the board: the toolbar is under it now.
    (0.2 ,(lambda () (let ((e (window-pixel-edges)))
                       (gif--glide (list (+ (nth 0 e) 260) (- (nth 3 e) 120)) 0.6))
            (gif--frame (take 2 (gif--chain)) nil 40)))
    (1.2 ,(lambda () (gif--xdo "key" "r"))
         ,(lambda () (with-current-buffer (window-buffer) toko-thread-compose-mode)))
    (0.4 ,(lambda () (gif--type "Make it shorter, one tweet.")))
    (0.6 ,(lambda () (gif--xdo "key" "ctrl+c" "ctrl+c"))
         ,(lambda () (nth 3 (gif--chain))))
    (1.6 ,(lambda () (gif--xdo "key" "q"))
         ,(lambda () (eq (window-buffer) (gif--board))))
    ;; 5. The chain of 4 cards becomes one stack.
    (0.3 ,(lambda () (gif--on-board (gif--frame (setq gif--ids (gif--chain)) nil 50)))
         ,#'gif--still)
    ;; Low on the card: its action bar covers the top of a small card.
    (0.5 ,(lambda () (gif--glide (gif--node-xy (gif--card "Draft the launch post") 0.3 0.85) 0.7
                                 "sleep" "0.3" "click" "1")))
    (0.6 ,(lambda () (gif--xdo "key" "K"))
         ,(lambda () (gif--on-board
                      (setq gif--stack (cl-find-if #'toko-stack--id (mapcar #'rary-node-id (rary-nodes)))))))
    ;; The stack and its last card, near: the pointer shows the bar of the stack.
    (0.8 ,(lambda () (gif--on-board (rary-select nil)
                                    (gif--frame (list gif--stack (nth 3 gif--ids)) 0.45 140)))
         ,#'gif--still)
    (0.2 ,(lambda () (gif--glide (gif--node-xy gif--stack 0.5 0.5) 0.7))
         ,(lambda () (and (gif--idle) (gif--bar gif--stack))))
    ;; 6. The command palette: C-k, a search, RET shows the card of the
    ;; tag urgent: step 7 changes its color.
    (0.6 ,(lambda () (gif--on-board (rary-select nil)) (gif--xdo "key" "ctrl+k"))
         ,(lambda () (and (gif--idle) (gif--find-one '(panel field query)))))
    (0.3 ,(lambda () (gif--type "refunds")))
    (0.6 ,(lambda () (gif--xdo "key" "Return"))
         ,(lambda () (gif--on-board (equal (rary-selected-nodes) (list (gif--card "Refunds count twice"))))))
    ;; 7. The tag panel: # shows the tag list with its search field, "urg"
    ;; and RET open the panel of the tag urgent, then a color swatch and an
    ;; outline tile change the preview and the card.
    (1.0 ,(lambda () (gif--on-board (rary-select nil)) (gif--xdo "key" "numbersign"))
         ,(lambda () (and (gif--idle) (gif--settled '(panel field filter)))))
    (0.3 ,(lambda () (gif--type "urg")))
    (0.5 ,(lambda () (gif--xdo "key" "Return"))
         ,(lambda () (and (gif--idle) (gif--settled '(panel chips color "orange")))))
    (0.4 ,(lambda () (gif--glide (gif--find-one '(panel chips color "orange")) 0.6 "sleep" "0.2" "click" "1")))
    (0.6 ,(lambda () (gif--glide (gif--find-one '(panel chips :outline double)) 0.6 "sleep" "0.2" "click" "1")))
    (1.4 ,(lambda () (gif--xdo "key" "Return")))
    ;; 8. A calm wide view of the whole board.
    (1.4 ,(lambda () (gif--on-board (gif--frame nil 0.35 70))
            (gif--glide (list (- (x-display-pixel-width) 200) (- (x-display-pixel-height) 60)) 0.8))
         ,#'gif--still)
    (0.1 ,(lambda () (gif--glide (gif--world 1150 690) 0.6)))
    (2.0 ,#'gif--end))
  "Steps: (PAUSE FUNCTION UNTIL).
FUNCTION runs PAUSE seconds after the step before ends.  The step ends
when UNTIL returns non-nil (default: the last xdotool process ended).")

(defun gif--play (steps)
  "Run the first of STEPS, wait for its end, then run the others.
A timer checks the end every 50 ms: between two checks, Emacs redraws
and reads the pointer moves and the keys."
  (pcase-let ((`(,pause ,fn ,until) (car steps)))
    (run-with-timer
     pause nil
     (lambda ()
       (let ((inhibit-message t))
         (message "gif: step %d at %.1f s" (- (length gif--steps) (length steps))
                  (- (float-time) (or gif--t0 (float-time)))))
       (condition-case err
           (funcall fn)
         (error (gif--log "gif: step %d: %S" (- (length gif--steps) (length steps)) err)))
       (let ((end (+ (float-time) 30)))
         (named-let wait ()
           (cond ((condition-case nil (funcall (or until #'gif--idle)) (error nil))
                  (gif--play (cdr steps)))
                 ((> (float-time) end)
                  (gif--log "gif: step %d did not end" (- (length gif--steps) (length steps)))
                  (gif--end))
                 (t (run-with-timer 0.05 nil #'wait)))))))))

(blink-cursor-mode -1)
;; The thread goes at the right of the board, half of the frame.
(add-to-list 'display-buffer-alist
             '("\\*toko thread" (display-buffer-reuse-window display-buffer-in-direction)
               (direction . right) (window-width . 0.5)))
;; No message in the echo area: the GIF shows the screen only.
(setq inhibit-message t)
;; The search fields of the panels edit in the minibuffer: the GIF shows
;; the text in the panel only.
(add-hook 'minibuffer-setup-hook
          (lambda ()
            (setq-local cursor-type nil)
            (let ((bg (face-background 'default nil t)))
              (face-remap-add-relative 'default :foreground bg)
              (face-remap-add-relative 'minibuffer-prompt :foreground bg))))
(setq frame-resize-pixelwise t)
(toko-demo-frame)
(set-frame-position nil 0 0)
;; The size is the text area: the border of the clean frame comes around it.
(let ((border (* 2 (frame-parameter nil 'internal-border-width))))
  (set-frame-size nil (- (x-display-pixel-width) border) (- (x-display-pixel-height) border) t))
;; A scene of scripts/gif-NAME.el sets its steps and plays them.
(unless (getenv "GIF_SCENE")
  (gif--play gif--steps))

;;; gif.el ends here
