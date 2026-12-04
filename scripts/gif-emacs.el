;;; gif-emacs.el --- The GIF of the Org agenda and of the project boards  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `make gif-emacs' loads this file after scripts/gif.el.  It makes the
;; board Launch with 3 cards, a reminder today on "Call the client", a
;; scheduled send today to claude on "Write the release notes", the file
;; ~/agenda.org with the line %%(toko-diary), and the git project
;; ~/invoice-app with report.py.  The rows go in the tables reminders
;; and scheduled with no timer: no reminder comes and no agent runs.
;;
;; Part A: the board shows, then M-x org-agenda-list opens the agenda of
;; the day at the right.  The two lines "Reminder: Call the client" and
;; "Send to claude: Write the release notes" are at their time in the
;; time grid.  The pointer clicks the title of the reminder, a link
;; toko:ID: the board selects the card "Call the client".
;;
;; Part B: report.py of ~/invoice-app fills the frame.  C-x p p shows the
;; known projects, "inv" and RET choose invoice-app, and the menu of the
;; project shows "[t] Toko board".  t asks "No toko board for
;; ~/invoice-app/.  Make the board ...", y makes the board, and the new
;; board opens with the toast "Agents of this board run in
;; ~/invoice-app/".  Then it writes $GIF_OUT.mp4 and exits.

;;; Code:

(require 'org-agenda)

(defconst gif-emacs--cards
  '(("Call the client" org ("todo") 0 0 300
     "Ask for the date of the launch and the price of the support plan.")
    ("Write the release notes" markdown ("note") 0 170 300
     "Write the notes of **2.0** from the git log.")
    ("Record the demo" org ("idea") 0 340 300
     "Two minutes: the CSV export and the faster reports."))
  "Cards of the board: (TITLE FORMAT TAGS X Y W BODY).")

(defun gif-emacs--times ()
  "Return the times (REMINDER SEND) for today, after now.
The reminder is at the next half hour, the send 30 minutes later.  Late
in the evening, both go back 3 hours: they stay on today."
  (let* ((r (* 1800 (ceiling (float-time) 1800)))
         (s (+ r 1800)))
    (if (equal (format-time-string "%F" s) (format-time-string "%F"))
        (list r s)
      (list (- r 10800) (- s 10800)))))

(defun gif-emacs--setup ()
  "Make the project, the agenda file, the database and the board Launch."
  (let ((project (expand-file-name "~/invoice-app/")))
    (make-directory project t)
    (let ((default-directory project))
      (write-region "\"\"\"The monthly report of the invoices.\"\"\"\n\n\ndef monthly_total(invoices):\n    return sum(i.amount for i in invoices)\n"
                    nil "report.py" nil 'silent)
      (call-process "git" nil nil nil "init" "-q"))
    (project-remember-project (project-current nil project))
    (write-region "* toko\n%%(toko-diary)\n" nil (expand-file-name "~/agenda.org") nil 'silent)
    (setq org-agenda-files (list (expand-file-name "~/agenda.org")))
    (setq toko-directory (expand-file-name "~/toko-data/"))
    ;; The minimap covers the cards in the narrow window.
    (setq toko-minimap nil)
    (toko-close)
    (pcase-dolist (`(,tag ,color ,preset) gif--tag-styles)
      (toko-tag-set tag :color color :style (or (nth 2 (assoc preset toko-tag-presets))
                                                (plist-get (toko-tag tag) :style))))
    (toko-set-setting "welcome-seen" t)
    (with-current-buffer (toko-open-board (toko-board-create "Launch"))
      (pcase-dolist (`(,title ,format ,tags ,x ,y ,w ,body) gif-emacs--cards)
        (let* ((card (toko-card (toko-card-create :title title :format format :tags tags :body body)))
               (id (apply #'rary-add-node :x x :y y :w w :h 120
                          :data (list :card (plist-get card :id) :tags (plist-get card :tags))
                          (toko--node-plist card))))
          (rary-node-fit-height id)))
      (pcase-let ((`(,r ,s) (gif-emacs--times))
                  (call (toko--node-card (rary-node (gif--card "Call the client"))))
                  (notes (toko--node-card (rary-node (gif--card "Write the release notes")))))
        (toko--exec "INSERT INTO reminders (card, at) VALUES (?, ?)" (list call (float r)))
        (toko--exec "INSERT INTO scheduled (card, board, agent, context, clear, at)
                     VALUES (?, ?, 'claude', 'card', 0, ?)"
                    (list notes toko--board (float s)))
        (toko-queue--show-labels call)
        (toko-queue--show-labels notes))
      (toko-flush))
    (delete-other-windows)
    (switch-to-buffer (gif--board))))

