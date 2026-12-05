;;; toko-around-test.el --- Tests of the windows and editors around a board  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The tests use the macros of
;; toko-test.el: each test has a new database in a temporary directory.
;; A click on the empty board hides the windows around it; the editor
;; of a card saves after a pause of the keys.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-stack)

(defmacro toko-around-test--with-board (&rest body)
  "Run BODY with a board \"A\" alone in the selected window.
BUF is the board buffer, CARD a card \"Plan\" with the text \"Step
one\" and ID its node.  Kill the editors of cards at the end."
  (declare (indent 0) (debug t))
  `(toko-test--with-db
     (let* ((rary-animate nil)
            (buf (toko-test--open "A"))
            (card (toko-card-create :title "Plan" :body "Step one"))
            (id (with-current-buffer buf (toko-place-card card))))
       (ignore id)
       (switch-to-buffer buf)
       (delete-other-windows)
       (unwind-protect
           (progn ,@body)
         (dolist (b (buffer-list))
           (when (or (buffer-local-value 'rary-text-edit-mode b)
                     (buffer-local-value 'toko-stack-edit-mode b))
             (let ((kill-buffer-query-functions nil))
               (kill-buffer b))))))))

(defun toko-around-test--versions (buf card)
  "Write the changes of the board BUF, then return the count of versions of CARD."
  (with-current-buffer buf
    (toko-flush))
  (length (toko-card-history card)))

(ert-deftest toko-around-test-click-hides-windows ()
  "A click on the empty board saves and closes its editors and hides the other windows.
The other buffers stay open.  With `toko-board-click-hides-windows'
nil, nothing changes."
  (toko-around-test--with-board
    (let ((rary-text-edit-display 'side-window)
          (toko-edit-autosave-delay nil)
          (other (get-buffer-create "*toko-around other*")))
      (unwind-protect
          (cl-flet ((open-all ()
                      (split-window-below)
                      (set-window-buffer (next-window) other)
                      (let ((editor (with-current-buffer buf (rary-text-edit id))))
                        (with-current-buffer editor
                          (goto-char (point-max))
                          (insert " and two")
                          (should (buffer-modified-p)))
                        (select-window (get-buffer-window buf))
                        editor)))
            ;; The option is off: nothing changes.
            (let ((editor (open-all))
                  (toko-board-click-hides-windows nil))
              (should (= (length (window-list)) 3))
              (with-current-buffer buf
                (run-hook-with-args 'rary-background-click-functions 0 0))
              (should (= (length (window-list)) 3))
              (should (buffer-live-p editor))
              (with-current-buffer editor
                (should (buffer-modified-p))
                (rary-text-edit-abort)))
            (delete-other-windows)
            ;; The option is on: the editor saves, all other windows go.
            (let ((editor (open-all)))
              (ert-with-message-capture messages
                (with-current-buffer buf
                  (run-hook-with-args 'rary-background-click-functions 0 0))
                (should (string-search "Hid 1 window; their buffers stay open" messages)))
              (should (= (length (window-list)) 1))
              (should (eq (window-buffer (selected-window)) buf))
              (should-not (buffer-live-p editor))
              (should (buffer-live-p other))
              (should (equal (plist-get (toko-card card) :body) "Step one and two"))))
        (kill-buffer other)))))

(ert-deftest toko-around-test-click-saves-stack-editor ()
  "A click on the empty board saves and closes the editor of a card of a stack."
  (toko-around-test--with-board
    (let* ((toko-edit-autosave-delay nil)
           (editor (with-current-buffer buf (toko-stack-edit-card card))))
      (with-current-buffer editor
        (goto-char (point-max))
        (insert " and two"))
      (select-window (get-buffer-window buf))
      (with-current-buffer buf
        (run-hook-with-args 'rary-background-click-functions 0 0))
      (should (= (length (window-list)) 1))
      (should-not (buffer-live-p editor))
      (should (equal (plist-get (toko-card card) :body) "Step one and two")))))

(ert-deftest toko-around-test-autosave ()
  "The editor of a card saves after a pause; point stays; a session makes one version."
  (toko-around-test--with-board
    (let* ((rary-text-edit-display 'bottom-window)
           (toko-edit-autosave-delay 0.05)
           (editor (with-current-buffer buf (rary-text-edit id))))
      (with-current-buffer editor
        (goto-char (point-max))
        (insert " and two")
        (should (toko-test--wait (lambda () (not (buffer-modified-p))) 3))
        (should (= (point) (point-max))))
      (should (buffer-live-p editor))
      (with-current-buffer buf
        (should (equal (rary-node-text (rary-node id)) "Step one and two")))
      (should (= (toko-around-test--versions buf card) 1))
      (should (equal (plist-get (toko-card card) :body) "Step one and two"))
      ;; A second save: a new text and a new title, no new version.
      (with-current-buffer editor
        (goto-char (point-max))
        (insert " and three")
        (goto-char 2)
        (insert "x")
        (should (toko-test--wait (lambda () (not (buffer-modified-p))) 3))
        ;; The save narrows to the text: point stays on the title line.
        (should (= (point) 3)))
      (with-current-buffer buf
        (should (equal (rary-node-title (rary-node id)) "Pxlan")))
      (should (= (toko-around-test--versions buf card) 1))
      (should (equal (caar (toko-card-history card)) "Step one"))
      (should (equal (plist-get (toko-card card) :body) "Step one and two and three"))
      ;; After the close, a new save makes a new version again.
      (with-current-buffer editor
        (rary-text-edit-finish))
      (with-current-buffer buf
        (rary-update-node id :text "Step four"))
      (should (= (toko-around-test--versions buf card) 2)))))

(ert-deftest toko-around-test-cancel-undoes ()
  "Cancel after an automatic save asks, then puts back the title and the text.
No keeps the editor open.  A cancel never shows the Send dialog."
  (toko-around-test--with-board
    (let ((rary-text-edit-display 'bottom-window)
          (toko-edit-autosave-delay 0.05)
          dialogs answer)
      (cl-letf (((symbol-function 'toko-send-dialog) (lambda (node) (push (rary-node-id node) dialogs)))
                ((symbol-function 'y-or-n-p) (lambda (&rest _) answer)))
        (cl-flet ((edit ()
                    (let ((editor (with-current-buffer buf (rary-text-edit id))))
                      (with-current-buffer editor
                        ;; As a new reply card.
                        (setq toko--send-on-close t)
                        (goto-char (point-min))
                        (insert "New ")
                        (goto-char (point-max))
                        (insert " and two")
                        (should (toko-test--wait (lambda () (not (buffer-modified-p))) 3)))
                      (with-current-buffer buf
                        (should (equal (rary-node-title (rary-node id)) "New Plan"))
                        (should (equal (rary-node-text (rary-node id)) "Step one and two"))
                        (toko-flush))
                      editor)))
          (let ((editor (edit)))
            ;; No: the editor stays open, with its Send dialog at the close.
            (with-current-buffer editor
              (should-error (call-interactively #'rary-text-edit-abort) :type 'user-error)
              (should toko--send-on-close))
            (should (buffer-live-p editor))
            ;; Yes: the title and the text of the open come back.
            (setq answer t)
            (with-current-buffer editor
              (call-interactively #'rary-text-edit-abort))
            (should-not (buffer-live-p editor))
            (with-current-buffer buf
              (should (equal (rary-node-title (rary-node id)) "Plan"))
              (should (equal (rary-node-text (rary-node id)) "Step one")))
            (should (equal (plist-get (toko-card card) :title) "Plan"))
            (should (equal (plist-get (toko-card card) :body) "Step one"))
            (should (= (toko-around-test--versions buf card) 1)))
          ;; A cancel out of a command keeps the saved text, without a dialog.
          (let ((editor (edit)))
            (with-current-buffer editor
              (rary-text-edit-abort))
            (should-not (buffer-live-p editor))
            (with-current-buffer buf
              (should (equal (rary-node-text (rary-node id)) "Step one and two"))))
          (should-not dialogs))))))

(ert-deftest toko-around-test-stack-editor ()
  "The editor of a card of a stack saves after a pause, and Cancel puts the body back."
  (toko-around-test--with-board
    (let* ((toko-edit-autosave-delay 0.05)
           (editor (with-current-buffer buf (toko-stack-edit-card card))))
      (with-current-buffer editor
        (goto-char (point-max))
        (insert " and two")
        (should (toko-test--wait (lambda () (not (buffer-modified-p))) 3))
        (insert " and three")
        (should (toko-test--wait (lambda () (not (buffer-modified-p))) 3)))
      (should (equal (plist-get (toko-card card) :body) "Step one and two and three"))
      (should (= (length (toko-card-history card)) 1))
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
        (with-current-buffer editor
          (toko-stack-edit-cancel)))
      (should-not (buffer-live-p editor))
      (should (equal (plist-get (toko-card card) :body) "Step one"))
      (should (= (length (toko-card-history card)) 1)))))

(provide 'toko-around-test)
;;; toko-around-test.el ends here
