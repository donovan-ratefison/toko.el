;;; gif-choices.el --- The GIF of the choices of an answer  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `make gif-choices' loads this file after scripts/gif.el.  It makes
;; the board Speed with a prompt card and two notes, and plays this
;; with the pointer: the action bar of the prompt, Send, Send in the
;; dialog, the live node, then the answer card that ends with the list
;; Choose:.  The pointer shows the action bar of the answer, clicks
;; Choose, then the choice "Fast fix, small" in the panel Choose.  The
;; reply card comes under the answer and goes to the agent at once, and
;; its answer comes.  The GIF ends on a calm view of the board.
;;
;; scripts/gif-choices-agent.sh gives the answers of the fake agent
;; (FAKE_AGENT_HOOK).  The minimap is off: it covers the answers.

;;; Code:

(setq toko-minimap nil)
(setenv "FAKE_AGENT_HOOK"
        (expand-file-name "gif-choices-agent.sh" (file-name-directory load-file-name)))

(defconst gif--choices-cards
  '(("The board opens slowly" markdown ("prompt") 0 0 320 #xdbeafe
     "Find why the board takes **3 s** to open and fix it.")
    ("Open time" org ("note") 0 220 320 nil
     "400 cards: 3.1 s.
20 cards: 0.2 s.")
    ("Speed goals" org ("todo") 0 380 320 #xfef3c7
     "- [ ] Open in less than 1 s
- [ ] Keep the tests green"))
  "Cards of the board: (TITLE FORMAT TAGS X Y W COLOR BODY).")

(defun gif--choices-setup ()
  "Make the project, the database and the board Speed, and show the board."
  (let ((project (expand-file-name "~/board-app/")))
    (make-directory project t)
    (setq toko-directory (expand-file-name "~/toko-data/"))
    (toko-close)
    (pcase-dolist (`(,tag ,color ,preset) gif--tag-styles)
      (toko-tag-set tag :color color :style (or (nth 2 (assoc preset toko-tag-presets))
                                                (plist-get (toko-tag tag) :style))))
    (toko-set-setting "welcome-seen" t)
    (with-current-buffer (toko-open-board (toko-board-create "Speed"))
      (toko-set-board-directory project)
      (pcase-dolist (`(,title ,format ,tags ,x ,y ,w ,color ,body) gif--choices-cards)
        (let* ((card (toko-card (toko-card-create :title title :format format :tags tags :body body)))
               (id (apply #'rary-add-node :x x :y y :w w :h 120
                          :data (list :card (plist-get card :id) :tags (plist-get card :tags))
                          (append (toko--node-plist card) (and color (list :color color))))))
          (rary-node-fit-height id)))
      (toko-flush))
    (delete-other-windows)
    (switch-to-buffer (gif--board))))

(defun gif--prompt ()
  "Return the node ID of the prompt card."
  (gif--card "The board opens slowly"))

(defun gif--thread-ids ()
  "Return the node IDs of the prompt, its answer, the reply and its answer."
  (let* ((a1 (gif--answer (gif--prompt)))
         (reply (gif--answer a1)))
    (delq nil (list (gif--prompt) a1 reply (gif--answer reply)))))

(setq gif--steps
      `(;; 1. The board, then the camera moves in to the prompt.
        (0.3 ,#'gif--choices-setup)
        (0.8 ,(lambda ()
                (x-focus-frame nil)
                (gif--frame nil nil 70)
                (setq gif--pointer (gif--world 700 520))
                (apply #'call-process "xdotool" nil nil nil "mousemove"
                       (mapcar #'number-to-string gif--pointer))
                (let ((inhibit-message nil))
                  (message nil))
                (gif--video-start)))
        ;; The prompt at the left, with room at its right for the answer.
        (0.6 ,(lambda () (gif--frame [-40 -120 860 560] 0.7 0))
             ,#'gif--still)
        ;; 2. The action bar of the prompt, Send, then Send in the dialog.
        (0.4 ,(lambda () (gif--glide (gif--node-xy (gif--prompt) 0.45 0.6) 0.8))
             ,(lambda () (and (gif--idle) (assq 'toko-send (gif--bar (gif--prompt))))))
        (0.5 ,(lambda () (gif--glide (cdr (assq 'toko-send (gif--bar (gif--prompt))))
                                     0.6 "sleep" "0.4" "click" "1")))
        (0.5 ignore ,(lambda () (gif--settled '(panel button send))))
        (0.6 ,(lambda () (gif--glide (gif--find-one '(panel button send)) 0.6 "sleep" "0.3" "click" "1")))
        ;; 3. The live node, then the answer card with the list Choose:.
        (0.2 ,(lambda () (gif--glide (gif--node-xy (gif--prompt) 1.2 1.8) 0.5))
             ,(lambda () (gif--answer (gif--prompt))))
        (0.8 ,(lambda () (gif--frame (gif--thread-ids) 0.6 60))
             ,#'gif--still)
        ;; 4. The action bar of the answer: Choose opens the panel Choose.
        (0.8 ,(lambda () (gif--glide (gif--node-xy (gif--answer (gif--prompt)) 0.45 0.5) 0.8))
             ,(lambda () (and (gif--idle) (assq 'toko-choose (gif--bar (gif--answer (gif--prompt)))))))
        (0.5 ,(lambda () (gif--glide (cdr (assq 'toko-choose (gif--bar (gif--answer (gif--prompt)))))
                                     0.6 "sleep" "0.5" "click" "1")))
        (0.3 ignore ,(lambda () (gif--settled '(panel choice choice 1))))
        ;; The pointer goes down the choices, then clicks the first one.
        (0.6 ,(lambda () (gif--glide (gif--find-one '(panel choice choice 3)) 0.6 "sleep" "0.5")))
        (0.2 ,(lambda () (gif--glide (gif--find-one '(panel choice choice 1)) 0.5 "sleep" "0.6" "click" "1"))
             ,(lambda () (nth 2 (gif--thread-ids))))
        ;; 5. The reply goes to the agent at once: the view keeps room
        ;; below it for the live node and the answer.
        (0.3 ,(lambda ()
                (let ((reply (nth 2 (gif--thread-ids))))
                  (gif--on-board
                   (let ((r (rary-node reply)))
                     (gif--frame (vector (- (rary-node-x r) 60) (- (rary-node-y r) 280)
                                         (+ (rary-node-w r) 120) (+ (rary-node-h r) 560))
                                 0.6 0)))
                  (gif--glide (list 840 330) 0.8)))
             ,(lambda () (and (gif--still) (nth 3 (gif--thread-ids)))))
        ;; 6. A calm view of the 4 cards of the conversation.  The toast
        ;; "claude answered" goes: it covers the footer of the answer.
        (1.0 ,(lambda () (gif--on-board (rary-hide-toast))
                (gif--frame (gif--thread-ids) 0.6 70))
             ,#'gif--still)
        (2.0 ,#'gif--end)))

(gif--play gif--steps)

;;; gif-choices.el ends here
