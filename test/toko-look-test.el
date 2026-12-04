;;; toko-look-test.el --- Tests of the board look, the card bar and the copies  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The look panel of a board and the
;; look of the new boards, the looks after a reload, the action bar of
;; each kind of card, the More panel, Copy text and Copy image.  The
;; clipboard of a batch Emacs is a stub: the tests catch what goes to
;; it.

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-ui)
(require 'toko-capture)
(require 'toko-stack)
(require 'toko-ui-test (expand-file-name "toko-ui-test" (file-name-directory (macroexp-file-name))))

(defconst toko-look-test--png
  (expand-file-name "../docs/board.png" (file-name-directory (macroexp-file-name)))
  "A PNG file of the repository.")

(defun toko-look-test--keys (id)
  "Return the keys of the action bar of the node ID."
  (mapcar (lambda (b) (plist-get b :key)) (rary-actions--buttons (rary-node id))))

(defun toko-look-test--rows ()
  "Return the titles of the rows of the panel that shows."
  (mapcar (lambda (r) (plist-get r :title))
          (plist-get (car (plist-get (car (plist-get (rary-panel) :sections)) :items)) :rows)))

(defun toko-look-test--click (value)
  "Click the row VALUE of the choice list of the panel that shows."
  (let ((last-input-event '(mouse-1 (nil))))
    (rary-panel--set 'pick value)))

(defun toko-look-test--toast ()
  "Return the text of the toast of the current board, or nil."
  (plist-get rary-toast--props :text))

(defun toko-look-test--asset (name)
  "Copy the test PNG to NAME in the assets directory and return its name."
  (let ((file (expand-file-name name (expand-file-name "assets" toko-directory))))
    (make-directory (file-name-directory file) t)
    (copy-file toko-look-test--png file t)
    file))

(defmacro toko-look-test--with-clipboard (&rest body)
  "Run BODY as on an X display; `clip' is the last value of `gui-set-selection'."
  (declare (indent 0) (debug t))
  `(let ((clip nil)
         (window-system 'x))
     (cl-letf (((symbol-function 'gui-set-selection) (lambda (_type data) (setq clip data))))
       ,@body)))

(defun toko-look-test--png-of (clip)
  "Return the image/png bytes that the clipboard string CLIP gives to a program."
  (should (toko--image-target-p 'CLIPBOARD 'image/png clip))
  (cdr (toko--image-convert 'CLIPBOARD 'image/png (get-text-property 0 'image/png clip))))

;;; Board look

(ert-deftest toko-look-test-panel ()
  "The look panel changes the board at once, Esc restores, new boards get the default."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (buf (toko-test--open "Main")))
      (with-current-buffer buf
        (should (eq (lookup-key toko-board-mode-map "B") #'toko-look))
        ;; The palette button of the toolbar.
        (run-hook-with-args 'rary-toolbar-functions 'toko-look)
        (should (equal (plist-get (rary-panel) :title) "Board look"))
        (should (equal (toko-ui-test--labels 'appearance) '("Auto" "Light" "Dark")))
        (should (equal (toko-ui-test--labels 'colors) '("Toko" "Emacs theme")))
        ;; Each choice is a tile: a card on a piece of board in its look.
        (should (equal (mapcar (lambda (o) (aref (plist-get (plist-get o :node) :theme) 0))
                               (cdr (plist-get (toko-ui-test--item 'appearance) :options)))
                       (list #xf6f6f7 #x0d0d0f)))
        ;; Toko and Emacs theme: the theme vectors of the two colors.
        (pcase-let ((`(,toko ,emacs) (mapcar (lambda (o) (plist-get (plist-get o :node) :theme))
                                             (plist-get (toko-ui-test--item 'colors) :options))))
          (should (equal toko (let ((toko--emacs-colors nil)) (toko-ui--theme))))
          (should (equal emacs (let ((toko--emacs-colors t)) (toko-ui--theme)))))
        (should (equal (toko-ui-test--labels 'color)
                       '("Default" "Paper" "Slate" "Sage" "Lavender" "Rose" "Custom...")))
        (should (equal (mapcar (lambda (o) (plist-get (plist-get o :node) :background))
                               (plist-get (toko-ui-test--item 'color) :options))
                       '(nil #xf7f5f0 #xf1f4f8 #xf0f4f0 #xf4f3f9 #xf8f2f2 nil)))
        (should (equal (toko-ui-test--labels 'pattern) '("None" "Dots" "Grid" "Cross" "Lines")))
        (should (equal (mapcar (lambda (o) (plist-get (plist-get o :node) :pattern))
                               (plist-get (toko-ui-test--item 'pattern) :options))
                       '(none dots grid cross lines)))
        ;; The preview: a new card in the format of new cards.
        (let ((preview (toko-ui-test--item-of-type 'preview)))
          (should (eq (plist-get (plist-get preview :node) :format) 'org))
          (should (string-search "=code=" (plist-get (plist-get preview :node) :text))))
        (should (equal (rary-panel-values)
                       '((format . org) (appearance . auto) (colors . toko) (color . default)
                         (pattern . dots))))
        ;; Each chip shows on the board at once.
        (rary-panel--set 'pattern 'grid)
        (should (eq (plist-get (rary-background) :pattern) 'grid))
        ;; Light or dark is the state of all of toko: rary stays in `auto'.
        (rary-panel--set 'appearance 'light)
        (should (eq toko-appearance 'light))
        (should (eq (rary-appearance) 'auto))
        (should-not (rary-dark-p))
        (rary-panel--set 'color "Sage")
        (should (eql (plist-get (rary-background) :color) #xf0f4f0))
        ;; Custom... shows the field Custom color with the color of the board,
        ;; and starts its edit.  The board shows a good color as you type: RET
        ;; commits the same text, so no change comes after the last key.
        (let ((start nil))
          (ert-simulate-keys (kbd "C-a C-k # 1 2 3 4 5 6 RET")
            (cl-letf (((symbol-function 'rary-panel-edit)
                       (let ((real (symbol-function 'rary-panel-edit)))
                         (lambda (key)
                           (setq start (cons key (toko-ui-test--value 'custom-color)))
                           (funcall real key)))))
              (rary-panel--set 'color 'custom)))
          (should (equal start '(custom-color . "#f0f4f0"))))
        (should (eql (plist-get (rary-background) :color) #x123456))
        (should (eq (toko-ui-test--value 'color) 'custom))
        (should (equal (toko-ui-test--value 'custom-color) "#123456"))
        (should (equal (plist-get (toko-ui-test--item 'custom-color) :placeholder) "#rrggbb"))
        (should-not (plist-get (toko-ui-test--item 'custom-color) :error))
        ;; The tile Custom... shows the custom color.
        (should (eql (plist-get (plist-get (car (last (plist-get (toko-ui-test--item 'color) :options))) :node)
                                :background)
                     #x123456))
        ;; A bad color shows the error and the board keeps its color.
        (dolist (bad '("#12" "123456" "#12345g" "red"))
          (rary-panel--set 'custom-color bad)
          (should (equal (plist-get (toko-ui-test--item 'custom-color) :error) "Use #rrggbb"))
          (should (eql (plist-get (rary-background) :color) #x123456)))
        (rary-panel--set 'custom-color " #ABCDEF ")
        (should-not (plist-get (toko-ui-test--item 'custom-color) :error))
        (should (eql (plist-get (rary-background) :color) #xabcdef))
        ;; C-g in an edit gives back the text and the color of before.
        (ert-simulate-keys (kbd "x C-g") (rary-panel-edit 'custom-color))
        (should (equal (toko-ui-test--value 'custom-color) " #ABCDEF "))
        (should (eql (plist-get (rary-background) :color) #xabcdef))
        ;; A new panel of a board with a custom color: Custom... and its field.
        (let ((items (cl-loop for sec in (plist-get (toko-ui--look-spec) :sections)
                              append (plist-get sec :items))))
          (should (eq (plist-get (car (cl-member 'color items :key (lambda (i) (plist-get i :key)))) :value)
                      'custom))
          (should (equal (plist-get (cl-find 'custom-color items :key (lambda (i) (plist-get i :key))) :value)
                         "#abcdef")))
        ;; A tint hides the field.
        (rary-panel--set 'color "Sage")
        (should-not (toko-ui-test--item 'custom-color))
        ;; Esc gives back the look of the open.
        (rary-panel-cancel)
        (should-not (rary-panel))
        (should (eq toko-appearance 'auto))
        (should (equal (rary-background) '(:color nil :pattern dots)))
        ;; Use for new boards, then Done.
        (toko-look)
        (rary-panel--set 'appearance 'dark)
        (rary-panel--set 'colors 'emacs)
        (rary-panel--set 'color "Slate")
        (rary-panel--set 'pattern 'cross)
        (should-not (toko-setting "default-look"))
        (rary-panel--press 'default)
        (should (equal (toko-setting "default-look")
                       '(:appearance "emacs" :background #x181b21 :pattern "cross")))
        (should (equal (plist-get (rary-panel) :title) "Board look"))
        (rary-panel-accept)
        (should-not (rary-panel))
        (should (eq toko-appearance 'dark))
        (should (rary-dark-p))
        (should toko--emacs-colors)
        (should (equal (rary-background) '(:color #x181b21 :pattern cross)))
        ;; A new board of the boards panel gets the default look.
        (execute-kbd-macro "b")
        (ert-simulate-keys (kbd "F r e s h RET") (rary-panel--set 'board 'custom)))
      (with-current-buffer (window-buffer)
        (should (equal (toko-board-name toko--board) "Fresh"))
        (should toko--emacs-colors)
        (should (rary-dark-p))
        (should (equal (rary-background) '(:color #x181b21 :pattern cross))))
      ;; A new board of the capture too.
      (with-temp-buffer
        (let ((transient-mark-mode t)
              (toko-capture-board "Ideas"))
          (insert "Captured")
          (push-mark (point-min) t t)
          (toko-capture)))
      (should (equal (toko--select "SELECT appearance, background, pattern FROM boards
                                      WHERE name = 'Ideas'")
                     '(("emacs" #x181b21 "cross")))))))

;; A fake `rary-theme' stands for a light or a dark Emacs
;; theme, as a batch Emacs has no faces with colors.
(defun toko-look-test--emacs-theme (dark)
  "Return a theme vector of `rary-theme' for a DARK or a light Emacs theme."
  (vector (if dark #x101010 #xfafafa) #x202020 #x303030 #x404040 #x505050 #x606060 #x707070
          "Sans 10"))

(ert-deftest toko-look-test-toko-look ()
  "A new board has the Toko look, light on a light Emacs theme, dark on a dark one.
The chip Emacs theme gives the colors of the Emacs theme, and a reload keeps it."
  (toko-test--with-db
    (let ((rary-animate nil))
      (dolist (dark '(nil t))
        (cl-letf (((symbol-function 'rary-theme) (lambda () (toko-look-test--emacs-theme dark))))
          (let ((buf (toko-test--open (if dark "Dark" "Light")))
                (c (alist-get (if dark 'dark 'light) toko-look-colors)))
            (with-current-buffer buf
              (should (eq (rary-appearance) 'auto))
              (should (eq (toko-dark-p) dark))
              (should (equal (funcall rary-theme-function)
                             (vector (plist-get c :paper) (plist-get c :surface) (plist-get c :border)
                                     (plist-get c :ink) (plist-get c :text) (plist-get c :edge)
                                     (plist-get c :accent) "Sans 10")))
              ;; The canvas color is the paper of the Toko app.
              (should (equal (toko-look-color :paper dark) (if dark "#0d0d0f" "#f6f6f7")))
              (should (member (list :background (toko-look-color :paper dark))
                              (alist-get 'default face-remapping-alist)))
              (toko-look)
              (should (eq (toko-ui-test--value 'appearance) 'auto))
              (should (eq (toko-ui-test--value 'colors) 'toko))
              ;; Emacs theme: the colors of `rary-theme', saved as "emacs".
              (rary-panel--set 'colors 'emacs)
              (rary-panel-accept)
              (should (equal (aref (funcall rary-theme-function) 0) (if dark #x101010 #xfafafa)))
              (toko-flush)
              (should (equal (toko--select "SELECT appearance FROM boards WHERE id = ?" (list toko--board))
                             '(("emacs")))))
            (let ((board (buffer-local-value 'toko--board buf))
                  (kill-buffer-query-functions nil))
              (kill-buffer buf)
              (with-current-buffer (toko-board-buffer board)
                (should toko--emacs-colors)
                (should (eq (rary-appearance) 'auto))
                (toko-look)
                (should (eq (toko-ui-test--value 'colors) 'emacs))
                ;; Back to Toko.
                (rary-panel--set 'colors 'toko)
                (rary-panel-accept)
                (should-not toko--emacs-colors)
                (should (equal (aref (funcall rary-theme-function) 0) (plist-get c :paper)))))))))))

(ert-deftest toko-look-test-open-points ()
  "The background menu has Board look; the boards panel has Look..."
  (toko-test--with-db
    (let ((rary-animate nil))
      (with-current-buffer (toko-test--open "Main")
        (let ((menu (rary-context-menu nil 0 0)))
          (should (eq (lookup-key menu [toko-look]) 'toko-look)))
        (toko-boards-panel)
        (should (equal (toko-ui-test--button 'look) "Look..."))
        (rary-panel--press 'look)
        (should (equal (plist-get (rary-panel) :title) "Board look"))))))

(ert-deftest toko-look-test-two-boards-reload ()
  "Two boards keep two backgrounds and one light or dark state after a reload."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (a (toko-test--open "A"))
           (b (toko-test--open "B")))
      (with-current-buffer a
        (rary-set-appearance 'dark)
        (rary-set-background :color #x1f1a1b :pattern 'grid))
      (with-current-buffer b
        (should (rary-dark-p))
        (rary-set-background :pattern 'lines))
      (should (toko-test--wait
               (lambda () (equal (mapcar #'cddr (toko--select "SELECT name, view, appearance, background,
                                                                 pattern FROM boards ORDER BY name"))
                                 '(("auto" #x1f1a1b "grid") ("auto" nil "lines"))))))
      (let ((ids (mapcar (lambda (buf) (buffer-local-value 'toko--board buf)) (list a b))))
        (let ((kill-buffer-query-functions nil))
          (mapc #'kill-buffer (list a b)))
        (toko-close)
        (setq toko-appearance 'auto)
        (with-current-buffer (toko-board-buffer (car ids))
          (should (eq toko-appearance 'dark))
          (should (rary-dark-p))
          (should (equal (rary-background) '(:color #x1f1a1b :pattern grid))))
        (with-current-buffer (toko-board-buffer (cadr ids))
          (should (rary-dark-p))
          (should (equal (rary-background) '(:color nil :pattern lines))))))))

;;; Action bar and More

(ert-deftest toko-look-test-bars-and-more ()
  "The bar and the More rows of a plain card, a card with an image, a linked card,
a card of a thread and an answer; a row runs its action."
  (toko-test--with-db
    (toko-look-test--asset "one.png")
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((rary-animate nil)
                 (img (toko-place-card (toko-card-create :title "Diagram" :body "[[file:assets/one.png]]")))
                 (l1 (toko-place-card (toko-card-create :title "Step 1")))
                 (l2 (toko-place-card (toko-card-create :title "Step 2"))))
            (rary-add-edge l1 l2 :kind 'arrow)
            (should (equal (toko-look-test--keys q) '(edit toko-send toko-copy-text toko-format toko-more)))
            (should (equal (toko-look-test--keys img)
                           '(edit toko-send toko-copy-text toko-copy-image toko-format toko-more)))
            (should (equal (toko-look-test--keys l1)
                           '(edit toko-send toko-copy-text toko-stack-collapse toko-format toko-more)))
            (let* ((a1 (rary-node-id (toko--card-node (toko-test--send q)))))
              ;; A card of a thread shows View thread, an answer Reply.
              (should (equal (toko-look-test--keys q)
                             '(edit toko-send toko-copy-text toko-thread toko-format toko-more)))
              (should (equal (toko-look-test--keys a1)
                             '(edit toko-send toko-copy-text toko-reply toko-format toko-more)))
              ;; The More panel lists all the actions, next to the card.
              (toko-card-more a1)
              (should (equal (plist-get (rary-panel) :anchor) a1))
              (should (equal (toko-look-test--rows)
                             '("Edit" "Send to agent..." "Send later..." "Remind me..." "Copy text" "Copy image" "Copy link"
                               "Duplicate" "Color..." "Tags..." "Format: Org" "History" "View thread" "Reply"
                               "Open in terminal" "Collapse chain" "Archive" "Move to board..." "Remove from board..." "Delete for good...")))
              (rary-panel-cancel))
            (toko-card-more q)
            (should (equal (toko-look-test--rows)
                           '("Edit" "Send to agent..." "Send later..." "Remind me..." "Copy text" "Copy image" "Copy link"
                             "Duplicate" "Color..." "Tags..." "Format: Markdown" "History" "View thread"
                             "Collapse chain" "Archive" "Move to board..." "Remove from board..." "Delete for good...")))
            (let ((rows (plist-get (car (plist-get (car (plist-get (rary-panel) :sections)) :items))
                                   :rows)))
              (should (equal (plist-get (nth 4 rows) :badge) "w"))
              ;; Each row has an icon file; Format has the icon of the format it gives.
              (should (cl-every (lambda (r) (file-exists-p (plist-get r :icon))) rows))
              (should (equal (file-name-base (plist-get (nth 10 rows) :icon)) "format-md"))
              ;; No image: Copy image is there, but disabled.
              (should (plist-get (nth 5 rows) :disabled)))
            ;; A click on a row runs it and closes the panel.
            (toko-look-test--click 'toko-copy-text)
            (should-not (rary-panel))
            (should (equal (car kill-ring) "Refactor the parser\n\nSplit it."))
            ;; A key that moves in the list does not run; RET does.
            (toko-card-more l2)
            (should (equal (toko-look-test--rows)
                           '("Edit" "Send to agent..." "Send later..." "Remind me..." "Copy text" "Copy image" "Copy link"
                             "Duplicate" "Color..." "Tags..." "Format: Markdown" "History" "Collapse chain" "Archive"
                             "Move to board..." "Remove from board..." "Delete for good...")))
            (cl-letf (((symbol-function 'toko-read-tags) (lambda (_) '("todo"))))
              (let ((last-input-event ?j))
                (rary-panel--set 'pick 'toko-tags))
              (should (rary-panel))
              (should (equal (plist-get (toko-card (toko--node-card (rary-node l2))) :tags) ""))
              (rary-panel-accept))
            (should (equal (plist-get (toko-card (toko--node-card (rary-node l2))) :tags) ":todo:"))
            ;; Archive: the card leaves the board; undo brings it back.
            (let ((card (toko--node-card (rary-node l2))))
              (toko-card-more l2)
              (toko-look-test--click 'toko-archive)
              (should-not (rary-node l2))
              (should (plist-get (toko-card card) :archived))
              (rary-undo)
              (should (rary-node l2))
              (should-not (plist-get (toko-card card) :archived)))))))))

;;; Copy text and Copy image

(ert-deftest toko-look-test-copy-text ()
  "Copy text puts the title, an empty line and the body in the kill ring and the clipboard."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (with-current-buffer buf
        (let* ((cut nil)
               (interprogram-cut-function (lambda (text) (setq cut text))))
          (should (eq (lookup-key toko-board-mode-map "w") #'toko-copy-text))
          (rary-select (list q))
          (execute-kbd-macro "w")
          (should (equal (car kill-ring) "Refactor the parser\n\nSplit it."))
          (should (equal cut "Refactor the parser\n\nSplit it."))
          (should (equal (toko-look-test--toast) "Copied the text of \"Refactor the parser\""))
          ;; The button of the bar.
          (rary-update-node q :text "")
          (funcall (plist-get (cl-find 'toko-copy-text (rary-actions--buttons (rary-node q))
                                       :key (lambda (b) (plist-get b :key)))
                              :run)
                   q)
          (should (equal cut "Refactor the parser")))))))

(ert-deftest toko-look-test-copy-image ()
  "Copy image: one image, several images (a panel), no image, an image node."
  (toko-test--with-db
    (let* ((one (toko-look-test--asset "one.png"))
           (two (toko-look-test--asset "two.png"))
           (bytes (toko--file-bytes toko-look-test--png)))
      (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
        (with-current-buffer buf
          (let* ((rary-animate nil)
                 (single (toko-place-card (toko-card-create :title "One" :body "See [[file:assets/one.png]]")))
                 (double (toko-place-card (toko-card-create :title "Two" :format 'markdown
                                                            :body "![a](assets/one.png)\n![b](assets/two.png)\n![c](assets/gone.png)"))))
            (should (equal (toko-card-images (rary-node double)) (list one two)))
            (toko-look-test--with-clipboard
              ;; One image: it goes at once, as PNG data.
              (rary-select (list single))
              (execute-kbd-macro "W")
              (should (equal (substring-no-properties clip) one))
              (should (equal (toko-look-test--png-of clip) bytes))
              (should (string-prefix-p "\211PNG" (toko-look-test--png-of clip)))
              (should (equal (toko-look-test--toast) "Copied the image one.png"))
              ;; A text has no image data.
              (should-not (toko--image-target-p 'CLIPBOARD 'image/png "text"))
              (should-not (toko--image-convert 'CLIPBOARD 'image/png "text"))
              ;; Several images: a panel lists them, the click copies one.
              (setq clip nil)
              (toko-copy-image (rary-node double))
              (should (equal (plist-get (rary-panel) :title) "Copy image"))
              (should (equal (plist-get (rary-panel) :anchor) double))
              (should (equal (toko-look-test--rows) '("one.png" "two.png")))
              (should-not clip)
              (toko-look-test--click two)
              (should (equal (substring-no-properties clip) two))
              (should (equal (toko-look-test--png-of clip) bytes))
              ;; No image: no button, and the command says so.
              (should-not (memq 'toko-copy-image (toko-look-test--keys q)))
              (should (equal (cadr (should-error (toko-copy-image (rary-node q)) :type 'user-error))
                             "This card has no image"))
              ;; An image node.
              (setq clip nil)
              (let ((node (rary-insert-image one 0 0)))
                (should (equal (toko-look-test--keys node)
                               '(view toko-copy-image copy replace delete)))
                (toko-copy-image (rary-node node))
                (should (equal (toko-look-test--png-of clip) bytes))))))))))

(ert-deftest toko-look-test-copy-without-display ()
  "Without X or pgtk, xclip takes the image on its standard input."
  (toko-test--with-db
    (let ((one (toko-look-test--asset "one.png"))
          (calls nil))
      (cl-letf (((symbol-function 'executable-find) (lambda (p) (and (equal p "xclip") "/usr/bin/xclip")))
                ((symbol-function 'call-process)
                 (lambda (program infile dest _display &rest args)
                   (push (list program infile dest args) calls))))
        (let ((window-system nil)
              (process-environment (append '("WAYLAND_DISPLAY" "DISPLAY=:99") process-environment)))
          (toko--copy-image-file one)))
      (should (equal calls `(("xclip" ,one 0 ("-selection" "clipboard" "-t" "image/png"))))))))

;;; Paste an image

(defun toko-look-test--pasted (text)
  "Return the file of the last pasted image link in TEXT, in `toko-directory'."
  (should (string-match "\\[\\[file:\\(assets/[^]]+\\.png\\)\\]\\]\n\\'" text))
  (expand-file-name (match-string 1 text) toko-directory))

(ert-deftest toko-look-test-paste-image ()
  "C-y: the clipboard image goes in the one selected card, else in a new card.
Without an image, the copied nodes come as before.  The card menu and
the background menu paste the image too."
  (toko-test--with-db
    (let ((bytes (toko--file-bytes toko-look-test--png))
          (clip nil))
      (cl-letf (((symbol-function 'rary-image--clipboard) (lambda () clip)))
        (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
          (with-current-buffer buf
            (let ((rary-animate nil)
                  (h (rary-node-h (rary-node q))))
              (should (eq (key-binding (kbd "C-y")) #'toko-yank))
              ;; One card selected: the link goes at the end of its text.
              (setq clip (cons 'png bytes))
              (rary-select (list q))
              (toko-yank)
              (let ((file (toko-look-test--pasted (rary-node-text (rary-node q)))))
                (should (string-prefix-p "Split it.\n[[file:assets/pasted-" (rary-node-text (rary-node q))))
                (should (equal (toko--file-bytes file) bytes))
                (should (> (rary-node-h (rary-node q)) h))
                (should (equal (toko-look-test--toast) "Image added to \"Refactor the parser\""))
                ;; One undo step.
                (rary-undo)
                (should (equal (rary-node-text (rary-node q)) "Split it."))
                (should (= (rary-node-h (rary-node q)) h)))
              ;; No card selected: a new card at the center of the view.
              (setq clip (list 'files toko-look-test--png))
              (rary-select nil)
              (let* ((n (length (rary-nodes)))
                     (id (toko-yank))
                     (node (rary-node id))
                     (c (rary-pixel-to-world 500 400)))
                (should (= (length (rary-nodes)) (1+ n)))
                (should (equal (rary-selected-nodes) (list id)))
                (should (equal (rary-node-title node) "Pasted image"))
                (should (equal (rary-node-text node) "[[file:assets/board.png]]\n"))
                (should (file-exists-p (expand-file-name "assets/board.png" toko-directory)))
                (should (< (abs (- (+ (rary-node-x node) (/ (rary-node-w node) 2.0)) (car c))) 1))
                (should (< (abs (- (+ (rary-node-y node) (/ (rary-node-h node) 2.0)) (cdr c))) 1))
                (toko-flush)
                (should (equal (plist-get (toko-card (toko--node-card node)) :title) "Pasted image"))
                (rary-undo)
                (should-not (rary-node id)))
              ;; An image node selected: a new card too, not a link in the node.
              (let ((img (rary-insert-image toko-look-test--png 0 0)))
                (rary-select (list img))
                (should (equal (rary-node-title (rary-node (toko-yank))) "Pasted image")))
              ;; The card menu has the item only with an image on the clipboard.
              (should (lookup-key (rary-context-menu (list 'node q) 0 0) [toko-paste-image]))
              (call-interactively (lookup-key (rary-context-menu (list 'node q) 0 0) [toko-paste-image]))
              (should (file-exists-p (toko-look-test--pasted (rary-node-text (rary-node q)))))
              ;; Paste here on the background: a new card at the click.
              (rary-select nil)
              (let ((n (length (rary-nodes))))
                (call-interactively (lookup-key (rary-context-menu nil 300 200) [paste]))
                (should (= (length (rary-nodes)) (1+ n)))
                (let ((node (rary-node (car (rary-selected-nodes)))))
                  (should (equal (rary-node-title node) "Pasted image"))
                  (should (= (+ (rary-node-x node) (/ (rary-node-w node) 2.0)) 300))))
              ;; No image: no menu item, and C-y pastes the copied nodes.
              (setq clip nil)
              (should-not (lookup-key (rary-context-menu (list 'node q) 0 0) [toko-paste-image]))
              (should (equal (cadr (should-error (toko-paste-image q) :type 'user-error))
                             "The clipboard has no image"))
              (rary-select (list q))
              (rary-copy)
              (let ((ids (toko-yank)))
                (should (equal (rary-node-title (rary-node (car ids))) "Refactor the parser"))))))))))

(provide 'toko-look-test)
;;; toko-look-test.el ends here
