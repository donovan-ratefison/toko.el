;;; toko-tasks-test.el --- Tests of the tasks button and the inbox  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The tests use the macros of
;; toko-test.el and toko-queue-test.el.  In batch mode no frame has the
;; focus: each answer and each failure goes to the inbox.

;;; Code:

(require 'ert)
(require 'toko-queue-test (expand-file-name "toko-queue-test" (file-name-directory (macroexp-file-name))))
(require 'toko-send-test (expand-file-name "toko-send-test" (file-name-directory (macroexp-file-name))))

(defun toko-tasks-test--button ()
  "Return the tasks button of the toolbar of this board, or nil."
  (cl-find 'toko-tasks (cadr (rary-toolbar)) :key (lambda (b) (plist-get b :key))))

(defun toko-tasks-test--answer (q)
  "Send the card of the node Q to the agent \"fake\" and return the answer card."
  (toko-send-to-agent (rary-node q) "fake")
  (should (toko-test--wait (lambda () (toko-queue-test--answers q)) 20))
  (car (toko-queue-test--answers q)))

(ert-deftest toko-tasks-test-look ()
  "The color: amber while sends run, green with an item, red with a failure."
  (should (equal (toko-tasks--look '((:queued nil)) nil) '(:color "#d97706" :spin t)))
  (should (equal (toko-tasks--look '((:queued 1)) '((:kind answer))) '(:color "#16a34a" :spin t)))
  (should (equal (toko-tasks--look nil '((:kind answer) (:kind failed))) '(:color "#dc2626" :spin nil)))
  (should (equal (toko-tasks--look nil '((:kind reminder))) '(:color "#16a34a" :spin nil))))

(ert-deftest toko-tasks-test-mode-line ()
  "The mode line text counts the sends and the items."
  (should (equal (toko-queue-mode-line-text nil '((:kind answer) (:kind answer) (:kind failed)))
                 "toko: 2 answered, 1 failed"))
  (should (equal (toko-queue-mode-line-text '((:queued nil) (:queued 1))
                                            '((:kind reminder) (:kind reminder) (:kind answer)))
                 "toko: 1 running, 1 queued, 1 answered, 2 reminders"))
  (toko-queue-test--with-agent
    (toko-tasks-test--answer q)
    (should (equal (string-trim toko-queue--mode-line) "toko: 1 answered"))
    (should (equal (get-text-property 1 'face toko-queue--mode-line)
                   '(:foreground "#16a34a" :weight bold)))
    (should (eq (lookup-key (get-text-property 1 'local-map toko-queue--mode-line) [mode-line mouse-1])
                #'toko-tasks))
    (toko-tasks-ack-all)
    (should (equal toko-queue--mode-line ""))))

(ert-deftest toko-tasks-test-answer ()
  "An answer that no focused frame shows: an item, a toolbar button, a toast."
  (toko-queue-test--with-agent
    (should-not (toko-tasks-test--button))
    (let* ((toasts nil)
           (answer (cl-letf (((symbol-function 'rary-show-toast)
                              (lambda (text &rest props) (push (cons text props) toasts) t)))
                     (toko-tasks-test--answer q)))
           (item (car toko-tasks--items)))
      (should (= (length toko-tasks--items) 1))
      (should (equal (list (plist-get item :kind) (plist-get item :board) (plist-get item :card)
                           (plist-get item :title) (plist-get item :agent))
                     (list 'answer toko--board answer "Refactor the parser" "fake")))
      (should (equal (car (car toasts)) "fake answered: Refactor the parser"))
      (should (equal (plist-get (cdar toasts) :hint) "J"))
      ;; The first button of the toolbar, with the count of the items and a full ring.
      (should (eq (car (cadr (rary-toolbar))) (toko-tasks-test--button)))
      (should (equal (plist-get (toko-tasks-test--button) :badge) "1"))
      (should (equal (plist-get (toko-tasks-test--button) :progress) 1))
      (should (equal (plist-get (toko-tasks-test--button) :color) "#16a34a"))
      (should-not (plist-get (toko-tasks-test--button) :spin))
      (should (equal (plist-get (toko-tasks-test--button) :tip) "Tasks: 1 answered (i)"))
      ;; The runs list shows the item after the runs.
      (with-current-buffer (save-window-excursion (toko-runs) (get-buffer "*toko runs*"))
        (should (equal (append (cadr (car tabulated-list-entries)) nil)
                       (list "fake" "Refactor the parser" "answered"
                             (format-time-string "%H:%M" (plist-get item :time)) ""))))
      (toko-tasks-ack-all)
      (should-not toko-tasks--items)
      (should-not (toko-tasks-test--button))
      (with-current-buffer "*toko runs*"
        (should-not tabulated-list-entries)))))

(ert-deftest toko-tasks-test-running-button ()
  "While a send runs, the button counts the sends and has no ring."
  (toko-queue-test--with-agent
    (let ((live (toko-send-to-agent (rary-node q) "fake")))
      (should (equal (plist-get (toko-tasks-test--button) :badge) "1"))
      (should-not (plist-get (toko-tasks-test--button) :progress))
      (should (equal (plist-get (toko-tasks-test--button) :color) "#d97706"))
      (should (eq (plist-get (toko-tasks-test--button) :spin) t))
      (should toko-queue--spinner)
      (should (string-match-p "\\` [⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏] toko: 1 running \\'" toko-queue--mode-line))
      (should (equal (plist-get (cadr (car (plist-get (car (plist-get (toko-tasks--spec) :sections)) :items)))
                                :rows)
                     nil))
      (let ((row (car (plist-get (car (plist-get (car (plist-get (toko-tasks--spec) :sections)) :items))
                                 :rows))))
        (should (equal (plist-get row :title) "Refactor the parser"))
        (should (string-prefix-p "fake · running 0:0" (plist-get row :detail))))
      (toko-agent-stop live)
      ;; A stop is not a failure: no item.
      (should-not toko-tasks--items)
      (should-not toko-queue--spinner)
      (should-not (toko-tasks-test--button)))))

(ert-deftest toko-tasks-test-select-acks ()
  "A selection of the answer card removes its item."
  (toko-queue-test--with-agent
    (let ((answer (toko-tasks-test--answer q)))
      (should toko-tasks--items)
      (rary-select (list q))
      (should toko-tasks--items)
      (rary-select (list (rary-node-id (toko--card-node answer))))
      (should-not toko-tasks--items))))

(ert-deftest toko-tasks-test-open ()
  "`toko-tasks-open' opens the board, selects the card and removes the item."
  (toko-queue-test--with-agent
    (let* ((answer (toko-tasks-test--answer q))
           (item (car toko-tasks--items))
           (other (toko-test--open "Other")))
      (should (eq (window-buffer) other))
      (toko-tasks-next)
      (should (eq (window-buffer) buf))
      (with-current-buffer buf
        (should (equal (rary-selected-nodes) (list (rary-node-id (toko--card-node answer))))))
      (should-not (memq item toko-tasks--items))
      (let ((messages nil))
        (cl-letf (((symbol-function 'message)
                   (lambda (fmt &rest args) (push (apply #'format fmt args) messages))))
          (toko-tasks-next))
        (should (equal messages '("No answer or reminder waits.")))))))

(ert-deftest toko-tasks-test-failed ()
  "A failure adds a failed item: red, and its open selects the red live node."
  (toko-queue-test--with-agent
    (let ((live (let ((process-environment (cons "FAKE_AGENT_FAIL=1" process-environment)))
                  (toko-send-to-agent (rary-node q) "fake"))))
      (should (toko-test--wait (lambda () toko-tasks--items) 20))
      (let ((item (car toko-tasks--items)))
        (should (eq (plist-get item :kind) 'failed))
        (should (equal (plist-get item :card) (toko--node-card (rary-node q))))
        (should (equal (plist-get (toko-tasks--look nil toko-tasks--items) :color) "#dc2626"))
        (should (string-match-p "1 failed" toko-queue--mode-line))
        (rary-select nil)
        (toko-tasks-open item)
        (should (equal (rary-selected-nodes) (list live)))
        (should-not toko-tasks--items)))))

(ert-deftest toko-tasks-test-failed-reply ()
  "An answer with the status failed adds a failed item; its open selects the answer card."
  (toko-send-test--with-reply "---\nstatus: failed\n---\nThe tests do not run."
    (let ((item (car toko-tasks--items)))
      (should (= (length toko-tasks--items) 1))
      (should (eq (plist-get item :kind) 'failed))
      (should (equal (plist-get item :card) (toko--node-card (rary-node answer))))
      (rary-select nil)
      (toko-tasks-open item)
      (should (equal (rary-selected-nodes) (list answer)))
      (should-not toko-tasks--items))))

(ert-deftest toko-tasks-test-panel ()
  "The panel: the empty text, then the rows of the items and Mark all seen."
  (toko-queue-test--with-agent
    (let ((spec nil))
      (cl-letf (((symbol-function 'rary-show-panel) (lambda (s _cb) (setq spec s) t)))
        (toko-tasks))
      (should (equal (plist-get (car (plist-get (car (plist-get spec :sections)) :items)) :text)
                     "No task runs and no answer waits."))
      (toko-tasks-test--answer q)
      (setq spec (toko-tasks--spec))
      (let ((row (car (plist-get (car (plist-get (car (plist-get spec :sections)) :items)) :rows))))
        (should (eq (plist-get row :value) (car toko-tasks--items)))
        (should (string-prefix-p "fake answered · " (plist-get row :detail))))
      (should (equal (mapcar (lambda (b) (plist-get b :key)) (plist-get spec :buttons))
                     '(ack-all runs close open))))))

(ert-deftest toko-tasks-test-deleted-card ()
  "A deleted card removes its item."
  (toko-queue-test--with-agent
    (let ((answer (toko-tasks-test--answer q)))
      (should toko-tasks--items)
      (toko-delete-cards (list answer))
      (should-not toko-tasks--items))))

(provide 'toko-tasks-test)
;;; toko-tasks-test.el ends here
