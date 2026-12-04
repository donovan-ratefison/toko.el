;;; gif-thread.el --- The GIF of the thread view  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `make gif-thread' loads this file after scripts/gif.el.  It makes the
;; git repository ~/invoice-app with report.py, where line 7 subtracts
;; the refunds a second time, and test_report.py.  The board "Invoices"
;; has a thread of 4 cards, made directly in the database (no run): a
;; question, a long answer of claude with a code block and the file
;; reference report.py:7, a second question and its answer.  The pointer
;; selects the last card and `v' opens its thread view.  In the thread,
;; `p' goes up to the first answer, TAB folds it, S-TAB folds all the
;; messages, then shows them again, and `n' goes down.  `M-g i' (imenu,
;; with `fido-vertical-mode') shows the messages "claude: ..." as a
;; vertical list: "refu" and RET go back to the first answer.  The
;; pointer clicks report.py:7: report.py opens at the right, with the
;; line 7 highlighted.  The GIF ends on the thread and the file.
;; Then it writes $GIF_OUT.mp4 and exits.

;;; Code:

(require 'hl-line)
(require 'icomplete)
(require 'imenu)

(defconst gif-thread--report
  "\"\"\"The monthly report of the invoices.\"\"\"


def monthly_total(invoices, refunds):
    total = sum(i.amount for i in invoices)
    total -= sum(r.amount for r in refunds)
    return total - sum(r.amount for r in refunds)


def report(invoices, refunds, month):
    total = monthly_total(invoices, refunds)
    return [
        f\"Report of {month}\",
        f\"Invoices: {len(invoices)}\",
        f\"Total: {total:.2f} EUR\",
    ]
"
  "The text of report.py.  Line 7 has the bug.")

(defconst gif-thread--test
  "from report import monthly_total


def test_no_refund():
    assert monthly_total([Invoice(100)], []) == 100
"
  "The text of test_report.py.")

(defconst gif-thread--messages
  '(("Wrong March total" "question" "markdown" nil
     "The report of March shows 1120 EUR. The invoices less the refunds give 1160 EUR.")
    ("Refunds count twice" "answer" "markdown" (:model "opus" :duration-ms 38000 :input-tokens 9800
                                                :output-tokens 2100 :cost-usd 0.04)
     "The total of March is 40 EUR too low: `monthly_total` subtracts each refund twice.

Line 6 subtracts the refunds. Line 7 subtracts them again, in report.py:7:

```python
    total -= sum(r.amount for r in refunds)
    return total - sum(r.amount for r in refunds)
```

The fix is one line: `return total`. A test in test_report.py can check a month with one refund.")
    ("Add a test for it" "question" "markdown" nil
     "Which test shows the bug?")
    ("A test for one refund" "answer" "markdown" (:model "opus" :duration-ms 21000 :input-tokens 11200
                                                  :output-tokens 900 :cost-usd 0.03)
     "Put it in test_report.py, next to the other test:

```python
def test_one_refund():
    invoices = [Invoice(1200)]
    refunds = [Refund(40)]
    assert monthly_total(invoices, refunds) == 1160
```

It fails now. It passes when report.py:7 returns `total`."))
  "The thread: (TITLE ROLE FORMAT STATS BODY), from the first question.")

(defvar gif-thread--cards nil "Card IDs of the thread, in order.")

(defun gif-thread--setup ()
  "Make the git project, the database, the board and its thread.
Then show the board."
  (let ((project (expand-file-name "~/invoice-app/")))
    (make-directory project t)
    (let ((default-directory project))
      (write-region gif-thread--report nil "report.py" nil 'silent)
      (write-region gif-thread--test nil "test_report.py" nil 'silent)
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
      ;; Each card follows the card before it, as after 2 sends to claude.
      (let (parent node)
        (pcase-dolist (`(,title ,role ,format ,stats ,body) gif-thread--messages)
          (let* ((answer (equal role "answer"))
                 (card (toko-card-create :title title :format (intern format) :body body
                                         :tags (if answer '("answer") '("urgent")))))
            (toko-thread-add card parent role (and answer "claude") (and answer "7f3a91c2-5d4e"))
            (when stats
              (toko-agent--save-stats card (list :time (float-time)) stats))
            ;; The questions at x 0 and 820, each answer at the right of its question.
            (let* ((x (pcase (length gif-thread--cards) (0 0) (1 380) (_ 820)))
                   (y (if (= (length gif-thread--cards) 3) (+ 60 (rary-node-y (rary-node node))
                                                              (rary-node-h (rary-node node)))
                        0))
                   (id (if answer
                           (toko-agent--answer-node card x y)
                         (let ((row (toko-card card)))
                           (apply #'rary-add-node :x x :y y :w 300 :h 120
                                  :data (list :card card :tags (plist-get row :tags))
                                  (toko--node-plist row))))))
              (unless answer
                (rary-node-fit-height id))
              (when node
                (if (equal role "answer")
                    (rary-add-edge node id :label "claude")
                  (rary-add-edge node id)))
              (setq node id))
            (setq parent card)
            (setq gif-thread--cards (append gif-thread--cards (list card))))))
      (toko-flush))
    (delete-other-windows)
    (switch-to-buffer (gif--board))))

