;;; gif-review.el --- The GIF of Review changes  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `make gif-review' loads this file after scripts/gif.el.  It makes the
;; git repository ~/invoice-app with report.py, where monthly_total
;; subtracts a refund twice, and a board with the prompt card "Refunds
;; count twice" and two other cards.  The pointer sends the card to the
;; agent (Send on the action bar, then Send in the dialog).  The fake
;; agent runs scripts/gif-review-agent.sh: it fixes report.py and adds
;; test_report.py.  The answer card comes with "2 files changed" in its
;; footer.  The pointer opens the More panel of the answer and clicks
;; Review changes: the buffer shows the stat and the colored diff, then
;; q closes it.  The GIF ends on a calm view of the board.
;; Then it writes $GIF_OUT.mp4 and exits.

;;; Code:

(defconst gif-review--report
  "\"\"\"The monthly report of the invoices.\"\"\"


def monthly_total(invoices, refunds):
    \"\"\"Return the total of the month, less the refunds.\"\"\"
    total = sum(i.amount for i in invoices)
    for r in refunds:
        total -= r.amount
    return total - sum(r.amount for r in refunds)
"
  "The text of report.py before the run.")

(defconst gif-review--cards
  '(("Release notes" markdown ("note") 0 0 300
     "## Version 2.0
- CSV export of the invoices
- Reports **3x faster**")
    ("API reference" markdown ("ref") 0 230 300
     "`GET /invoices?month=3` returns the invoices of March.")
    ("Refunds count twice" org ("urgent") 380 0 320
     "A refund of 40 EUR lowers the total by *80 EUR*.
Fix =monthly_total= in =report.py=."))
  "Cards of the board: (TITLE FORMAT TAGS X Y W BODY).")

(defvar gif-review--q nil "Node ID of the card Refunds count twice.")

(defun gif-review--setup ()
  "Make the git project, the database and the board, and show the board."
  (let ((project (expand-file-name "~/invoice-app/")))
    (make-directory project t)
    (let ((default-directory project))
      (write-region gif-review--report nil "report.py" nil 'silent)
      (dolist (args '(("init" "-q") ("config" "user.name" "Ada") ("config" "user.email" "ada@example.com")
                      ("add" "-A") ("commit" "-q" "-m" "Monthly report")))
        (apply #'call-process "git" nil nil nil args)))
    (setq toko-directory (expand-file-name "~/toko-data/"))
    (toko-close)
    (pcase-dolist (`(,tag ,color ,preset) gif--tag-styles)
      (toko-tag-set tag :color color :style (or (nth 2 (assoc preset toko-tag-presets))
                                                (plist-get (toko-tag tag) :style))))
    (toko-set-setting "welcome-seen" t)
    (with-current-buffer (toko-open-board (toko-board-create "Invoices"))
      (toko-set-board-directory project)
      (pcase-dolist (`(,title ,format ,tags ,x ,y ,w ,body) gif-review--cards)
        (let* ((card (toko-card (toko-card-create :title title :format format :tags tags :body body)))
               (id (apply #'rary-add-node :x x :y y :w w :h 120
                          :data (list :card (plist-get card :id) :tags (plist-get card :tags))
                          (toko--node-plist card))))
          (rary-node-fit-height id)))
      (setq gif-review--q (gif--card "Refunds count twice"))
      (toko-flush))
    (delete-other-windows)
    (switch-to-buffer (gif--board))))

(defun gif-review--changes-p ()
  "Return non-nil when the answer has its changes."
  (when-let* ((a (gif--answer gif-review--q)))
    (gif--on-board (toko-agent-card-changes (toko--node-card (rary-node a))))))

(setenv "FAKE_AGENT_HOOK" (expand-file-name "gif-review-agent.sh" (file-name-directory load-file-name)))
;; The changes go at the right of the board, more than half of the frame.
(add-to-list 'display-buffer-alist
             '("\\*toko changes" (display-buffer-in-direction)
               (direction . right) (window-width . 0.6)))

(setq gif--steps
      `(;; 1. The board, wide, then the camera moves in to the card.
        (0.3 ,#'gif-review--setup)
        (0.8 ,(lambda ()
                (x-focus-frame nil)
                (gif--frame nil nil 70)
                (setq gif--pointer (gif--world 200 420))
                (apply #'call-process "xdotool" nil nil nil "mousemove"
                       (mapcar #'number-to-string gif--pointer))
                (let ((inhibit-message nil))
                  (message nil))
                (gif--video-start)))
        ;; A world box: the three cards, with room above them for the tips
        ;; of the action bar and at the right for the answer.
        (0.8 ,(lambda () (gif--frame [-20 -110 1180 500] 0.75 0))
             ,#'gif--still)
        ;; 2. Send on the action bar, then Send in the dialog.
        (0.4 ,(lambda () (gif--glide (gif--node-xy gif-review--q 0.45 0.55) 0.8))
             ,(lambda () (and (gif--idle) (assq 'toko-send (gif--bar gif-review--q)))))
        (0.4 ,(lambda () (gif--glide (cdr (assq 'toko-send (gif--bar gif-review--q))) 0.6
                                     "sleep" "0.4" "click" "1")))
        (0.5 ignore ,(lambda () (gif--settled '(panel button send))))
        (0.4 ,(lambda () (gif--glide (gif--find-one '(panel button send)) 0.6 "sleep" "0.3" "click" "1")))
        ;; 3. The live node, then the answer card with its changes.
        (0.2 ,(lambda () (gif--glide (gif--node-xy gif-review--q 0.5 2.2) 0.6))
             ,#'gif-review--changes-p)
        (0.6 ,(lambda () (gif--frame (list gif-review--q (gif--answer gif-review--q)) 0.6 60))
             ,#'gif--still)
        ;; The footer "... 2 files changed": the pointer shows it.
        (0.3 ,(lambda () (gif--glide (gif--node-xy (gif--answer gif-review--q) 0.75 1.08) 0.7)))
        ;; 4. More on the action bar of the answer, then Review changes.
        (0.6 ,(lambda () (gif--glide (gif--node-xy (gif--answer gif-review--q) 0.5 0.5) 0.5))
             ,(lambda () (and (gif--idle) (assq 'toko-more (gif--bar (gif--answer gif-review--q))))))
        (0.3 ,(lambda () (gif--glide (cdr (assq 'toko-more (gif--bar (gif--answer gif-review--q)))) 0.6
                                     "sleep" "0.4" "click" "1")))
        ;; Review changes is low in the list: the wheel scrolls to it.
        (0.3 ignore ,(lambda () (gif--settled '(panel choice pick edit))))
        (0.1 ,(lambda () (gif--glide (gif--find-one '(panel choice pick history)) 0.4
                                     "sleep" "0.2" "click" "5" "sleep" "0.1" "click" "5"))
             ,(lambda () (and (gif--idle) (gif--settled '(panel choice pick changes)))))
        (0.3 ,(lambda () (gif--glide (gif--find-one '(panel choice pick changes)) 0.5 "sleep" "0.3" "click" "1"))
             ,(lambda () (with-current-buffer (window-buffer) (derived-mode-p 'toko-changes-mode))))
        ;; 5. The stat and the diff.  The diff scrolls 6 lines to show the
        ;; end of the new test, then q closes the buffer.
        (2.0 ,(lambda () (gif--xdo "key" "ctrl+u" "6" "ctrl+v")))
        (1.6 ,(lambda () (gif--xdo "key" "q"))
             ,(lambda () (eq (window-buffer) (gif--board))))
        ;; 6. A calm view of the board.
        (0.3 ,(lambda () (gif--on-board (rary-select nil) (gif--frame nil 0.4 70)))
             ,#'gif--still)
        (0.1 ,(lambda () (gif--glide (gif--world 200 420) 0.6)))
        (1.2 ,#'gif--end)))

(gif--play gif--steps)

;;; gif-review.el ends here
