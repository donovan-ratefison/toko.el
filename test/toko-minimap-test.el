;;; toko-minimap-test.el --- Tests of the minimap of a board  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  A board shows the minimap by default
;; (`toko-minimap').  The key m, the toolbar button and the item of the
;; View submenu toggle it, and the board keeps the choice after a
;; reload.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))

(defun toko-minimap-test--button ()
  "Return the Minimap button of the toolbar of this board."
  (cl-find 'toko-minimap (cadr (rary-toolbar)) :key (lambda (b) (plist-get b :key))))

(defun toko-minimap-test--item ()
  "Return the Minimap item of the View submenu of the background menu."
  (cdr (assq 'minimap (lookup-key (rary-context-menu nil 0 0) [toko-menu-view]))))

(defun toko-minimap-test--reopen ()
  "Kill the board buffer and open the board again.  Return the new buffer."
  (let ((board toko--board))
    (kill-buffer (current-buffer))
    (set-buffer (toko-open-board board))))

(ert-deftest toko-minimap-test-default ()
  "A new board shows the minimap; `toko-minimap' nil hides it on a new board."
  (should (eq (keymap-lookup toko-board-mode-map "m") #'toko-toggle-minimap))
  (toko-test--with-db
    (with-current-buffer (toko-test--open "A")
      (should rary--minimap)
      (let ((b (toko-minimap-test--button)))
        (should (equal (plist-get b :tip) "Minimap (m)"))
        (should (eq (plist-get b :state) 'on))
        (should (file-readable-p (plist-get b :icon)))))
    (let ((toko-minimap nil))
      (with-current-buffer (toko-test--open "B")
        (should-not rary--minimap)
        (should (eq (plist-get (toko-minimap-test--button) :state) 'normal))))))

(ert-deftest toko-minimap-test-toggle ()
  "The toolbar button and the View item toggle the minimap and its button state."
  (toko-test--with-db
    (with-current-buffer (toko-test--open "A")
      (run-hook-with-args 'rary-toolbar-functions 'toko-minimap)
      (should-not rary--minimap)
      (should (eq (plist-get (toko-minimap-test--button) :state) 'normal))
      ;; The View submenu has the item of toko, unchecked now.
      (let ((item (toko-minimap-test--item)))
        (should (eq (nth 2 item) #'toko-toggle-minimap))
        (should (equal (plist-get (nthcdr 3 item) :button) '(:toggle))))
      (toko-toggle-minimap)
      (should rary--minimap)
      (should (eq (plist-get (toko-minimap-test--button) :state) 'on))
      (should (equal (plist-get (nthcdr 3 (toko-minimap-test--item)) :button) '(:toggle . t))))))

(ert-deftest toko-minimap-test-saved ()
  "Each board keeps its choice after a reload, also against `toko-minimap'."
  (toko-test--with-db
    (let ((other (toko-test--open "B")))
      (with-current-buffer (toko-test--open "A")
        (toko-toggle-minimap)
        (toko-minimap-test--reopen)
        (should-not rary--minimap)
        (should (eq (plist-get (toko-minimap-test--button) :state) 'normal))
        ;; The other board keeps the default.
        (with-current-buffer other (should rary--minimap))
        ;; A board with a choice of its own does not follow the option.
        (toko-toggle-minimap)
        (let ((toko-minimap nil))
          (toko-minimap-test--reopen)
          (should rary--minimap))))))

(provide 'toko-minimap-test)

;;; toko-minimap-test.el ends here
