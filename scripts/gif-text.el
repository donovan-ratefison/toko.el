;;; gif-text.el --- The GIF of the board as text  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `make gif-text' loads this file after scripts/gif.el.  It makes the
;; board "Release plan" with 6 cards in two rows and two arrows with a
;; label, directly in the database.  `C-s' and "quote" search the board:
;; the minibuffer shows "[1/2] Fix the parser" and the board selects the
;; card.  `C-s' goes to "[2/2] Write tests", and `RET' ends the search.
;; `TAB' twice moves the selection, and the echo area shows the title of
;; each card, for a screen reader.  `x' opens the outline "*toko text:
;; Release plan*" at the right, with `hl-line-mode'.  In the outline,
;; isearch finds "notes", and `RET' selects "Release notes" on the board.
;; A click on "Tag the release" moves point of the outline to its
;; heading.  The GIF ends on the board and the outline.
;; Then it writes $GIF_OUT.mp4 and exits.

;;; Code:

(require 'hl-line)
(require 'toko-text)

(defconst gif-text--cards
  '(("Fix the parser" ("bug") 0 0
     "The tokenizer breaks on nested quotes.")
    ("Write tests" ("agent-pi") 300 0
     "Cover the three quote cases.")
    ("Update the manual" ("todo") 600 0
     "Users recieve a warning on an old config.
Explain the new option.")
    ("Check the spelling" ("idea") 0 230
     "Run ispell on the outline of the board.")
    ("Release notes" ("note") 300 230
     "List the fixes of 0.4.0.")
    ("Tag the release" ("urgent") 600 230
     "Tag v0.4.0 when the tests pass."))
  "Cards of the board, in reading order: (TITLE TAGS X Y BODY).")

(defun gif-text--setup ()
  "Make the database and the board Release plan, and show the board."
  (setq toko-directory (expand-file-name "~/toko-data/")
        toko-default-format 'org)
  (toko-close)
  (pcase-dolist (`(,tag ,color ,preset) gif--tag-styles)
    (toko-tag-set tag :color color :style (or (nth 2 (assoc preset toko-tag-presets))
                                              (plist-get (toko-tag tag) :style))))
  (toko-tag-set "bug" :color "rose")
  (toko-tag-set "agent-pi" :color "blue")
  (toko-set-setting "welcome-seen" t)
  (with-current-buffer (toko-open-board (toko-board-create "Release plan"))
    ;; TAB follows the z-order: the cards are made in reading order.
    (pcase-dolist (`(,title ,tags ,x ,y ,body) gif-text--cards)
      (let* ((card (toko-card (toko-card-create :title title :format 'org :tags tags :body body)))
             (id (apply #'rary-add-node :x x :y y :w 260 :h 120
                        :data (list :card (plist-get card :id) :tags (plist-get card :tags))
                        (toko--node-plist card))))
        (rary-node-fit-height id)))
    (rary-add-edge (gif--card "Fix the parser") (gif--card "Release notes") :label "fixed in")
    (rary-add-edge (gif--card "Write tests") (gif--card "Tag the release") :label "before")
    ;; The minimap covers the cards when the board is narrow.
    (when rary--minimap
      (toko-toggle-minimap))
    (toko-flush))
  (delete-other-windows)
  (switch-to-buffer (gif--board)))

(defun gif-text--selected-p (title)
  "Return non-nil when the card TITLE is the single selected node."
  (gif--on-board (equal (rary-selected-nodes) (list (gif--card title)))))

(defun gif-text--outline ()
  "Return the outline buffer, or nil."
  (get-buffer "*toko text: Release plan*"))

(defun gif-text--at (title)
  "Return non-nil when point of the outline window is on the line of the heading TITLE."
  (when-let* ((buf (gif-text--outline))
              (win (get-buffer-window buf)))
    (with-current-buffer buf
      (save-excursion
        (goto-char (window-point win))
        (forward-line 0)
        (looking-at-p (concat "\\* " (regexp-quote title)))))))

(defun gif-text--highlight ()
  "Move the highlight of `hl-line-mode' in the outline to its point.
A selection on the board moves point of the outline, but no command
runs in the outline, so `hl-line-mode' does not see the move."
  (when-let* ((buf (gif-text--outline)))
    (with-current-buffer buf
      (hl-line-highlight))))

;; The outline opens at the right, a bit less than half of the frame.
(add-to-list 'display-buffer-alist
             '("\\*toko text" (display-buffer-in-direction) (direction . right) (window-width . 0.46)))
(add-hook 'toko-text-mode-hook #'hl-line-mode)
(add-hook 'rary-selection-changed-hook #'gif-text--highlight 90)
;; The GIF shows the minibuffer of the search: not the hook of gif.el
;; that hides the text of the minibuffer.
(setq minibuffer-setup-hook (seq-filter #'symbolp minibuffer-setup-hook))

(setq gif--steps
      `(;; 1. The board with 6 cards.
        (0.3 ,#'gif-text--setup)
        (0.8 ,(lambda ()
                (x-focus-frame nil)
                (gif--frame nil nil 50)
                ;; The pointer waits under the cards: no hover.
                (setq gif--pointer (gif--world 450 470))
                (apply #'call-process "xdotool" nil nil nil "mousemove"
                       (mapcar #'number-to-string gif--pointer))
                ;; The echo area shows the search and the titles.
                (setq inhibit-message nil)
                (message nil)
                (gif--video-start)))
        ;; 2. C-s and "quote": the first match, then C-s goes to the
        ;; second match, and RET ends the search.
        (1.2 ,(lambda () (gif--xdo "key" "ctrl+s"))
             ,(lambda () (and (gif--idle) (active-minibuffer-window))))
        (0.6 ,(lambda () (gif--xdo "type" "--delay" "180" "quote"))
             ,(lambda () (and (gif--idle) (gif-text--selected-p "Fix the parser"))))
        (1.8 ,(lambda () (gif--xdo "key" "ctrl+s"))
             ,(lambda () (and (gif--idle) (gif-text--selected-p "Write tests"))))
        (1.8 ,(lambda () (gif--xdo "key" "Return"))
             ,(lambda () (and (gif--idle) (not (active-minibuffer-window)))))
        ;; 3. TAB twice: the echo area shows the title of each card.
        (0.8 ,(lambda () (gif--xdo "key" "Tab"))
             ,(lambda () (and (gif--idle) (gif-text--selected-p "Update the manual"))))
        (1.4 ,(lambda () (gif--xdo "key" "Tab"))
             ,(lambda () (and (gif--idle) (gif-text--selected-p "Check the spelling"))))
        ;; 4. x: the outline at the right.  The board shows all its cards
        ;; in its narrow window.
        (1.4 ,(lambda () (gif--xdo "key" "x"))
             ,(lambda () (and (gif--idle) (gif-text--at "Check the spelling"))))
        (0.2 ,(lambda () (gif--frame nil 0.6 20))
             ,#'gif--still)
        ;; 5. isearch "notes" in the outline, RET ends it, then RET
        ;; selects Release notes on the board.
        (2.6 ,(lambda () (gif--xdo "key" "ctrl+s"))
             ,(lambda () (and (gif--idle) isearch-mode)))
        (0.4 ,(lambda () (gif--xdo "type" "--delay" "180" "notes"))
             ,(lambda () (and (gif--idle) (gif-text--at "Release notes"))))
        (1.4 ,(lambda () (gif--xdo "key" "Return"))
             ,(lambda () (and (gif--idle) (not isearch-mode))))
        (0.8 ,(lambda () (gif--xdo "key" "Return"))
             ,(lambda () (and (gif--idle) (gif-text--selected-p "Release notes"))))
        ;; 6. A click on Tag the release: point of the outline goes to
        ;; its heading.
        (1.6 ,(lambda () (gif--glide (gif--node-xy (gif--card "Tag the release") 0.5 0.3) 0.9
                                     "sleep" "0.3" "click" "1"))
             ,(lambda () (and (gif--idle) (gif-text--at "Tag the release"))))
        ;; 7. A calm end: the pointer leaves the cards.
        (0.6 ,(lambda () (gif--glide (gif--screen 280 560) 0.8)))
        (2.5 ,#'gif--end)))

(gif--play gif--steps)

;;; gif-text.el ends here
