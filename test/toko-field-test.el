;;; toko-field-test.el --- Tests of the text fields of the panels  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The text fields of the panels: the
;; time of the Send dialog and its parse, the custom model, Send later,
;; the search and the board name of the boards panel, and the filter of
;; the legend.  `rary-panel--set' changes a field as an edit does; a
;; real edit runs in the minibuffer with `ert-simulate-keys'.

;;; Code:

(require 'ert)
(require 'ert-x)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-ui-test (expand-file-name "toko-ui-test" (file-name-directory (macroexp-file-name))))

(defun toko-field-test--detail (key)
  "Return the detail of the item KEY of the panel that shows."
  (plist-get (toko-ui-test--item key) :detail))

(defun toko-field-test--error (key)
  "Return the error of the field KEY of the panel that shows."
  (plist-get (toko-ui-test--item key) :error))

(ert-deftest toko-field-test-parse-time ()
  "The field Send at reads an Org date with a time; a past time is refused."
  (should (< (abs (- (toko-ui--parse-time "+1h") (+ (float-time) 3600))) 120))
  (should (= (toko-ui--parse-time "tomorrow 9:00") (toko-ui--tomorrow-9)))
  (should (= (toko-ui--parse-time " Tomorrow 9:00 ") (toko-ui--tomorrow-9)))
  (dolist (case '(("" . "Type a time")
                  ("xyz" . "Cannot read this time")
                  ("2020-01-01 10:00" . "This time is past")))
    (should (equal (cadr (should-error (toko-ui--parse-time (car case)) :type 'user-error))
                   (cdr case))))
  (should (equal (toko-ui--date (float-time (encode-time '(0 0 18 1 12 2026 nil -1 nil))))
                 "Tue 1 Dec, 18:00")))

(ert-deftest toko-field-test-send-fields ()
  "Custom model and Send at: their value, their error, and the refusal of Send."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-ui-test--with-agents
        (with-current-buffer buf
          (rary-select (list q))
          (call-interactively #'toko-send-to-agent)
          ;; Custom model: C-g keeps the empty value, which Send refuses.
          (ert-simulate-keys (kbd "o C-g") (rary-panel--set 'model 'custom))
          (should (equal (toko-ui-test--value 'custom-model) ""))
          (should (equal (toko-field-test--error 'custom-model) "Type a model name"))
          (should (eq (plist-get (toko-ui-test--item 'custom-model) :history) 'toko-ui--model-history))
          (rary-panel--set 'custom-model "-bad")
          (should (equal (toko-field-test--error 'custom-model) "Not a valid model name: \"-bad\""))
          (should (string-suffix-p "--include-partial-messages" (toko-ui-test--command)))
          (should (equal (cadr (should-error (rary-panel--press 'send) :type 'user-error))
                         "Not a valid model name: \"-bad\""))
          (should (eq rary-panel--focus 'custom-model))
          (should-not (toko-agent-runs))
          (rary-panel--set 'custom-model "opus-9")
          (should-not (toko-field-test--error 'custom-model))
          ;; Send at: the footer shows the time that Org reads.
          (ert-simulate-keys (kbd "RET") (rary-panel--set 'when 'pick))
          (should (equal (toko-field-test--error 'at) "Type a time"))
          (should-not (toko-field-test--detail 'at))
          (rary-panel--set 'at "xyz")
          (should (equal (toko-field-test--error 'at) "Cannot read this time"))
          (rary-panel--set 'at "2020-01-01 10:00")
          (should (equal (toko-field-test--error 'at) "This time is past"))
          (should (equal (toko-ui-test--button 'send) "Schedule"))
          (should (equal (cadr (should-error (rary-panel--press 'send) :type 'user-error))
                         "This time is past"))
          (should (eq rary-panel--focus 'at))
          (should-not (toko--select "SELECT 1 FROM scheduled"))
          (rary-panel--set 'at "+2d 10:00")
          (let ((at (toko-ui--parse-time "+2d 10:00")))
            (should (equal (plist-get (rary-panel) :footer) (concat "Sends " (toko-ui--date at))))
            (should-not (toko-field-test--error 'at))
            (rary-panel--press 'send)
            (should (equal (toko--select "SELECT agent, model, at FROM scheduled")
                           `(("fake" "opus-9" ,at)))))
          ;; A: the Send dialog with the field Send at focused, no minibuffer.
          (rary-select (list q))
          (call-interactively #'toko-send-later)
          (should (eq (toko-ui-test--value 'when) 'pick))
          (should (eq rary-panel--focus 'at))
          (should-not rary-panel--edit)
          (rary-panel--set 'at "+1h")
          (rary-panel--press 'send)
          (should (= (caar (toko--select "SELECT count(*) FROM scheduled")) 2)))))))

(ert-deftest toko-field-test-prompt ()
  "The edit of a field without a label shows the clear name of the value."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-ui-test--with-agents
        (with-current-buffer buf
          (rary-select (list q))
          (call-interactively #'toko-send-to-agent)
          (let (prompt)
            (cl-letf (((symbol-function 'read-from-minibuffer)
                       (lambda (p &rest _) (setq prompt p) "opus-9")))
              (rary-panel--set 'model 'custom))
            (should (equal prompt "Custom model: "))
            (should (equal (toko-ui-test--value 'custom-model) "opus-9"))))))))

(ert-deftest toko-field-test-boards ()
  "The search of the boards panel, its RET, and the panel of a board name."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (other (toko-board-create "Other"))
           (notes (toko-board-create "Notes"))
           (buf (toko-test--open "Main")))
      (with-current-buffer buf
        ;; The count of a board leaves out its archived cards.
        (let ((cards (list (toko-card-create :title "A") (toko-card-create :title "B"))))
          (mapc #'toko-place-card cards)
          (toko-card-update (car cards) :archived t))
        (toko-boards-panel)
        (should (eq rary-panel--focus 'search))
        (should (equal (plist-get (car (plist-get (toko-ui-test--item 'board) :rows)) :detail) "1 card"))
        ;; The rows follow the search, without case; the first match is selected.
        (rary-panel--set 'search "OT")
        (should (equal (sort (toko-ui-test--labels 'board) #'string<) '("New board..." "Notes" "Other")))
        (should (equal (toko-ui-test--value 'board)
                       (plist-get (car (plist-get (toko-ui-test--item 'board) :rows)) :value)))
        (rary-panel--set 'search "")
        (should (= (length (toko-ui-test--labels 'board)) 4))
        (should (equal (toko-ui-test--value 'board) toko--board))
        ;; A real edit: RET opens the first match.
        (ert-simulate-keys (kbd "n o t RET") (rary-panel-accept)))
      (should (eq (window-buffer) (toko--board-buffer notes)))
      (with-current-buffer (window-buffer)
        ;; No match: New board... is selected; RET shows the name panel.
        (toko-boards-panel)
        (rary-panel--set 'search "Ideas")
        (should (equal (toko-ui-test--labels 'board) '("New board...")))
        (ert-simulate-keys (kbd "C-g") (rary-panel--press 'open))
        (should (equal (plist-get (rary-panel) :title) "New board"))
        (should (equal (toko-ui-test--value 'name) "Ideas"))
        ;; An empty or used name shows why, and Create does nothing.
        (rary-panel--set 'name " ")
        (should (equal (toko-field-test--error 'name) "Type a name"))
        (rary-panel--set 'name "Other")
        (should (equal (toko-field-test--error 'name) "A board named Other exists"))
        (should-error (rary-panel--press 'done) :type 'user-error)
        (should (equal (plist-get (rary-panel) :title) "New board"))
        (should (= (length (toko-boards)) 3))
        ;; Cancel shows the boards again.
        (rary-panel--press 'cancel-button)
        (should (equal (plist-get (rary-panel) :title) "Boards"))
        ;; Rename: the field starts with the name; RET in the edit renames.
        (rary-panel--set 'board other)
        ;; The edit starts at once: the keys go to the name.
        (let ((seen nil))
          (ert-simulate-keys (kbd "SPC 2 RET")
            (cl-letf (((symbol-function 'rary-panel-edit)
                       (let ((real (symbol-function 'rary-panel-edit)))
                         (lambda (key)
                           (setq seen (list (plist-get (rary-panel) :title) (toko-ui-test--value key)
                                            (toko-field-test--error key)))
                           (funcall real key)))))
              (rary-panel--press 'rename)))
          (should (equal seen '("Rename board" "Other" nil))))
        (should (equal (toko-board-name other) "Other 2"))
        (should (equal (plist-get (rary-panel) :title) "Boards"))
        ;; New board... then Create.
        (ert-simulate-keys (kbd "F r e s h RET") (rary-panel--set 'board 'custom)))
      (should (equal (toko-board-name (buffer-local-value 'toko--board (window-buffer))) "Fresh")))))

(ert-deftest toko-field-test-legend ()
  "The legend has a filter field with more than 8 tags."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (tags '("alpha" "beta" "gamma" "delta" "epsilon" "zeta" "eta" "theta" "iota"))
           (buf (toko-test--open "B")))
      (with-current-buffer buf
        (dolist (tag (take 8 tags))
          (toko-place-card (toko-card-create :title tag :tags (list tag)))
          (toko-tag-set tag :color "teal"))
        (toko-legend)
        (should-not (toko-ui-test--item 'filter))
        (rary-panel-cancel)
        (toko-place-card (toko-card-create :title "iota" :tags '("iota")))
        (toko-tag-set "iota" :color "rose")
        (toko-legend)
        (should (eq rary-panel--focus 'filter))
        (should (= (length (toko-ui-test--labels 'tag)) 9))
        (rary-panel--set 'filter "ETA")
        (should (equal (sort (toko-ui-test--labels 'tag) #'string<) '("#beta" "#eta" "#theta" "#zeta")))
        (rary-panel--set 'filter "xyz")
        (should-not (toko-ui-test--item 'tag))
        (rary-panel--set 'filter "")
        ;; A tag still selects its cards.
        (rary-panel--set 'tag "iota")
        (should (= (length (rary-selected-nodes)) 1))
        (rary-panel-cancel)))))

(provide 'toko-field-test)
;;; toko-field-test.el ends here
