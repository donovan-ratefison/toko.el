;;; toko-chrome-test.el --- Tests of the board without Emacs chrome  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  A board has no mode line and no
;; scroll bars, and its cards use the face `toko-card'; the other toko
;; buffers keep their mode line.  A confirmation shows as a toast on a
;; visible board.  The clean frame of `make run' colors its internal
;; border with the board, and gives `variable-pitch' a real family.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-demo)
(require 'toko-thread)

(ert-deftest toko-chrome-test-mode-line ()
  "A board has no mode line and no scroll bars.  A thread buffer has no mode line."
  (toko-test--with-db
    (let ((buf (toko-test--open "A")))
      (with-current-buffer buf
        (should (local-variable-p 'mode-line-format))
        (should-not mode-line-format)
        (should-not vertical-scroll-bar)
        ;; A late mouse release does not run the global region commands.
        (should (eq (key-binding [drag-mouse-1]) #'ignore))
        (should (eq (key-binding [mouse-2]) #'ignore))
        (should (eq (buffer-local-value 'rary-text-face buf) 'toko-card))
        (should (eq (face-attribute 'toko-card :inherit) 'variable-pitch)))))
  (with-temp-buffer
    (toko-thread-mode)
    (should (local-variable-p 'mode-line-format))
    (should-not mode-line-format)))

(ert-deftest toko-chrome-test-tell ()
  "A visible board shows a toast.  A board without a window uses the echo area."
  (toko-test--with-db
    (let ((buf (toko-test--open "A"))
          (hidden (toko-board-buffer (toko-board-create "B")))
          toast said)
      (cl-letf (((symbol-function 'rary-show-toast) (lambda (&rest args) (setq toast args)))
                ((symbol-function 'message) (lambda (fmt &rest args) (setq said (apply #'format fmt args)))))
        (with-current-buffer buf
          (toko--tell "Card restored" :timeout 3))
        (should (equal toast '("Card restored" :timeout 3)))
        (should-not said)
        (with-current-buffer hidden
          (toko--tell "Card \"x\" is on board B"))
        (should (equal said "Card \"x\" is on board B"))))))

(ert-deftest toko-chrome-test-frame-border ()
  "The internal border gets the board background only in a frame with a border."
  (toko-test--with-db
    (let* ((buf (toko-test--open "A"))
           (win (get-buffer-window buf))
           (old (face-background 'internal-border (window-frame win)))
           (bg (with-current-buffer buf
                 (plist-get (cadr (assq 'default face-remapping-alist)) :background))))
      (should (stringp bg))
      (unwind-protect
          (progn
            (set-face-background 'internal-border "red" (window-frame win))
            (toko--frame-border win)
            (should (equal (face-background 'internal-border (window-frame win)) "red"))
            (cl-letf (((symbol-function 'frame-internal-border-width) (lambda (&rest _) 12)))
              (toko--frame-border win))
            (should (equal (face-background 'internal-border (window-frame win)) bg)))
        (set-face-background 'internal-border old (window-frame win))))))

(ert-deftest toko-chrome-test-fit-to-font ()
  "At its first open, a board fits the cards that had the height of the old font.
A resized card keeps its height.  The fit happens once."
  (toko-test--with-db
    (let* ((buf (toko-test--open "A"))
           (board (buffer-local-value 'toko--board buf))
           auto big)
      (with-current-buffer buf
        (setq auto (toko-place-card (toko-card-create :title "Auto"))
              big (toko-place-card (toko-card-create :title "Big")))
        (rary-update-node auto :h 100)
        (rary-update-node big :h 300)
        (toko-flush))
      (kill-buffer buf)
      ;; A board of an older version: no fit yet.
      (toko-set-setting (toko--fit-key board) :null)
      (cl-letf (((symbol-function 'rary-node-fit-height)
                 (lambda (id) (rary-update-node id :h (if (eq rary-text-face 'default) 100 80)))))
        (with-current-buffer (toko-open-board board)
          (should (= (rary-node-h (rary-node auto)) 80))
          (should (= (rary-node-h (rary-node big)) 300))
          (should-not (rary-last-undo-step))
          (should (toko-setting (toko--fit-key board)))
          ;; The heights are saved, and the next open does not fit again.
          (rary-update-node auto :h 100)
          (toko-flush)
          (kill-buffer))
        (with-current-buffer (toko-open-board board)
          (should (= (rary-node-h (rary-node auto)) 100)))))))

(ert-deftest toko-chrome-test-sans-font ()
  "`toko-demo-sans-font' sets the first installed family only when the face has none."
  (let ((family (face-attribute 'variable-pitch :family))
        (height (face-attribute 'variable-pitch :height)))
    (unwind-protect
        (cl-letf (((symbol-function 'font-family-list) (lambda (&rest _) '("Cantarell" "Noto Sans")))
                  ((symbol-function 'find-font)
                   (lambda (spec &rest _)
                     (member (format "%s" (font-get spec :family)) '("Cantarell" "Noto Sans")))))
          (set-face-attribute 'variable-pitch nil :family "Sans Serif")
          (should (equal (toko-demo-sans-font) "Noto Sans"))
          (should (equal (face-attribute 'variable-pitch :family) "Noto Sans"))
          ;; A real family stays.
          (set-face-attribute 'variable-pitch nil :family "Cantarell")
          (should-not (toko-demo-sans-font))
          (should (equal (face-attribute 'variable-pitch :family) "Cantarell")))
      (set-face-attribute 'variable-pitch nil :family family :height height))))

(provide 'toko-chrome-test)
;;; toko-chrome-test.el ends here