(defun gif-thread--buffer ()
  "Return the thread buffer, or nil."
  (cl-find-if (lambda (b) (with-current-buffer b (derived-mode-p 'toko-thread-mode))) (buffer-list)))

(defun gif-thread--at (card)
  "Return non-nil when point of the thread is on the heading line of CARD."
  (when-let* ((buf (gif-thread--buffer)))
    (with-current-buffer buf
      (eq (point) (cdr (assoc card toko-thread--positions))))))

(defun gif-thread--xy (text)
  "Return the screen pixel of the center of the first TEXT in the first answer.
Return nil when TEXT is not in the thread window."
  (let* ((buf (gif-thread--buffer))
         (win (get-buffer-window buf))
         (pos (with-current-buffer buf
                (save-excursion
                  (goto-char (cdr (assoc (nth 1 gif-thread--cards) toko-thread--positions)))
                  (search-forward text)
                  (cons (match-beginning 0) (match-end 0)))))
         (a (pos-visible-in-window-p (car pos) win t))
         (b (pos-visible-in-window-p (cdr pos) win t))
         ;; X counts from the text area, Y from the top of the window.
         (in (window-inside-pixel-edges win))
         (fe (frame-edges nil 'native-edges)))
    (when (and a b)
      (list (round (+ (nth 0 fe) (nth 0 in) (/ (+ (car a) (car b)) 2.0)))
            (round (+ (nth 1 fe) (nth 1 (window-pixel-edges win)) (cadr a) 10))))))

;; The thread takes the window of the board.  A file of the thread opens
;; at its right, half of the frame.
(add-to-list 'display-buffer-alist '("\\*toko thread" (display-buffer-same-window)))
(add-to-list 'display-buffer-alist
             '("\\.py\\'" (display-buffer-in-direction) (direction . right) (window-width . 0.5)))
;; The file shows its line numbers.
(add-hook 'python-mode-hook #'display-line-numbers-mode)
;; The GIF shows the minibuffer of imenu: not the hook of gif.el that
;; hides the text of the minibuffer.
(setq minibuffer-setup-hook (seq-filter #'symbolp minibuffer-setup-hook))
(setq imenu-auto-rescan t)
(fido-vertical-mode 1)

(setq gif--steps
      `(;; 1. The board with the thread of 4 cards.
        (0.3 ,#'gif-thread--setup)
        (0.8 ,(lambda ()
                (x-focus-frame nil)
                ;; The cards above the minimap, at the bottom right.
                (gif--on-board (rary-set-view -140 -120 0.7))
                (setq gif--pointer (gif--world 200 520))
                (apply #'call-process "xdotool" nil nil nil "mousemove"
                       (mapcar #'number-to-string gif--pointer))
                (let ((inhibit-message nil))
                  (message nil))
                (gif--video-start)))
        ;; 2. The pointer selects the last card, then v opens its thread.
        (1.0 ,(lambda () (gif--glide (gif--node-xy (gif--card "A test for one refund") 0.5 0.6) 0.9
                                     "sleep" "0.3" "click" "1"))
             ,(lambda () (and (gif--idle) (gif--on-board (rary-selected-nodes)))))
        (0.6 ,(lambda () (gif--xdo "key" "v"))
             ,(lambda () (eq (window-buffer) (gif-thread--buffer))))
        ;; The pointer goes to the right margin of the thread.
        (0.2 ,(lambda () (gif--glide (list 990 560) 0.7)))
        ;; 3. p goes up to the first answer, TAB folds it.
        (1.0 ,(lambda () (gif--xdo "key" "--delay" "600" "p" "p"))
             ,(lambda () (and (gif--idle) (gif-thread--at (nth 1 gif-thread--cards)))))
        (1.0 ,(lambda () (gif--xdo "key" "Tab")))
        ;; S-TAB folds all the messages, then S-TAB shows them all again.
        (1.6 ,(lambda () (gif--xdo "key" "shift+Tab")))
        (1.8 ,(lambda () (gif--xdo "key" "shift+Tab")))
        ;; n goes down to the last answer.
        (1.2 ,(lambda () (gif--xdo "key" "--delay" "600" "n" "n"))
             ,(lambda () (and (gif--idle) (gif-thread--at (nth 3 gif-thread--cards)))))
        ;; 4. M-g i: the messages in a vertical list.  "refu" and RET go
        ;; back to the first answer.
        (1.0 ,(lambda () (gif--xdo "key" "alt+g" "i"))
             ,(lambda () (and (gif--idle) (active-minibuffer-window))))
        (1.2 ,(lambda () (gif--type "refu")))
        (1.0 ,(lambda () (gif--xdo "key" "Return"))
             ,(lambda () (and (gif--idle) (not (active-minibuffer-window))
                              (gif-thread--at (nth 1 gif-thread--cards)))))
        ;; 5. A click on report.py:7 opens the file at its line.
        (1.0 ,(lambda () (gif--glide (gif-thread--xy "report.py:7") 0.9 "sleep" "0.4" "click" "1"))
             ,(lambda () (and (gif--idle) (equal (buffer-name (window-buffer)) "report.py"))))
        ;; 6. Line 7 pulses, then keeps the highlight of `hl-line-mode'.
        ;; A calm end: the pointer leaves the text.
        (0.3 ,(lambda () (gif--glide (list 900 460) 0.8)))
        (2.5 ,#'gif--end)))

(gif--play gif--steps)

;;; gif-thread.el ends here
