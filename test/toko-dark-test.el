;;; toko-dark-test.el --- Tests of the light or dark state of toko  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The sun or moon button of a board,
;; the key T, the Appearance menu and the look panel set the light or
;; dark state of all of toko (`toko-appearance'): the other boards, the
;; threads, the history, the editors and the frame of `make run'
;; follow, and the database keeps the state.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-thread)
(require 'toko-history)
(require 'toko-stack)
(require 'toko-demo)
(require 'toko-palette)

(defun toko-dark-test--bg (face)
  "Return the background of FACE."
  (face-attribute face :background nil t))

(defun toko-dark-test--check (dark)
  "Check that the faces of toko have the DARK or the light colors."
  (should (eq (toko-dark-p) dark))
  (should (equal (toko-dark-test--bg 'toko-thread) (toko-look-color :paper dark)))
  (should (equal (toko-dark-test--bg 'toko-thread-answer) (toko-look-color :surface dark)))
  (should (equal (toko-dark-test--bg 'toko-paper) (toko-look-color :paper dark)))
  (should (equal (toko-dark-test--bg 'toko-history-added) (toko-history--tint "emerald" 0.12 dark))))

(ert-deftest toko-dark-test-one-state ()
  "A toggle on one board changes the other board, a thread, the history and an editor.
The state stays after a reload of the database."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (a (toko-test--open "A"))
           (b (toko-test--open "B"))
           (q (toko-card-create :title "Question" :body "Why?"))
           (answer (toko-card-create :title "Answer: Question" :body "Because."))
           thread history editor)
      (toko-thread-add q nil "question")
      (toko-thread-add answer q "answer" "claude" "s1")
      (toko-card-update q :body "Why not?")
      (unwind-protect
          (progn
            (setq thread (toko-thread answer)
                  history (toko-history q))
            (with-current-buffer a
              (setq editor (rary-text-edit (toko-place-card q) 'bottom-window)))
            ;; The buffers of toko have the faces of toko.
            (with-current-buffer thread
              (should (memq 'toko-thread (alist-get 'default face-remapping-alist))))
            (with-current-buffer history
              (should (memq 'toko-thread (alist-get 'default face-remapping-alist))))
            (with-current-buffer editor
              (should (memq 'toko-paper (alist-get 'default face-remapping-alist))))
            (with-current-buffer a (toko-set-appearance 'light))
            (toko-dark-test--check nil)
            (with-current-buffer b (should-not (rary-dark-p)))
            ;; The sun or moon button of board A: rary goes to its dark
            ;; appearance, toko makes it the state of all of toko.
            (with-current-buffer a
              (rary-toggle-appearance)
              (should (eq (rary-appearance) 'auto))
              (should (rary-dark-p)))
            (should (eq toko-appearance 'dark))
            (toko-dark-test--check t)
            (with-current-buffer b
              (should (eq (rary-appearance) 'auto))
              (should (rary-dark-p))
              (should (equal (aref (funcall rary-theme-function) 0)
                             (plist-get (alist-get 'dark toko-look-colors) :paper))))
            ;; The thread shows again: its agent has the dark color.
            (with-current-buffer thread
              (let ((name (toko-thread--name (car (toko-thread-messages (list answer))))))
                (should (equal (toko-thread--agent-color name)
                               (nth 2 (assoc (nth (mod (sxhash-equal name) 5) toko-thread--agent-colors)
                                             toko-tag-palette))))
                (goto-char (point-min))
                (should (text-property-search-forward
                         'font-lock-face (toko-thread--agent-face name)
                         (lambda (v p) (or (equal v p) (and (consp p) (member v p))))))))
            (should (equal (toko-setting "appearance") "dark"))
            ;; The key T of board B: back to light.
            (with-current-buffer b
              (should (eq (keymap-lookup toko-board-mode-map "T") #'toko-toggle-appearance))
              (toko-toggle-appearance))
            (toko-dark-test--check nil)
            (with-current-buffer a (should-not (rary-dark-p)))
            (toko-toggle-appearance)
            ;; A reload: the database gives the state back.
            (let ((ids (mapcar (lambda (buf) (buffer-local-value 'toko--board buf)) (list a b)))
                  (kill-buffer-query-functions nil))
              (mapc #'kill-buffer (list a b))
              (toko-close)
              (setq toko-appearance 'auto)
              (with-current-buffer (toko-board-buffer (car ids))
                (should (eq toko-appearance 'dark))
                (should (rary-dark-p))
                (toko-dark-test--check t))))
        (let ((kill-buffer-query-functions nil))
          (dolist (buf (list thread history editor))
            (when (buffer-live-p buf)
              (kill-buffer buf))))))))

(ert-deftest toko-dark-test-auto-and-menus ()
  "Auto follows the Emacs theme; the Appearance menu, the palette and the look panel."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (theme-dark nil)
           (buf (toko-test--open "A")))
      (cl-letf (((symbol-function 'rary-theme)
                 (lambda () (vector (if theme-dark #x101010 #xfafafa) #x202020 #x303030 #x404040
                                    #x505050 #x606060 #x707070 "Sans 10"))))
        (with-current-buffer buf
          (toko-set-appearance 'auto)
          (toko--theme-changed)
          (toko-dark-test--check nil)
          ;; A dark Emacs theme: all of toko follows it.
          (setq theme-dark t)
          (toko--theme-changed)
          (toko-dark-test--check t)
          (should (rary-dark-p))
          ;; An explicit state does not follow the Emacs theme.
          (toko-set-appearance 'light)
          (toko--theme-changed)
          (toko-dark-test--check nil)
          ;; The Appearance submenu of the background menu: one radio item per state.
          (let ((menu (lookup-key (rary-context-menu nil 0 0) [toko-menu-view appearance])))
            (should (keymapp menu))
            (should (equal (plist-get (nthcdr 4 (assq 'light menu)) :button) '(:radio . t)))
            (should (equal (plist-get (nthcdr 4 (assq 'dark menu)) :button) '(:radio)))
            (funcall (lookup-key menu [dark]))
            (should (eq toko-appearance 'dark)))
          ;; The command palette has the toggle.
          (should (assq 'toko-toggle-appearance toko-palette-commands))
          ;; The look panel: Light, then Esc gives the state of before.
          (toko-look)
          (should (eq (alist-get 'appearance (rary-panel-values)) 'dark))
          (rary-panel--set 'appearance 'light)
          (toko-dark-test--check nil)
          (rary-panel-cancel)
          (toko-dark-test--check t)
          (should (equal (toko-setting "appearance") "dark")))))))

(ert-deftest toko-dark-test-demo-frame ()
  "The frame of `make run' takes the colors of the state."
  (toko-test--with-db
    (let ((saved (mapcar (lambda (f) (list f (face-attribute f :background) (face-attribute f :foreground)))
                         '(default fringe internal-border vertical-border)))
          (toko-look-changed-hook toko-look-changed-hook))
      (unwind-protect
          (progn
            (add-hook 'toko-look-changed-hook #'toko-demo--look)
            (toko-set-appearance 'dark)
            (should (equal (face-background 'fringe) (toko-look-color :paper t)))
            (should (equal (face-background 'internal-border) (toko-look-color :paper t)))
            (toko-set-appearance 'light)
            (should (equal (face-background 'fringe) (toko-look-color :paper))))
        (pcase-dolist (`(,f ,bg ,fg) saved)
          (set-face-attribute f nil :background bg :foreground fg))))))

(provide 'toko-dark-test)
;;; toko-dark-test.el ends here