(defun gif-emacs--text-xy (buffer text)
  "Return the screen pixel of the middle of TEXT in the window of BUFFER."
  (let ((win (get-buffer-window buffer)))
    (with-current-buffer buffer
      (save-excursion
        (goto-char (point-min))
        (search-forward text)
        (let ((xy (posn-x-y (posn-at-point (- (point) (/ (length text) 2)) win)))
              (in (window-inside-pixel-edges win))
              (fe (frame-edges nil 'native-edges)))
          (list (+ (nth 0 fe) (nth 0 in) (car xy))
                (+ (nth 1 fe) (nth 1 in) (cdr xy) (/ (line-pixel-height) 2))))))))

(defun gif-emacs--board-p (name)
  "Return non-nil when the selected window shows the board NAME."
  (with-current-buffer (window-buffer)
    (and toko--board (equal (toko-board-name toko--board) name))))

;; The scene shows the minibuffer: remove the hook of gif.el that hides
;; its text.
(setq minibuffer-setup-hook (cl-remove-if #'interpreted-function-p minibuffer-setup-hook))
(fido-vertical-mode 1)
(setq org-agenda-span 'day
      org-agenda-window-setup 'other-window
      ;; Shorter lines of the time grid: the titles show in full.
      org-agenda-time-grid '((daily today require-timed) (800 1000 1200 1400 1600 1800 2000)
                             " \u2504\u2504 " "\u2504\u2504\u2504\u2504\u2504\u2504\u2504\u2504\u2504\u2504")
      org-agenda-current-time-string "\u2190 now \u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500")
;; The menu of C-x p p is one line of the echo area, with "Toko board"
;; at its end: the scene removes Find directory to keep it on the line.
(with-eval-after-load 'project
  (setq project-switch-commands (cl-remove 'project-find-dir project-switch-commands :key #'car)))
;; The agenda goes at the right of the board, 62 percent of the frame.
(add-to-list 'display-buffer-alist
             '("\\*Org Agenda\\*" (display-buffer-in-direction)
               (direction . right) (window-width . 0.62)))

(setq gif--steps
      `(;; 1. The board Launch, with the labels of the reminder and the send.
        (0.3 ,#'gif-emacs--setup)
        (0.8 ,(lambda ()
                (x-focus-frame nil)
                (gif--frame nil nil 70)
                (setq gif--pointer (gif--world 420 520))
                (apply #'call-process "xdotool" nil nil nil "mousemove"
                       (mapcar #'number-to-string gif--pointer))
                (let ((inhibit-message nil))
                  (message nil))
                (gif--video-start)))
        ;; 2. M-x org-agenda-list: the agenda of the day at the right.
        (2.4 ,(lambda () (gif--xdo "key" "alt+x")))
        (0.3 ,(lambda () (gif--type "org-agenda-list")))
        (0.5 ,(lambda () (gif--xdo "key" "Return"))
             ,(lambda () (get-buffer-window "*Org Agenda*")))
        (0.2 ,(lambda () (gif--frame nil 0.4 40))
             ,#'gif--still)
        ;; The pointer goes along the two lines, then clicks the title of
        ;; the reminder: the board selects its card.
        (2.2 ,(lambda () (gif--glide (gif-emacs--text-xy "*Org Agenda*" "Write the release notes") 0.8)))
        (1.4 ,(lambda () (gif--glide (gif-emacs--text-xy "*Org Agenda*" "Call the client") 0.6
                                     "sleep" "0.5" "click" "1"))
             ,(lambda () (gif--on-board (equal (rary-selected-nodes) (list (gif--card "Call the client"))))))
        ;; 3. report.py of the project fills the frame.
        (2.6 ,(lambda ()
                (delete-other-windows)
                (find-file (expand-file-name "~/invoice-app/report.py"))
                (gif--glide (list 900 420) 0.6)))
        ;; 4. C-x p p, "inv" and RET: the menu of the project.  The
        ;; echo area shows the menu: the messages show for this step.
        (1.0 ,(lambda () (setq inhibit-message nil) (gif--xdo "key" "ctrl+x" "p" "p"))
             ,(lambda () (and (gif--idle) (active-minibuffer-window))))
        (0.6 ,(lambda () (gif--type "inv")))
        (0.8 ,(lambda () (gif--xdo "key" "Return")))
        ;; 5. t: toko asks, y makes the board.
        (2.4 ,(lambda () (setq inhibit-message t) (gif--xdo "key" "t"))
             ,(lambda () (and (gif--idle) (active-minibuffer-window))))
        (2.6 ,(lambda () (gif--xdo "key" "y"))
             ,(lambda () (gif-emacs--board-p "invoice-app")))
        ;; 6. A calm end on the new board and its toast.
        (4.0 ,#'gif--end)))

(gif--play gif--steps)

;;; gif-emacs.el ends here
