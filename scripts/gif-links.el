;;; gif-links.el --- The GIF of the links to cards  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `make gif-links' loads this file after scripts/gif.el.  It makes the
;; board Launch with 4 cards: "Release plan" (Org, tag urgent), and
;; "Launch checklist" with an Org link to "Release plan" in its text.
;; The pointer opens the context menu of "Release plan", goes to Copy,
;; then clicks Copy link: the toast "Link copied: Release plan" shows.
;; Then ~/notes.org opens at the right, and C-y pastes the link: Org
;; shows it as "Release plan".  The pointer selects "Landing page" on
;; the board, puts point on the link in notes.org, and C-c C-o selects
;; "Release plan" and shows it.  Then the camera goes back to the
;; checklist: a click selects it, a click on its link selects "Release
;; plan" again.  The GIF ends on a calm view.
;; Then it writes $GIF_OUT.mp4 and exits.

;;; Code:

(require 'org)

(defconst gif-links--cards
  '(("Release plan" org ("urgent") 0 0
     "Ship *v2.0* on Friday.
Freeze the features on Wednesday.")
    ("Landing page" markdown ("idea") 340 0
     "**Invoices in one click.**

No setup. No spreadsheet.")
    ("Release notes" markdown ("note") 0 210
     "## Version 2.0
- CSV export of the invoices
- Reports **3x faster**")
    ("Launch checklist" org ("todo") 340 210
     "- [X] Freeze the features
- [ ] Read %s
- [ ] Tag v2.0"))
  "Cards of the board: (TITLE FORMAT TAGS X Y BODY).
The body of the checklist gets the link to the first card at %s.")

(defvar gif-links--plan nil "Node ID of the card Release plan.")
(defvar gif-links--notes nil "The window of notes.org.")

(defun gif-links--setup ()
  "Make the database, the board Launch and ~/notes.org, and show the board."
  (setq toko-directory (expand-file-name "~/toko-data/")
        toko-default-format 'org)
  (toko-close)
  (pcase-dolist (`(,tag ,color ,preset) gif--tag-styles)
    (toko-tag-set tag :color color :style (or (nth 2 (assoc preset toko-tag-presets))
                                              (plist-get (toko-tag tag) :style))))
  (toko-set-setting "welcome-seen" t)
  (with-current-buffer (toko-open-board (toko-board-create "Launch"))
    (let (link)
      (pcase-dolist (`(,title ,format ,tags ,x ,y ,body) gif-links--cards)
        (let* ((card (toko-card (toko-card-create :title title :format format :tags tags
                                                  :body (format body link))))
               (id (apply #'rary-add-node :x x :y y :w 280 :h 120
                          :data (list :card (plist-get card :id) :tags (plist-get card :tags))
                          (toko--node-plist card))))
          (rary-node-fit-height id)
          (unless link
            (setq link (toko-link-text (plist-get card :id) 'org)
                  gif-links--plan id)))))
    ;; The minimap covers the checklist when the board is narrow.
    (when rary--minimap
      (toko-toggle-minimap))
    (toko-flush))
  ;; Org loads now, before the video.
  (write-region "* Meeting\nTalk about the launch date.\nThe plan: "
                nil "~/notes.org" nil 'silent)
  (with-current-buffer (find-file-noselect "~/notes.org")
    ;; A larger text, away from the edge: the GIF is 880 pixels wide.
    (text-scale-set 1)
    (setq line-prefix "  ")
    (goto-char (point-max)))
  (delete-other-windows)
  (switch-to-buffer (gif--board)))

(defun gif-links--text-xy (win pos &optional dx)
  "Return the screen pixel of POS in the window WIN, DX pixels at its right."
  (let ((p (pos-visible-in-window-p pos win t))
        (in (window-inside-pixel-edges win))
        (fe (frame-edges nil 'native-edges)))
    (list (round (+ (nth 0 fe) (nth 0 in) (car p) (or dx 0)))
          (round (+ (nth 1 fe) (nth 1 in) (cadr p) (/ (frame-char-height) 2))))))

(defun gif-links--link-xy (id)
  "Return the screen pixel of the center of the link in the text of node ID."
  (gif--on-board
   (let* ((node (rary-node id))
          (box (list (gif--node-xy id 0 0) (gif--node-xy id 1 1)))
          (o (gif--screen 0 0))
          (n 0) (sx 0) (sy 0))
     (cl-loop for y from (cadr (car box)) below (cadr (cadr box)) by 3 do
              (cl-loop for x from (car (car box)) below (car (cadr box)) by 3
                       for w = (rary-pixel-to-world (- x (car o)) (- y (cadr o)))
                       when (rary-text--link-at node (car w) (cdr w))
                       do (setq n (1+ n) sx (+ sx x) sy (+ sy y))))
     (and (> n 0) (list (/ sx n) (/ sy n))))))

(defun gif-links--selected-p (id)
  "Return non-nil when node ID is the single selected node."
  (gif--on-board (equal (rary-selected-nodes) (list id))))

(defun gif-links--right ()
  "Frame the right column of the board: Release plan is out of the view."
  (gif--frame (vector 325 -50 600 450) 0.6 0))

(setq gif--steps
      `(;; 1. The board, wide, then the camera moves in to the cards.
        (0.3 ,#'gif-links--setup)
        (0.8 ,(lambda ()
                (x-focus-frame nil)
                (gif--frame nil nil 260)
                (setq gif--pointer (gif--world 620 480))
                (apply #'call-process "xdotool" nil nil nil "mousemove"
                       (mapcar #'number-to-string gif--pointer))
                (let ((inhibit-message nil))
                  (message nil))
                (gif--video-start)))
        (0.8 ,(lambda () (gif--frame nil 0.75 60))
             ,#'gif--still)
        ;; 2. The context menu of Release plan: Copy, then Copy link.
        (0.4 ,(lambda () (gif--glide (gif--node-xy gif-links--plan 0.35 0.45) 0.8)))
        ;; Emacs waits in the GTK menu: one xdotool process does it all.
        ;; The menu opens at the pointer, so the items are at fixed
        ;; offsets from it: Copy, then right into its submenu, then down
        ;; to Copy link.
        (0.4 ,(lambda ()
                (pcase-let ((`(,x ,y) gif--pointer))
                  (apply #'gif--xdo
                         (append '("click" "3" "sleep" "0.6")
                                 (gif--moves (list (+ x 60) (+ y 211)) 0.6)
                                 '("sleep" "0.5")
                                 (gif--moves (list (+ x 200) (+ y 211)) 0.4)
                                 (gif--moves (list (+ x 230) (+ y 265)) 0.4)
                                 '("sleep" "0.5" "click" "1")))))
             ,(lambda () (and (gif--idle) (equal (current-kill 0 t)
                                                 (toko-link-text (gif--on-board (toko--node-card
                                                                                  (rary-node gif-links--plan))))))))
        ;; 3. notes.org at the right, and C-y pastes the link.
        (1.6 ,(lambda ()
                (setq gif-links--notes
                      (display-buffer (find-file-noselect "~/notes.org")
                                      '(display-buffer-in-direction (direction . right)
                                                                    (window-width . 0.4))))
                (select-window gif-links--notes)
                (gif-links--right))
             ,#'gif--still)
        (0.6 ,(lambda () (gif--xdo "key" "ctrl+y")))
        ;; 4. Select Landing page, then C-c C-o on the link in notes.org.
        (1.2 ,(lambda () (gif--glide (gif--node-xy (gif--card "Landing page") 0.5 0.6) 0.8
                                     "sleep" "0.3" "click" "1"))
             ,(lambda () (and (gif--idle) (gif-links--selected-p (gif--card "Landing page")))))
        (0.8 ,(lambda () (gif--glide (gif-links--text-xy gif-links--notes
                                                         (with-current-buffer (window-buffer gif-links--notes)
                                                           (point-max))
                                                         40)
                                     0.8 "sleep" "0.3" "click" "1")))
        (0.4 ,(lambda () (gif--xdo "key" "alt+b")))
        (0.6 ,(lambda () (gif--xdo "key" "ctrl+c" "ctrl+o"))
             ,(lambda () (and (gif--idle) (gif-links--selected-p gif-links--plan))))
        ;; 5. The checklist: a click selects it, a click on its link
        ;; selects Release plan.
        (1.6 ,(lambda () (gif-links--right))
             ,#'gif--still)
        (0.4 ,(lambda () (gif--glide (gif--node-xy (gif--card "Launch checklist") 0.6 0.85) 0.8
                                     "sleep" "0.3" "click" "1"))
             ,(lambda () (and (gif--idle) (gif-links--selected-p (gif--card "Launch checklist")))))
        (0.8 ,(lambda () (gif--glide (gif-links--link-xy (gif--card "Launch checklist")) 0.6
                                     "sleep" "0.4" "click" "1"))
             ,(lambda () (and (gif--idle) (gif-links--selected-p gif-links--plan))))
        ;; 6. A calm end: the 4 cards, the pointer on an empty place.
        (1.4 ,(lambda () (gif--frame nil 0.5 40)
                (gif--glide (gif--screen 320 560) 0.8))
             ,(lambda () (and (gif--idle) (gif--still))))
        (1.6 ,#'gif--end)))

(gif--play gif--steps)

;;; gif-links.el ends here
