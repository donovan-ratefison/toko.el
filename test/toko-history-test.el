;;; toko-history-test.el --- Tests of toko-history  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The tests use the macros of
;; toko-test.el: each test has a new database in a temporary directory.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-history)
(require 'toko-library)
(require 'ediff)


(defmacro toko-history-test--with-db (&rest body)
  "Run BODY with a new database, then kill the buffers of the history."
  (declare (indent 0) (debug t))
  `(toko-test--with-db
     (unwind-protect
         (progn ,@body)
       (dolist (b (buffer-list))
         (when (or (eq (buffer-local-value 'major-mode b) 'toko-history-mode)
                   (string-prefix-p "*toko " (buffer-name b)))
           (let ((kill-buffer-query-functions nil))
             (kill-buffer b)))))))

(defconst toko-history-test--bodies
  '("one\ntwo\nthree" "one\nTWO\nthree" "one\nTWO\nthree\nfour" "one\nTWO\nfour")
  "The bodies of the test card, the oldest first.")

(defun toko-history-test--card ()
  "Make the card \"Plan\" with 3 saves and return its ID."
  (let ((id (toko-card-create :title "Plan" :body (car toko-history-test--bodies))))
    (dolist (body (cdr toko-history-test--bodies))
      (toko-card-update id :body body))
    id))

(defun toko-history-test--goto (label)
  "Go to the row of the version LABEL in the current history buffer."
  (goto-char (point-min))
  (while (and (not (eobp))
              (not (equal (elt (tabulated-list-get-entry) 0) label)))
    (forward-line 1))
  (should (equal (elt (tabulated-list-get-entry) 0) label)))

(defun toko-history-test--rows ()
  "Return the rows of this history buffer: Version, Size, Change, First line."
  (save-excursion
    (goto-char (point-min))
    (let (rows)
      (while (not (eobp))
        (when-let* ((e (tabulated-list-get-entry)))
          (push (list (aref e 0) (aref e 2) (aref e 3) (aref e 4)) rows))
        (forward-line 1))
      (nreverse rows))))

(ert-deftest toko-history-test-rows ()
  "A card with 3 saves has 4 rows, the newest first, with sizes and changes."
  (toko-history-test--with-db
    (with-current-buffer (toko-history (toko-history-test--card))
      (should (equal (buffer-name) "*toko history: Plan*"))
      (should (string-match-p "Plan" header-line-format))
      (should (equal (toko-history-test--rows)
                     '(("current" "12" "" "one")
                       ("-1" "18" "+0 -1" "three")
                       ("-2" "13" "+1 -0" "four")
                       ("-3" "13" "+1 -1" "two"))))
      ;; A second call shows the same buffer.
      (should (eq (toko-history toko-history--card) (current-buffer))))))

(ert-deftest toko-history-test-changes ()
  "Line counts of a change."
  (should (equal (toko-history-changes "" "a\nb") '(2 0 "a")))
  (should (equal (toko-history-changes "a\nb\nc" "a\nc") '(0 1 "b")))
  (should (equal (toko-history-changes "a\nb\nc\nd" "a\nx\nc\ny") '(2 2 "b")))
  (should (equal (toko-history-changes "same" "same") '(0 0 nil))))

(ert-deftest toko-history-test-diff ()
  "`=' on -2 shows its diff against the current text."
  (toko-history-test--with-db
    (with-current-buffer (toko-history (toko-history-test--card))
      (toko-history-test--goto "-2")
      (with-current-buffer (toko-history-diff)
        (should (derived-mode-p 'diff-mode))
        (should buffer-read-only)
        (let ((text (buffer-string)))
          (should (string-match-p "^--- Plan, [0-9-]+ [0-9:]+$" text))
          (should (string-match-p "^\\+\\+\\+ Plan, current$" text))
          (should (string-match-p "^-three$" text))
          (should (string-match-p "^\\+four$" text))
          (should-not (string-match-p "^[-+]one$" text)))))))

(ert-deftest toko-history-test-ediff ()
  "`e' calls `ediff-buffers' on the version and the current text.
The end of the session kills the two buffers."
  (toko-history-test--with-db
    (with-current-buffer (toko-history (toko-history-test--card))
      (toko-history-test--goto "-1")
      (let (args)
        (cl-letf (((symbol-function 'ediff-buffers) (lambda (&rest a) (setq args a))))
          (toko-history-ediff))
        (pcase-let ((`(,a ,b ,hooks) args))
          (should (equal (with-current-buffer a (buffer-string)) (nth 2 toko-history-test--bodies)))
          (should (equal (with-current-buffer b (buffer-string)) (nth 3 toko-history-test--bodies)))
          (should (string-match-p "\\`\\*toko Plan, [0-9-]+ [0-9:]+\\*\\'" (buffer-name a)))
          (should (equal (buffer-name b) "*toko Plan, current*"))
          (let ((ediff-quit-hook nil))
            (with-temp-buffer
              (mapc #'funcall hooks)
              (should (eq ediff-window-setup-function #'ediff-setup-windows-plain))
              (run-hooks 'ediff-quit-hook)))
          (should-not (buffer-live-p a))
          (should-not (buffer-live-p b)))))))

(ert-deftest toko-history-test-mark ()
  "`m' on -3 then `=' on -1 compares -3 and -1."
  (toko-history-test--with-db
    (with-current-buffer (toko-history (toko-history-test--card))
      (toko-history-test--goto "-3")
      (toko-history-mark)
      (should (looking-at-p "\\*"))
      (toko-history-test--goto "-1")
      (with-current-buffer (toko-history-diff)
        (let ((text (buffer-string)))
          (should-not (string-match-p "current" text))
          (should (string-match-p "^-two$" text))
          (should (string-match-p "^\\+TWO$" text))
          (should (string-match-p "^\\+four$" text))
          (should-not (string-match-p "^-three$" text))))
      ;; The mark stays after a refresh, and m again removes it.
      (toko-history-refresh)
      (toko-history-test--goto "-3")
      (should (looking-at-p "\\*"))
      (toko-history-mark)
      (should-not toko-history--mark))))

(ert-deftest toko-history-test-restore ()
  "`r' on -2 restores its body after a yes, and does nothing after a no."
  (toko-history-test--with-db
    (let* ((card (toko-history-test--card))
           (board (toko-test--open "Board"))
           (node (with-current-buffer board (toko-place-card card))))
      (with-current-buffer (toko-history card)
        (toko-history-test--goto "-2")
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
          (call-interactively #'toko-history-restore))
        (should (equal (plist-get (toko-card card) :body) (nth 3 toko-history-test--bodies)))
        (should (= (length (toko-card-history card)) 3))
        (toko-history-test--goto "-2")
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
          (call-interactively #'toko-history-restore))
        (should (equal (plist-get (toko-card card) :body) (nth 1 toko-history-test--bodies)))
        (should (equal (car (car (toko-card-history card))) (nth 3 toko-history-test--bodies)))
        (should (equal (mapcar #'car (toko-history-test--rows)) '("current" "-1" "-2" "-3" "-4")))
        (toko-history-test--goto "-1")
        (should (equal (plist-get (tabulated-list-get-id) :body) (nth 3 toko-history-test--bodies))))
      (with-current-buffer board
        (should (equal (rary-node-text (rary-node node)) (nth 1 toko-history-test--bodies)))))))

(ert-deftest toko-history-test-equal-neighbors ()
  "Two equal neighbors in the history show as one row."
  (toko-history-test--with-db
    (let ((card (toko-card-create :title "Same" :body "b")))
      (dolist (row '(("a" 100.0) ("a" 200.0) ("b" 300.0)))
        (toko--exec "INSERT INTO history (card, body, saved) VALUES (?, ?, ?)"
                    (list card (car row) (cadr row))))
      (should (equal (mapcar (lambda (v) (plist-get v :body)) (toko-history-versions card))
                     '("b" "a")))
      ;; The kept row has the time of the older one.
      (should (equal (plist-get (cadr (toko-history-versions card)) :time)
                     (plist-get (toko-card card) :created)))
      (with-current-buffer (toko-history card)
        (should (equal (mapcar #'car (toko-history-test--rows)) '("current" "-1")))))))

(ert-deftest toko-history-test-view ()
  "`v' shows the version in the card format, read only."
  (toko-history-test--with-db
    (let ((org (toko-history-test--card))
          (md (toko-card-create :title "Notes" :body "# Old" :format 'markdown)))
      (toko-card-update md :body "# New")
      (with-current-buffer (toko-history org)
        (toko-history-test--goto "-3")
        (with-current-buffer (toko-history-view)
          (should (derived-mode-p 'org-mode))
          (should buffer-read-only)
          (should (equal (buffer-string) (car toko-history-test--bodies)))))
      (with-current-buffer (toko-history md)
        (toko-history-test--goto "-1")
        (with-current-buffer (toko-history-view)
          (should (eq major-mode (if (fboundp 'markdown-mode) 'markdown-mode 'text-mode)))
          (should buffer-read-only)
          (should (equal (buffer-string) "# Old")))))))

(ert-deftest toko-history-test-keys ()
  "The board and the library have the key h."
  (should (eq (keymap-lookup toko-board-mode-map "h") #'toko-history))
  (should (eq (keymap-lookup toko-library-mode-map "h") #'toko-history)))

(provide 'toko-history-test)
;;; toko-history-test.el ends here
