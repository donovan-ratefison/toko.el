;;; toko-logo.el --- The animated logo of the toko help panel  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The logo of the About page of the Toko app (TokoMark.tsx and
;; TokoLogo.tsx of the app): three stones with a hearth, and the word
;; TOKO.  The welcome panel (`toko-help') shows it as its banner.  The
;; flames are violet, as the logo of Emacs.
;;
;; `toko-logo-svg' makes the SVG text of one image.  When the pointer
;; goes on the banner, the K and the last O swap places (TOKO reads
;; TOOK), the two O blink, and the fire grows.  When the pointer goes
;; away, the fire stays 0.8 s, then it goes down to the ember in 25 s.
;; A timer of 30 images a second sends the new images with
;; `rary-panel-set-banner' while an animation runs.  The timings and
;; the curves are the CSS of the app (styles.css).

;;; Code:

(require 'cl-lib)
(require 'rary)
(require 'rary-panel)

(declare-function rary-panel-set-banner "rary-panel" (svg))

;;; Curves and keyframes

(defconst toko-logo--ease '(0.25 0.1 0.25 1) "The CSS curve `ease'.")
(defconst toko-logo--ease-out '(0 0 0.58 1) "The CSS curve `ease-out'.")
(defconst toko-logo--ease-in-out '(0.42 0 0.58 1) "The CSS curve `ease-in-out'.")

(defun toko-logo--bezier (curve x)
  "Return the value of the CSS cubic-bezier CURVE at X, from 0 to 1.
CURVE is (X1 Y1 X2 Y2).  A bisection finds the parameter of X."
  (cl-destructuring-bind (x1 y1 x2 y2) curve
    (cl-flet ((at (a b u) (+ (* 3 a u (- 1 u) (- 1 u)) (* 3 b u u (- 1 u)) (* u u u))))
      (cond ((<= x 0) 0.0)
            ((>= x 1) 1.0)
            (t (let ((lo 0.0) (hi 1.0))
                 (dotimes (_ 20)
                   (if (< (at x1 x2 (/ (+ lo hi) 2)) x)
                       (setq lo (/ (+ lo hi) 2))
                     (setq hi (/ (+ lo hi) 2))))
                 (at y1 y2 (/ (+ lo hi) 2))))))))

(defun toko-logo--track (frames p curve)
  "Return the values of the keyframes FRAMES at the percent P.
FRAMES is a list of (PERCENT . VALUES), from 0 to 100.  CURVE eases
each segment, as the CSS `animation-timing-function'."
  (cl-loop for (a b) on frames
           unless b return (cdr a)
           when (<= p (car b))
           return (let ((e (toko-logo--bezier curve (/ (- p (car a)) (- (car b) (car a))))))
                    (cl-mapcar (lambda (u v) (+ u (* e (- v u)))) (cdr a) (cdr b)))))

;;; The image

(defconst toko-logo--swap-time 3.2 "Time of the letter swap in seconds.")

(defconst toko-logo--swap-k
  '((0 0 0) (7.8 65 50) (15.6 130 0) (84.4 130 0) (92.2 65 50) (100 0 0))
  "Keyframes toko-swap-k: the translation of the K.")

(defconst toko-logo--swap-o
  '((0 0 0 1) (7.8 -57 -50 1) (15.6 -114 0 1) (21.9 -114 0 1) (24.4 -114 0 0.1)
    (26.9 -114 0 1) (48.4 -114 0 1) (50.9 -114 0 0.1) (53.4 -114 0 1)
    (84.4 -114 0 1) (92.2 -57 -50 1) (100 0 0 1))
  "Keyframes toko-swap-o: the translation and the vertical scale of the last O.")

(defconst toko-logo--blink
  '((0 1) (21.9 1) (24.4 0.1) (26.9 1) (48.4 1) (50.9 0.1) (53.4 1) (100 1))
  "Keyframes toko-blink: the vertical scale of the first O.")

(defconst toko-logo--pupil-alpha
  '((0 0) (15.6 0) (18.8 1) (78.1 1) (81.3 0) (100 0))
  "Keyframes toko-pupil: the opacity of the pupils.")

(defconst toko-logo--pupil-move
  '((0 0 1) (21.9 0 1) (24.4 0 0.1) (26.9 0 1) (29.7 0 1) (34.4 -13 1) (48.4 -13 1)
    (50.9 -13 0.1) (53.4 -13 1) (56.3 -13 1) (60.9 13 1) (76.6 13 1) (79.7 0 1) (100 0 1))
  "Keyframes toko-pupil: the translation and the vertical scale of the pupils.")

(defconst toko-logo--sparks
  '((52 24 -5 0.2 1.4 "#ddd0ff") (55 18 3 0.7 1.7 "#b57cf0") (58 23 7 1.1 1.4 "#ddd0ff")
    (54 27 -2 0.45 1.2 "#b57cf0") (57 21 4 0.95 1.6 "#ddd0ff"))
  "The sparks: (X Y DX DELAY DURATION COLOR).
X, Y is the bottom point of the spark, DX its move to the side, DELAY
the time that its loop is in advance and DURATION the time of a loop.")

(defconst toko-logo--head
  (concat
   "<svg xmlns=\"http://www.w3.org/2000/svg\" class=\"toko-logo\" width=\"119\" height=\"34\" viewBox=\"-4 -9 119 34\">"
   "<defs><radialGradient id=\"toko-glow\">"
   "<stop offset=\"0\" stop-color=\"#a77bf0\" stop-opacity=\"0.55\"/>"
   "<stop offset=\"0.6\" stop-color=\"#a77bf0\" stop-opacity=\"0.18\"/>"
   "<stop offset=\"1\" stop-color=\"#a77bf0\" stop-opacity=\"0\"/>"
   "</radialGradient></defs>"
   ;; The mark: 129 x 63 in 45 x 22.
   "<g transform=\"scale(0.34884)\">"
   "<path fill=\"#494331\" opacity=\"0.1\" d=\"m60.544,33.611c-11.046,0-23.194,6.974-23.194,8.189c0,0.581,1.44,3.029,4.152,5.424c-15.164,0.686-40.072,3.1-39.072,7.188c0.341,1.395,9.625,7.923,21.499,7.923c11.874,0,33.816-3.367,35.228-3.629c3.337-0.618,5.953-0.129,7.949-0.777c7.116,0.94,14.612,1.671,19.094,1.671c5.535,0,29.326-0.259,30.599-0.578c1.522-0.382,7.777-9.799,12.089-13.725c-3.1-3.671-10.955-8.639-10.955-8.639c-16.687-1.578-24.612-0.489-32.864-0.712c-1.215-0.033-13.479-2.333-24.525-2.333z\"/>"
   "<g transform=\"translate(-36.867118,-81.151589)\">"
   "<g stroke-linejoin=\"round\" stroke-linecap=\"round\" transform=\"matrix(0.25524501,0,0,0.14420528,-46.151121,74.229734)\">"
   "<path d=\"m 510,55 70,-7 45,47 9,105 -12,95 -57,35 -70,-4 -23,-56 -6,-140 z\" fill=\"#8e8471\"/>"
   "<polygon points=\"495,326 472,270 480,215 525,250\" fill=\"#7e7562\"/>"
   "<polygon points=\"565,330 495,326 505,300 540,302\" fill=\"#494331\"/>"
   "<path d=\"M 625,95 547.09775,163.59355 484.95205,98.304021 510,55 580,48 Z\" fill=\"#a49a83\"/>"
   "<polygon points=\"592,142 555,140 580,48 625,95\" fill=\"#b0a58d\"/>"
   "<path transform=\"translate(0.06859075,-0.16297938)\" d=\"M 545,165 571.4622,142.83682 625,95 l 9,105 -12,95 -57,35 z\" fill=\"#5b5341\"/>"
   "</g>"
   ;; The hearth between the back stone and the two front stones.
   "<g transform=\"translate(36.867118,81.151589)\">"
   "<polygon points=\"50,51 53,47.5 57,46.5 61,48 63,51\" fill=\"#4f2a80\"/>"
   "<polygon points=\"54,51 56,48.5 59,49 60,51\" fill=\"#a52ecb\"/>")
  "The SVG text of the logo up to the fire.")

(defconst toko-logo--stones
  (concat
   "</g>"
   "<g stroke-linejoin=\"round\" stroke-linecap=\"round\" transform=\"matrix(0.26458333,0,0,0.1454831,17.023369,92.396165)\">"
   "<path d=\"m 110,60 80,-15 40,45 10,190 -40,50 -80,2 L 85,295 75,140 Z\" fill=\"#8e8471\"/>"
   "<polygon points=\"135,240 120,332 85,295 90,210\" fill=\"#7e7562\"/>"
   "<polygon points=\"110,60 190,45 230,90 170,130 105,105\" fill=\"#a49a83\"/>"
   "<polygon points=\"230,90 196,140 170,130 190,45\" fill=\"#b0a58d\"/>"
   "<path d=\"M 200,330 196.03809,140.25074 230,90 240,280 Z\" fill=\"#5b5341\"/>"
   "<path d=\"M 106.73015,103.96057 170,130 l 26,10\" fill=\"none\" stroke=\"#b3a88f\" stroke-width=\"2.5\"/>"
   "</g>"
   "<g stroke-linejoin=\"round\" stroke-linecap=\"round\" transform=\"matrix(0.24520931,0,0,0.1461602,35.787098,88.616602)\">"
   "<path d=\"m 330,68 62,-18 36,38 8,92 -8,120 -58,32 -65,-4 -23,-58 -6,-120 z\" fill=\"#8e8471\"/>"
   "<polygon points=\"288,210 330,245 305,328 282,270\" fill=\"#7e7562\"/>"
   "<path d=\"M 428,88 368,128 307.46808,102.61587 330,68 392,50 Z\" fill=\"#a49a83\"/>"
   "<polygon points=\"428,88 398,138 368,128 392,50\" fill=\"#b0a58d\"/>"
   "<path transform=\"matrix(0.90644596,0,0,0.9402087,30.023651,8.7693901)\" d=\"m 358.48963,163.17993 -84.74125,-15.98306 30.77096,-45.68119 79.13213,32.77977 z\" fill=\"#a49a83\"/>"
   "<polygon transform=\"translate(0.3917371,0.24304237)\" points=\"428,88 436,180 428,300 370,332 350,165\" fill=\"#5b5341\"/>"
   "</g>")
  "The SVG text of the two front stones, after the fire.")

(defun toko-logo--about (ox oy transform)
  "Return the attribute transform: TRANSFORM about the point OX, OY."
  (format " transform=\"translate(%g %g) %s translate(%g %g)\"" ox oy transform (- ox) (- oy)))

(defun toko-logo--flame (ox oy period reverse time burning)
  "Return the attribute transform of a flame at TIME, about OX, OY.
The flame flickers in a loop of PERIOD seconds, in the direction
alternate, or alternate-reverse when REVERSE.  Without BURNING, return
the empty string."
  (if (not burning)
      ""
    (let* ((n (/ time period))
           (f (- n (floor n)))
           (e (toko-logo--bezier toko-logo--ease-in-out
                                 (if (xor reverse (cl-oddp (floor n))) (- 1 f) f))))
      (toko-logo--about ox oy (format "scale(%.2f %.2f) skewX(%.2f)"
                                      (- 1 (* 0.08 e)) (+ 1 (* 0.12 e)) (* -4 e))))))

(defun toko-logo--spark (spark time burning)
  "Return the SVG text of SPARK at TIME, an element of `toko-logo--sparks'.
Without BURNING, the spark does not show."
  (cl-destructuring-bind (x y dx delay duration color) spark
    (concat (format "<polygon points=\"%g,%g %g,%g %g,%g %g,%g\" fill=\"%s\""
                    (- x 1.5) (- y 2) x (- y 4) (+ x 1.5) (- y 2) x y color)
            (if (not burning)
                " opacity=\"0\"/>"
              (let* ((n (/ (+ time delay) duration))
                     (p (- n (floor n)))
                     (e (toko-logo--bezier toko-logo--ease-out p)))
                (concat (format " opacity=\"%.2f\""
                                (car (toko-logo--track '((0 0) (15 1) (100 0)) (* 100 p) toko-logo--ease-out)))
                        (toko-logo--about x y (format "translate(%.2f %.2f) scale(%.2f)"
                                                      (* dx e) (* -34 e) (- 1 (* 0.6 e))))
                        "/>"))))))

(defun toko-logo-svg (fire-scale fire-alpha heat time swap ink)
  "Return the SVG text of one image of the logo.
FIRE-SCALE, 0 to 1, is the size of the fire, FIRE-ALPHA its opacity
and HEAT the opacity of the light on the stones and of the sparks.
TIME, in seconds, moves the flames and the sparks, while FIRE-ALPHA or
HEAT is above 0.  SWAP is the time in seconds since the start of the
letter swap (0 to 3.2), or nil for the letters at rest.  INK is the
color \"#rrggbb\" of the word TOKO."
  (let* ((burning (or (> fire-alpha 0) (> heat 0)))
         (p (and swap (* 100 (/ (min (max swap 0) toko-logo--swap-time) toko-logo--swap-time))))
         (pupil (if p
                    (let ((alpha (car (toko-logo--track toko-logo--pupil-alpha p toko-logo--ease-in-out)))
                          (move (toko-logo--track toko-logo--pupil-move p toko-logo--ease-in-out)))
                      (lambda (cx)
                        (concat (format " opacity=\"%.2f\"" alpha)
                                (toko-logo--about cx 52 (apply #'format "translate(%.2f 0) scale(1 %.2f)" move)))))
                  (lambda (_) " opacity=\"0\""))))
    (concat
     toko-logo--head
     ;; The fire: its glow and three flames.  It grows from the bottom center.
     (format "<g opacity=\"%.2f\"" fire-alpha)
     (toko-logo--about 56 54 (format "scale(%.2f %.2f)" (+ 0.3 (* 0.7 fire-scale)) fire-scale))
     ">"
     "<ellipse cx=\"56\" cy=\"34\" rx=\"26\" ry=\"20\" fill=\"url(#toko-glow)\"/>"
     "<g" (toko-logo--flame 48.5 50 0.4 nil time burning) ">"
     "<polygon points=\"46,50 46,42 48,34 51,42 51,50\" fill=\"#6b3fa0\"/></g>"
     "<g" (toko-logo--flame 64 50 0.33 t time burning) ">"
     "<polygon points=\"61,50 62,40 66,30 67,42 66,50\" fill=\"#7e55b3\"/>"
     "<polygon points=\"61,50 62,40 66,30 64,50\" fill=\"#9a6dd7\"/></g>"
     "<g" (toko-logo--flame 56.5 50 0.47 nil time burning) ">"
     "<polygon points=\"48,50 49,38 53,26 56,12 59,24 63,34 65,50\" fill=\"#7e55b3\"/>"
     "<polygon points=\"48,50 49,38 53,26 56,12 56,50\" fill=\"#9a6dd7\"/>"
     "<polygon points=\"52,50 53,40 56,30 58,40 60,50\" fill=\"#c7b3f5\"/>"
     "<polygon points=\"53,50 54,42 56,34 56,50\" fill=\"#f3edff\"/></g>"
     "</g>"
     toko-logo--stones
     ;; The heat in front of the stones: a light on their faces and sparks.
     (format "<g transform=\"translate(36.867118,81.151589)\" opacity=\"%.2f\">" heat)
     "<ellipse cx=\"56\" cy=\"36\" rx=\"36\" ry=\"26\" fill=\"url(#toko-glow)\" opacity=\"0.6\" style=\"mix-blend-mode:screen\"/>"
     (mapconcat (lambda (s) (toko-logo--spark s time burning)) toko-logo--sparks "")
     "</g></g></g>"
     ;; The word: 488 x 126 in 62 x 16, at 49, 3.
     "<g transform=\"translate(50.54 4.524) scale(0.12698)\">"
     (format "<g fill=\"none\" stroke=\"%s\" stroke-width=\"24\" stroke-linecap=\"round\" stroke-linejoin=\"round\">" ink)
     "<path d=\"M0,12 H90\"/><path d=\"M45,12 V88\"/>"
     "<circle cx=\"182\" cy=\"52\" r=\"38\""
     (if p (toko-logo--about 182 52 (format "scale(1 %.2f)" (car (toko-logo--track toko-logo--blink p toko-logo--ease-in-out)))) "")
     "/><g"
     (if p (apply #'format " transform=\"translate(%.2f %.2f)\"" (toko-logo--track toko-logo--swap-k p toko-logo--ease-in-out)) "")
     "><path d=\"M274,12 V88\"/><path d=\"M326,12 L274,64\"/><path d=\"M298,40 L334,88\"/></g>"
     "<circle cx=\"426\" cy=\"52\" r=\"38\""
     (if p (toko-logo--about 426 52 (apply #'format "translate(%.2f %.2f) scale(1 %.2f)"
                                           (toko-logo--track toko-logo--swap-o p toko-logo--ease-in-out)))
       "")
     "/></g>"
     ;; The pupils of the two O when they are side by side.
     (format "<circle cx=\"182\" cy=\"52\" r=\"11\" fill=\"%s\"%s/>" ink (funcall pupil 182))
     (format "<circle cx=\"312\" cy=\"52\" r=\"11\" fill=\"%s\"%s/>" ink (funcall pupil 312))
     "</g></svg>")))

(defun toko-logo-ink ()
  "Return the color of the panel titles of this board as \"#rrggbb\".
It is the title color of the theme of `rary-theme-function'."
  (format "#%06x" (aref (funcall rary-theme-function) 3)))

;;; The animation

(defvar toko-logo--clock #'float-time
  "Function that returns the time in seconds.  The tests change it.")

(defconst toko-logo--lit
  `((1 0.8 ,toko-logo--ease-out) (1 0.2 ,toko-logo--ease) (1 0.8 ,toko-logo--ease))
  "The moves of a lit fire, for the size, the opacity and the heat.
Each move is (TARGET DURATION CURVE).")

(defconst toko-logo--dying
  '((0 25 (0.5 0 1 1)) (0 25 (0.9 0 1 1)) (0 25 (0.5 0 1 1)))
  "The moves of a fire that goes down: as `toko-logo--lit'.")

(defvar-local toko-logo--fire 'out
  "The state of the fire: `out', `lit' or `dying'.")

(defvar-local toko-logo--due nil
  "The time of the next change of `toko-logo--fire', or nil.")

(defvar-local toko-logo--moves nil
  "The moves of the size, the opacity and the heat of the fire.
Each move is (FROM TO START DURATION CURVE).  nil is all 0.")

(defvar-local toko-logo--swap nil
  "The start time of the letter swap that runs, or nil.")

(defvar-local toko-logo--hover nil
  "Non-nil while the pointer is on the logo.")

(defvar-local toko-logo--timer nil
  "The timer of the animation, or nil.")

(defun toko-logo--values (now)
  "Return the size, the opacity and the heat of the fire at the time NOW."
  (if (not toko-logo--moves)
      (list 0 0 0)
    (cl-loop for (from to start duration curve) in toko-logo--moves
             collect (+ from (* (- to from) (toko-logo--bezier curve (/ (- now start) duration)))))))

(defun toko-logo--aim (now moves)
  "Start MOVES, a value as `toko-logo--lit', at the time NOW.
Each move starts from the value at NOW."
  (setq toko-logo--moves
        (cl-loop for v in (toko-logo--values now)
                 for (to duration curve) in moves
                 collect (list v to now duration curve))))

(defun toko-logo--step (now)
  "Change the state of the fire and of the swap for the time NOW."
  (while (and toko-logo--due (>= now toko-logo--due))
    (if (not (eq toko-logo--fire 'lit))
        (setq toko-logo--fire 'out
              toko-logo--due nil)
      (toko-logo--aim toko-logo--due toko-logo--dying)
      (setq toko-logo--fire 'dying
            toko-logo--due (+ toko-logo--due 25))))
  (when (and toko-logo--swap (>= (- now toko-logo--swap) toko-logo--swap-time))
    (setq toko-logo--swap nil)))

(defun toko-logo--frame (now)
  "Return the SVG text of the logo at the time NOW."
  (pcase-let ((`(,size ,alpha ,heat) (toko-logo--values now)))
    (toko-logo-svg size alpha heat now (and toko-logo--swap (- now toko-logo--swap)) (toko-logo-ink))))

(defun toko-logo--shown-p ()
  "Return non-nil when the panel that shows has the banner of the logo."
  (let ((svg (plist-get (plist-get (rary-panel) :banner) :svg)))
    (and (stringp svg) (string-search "class=\"toko-logo\"" svg))))

(defun toko-logo--stop ()
  "Stop the timer of the animation."
  (when toko-logo--timer
    (cancel-timer toko-logo--timer)
    (setq toko-logo--timer nil)))

(defun toko-logo-reset ()
  "Stop the animation and put the logo of this board at rest."
  (toko-logo--stop)
  (setq toko-logo--fire 'out
        toko-logo--due nil
        toko-logo--moves nil
        toko-logo--swap nil
        toko-logo--hover nil))

(defun toko-logo--tick ()
  "Show the next image of the logo, or stop the animation.
The animation stops when it ends, or when the panel that shows does
not have the logo.  An error stops it too."
  (condition-case err
      (if (not (toko-logo--shown-p))
          (toko-logo-reset)
        (let ((now (funcall toko-logo--clock)))
          (toko-logo--step now)
          (rary-panel-set-banner (toko-logo--frame now))
          (unless (or (memq toko-logo--fire '(lit dying)) toko-logo--swap)
            (toko-logo--stop))))
    (error (toko-logo--stop)
           (message "toko logo: %s" (error-message-string err)))))

(defun toko-logo--start ()
  "Start the timer of the animation, when it does not run."
  (unless toko-logo--timer
    (let ((buffer (current-buffer))
          timer)
      (setq timer (run-at-time 0 (/ 1.0 30)
                               (lambda ()
                                 (if (buffer-live-p buffer)
                                     (with-current-buffer buffer (toko-logo--tick))
                                   (cancel-timer timer))))
            toko-logo--timer timer))))

(defun toko-logo--hover-fn (hit _px _py)
  "Light the fire when HIT is the banner of the logo, else let it go down.
This is in `rary-hover-functions'."
  (let ((on (equal hit '(panel banner)))
        (now (funcall toko-logo--clock)))
    (cond ((and on (not toko-logo--hover) (toko-logo--shown-p))
           (setq toko-logo--hover t)
           (toko-logo--step now)
           (unless (eq toko-logo--fire 'lit)
             (toko-logo--aim now toko-logo--lit))
           (setq toko-logo--fire 'lit
                 toko-logo--due nil)
           (unless toko-logo--swap
             (setq toko-logo--swap now))
           (toko-logo--start))
          ((and toko-logo--hover (not on))
           (setq toko-logo--hover nil)
           (when (eq toko-logo--fire 'lit)
             (setq toko-logo--due (+ now 0.8)))))))

(add-hook 'rary-hover-functions #'toko-logo--hover-fn)

(provide 'toko-logo)
;;; toko-logo.el ends here
