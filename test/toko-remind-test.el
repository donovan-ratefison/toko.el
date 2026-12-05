;;; toko-remind-test.el --- Tests of the reminders on cards  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The tests use the macros of
;; toko-test.el: each test has a new database in a temporary directory.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-remind)

(defmacro toko-remind-test--with-card (&rest body)
  "Run BODY with a new database and a board with one card.
The variables `buf', `q' and `card' are the board buffer, the node of
the card and the card ID.  The toasts go to the list `toasts'."
  (declare (indent 0) (debug t))
  `(toko-test--with-db
     (pcase-let* ((`(,buf ,q) (toko-test--agent-board))
                  (card (with-current-buffer buf (toko--node-card (rary-node q))))
                  (toasts nil))
       (cl-letf (((symbol-function 'rary-show-toast)
                  (lambda (text &rest props) (push (cons text props) toasts) t)))
         (unwind-protect
             (with-current-buffer buf
               (ignore q card toasts)
               ,@body)
           (maphash (lambda (_key timer) (cancel-timer timer)) toko-remind--timers)
           (clrhash toko-remind--timers))))))

(defun toko-remind-test--rows ()
  "Return the rows of the table reminders: (CARD AT)."
  (toko--select "SELECT card, at FROM reminders"))

(defun toko-remind-test--item (card)
  "Return the reminder item of CARD in the inbox, or nil."
  (cl-find-if (lambda (i) (and (eq (plist-get i :kind) 'reminder) (equal (plist-get i :card) card)))
              toko-tasks--items))

(ert-deftest toko-remind-test-future ()
  "A reminder in the future: a row, a timer and the label \"remind TIME\"."
  (toko-remind-test--with-card
    (let ((at (+ (float-time) 3600)))
      (toko-remind (list card) at)
      (should (equal (toko-remind-test--rows) (list (list card at))))
      (should (gethash (cons (toko-queue--file) card) toko-remind--timers))
      (should (equal (gethash card toko--card-labels) (list (toko-queue--label at "remind"))))
      (should (string-match-p (format "<i>%s</i>" (toko-queue--label at "remind")) (toko--format (rary-node q))))
      (should (equal (caar toasts) (concat "Reminder set: " (toko-ui--date at))))
      (should-not toko-tasks--items))))

(ert-deftest toko-remind-test-past ()
  "A reminder in the past is due at once: an item, a toast, the label \"reminder due\"."
  (toko-remind-test--with-card
    (toko-remind (list card) (- (float-time) 10))
    (should (toko-test--wait (lambda () (toko-remind-test--item card)) 5))
    (let ((item (toko-remind-test--item card)))
      (should (equal (list (plist-get item :board) (plist-get item :title))
                     (list toko--board "Refactor the parser")))
      (should (equal (car toasts)
                     (list "Reminder: Refactor the parser" :action "Show" :hint "J" :timeout nil
                           :callback (plist-get (cdar toasts) :callback)))))
    (should (equal (gethash card toko--card-labels) '("reminder due")))
    (should (equal (toko-queue-mode-line-text nil toko-tasks--items) "toko: 1 reminder"))))

(ert-deftest toko-remind-test-open ()
  "`toko-tasks-open' on a reminder: the card shows, the row and the label go."
  (toko-remind-test--with-card
    (toko-remind (list card) (- (float-time) 10))
    (should (toko-test--wait (lambda () (toko-remind-test--item card)) 5))
    (rary-select nil)
    (toko-tasks-open (toko-remind-test--item card))
    (should (equal (rary-selected-nodes) (list q)))
    (should-not toko-tasks--items)
    (should-not (toko-remind-test--rows))
    (should-not (gethash card toko--card-labels))))

(ert-deftest toko-remind-test-board-deleted ()
  "A due reminder of a deleted board goes to another board: the row stays."
  (toko-remind-test--with-card
    (let ((other (toko-board-create "Other")))
      (toko-remind (list card) (- (float-time) 10))
      (should (toko-test--wait (lambda () (toko-remind-test--item card)) 5))
      (toko-delete-board toko--board)
      (should (equal (plist-get (toko-remind-test--item card) :board) other))
      (should (toko-remind-test--rows)))))

(ert-deftest toko-remind-test-replace ()
  "A new reminder replaces the old one and removes its due item."
  (toko-remind-test--with-card
    (toko-remind (list card) (- (float-time) 10))
    (should (toko-test--wait (lambda () (toko-remind-test--item card)) 5))
    (let ((at (+ (float-time) 7200)))
      (toko-remind (list card) at)
      (should-not toko-tasks--items)
      (should (equal (toko-remind-test--rows) (list (list card at))))
      (should (equal (gethash card toko--card-labels) (list (toko-queue--label at "remind")))))))

(ert-deftest toko-remind-test-clear ()
  "Clear: no row, no timer, no label."
  (toko-remind-test--with-card
    (toko-remind (list card) (+ (float-time) 3600))
    (toko-remind (list card) nil)
    (should-not (toko-remind-test--rows))
    (should-not (gethash (cons (toko-queue--file) card) toko-remind--timers))
    (should-not (gethash card toko--card-labels))
    (should (equal (caar toasts) "Reminder cleared"))))

(ert-deftest toko-remind-test-deleted-card ()
  "A deleted card loses its reminder: its timer does nothing."
  (toko-remind-test--with-card
    (toko-remind (list card) (+ (float-time) 0.3))
    (toko-delete-cards (list card))
    (should-not (toko-remind-test--rows))
    (should (toko-test--wait (lambda () (= (hash-table-count toko-remind--timers) 0)) 5))
    (should-not toko-tasks--items)))

(ert-deftest toko-remind-test-restore ()
  "A reminder whose time passed while Emacs was closed is due when the database opens."
  (toko-remind-test--with-card
    (let ((messages nil))
      (toko--exec "INSERT INTO reminders (card, at) VALUES (?, ?)" (list card (- (float-time) 3600)))
      (kill-buffer buf)
      (toko-close)
      (cl-letf (((symbol-function 'message)
                 (lambda (fmt &rest args) (when fmt (push (apply #'format fmt args) messages)))))
        (toko-db))
      (should (member "1 reminder is due. Press J on a board." messages))
      (should (toko-remind-test--item card))
      (should (equal (gethash card toko--card-labels) '("reminder due")))
      ;; No toast at the open.
      (should-not toasts))))

(ert-deftest toko-remind-test-labels ()
  "A card with a scheduled send and a reminder shows the two labels."
  (toko-remind-test--with-card
    (let ((later (+ (float-time) 3600))
          (remind (+ (float-time) 7200)))
      (toko--exec "INSERT INTO scheduled (card, board, agent, context, clear, at)
                   VALUES (?, ?, 'fake', 'card', 0, ?)" (list card toko--board later))
      (toko-remind (list card) remind)
      (let ((both (list (toko-queue--label later) (toko-queue--label remind "remind"))))
        (should (equal (gethash card toko--card-labels) both))
        ;; The restore of the scheduled sends keeps the label of the reminder.
        (toko-scheduled-restore)
        (should (equal (gethash card toko--card-labels) both)))
      (maphash (lambda (_key timer) (cancel-timer timer)) toko-queue--timers)
      (clrhash toko-queue--timers))))

(ert-deftest toko-remind-test-panel ()
  "The panel Remind me: chips, the field of a reminder, the footer Now."
  (toko-remind-test--with-card
   (let ((spec nil))
     ;; The real panel checks the spec too: a reserved button key fails.
     (advice-add 'rary-show-panel :before (lambda (s _cb) (setq spec s)) '((name . toko-remind-test)))
     (unwind-protect
         (progn
           (rary-select (list q))
           (call-interactively #'toko-remind)
           (should (equal (mapcar (lambda (o) (plist-get o :label))
				  (plist-get (car (plist-get (car (plist-get spec :sections)) :items)) :options))
			  '("In 5 minutes" "In 30 minutes" "In 4 hours" "Tomorrow 9:00" "Date and time...")))
           (should (string-prefix-p "Reminds " (plist-get spec :footer)))
           (should (equal (mapcar (lambda (b) (plist-get b :key)) (plist-get spec :buttons)) '(cancel-button set)))
           (let ((at (+ (float-time) 3600)))
             (toko-remind (list card) at)
             (call-interactively #'toko-remind)
             (should (equal (plist-get spec :footer) (concat "Now: " (toko-ui--date at))))
             ;; The button of the time, under the chips.
             (should (equal (plist-get (car (plist-get (cadr (plist-get (car (plist-get spec :sections)) :items))
                                                       :buttons))
                                       :label)
                            (concat (toko-ui--date at) " · Change...")))
             (should (equal (mapcar (lambda (b) (plist-get b :key)) (plist-get spec :buttons))
                            '(clear cancel-button set)))))
       (advice-remove 'rary-show-panel 'toko-remind-test)))))

(ert-deftest toko-remind-test-picker ()
  "Date and time... shows the time picker Remind at; Choose, then Set, sets the reminder."
  (toko-remind-test--with-card
    (let ((rary-animate nil))
      (rary-select (list q))
      (call-interactively #'toko-remind)
      ;; Cancel without a time: the chips come back to In 5 minutes.
      (rary-panel--set 'when 'pick)
      (should (equal (plist-get (rary-panel) :title) "Remind at"))
      (rary-panel--press 'cancel-button)
      (should (equal (alist-get 'when (rary-panel-values)) 300))
      (rary-panel--set 'when 'pick)
      (rary-panel--set 'text "in 2 hours")
      (rary-panel--press 'ok)
      (should (string-prefix-p "Remind me" (plist-get (rary-panel) :title)))
      (should (eq (alist-get 'when (rary-panel-values)) 'pick))
      (should (string-prefix-p "Reminds " (plist-get (rary-panel) :footer)))
      ;; The button of the time shows the picker again; Esc keeps the time.
      (rary-panel--action 'pick-time)
      (should (equal (plist-get (rary-panel) :title) "Remind at"))
      (rary-panel-cancel)
      (rary-panel--press 'set)
      (should-not (rary-panel))
      (should (< (abs (- (cadar (toko-remind-test--rows)) (+ (float-time) 7200))) 60)))))

(ert-deftest toko-remind-test-action ()
  "Remind me... is in the context menu after the Send submenu, and in the palette."
  (toko-remind-test--with-card
    (should (lookup-key (rary-context-menu (list 'node q) 0 0) [toko-remind]))
    (require 'toko-palette)
    (should (assq 'toko-remind toko-palette-commands))
    (should (eq (keymap-lookup toko-board-mode-map "@") #'toko-remind))))

(provide 'toko-remind-test)
;;; toko-remind-test.el ends here
