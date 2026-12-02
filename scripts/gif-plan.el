;;; gif-plan.el --- The GIF of a plan on the board, then Send each  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `make gif-plan' loads this file after scripts/gif.el.  It makes the
;; board Export with the prompt card "Add a CSV export" and two other
;; cards.  The pointer opens the action bar of the prompt card, clicks
;; Send, then Send in the dialog: the card goes to claude.  The fake
;; agent runs scripts/gif-plan-agent.sh, which calls the real script
;; toko-card of the skill toko-board: 3 step cards with the tags
;; agent-pi and agent-claude come under the prompt card, with the arrow
;; "plan", and the answer tells the user to press E.  The pointer
;; selects the 3 cards (a click, then two shift clicks) and presses E:
;; Send each sends the two steps of pi one after the other and the step
;; of claude.  The 3 answers come next to their cards, and the scene
;; ends on a calm view of the whole plan.

;;; Code:

(defconst gif-plan--cards
  '(("Invoices page" org ("idea") -100 0 280 #xfce7f3
     "Show the invoices of a month in a table.")
    ("Release notes" markdown ("note") -100 170 280 nil
     "## Version 2.1
- CSV export of the invoices")
    ("Add a CSV export" markdown ("prompt") 360 0 300 #xdbeafe
     "Users want the invoices of a month as a CSV file.

Columns: number, date, client, amount.

Make a plan on the board in 3 steps. Give each step to an agent."))
  "Cards of the board: (TITLE FORMAT TAGS X Y W COLOR BODY).")

(defconst gif-plan--steps
  '("1. Write the CSV writer" "2. Add the Export button" "3. Test the export")
  "Titles of the cards that the agent adds.")

(defun gif-plan--ids ()
  "Return the node IDs of the step cards that are on the board."
  (delq nil (mapcar #'gif--card gif-plan--steps)))

(defun gif-plan--setup ()
  "Make the project, the database and the board Export, and show the board."
  (let ((project (expand-file-name "~/invoice-app/")))
    (make-directory project t)
    (setq toko-directory (expand-file-name "~/toko-data/"))
    ;; The minimap covers the step cards at the bottom right.
    (setq toko-minimap nil)
    (toko-close)
    (pcase-dolist (`(,tag ,color ,preset) gif--tag-styles)
      (toko-tag-set tag :color color :style (or (nth 2 (assoc preset toko-tag-presets))
                                                (plist-get (toko-tag tag) :style))))
    (toko-set-setting "welcome-seen" t)
    (with-current-buffer (toko-open-board (toko-board-create "Export"))
      (toko-set-board-directory project)
      (pcase-dolist (`(,title ,format ,tags ,x ,y ,w ,color ,body) gif-plan--cards)
        (let* ((card (toko-card (toko-card-create :title title :format format :tags tags :body body)))
               (id (apply #'rary-add-node :x x :y y :w w :h 120
                          :data (list :card (plist-get card :id) :tags (plist-get card :tags))
                          (append (toko--node-plist card) (and color (list :color color))))))
          (rary-node-fit-height id)))
      (toko-flush))
    (delete-other-windows)
    (switch-to-buffer (gif--board))))

;; The agent of the scene, and the path of toko-card for it.
(let ((dir (file-name-directory load-file-name)))
  (setenv "FAKE_AGENT_HOOK" (expand-file-name "gif-plan-agent.sh" dir))
  (setenv "GIF_TOKO_CARD" (expand-file-name "../skills/toko-board/toko-card" dir)))
;; Send each asks with `y-or-n-p'.  The GIF does not show it.
(advice-add 'y-or-n-p :override #'always)
;; Short runs: the GIF stays under 25 s.
(setenv "FAKE_AGENT_DELAY" "1")

(setq gif--steps
      `(;; 1. The board, wide, then the camera moves in to the prompt card.
        (0.3 ,#'gif-plan--setup)
        (0.8 ,(lambda ()
                (x-focus-frame nil)
                (gif--frame nil nil 70)
                (setq gif--pointer (gif--world 560 420))
                (apply #'call-process "xdotool" nil nil nil "mousemove"
                       (mapcar #'number-to-string gif--pointer))
                (let ((inhibit-message nil))
                  (message nil))
                (gif--video-start)))
        ;; The prompt card at the left, with room at its right for the
        ;; live node and under it for the plan.
        (0.8 ,(lambda () (gif--frame [300 -120 1160 640] 0.75 0))
             ,#'gif--still)
        ;; 2. The action bar of the prompt card, then Send.
        (0.4 ,(lambda () (gif--glide (gif--node-xy (gif--card "Add a CSV export") 0.45 0.55) 0.8))
             ,(lambda () (and (gif--idle) (assq 'toko-send (gif--bar (gif--card "Add a CSV export"))))))
        (0.5 ,(lambda () (gif--glide (cdr (assq 'toko-send (gif--bar (gif--card "Add a CSV export"))))
                                     0.5 "sleep" "0.3" "click" "1")))
        ;; 3. The Send dialog: Send to claude.
        (0.5 ignore ,(lambda () (gif--find-one '(panel button send))))
        (0.6 ,(lambda () (gif--glide (gif--find-one '(panel button send)) 0.6 "sleep" "0.2" "click" "1")))
        ;; 4. The agent adds the 3 step cards, then its answer comes.
        (0.2 ,(lambda () (gif--glide (gif--world 900 520) 0.6))
             ,(lambda () (= 3 (length (gif-plan--ids)))))
        (0.2 ,(lambda () (gif--frame (cons (gif--card "Add a CSV export") (gif-plan--ids)) 0.6 60))
             ,(lambda () (gif--answer (gif--card "Add a CSV export"))))
        (0.3 ,(lambda () (gif--frame (append (list (gif--card "Add a CSV export")
                                                   (gif--answer (gif--card "Add a CSV export")))
                                             (gif-plan--ids))
                                     0.6 50))
             ,#'gif--still)
        ;; 5. The pointer selects the 3 steps: a click, then two shift
        ;; clicks.  Low on the card: the action bar covers its top.
        (1.0 ,(lambda ()
                (pcase-let ((`(,a ,b ,c) (gif-plan--ids)))
                  (apply #'gif--xdo
                         (append (gif--moves (gif--node-xy a 0.5 0.8) 0.7) (list "sleep" "0.3" "click" "1")
                                 (gif--moves (gif--node-xy b 0.5 0.8) 0.5)
                                 (list "sleep" "0.3" "keydown" "shift" "click" "1" "keyup" "shift")
                                 (gif--moves (gif--node-xy c 0.5 0.8) 0.5)
                                 (list "sleep" "0.3" "keydown" "shift" "click" "1" "keyup" "shift")))))
             ,(lambda () (and (gif--idle) (gif--on-board (= 3 (length (toko-agent-selected-cards)))))))
        ;; 6. The view makes room for the answers before the send: they
        ;; go at the right of their cards, or lower when a card is there.
        ;; An answer out of the view makes the board move to it.
        (0.4 ,(lambda () (gif--frame [350 0 1510 840] 0.6 70)
                ;; The pointer waits at the bottom left, out of the cards.
                (gif--glide (list 60 (- (x-display-pixel-height) 60)) 0.6))
             ,(lambda () (and (gif--idle) (gif--still))))
        ;; E: Send each.  pi runs its two steps one after the other.
        (0.3 ,(lambda () (gif--xdo "key" "E"))
             ,(lambda () (cl-every #'gif--answer (gif-plan--ids))))
        ;; A calm view of the whole plan.
        (0.6 ,(lambda ()
                (gif--on-board (rary-select nil))
                (let ((q (gif--card "Add a CSV export")))
                  (gif--frame (append (list q (gif--answer q)) (gif-plan--ids)
                                      (mapcar #'gif--answer (gif-plan--ids)))
                              0.5 70)))
             ;; The toast "pi answered" covers the last answer: wait for its end.
             ,(lambda () (and (gif--still) (gif--on-board (null rary-toast--timer)))))
        (1.5 ,#'gif--end)))

(gif--play gif--steps)

;;; gif-plan.el ends here
