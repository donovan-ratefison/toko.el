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

(defun toko-history-test--goto (n)
  "Go to the row of the version N of this history buffer: 0 is the current text."
  (toko-history--goto (nth n toko-history--versions))
  (should (equal (toko-history--version) (nth n toko-history--versions))))

(defun toko-history-test--rows ()
  "Return the rows of this history buffer: (KIND SIZE TEXT) for each version."
  (mapcar #'cddr (toko-history--rows toko-history--versions)))

(defun toko-history-test--row-text ()
  "Return the text of the row at point."
  (buffer-substring-no-properties (line-beginning-position) (line-end-position)))

(defun toko-history-test--header-action (label)
  "Return the string of the header action LABEL of this buffer.
The header line is a form (:eval (toko-thread--header-fit LEFT WIDTH
\\='ACTIONS)): `format-mode-line' gives an empty text in batch."
  (car (cl-find label (cadr (nth 3 (cadr header-line-format))) :key #'car
                :test (lambda (k s) (string-search k s)))))

(ert-deftest toko-history-test-rows ()
  "A card with 3 saves has 4 rows, the newest first, with the change of each save."
  (toko-history-test--with-db
    (with-current-buffer (toko-history (toko-history-test--card))
      (should (equal (buffer-name) "*toko history: Plan*"))
      (should (equal (toko-history-test--rows)
                     '(("Removed" "-1 word" "three")
                       ("Added" "+1 word" "four")
                       ("Edited" "Same size" "TWO")
                       ("Created" "3 words" "one"))))
      ;; The rows show the time in words; the first row has the badge Current.
      (toko-history-test--goto 0)
      (should (string-match-p "\\`Today [0-9][0-9]:[0-9][0-9]" (string-trim (toko-history-test--row-text))))
      (should (string-search "Current" (toko-history-test--row-text)))
      (toko-history-test--goto 3)
      (should (string-search "Created" (toko-history-test--row-text)))
      (should-not (string-search "Current" (toko-history-test--row-text)))
      ;; A second call shows the same buffer.
      (should (eq (toko-history toko-history--card) (current-buffer))))))

(ert-deftest toko-history-test-when ()
  "The time of a version in words."
  (let ((now (current-time)))
    (should (equal (toko-history--when now) (format-time-string "Today %H:%M" now)))
    (should (equal (toko-history--when (time-subtract now 86400))
                   (format-time-string "Yesterday %H:%M" (time-subtract now 86400))))
    (should (string-match-p "\\`[A-Z][a-z]+ [0-9]+ 2020, [0-9:]+\\'"
                            (toko-history--when (encode-time '(0 2 14 28 11 2020 nil nil nil)))))))

(ert-deftest toko-history-test-changes ()
  "Line counts of a change."
  (should (equal (toko-history-changes "" "a\nb") '(2 0 "a")))
  (should (equal (toko-history-changes "a\nb\nc" "a\nc") '(0 1 "b")))
  (should (equal (toko-history-changes "a\nb\nc\nd" "a\nx\nc\ny") '(2 2 "b")))
  (should (equal (toko-history-changes "x\ny" "x\nz") '(1 1 "y")))
  (should (equal (toko-history-changes "same" "same") '(0 0 nil))))

(ert-deftest toko-history-test-look ()
  "The list has the look of a thread: no mode line, the paper, a flat header line.
The header actions run on mouse-1 and mouse-2."
  (toko-history-test--with-db
    (with-current-buffer (toko-history (toko-history-test--card))
      (should-not mode-line-format)
      (should (assq 'default face-remapping-alist))
      (should (memq 'toko-thread (flatten-tree (alist-get 'default face-remapping-alist))))
      (should (eq (car header-line-format) :eval))
      (should hl-line-mode)
      (should (eq hl-line-face 'toko-history-selected))
      (dolist (label '("View" "Diff" "Ediff" "Mark" "Restore" "Refresh" "Close"))
        (let ((map (get-text-property 0 'keymap (toko-history-test--header-action label))))
          (should (functionp (keymap-lookup map "<header-line> <mouse-1>")))
          (should (eq (keymap-lookup map "<header-line> <mouse-1>")
                      (keymap-lookup map "<header-line> <mouse-2>")))))
      ;; The keys show next to the labels.
      (should (toko-history-test--header-action "Restore  r"))
      (should (toko-history-test--header-action "Close  q"))
      ;; A click on Mark marks the version at point.
      (toko-history-test--goto 2)
      (let ((map (get-text-property 0 'keymap (toko-history-test--header-action "Mark"))))
        (funcall (keymap-lookup map "<header-line> <mouse-2>")
                 `(mouse-2 (,(selected-window) header-line (0 . 0) 0))))
      (should (equal toko-history--mark (nth 2 toko-history--versions))))))

(ert-deftest toko-history-test-diff ()
  "`=' on -2 shows its diff against the current text, in the Toko look."
  (toko-history-test--with-db
    (with-current-buffer (toko-history (toko-history-test--card))
      (toko-history-test--goto 2)
      (with-current-buffer (toko-history-diff)
        (should (derived-mode-p 'toko-history-diff-mode))
        (should (derived-mode-p 'diff-mode))
        (should buffer-read-only)
        (should-not mode-line-format)
        (should (toko-history-test--header-action "Close  q"))
        (let ((text (buffer-string)))
          (should (string-match-p "^--- Plan, [0-9-]+ [0-9:]+$" text))
          (should (string-match-p "^\\+\\+\\+ Plan, current$" text))
          (should (string-match-p "^-three$" text))
          (should (string-match-p "^\\+four$" text))
          (should-not (string-match-p "^[-+]one$" text)))
        ;; The lines --- and +++ do not show, the hunk line shows "Line 1".
        (let ((displays (mapcar (lambda (ov) (overlay-get ov 'display)) (overlays-in (point-min) (point-max)))))
          (should (= (cl-count "" displays :test #'equal) 2))
          (should (member "Line 1" displays)))))))

(ert-deftest toko-history-test-diff-faces ()
  "The diff has soft tints of the Toko palette, not the faces of `diff-mode'."
  (toko-history-test--with-db
    (with-current-buffer (toko-history (toko-history-test--card))
      (toko-history-test--goto 2)
      (with-current-buffer (toko-history-diff)
        (pcase-dolist (`(,face . ,to) '((diff-added . toko-history-added)
                                        (diff-indicator-added . toko-history-added)
                                        (diff-removed . toko-history-removed)
                                        (diff-refine-added . toko-history-refine-added)
                                        (diff-refine-removed . toko-history-refine-removed)
                                        (diff-hunk-header . toko-thread-meta)))
          (should (memq to (flatten-tree (alist-get face face-remapping-alist)))))
        ;; The tints come from the tag colors emerald and rose over the paper.
        (should (equal (toko-history--tint "emerald" 0 nil) (toko-look-color :paper)))
        (should (equal (toko-history--tint "rose" 1 t) (nth 2 (assoc "rose" toko-tag-palette))))
        (should (equal (cadr (memq :background (cdr (assq t (face-default-spec 'toko-history-added)))))
                       (toko-history--tint "emerald" 0.12 nil)))
        ;; The + and - signs are bold, in the tag colors.
        (should (equal (face-default-spec 'toko-history-sign-removed)
                       `((((background dark)) :foreground ,(nth 2 (assoc "rose" toko-tag-palette)) :weight bold)
                         (t :foreground ,(nth 1 (assoc "rose" toko-tag-palette)) :weight bold))))
        ;; The lines have the faces of diff-mode, remapped above.
        (font-lock-ensure)
        (goto-char (point-min))
        (re-search-forward "^\\+four$")
        (should (memq 'diff-added (ensure-list (get-text-property (1+ (match-beginning 0)) 'face))))))))

(ert-deftest toko-history-test-ediff ()
  "`e' calls `ediff-buffers' on the version and the current text.
The end of the session kills the two buffers."
  (toko-history-test--with-db
    (with-current-buffer (toko-history (toko-history-test--card))
      (toko-history-test--goto 1)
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
      (toko-history-test--goto 3)
      (toko-history-mark)
      (should (string-search "Marked" (toko-history-test--row-text)))
      (toko-history-test--goto 1)
      (should-not (string-search "Marked" (toko-history-test--row-text)))
      (with-current-buffer (toko-history-diff)
        (let ((text (buffer-string)))
          (should-not (string-match-p "current" text))
          (should (string-match-p "^-two$" text))
          (should (string-match-p "^\\+TWO$" text))
          (should (string-match-p "^\\+four$" text))
          (should-not (string-match-p "^-three$" text))))
      ;; The mark stays after a refresh, and m again removes it.
      (toko-history-refresh)
      (toko-history-test--goto 3)
      (should (string-search "Marked" (toko-history-test--row-text)))
      (toko-history-mark)
      (should-not toko-history--mark)
      (should-not (string-search "Marked" (buffer-string))))))

(ert-deftest toko-history-test-restore ()
  "`r' on -2 restores its body after a yes, and does nothing after a no."
  (toko-history-test--with-db
    (let* ((card (toko-history-test--card))
           (board (toko-test--open "Board"))
           (node (with-current-buffer board (toko-place-card card))))
      (with-current-buffer (toko-history card)
        (toko-history-test--goto 2)
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
          (call-interactively #'toko-history-restore))
        (should (equal (plist-get (toko-card card) :body) (nth 3 toko-history-test--bodies)))
        (should (= (length (toko-card-history card)) 3))
        (toko-history-test--goto 2)
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
          (call-interactively #'toko-history-restore))
        (should (equal (plist-get (toko-card card) :body) (nth 1 toko-history-test--bodies)))
        (should (equal (car (car (toko-card-history card))) (nth 3 toko-history-test--bodies)))
        (should (= (length (toko-history-test--rows)) 5))
        (should (= (how-many "Today" (point-min) (point-max)) 5))
        (toko-history-test--goto 1)
        (should (equal (plist-get (toko-history--version) :body) (nth 3 toko-history-test--bodies))))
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
        (should (= (length (toko-history-test--rows)) 2))))))

(ert-deftest toko-history-test-view ()
  "`v' shows the version in the card format, read only, in the Toko look."
  (toko-history-test--with-db
    (let ((org (toko-history-test--card))
          (md (toko-card-create :title "Notes" :body "# Old" :format 'markdown)))
      (toko-card-update md :body "# New")
      (with-current-buffer (toko-history org)
        (toko-history-test--goto 3)
        (with-current-buffer (toko-history-view)
          (should (derived-mode-p 'org-mode))
          (should buffer-read-only)
          (should-not mode-line-format)
          (should (toko-history-test--header-action "Close  q"))
          (should (equal (buffer-string) (car toko-history-test--bodies)))))
      (with-current-buffer (toko-history md)
        (toko-history-test--goto 1)
        (with-current-buffer (toko-history-view)
          (should (eq major-mode (if (fboundp 'markdown-mode) 'markdown-mode 'text-mode)))
          (should buffer-read-only)
          (should (equal (buffer-string) "# Old")))))))

(ert-deftest toko-history-test-close ()
  "Close in the list kills the list, the previews and the diffs, and gives the windows back.
Close in a diff kills the diff only."
  (toko-history-test--with-db
    (let ((card (toko-history-test--card))
          (board (get-buffer-create "*toko-history-test board*")))
      (delete-other-windows)
      (switch-to-buffer board)
      (let ((list (toko-history card)))
        (should (eq (keymap-lookup toko-history-mode-map "q") #'toko-history-close))
        (should (eq (keymap-lookup toko-history-diff-mode-map "q") #'toko-history-close))
        ;; A diff, closed alone: the list stays.
        (toko-history-test--goto 2)
        (let ((diff (toko-history-diff)))
          (with-current-buffer diff (toko-history-close))
          (should-not (buffer-live-p diff))
          (should (buffer-live-p list)))
        ;; A diff and a preview, closed with the list.
        (select-window (get-buffer-window list))
        (toko-history-test--goto 2)
        (let ((diff (toko-history-diff))
              (view (progn (select-window (get-buffer-window list))
                           (toko-history-test--goto 3)
                           (toko-history-view))))
          (select-window (get-buffer-window list))
          (toko-history-close)
          (dolist (b (list list diff view))
            (should-not (buffer-live-p b))))
        (should-not (cl-find-if (lambda (b) (string-prefix-p "*toko " (buffer-name b))) (buffer-list)))
        (should (equal (window-list) (list (get-buffer-window board)))))
      (kill-buffer board))))

(ert-deftest toko-history-test-keys ()
  "The board has the key h."
  (should (eq (keymap-lookup toko-board-mode-map "h") #'toko-history)))

(provide 'toko-history-test)
;;; toko-history-test.el ends here
