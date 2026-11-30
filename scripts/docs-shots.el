;;; docs-shots.el --- The screenshots of the README on a private X server  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Load this file with `SHOTS_EL=scripts/docs-shots.el make shots'.
;; It puts links claude and pi to the fake agent first on the PATH,
;; opens the demo and writes the full screen to $SHOTS_DIR (out/):
;; board.png, send-options.png (the Send dialog of one card),
;; send-dialog.png (the Send dialog of 3 cards), legend.png and
;; stack.png.  Crop the dialogs and the panels before they go to docs/.

;;; Code:

(require 'toko-demo)

(defvar docs-shots--dir (file-name-as-directory (getenv "SHOTS_DIR")) "Output directory.")

;; Never the real agents: claude and pi are links to the fake agent.
(let ((bin (make-temp-file "docs-shots-bin-" t))
      (fake (expand-file-name "scripts/fake-agent.sh")))
  (make-symbolic-link fake (expand-file-name "claude" bin))
  (make-symbolic-link fake (expand-file-name "pi" bin))
  (push bin exec-path)
  (setenv "PATH" (concat bin path-separator (getenv "PATH"))))
(unless (string-suffix-p "fake-agent.sh" (file-truename (or (executable-find "claude") "")))
  (message "docs-shots: claude is not the fake agent")
  (kill-emacs 1))

(defun docs-shots--shot (name)
  "Write the screen to NAME.png."
  (redisplay t)
  (call-process "import" nil nil nil "-window" "root" (concat docs-shots--dir name ".png")))

(defun docs-shots--key (&rest keys)
  "Press KEYS with xdotool."
  (apply #'call-process "xdotool" nil nil nil "key" "--delay" "80" keys))

(defmacro docs-shots--on-board (&rest body)
  "Run BODY in the board buffer, with its window selected."
  `(let ((board (car (toko--boards))))
     (select-window (get-buffer-window board))
     (with-current-buffer board ,@body)))

(defconst docs-shots--steps
  `((0.5 ,(lambda () (toko-demo)))
    (1.5 ,(lambda () (x-focus-frame nil)
            (call-process "xdotool" nil nil nil "mousemove" "1900" "1060")))
    (0.5 ,(lambda () (docs-shots--shot "board")))
    ;; The Send dialog of one card, with the agent claude.
    (0.2 ,(lambda () (docs-shots--on-board (rary-select '("parser"))
                                           (toko-send-dialog (rary-node "parser")))))
    (1.0 ,(lambda () (docs-shots--key "Down")))
    (1.0 ,(lambda () (docs-shots--shot "send-options")
            (docs-shots--key "Escape")))
    ;; The Send dialog of 3 cards: the row Cards.
    (0.8 ,(lambda () (docs-shots--on-board (rary-select '("parser" "release" "ideas"))
                                           (call-interactively #'toko-send-to-agent))))
    (1.0 ,(lambda () (docs-shots--key "Down")))
    (1.0 ,(lambda () (docs-shots--shot "send-dialog")
            (docs-shots--key "Escape")))
    ;; The legend: a dot of the tag color.
    (0.8 ,(lambda () (docs-shots--on-board (rary-select nil) (toko-legend))))
    (1.0 ,(lambda () (docs-shots--shot "legend")
            (docs-shots--on-board (rary-hide-panel))))
    ;; A stack and the list of its cards.
    (0.8 ,(lambda () (docs-shots--on-board
                      (let ((stack (toko-stack-collapse "review")))
                        (rary-select (list stack))
                        (toko-stack-list stack)))))
    (1.2 ,(lambda () (docs-shots--shot "stack")
            (kill-emacs 0))))
  "Steps: (SECONDS FUNCTION).  Each function runs SECONDS after the last one.")

(defun docs-shots--play (steps)
  "Run the first of STEPS after its delay, then the others."
  (when steps
    (run-with-timer (caar steps) nil
                    (lambda ()
                      (docs-shots--play (cdr steps))
                      (condition-case err
                          (funcall (cadar steps))
                        (error (message "docs-shots: %S" err)))))))

(set-frame-size nil 1902 1026 t)
(docs-shots--play docs-shots--steps)

;;; docs-shots.el ends here
