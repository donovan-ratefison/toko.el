;;; toko-format-test.el --- Tests of the card format and the menus of toko  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The format of a card (Org or Markdown): the change, its undo, the
;; database, a second board, the action bar, the editor and the format
;; of new cards in the look panel.  The layout of the context menus.

;;; Code:

(require 'ert)
(require 'toko-test)
(require 'toko-ui-test)

(defun toko-format-test--db-format (card)
  "Return the format of CARD in the database, a string."
  (caar (toko--select "SELECT format FROM cards WHERE id = ?" (list card))))

(defun toko-format-test--header ()
  "Return the text of the toko part of the header line of this editor.
`format-mode-line' gives an empty string in batch mode."
  (eval (nth 1 (car header-line-format)) t))

(defun toko-format-test--items (menu)
  "Return the keys of all items of MENU and of its submenus, without separators."
  (let (keys)
    (map-keymap (lambda (key b)
                  (when (and (eq (car-safe b) 'menu-item) (not (toko--menu-sep-p b)))
                    (if (and (keymapp (nth 2 b)) (string-prefix-p "toko-menu-" (symbol-name key)))
                        (setq keys (append (toko-format-test--items (nth 2 b)) keys))
                      (push key keys))))
                menu)
    keys))

(defun toko-format-test--top (menu)
  "Return the labels of the top level rows of MENU, without separators."
  (let (rows)
    (map-keymap (lambda (_key b)
                  (when (and (eq (car-safe b) 'menu-item) (not (toko--menu-sep-p b)))
                    (push (nth 1 b) rows)))
                menu)
    (nreverse rows)))

(ert-deftest toko-format-test-mode ()
  "Org gives `org-mode'.  Markdown never fails: without the package
`markdown-mode' and without tree-sitter, it gives `text-mode'."
  (with-temp-buffer
    (toko-format-mode 'org)
    (should (derived-mode-p 'org-mode)))
  (cl-letf (((symbol-function 'markdown-mode) nil)
            ((symbol-function 'treesit-ready-p) #'ignore))
    (with-temp-buffer
      (toko-format-mode 'markdown)
      (should (eq major-mode 'text-mode)))))

(ert-deftest toko-format-test-change ()
  "A format change: the node, one undo step, the database, a second board."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (card (toko-card-create :title "Plan" :body "* Step\n=code="))
           (a (toko-test--open "A"))
           (b (toko-test--open "B"))
           (na (with-current-buffer a (toko-place-card card)))
           (nb (with-current-buffer b (toko-place-card card))))
      (with-current-buffer a
        (rary-select (list na))
        (should (eq (lookup-key toko-board-mode-map "F") #'toko-set-format))
        (call-interactively #'toko-set-format)
        (should (eq (rary-node-format (rary-node na)) 'markdown))
        ;; The text does not change.
        (should (equal (rary-node-text (rary-node na)) "* Step\n=code="))
        (should (equal (toko-format-test--db-format card) "markdown"))
        (should (equal (plist-get (toko-card card) :body) "* Step\n=code="))
        (with-current-buffer b
          (should (eq (rary-node-format (rary-node nb)) 'markdown)))
        ;; One undo step gives the format back, on both boards.
        (rary-undo)
        (should (eq (rary-node-format (rary-node na)) 'org))
        (toko-flush)
        (should (equal (toko-format-test--db-format card) "org"))
        (with-current-buffer b
          (should (eq (rary-node-format (rary-node nb)) 'org)))
        ;; The Format submenu: the current format is marked, the other one
        ;; sets it.
        (let* ((sub (lookup-key (rary-context-menu (list 'node na) 0 0) [toko-format]))
               (org (assq 'org (cdr sub)))
               (md (assq 'markdown (cdr sub))))
          (should (equal (nth 2 org) "Org"))
          (should (equal (plist-get (nthcdr 4 org) :button) '(:radio . t)))
          (should (equal (plist-get (nthcdr 4 md) :button) '(:radio . nil)))
          (funcall (nth 3 md))
          (should (eq (rary-node-format (rary-node na)) 'markdown))
          (should (equal (toko-format-test--db-format card) "markdown")))))))

(ert-deftest toko-format-test-bar-and-editor ()
  "The format button of the action bar, and the format button of the editor."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (buf (toko-test--open "A"))
           (card (toko-card-create :title "Note" :body "Text")))
      (with-current-buffer buf
        (let* ((id (toko-place-card card))
               (button (cl-find 'toko-format (rary-actions--buttons (rary-node id))
                                :key (lambda (b) (plist-get b :key)))))
          (should (string-suffix-p "format-org.svg" (plist-get button :icon)))
          (should (equal (plist-get button :tip) "Format: Org. Click for Markdown (F)"))
          (funcall (plist-get button :run) id)
          (should (eq (rary-node-format (rary-node id)) 'markdown))
          (should (string-suffix-p "format-md.svg"
                                   (plist-get (cl-find 'toko-format (rary-actions--buttons (rary-node id))
                                                       :key (lambda (b) (plist-get b :key)))
                                              :icon)))
          ;; The editor shows the format in its header line; its button
          ;; and its key change it.
          (let ((editor (rary-text-edit id 'bottom-window)))
            (unwind-protect
                (with-current-buffer editor
                  (should toko-card-edit-mode)
                  (should (string-match-p "Markdown" (toko-format-test--header)))
                  (should (eq (keymap-lookup toko-card-edit-mode-map "C-c C-x F") #'toko-edit-toggle-format))
                  (insert "New ")
                  (toko-edit-toggle-format)
                  (should (derived-mode-p 'org-mode))
                  ;; The major mode change keeps the editor, its text and its header.
                  (should toko-card-edit-mode)
                  (should (buffer-modified-p))
                  ;; The first line is the title of the card.
                  (should (equal (buffer-string) "Note\nNew Text"))
                  (should (string-match-p "Org" (toko-format-test--header)))
                  (should (eq (with-current-buffer buf (rary-node-format (rary-node id))) 'org))
                  (should (equal (toko-format-test--db-format card) "org"))
                  ;; A major mode change by hand keeps the format in the header, once.
                  (text-mode)
                  (should toko-card-edit-mode)
                  (should (string-match-p "Org" (toko-format-test--header)))
                  ;; The toko part, then the header of rary.
                  (should (= (length header-line-format) 2)))
              (let ((kill-buffer-query-functions nil))
                (kill-buffer editor)))))))))

(ert-deftest toko-format-test-bar-limit ()
  "A card with an image, a chain and its format has 6 buttons: Copy image goes."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (buf (toko-test--open "A")))
      (with-current-buffer buf
        (let ((a (toko-place-card (toko-card-create :title "A" :body "[[file:assets/x.png]]")))
              (b (toko-place-card (toko-card-create :title "B"))))
          (rary-add-edge a b :kind 'arrow)
          (cl-letf (((symbol-function 'toko-card-images) (lambda (_node) '("x.png"))))
            (should (equal (mapcar (lambda (b) (plist-get b :key)) (rary-actions--buttons (rary-node a)))
                           '(edit toko-send toko-copy-text toko-stack-collapse toko-format toko-more)))))))))

(ert-deftest toko-format-test-new-cards ()
  "The look panel shows and sets the format of new cards, Esc restores it,
and the database keeps it."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (toko-default-format 'org)
           (buf (toko-test--open "A")))
      (with-current-buffer buf
        (toko-look)
        (should (equal (toko-ui-test--labels 'format) '("Org" "Markdown")))
        (rary-panel--set 'format 'markdown)
        (should (eq toko-default-format 'markdown))
        (should (equal (toko-setting "default-format") "markdown"))
        (should (eq (rary-node-format (rary-node (toko--new-node 0 0))) 'markdown))
        (rary-panel-cancel)
        (should (eq toko-default-format 'org))
        (toko-look)
        (rary-panel--set 'format 'markdown)
        (rary-panel-accept))
      ;; The database keeps the choice: a new open reads it.
      (setq toko-default-format 'org)
      (toko-close)
      (toko-db)
      (should (eq toko-default-format 'markdown)))))

(ert-deftest toko-format-test-new-card-editor ()
  "`n' opens the editor of the new card.  A card of code opens no editor."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (rary-text-edit-display 'bottom-window)
           (buf (toko-test--open "A")))
      (switch-to-buffer buf)
      (delete-other-windows)
      (with-current-buffer buf
        ;; Code: `rary-new-node' out of a command, a card of the database.
        (rary-new-node 0 0)
        (toko-place-card (toko-card-create :title "Code"))
        (should-not toko--new-card)
        (should-not (memq #'toko--edit-new-card post-command-hook))
        (should (= (length (window-list)) 1))
        (execute-kbd-macro "n")
        ;; The editor has the focus: it is the current buffer now.
        (let* ((id (with-current-buffer buf (car (rary-selected-nodes))))
               (editor (rary-text--editor buf id)))
          (should (equal (with-current-buffer buf (rary-node-title (rary-node id))) toko--new-title))
          (should editor)
          (should (eq (window-buffer (selected-window)) editor))
          (should-not (memq #'toko--edit-new-card post-command-hook))
          (with-current-buffer editor
            ;; An empty first line with the placeholder "Title".
            (should (equal (buffer-string) ""))
            (should (equal (overlay-get toko--editor-title-overlay 'before-string) "Title"))
            (rary-text-edit-abort)))))))

(ert-deftest toko-format-test-new-card-title ()
  "The first line of the editor of a new card is its title at the save.
The Org or Markdown heading mark goes, and the empty line after the
title.  An empty first line keeps the title `toko--new-title'.  The title
and the text are one undo step."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (rary-text-edit-display 'bottom-window)
           (buf (toko-test--open "A")))
      (switch-to-buffer buf)
      (delete-other-windows)
      (cl-flet ((new (text)
                  ;; `n', then TEXT in the editor and C-c C-c.
                  (set-buffer buf)
                  (execute-kbd-macro "n")
                  ;; The editor has the focus: it is the current buffer now.
                  (set-buffer buf)
                  (let ((id (car (rary-selected-nodes))))
                    (with-current-buffer (rary-text--editor buf id)
                      (insert text)
                      (rary-text-edit-ctrl-c-ctrl-c))
                    (set-buffer buf)
                    (rary-node id))))
        (let ((n (new "  Plan the CSV export  ")))
          (should (equal (rary-node-title n) "Plan the CSV export"))
          (should (equal (rary-node-text n) "")))
        (let* ((n (new "Line one\nLine two\nLine three"))
               (card (toko--node-card n)))
          (should (equal (rary-node-title n) "Line one"))
          (should (equal (rary-node-text n) "Line two\nLine three"))
          (toko-flush)
          (should (equal (plist-get (toko-card card) :title) "Line one"))
          ;; One undo step gives back the empty new card.
          (rary-undo)
          (should (equal (rary-node-title n) toko--new-title))
          (should-not (rary-node-text n)))
        (let ((n (new "* Org title\n\nBody")))
          (should (equal (rary-node-title n) "Org title"))
          (should (equal (rary-node-text n) "Body")))
        (let ((toko-default-format 'markdown))
          (should (equal (rary-node-title (new "# Markdown title\nBody")) "Markdown title")))
        (let ((n (new "\nOnly a text")))
          (should (equal (rary-node-title n) toko--new-title))
          (should (equal (rary-node-text n) "Only a text")))))))

(defun toko-format-test--edit (buf id fn)
  "Open the editor of node ID of BUF, call FN in it, then close it.
FN saves or cancels the editor.  Return the node."
  (let ((editor (with-current-buffer buf (rary-text-edit id))))
    (with-current-buffer editor
      (funcall fn))
    (when (buffer-live-p editor)
      (let ((kill-buffer-query-functions nil))
        (kill-buffer editor)))
    (with-current-buffer buf
      (rary-node id))))

(ert-deftest toko-format-test-editor-title ()
  "The editor of a card shows its title on the first line, then its text.
A save without a change changes nothing.  A change of the title or of
the text changes only that part; only a new text makes a version.  An
empty first line keeps the title.  \\`C-x C-s' keeps the first line."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (rary-text-edit-display 'bottom-window)
           (buf (toko-test--open "A"))
           (card (toko-card-create :title "Plan" :body "Step one\nStep two"))
           (id (with-current-buffer buf (toko-place-card card))))
      (switch-to-buffer buf)
      (delete-other-windows)
      (cl-flet ((row () (with-current-buffer buf (toko-flush)) (toko-card card))
                (versions () (with-current-buffer buf (toko-flush)) (length (toko-card-history card))))
        ;; The open: the title, then the text; point at the text.
        (toko-format-test--edit buf id
                                (lambda ()
                                  (should (equal (buffer-string) "Plan\nStep one\nStep two"))
                                  (should (looking-at-p "Step one"))
                                  (should-not (buffer-modified-p))
                                  (should (eq (overlay-get toko--editor-title-overlay 'face) 'bold))
                                  (should (= (overlay-end toko--editor-title-overlay) 5))
                                  (rary-text-edit-abort)))
        ;; A save without a change: the same card, no version.
        (let ((before (row)))
          (toko-format-test--edit buf id #'rary-text-edit-ctrl-c-ctrl-c)
          (should (equal (row) before))
          (should (= (versions) 0)))
        ;; The title only: no version.
        (let ((n (toko-format-test--edit buf id
                                         (lambda ()
                                           (goto-char (point-min))
                                           (insert "New ")
                                           (rary-text-edit-ctrl-c-ctrl-c)))))
          (should (equal (rary-node-title n) "New Plan"))
          (should (equal (rary-node-text n) "Step one\nStep two"))
          (should (equal (plist-get (row) :title) "New Plan"))
          (should (= (versions) 0)))
        ;; The text only: one version, the same title.
        (let ((n (toko-format-test--edit buf id
                                         (lambda ()
                                           (goto-char (point-max))
                                           (insert "\nStep three")
                                           (rary-text-edit-ctrl-c-ctrl-c)))))
          (should (equal (rary-node-title n) "New Plan"))
          (should (equal (rary-node-text n) "Step one\nStep two\nStep three"))
          (should (= (versions) 1))
          (should (equal (caar (toko-card-history card)) "Step one\nStep two")))
        ;; An empty first line keeps the title.
        (let ((n (toko-format-test--edit buf id
                                         (lambda ()
                                           (goto-char (point-min))
                                           (delete-region (point) (line-end-position))
                                           (rary-text-edit-ctrl-c-ctrl-c)))))
          (should (equal (rary-node-title n) "New Plan"))
          (should (equal (rary-node-text n) "Step one\nStep two\nStep three")))
        ;; C-x C-s saves and keeps the first line; the header line gets the title.
        (toko-format-test--edit buf id
                                (lambda ()
                                  (goto-char (point-min))
                                  (delete-region (point) (line-end-position))
                                  (insert "Final plan")
                                  (rary-text-edit-save)
                                  (should (equal (buffer-string) "Final plan\nStep one\nStep two\nStep three"))
                                  (should-not (buffer-modified-p))
                                  (should (equal rary-text--edit-title "Final plan"))
                                  (should (equal (with-current-buffer buf (rary-node-title (rary-node id)))
                                                 "Final plan"))
                                  (rary-text-edit-abort)))
        (should (equal (plist-get (row) :title) "Final plan"))
        (should (= (versions) 1))
        ;; A text that starts with an empty line stays the same.
        (with-current-buffer buf
          (rary-update-node id :text "\nAfter an empty line"))
        (let ((before (row)))
          (toko-format-test--edit buf id #'rary-text-edit-ctrl-c-ctrl-c)
          (should (equal (row) before))
          (should (equal (rary-node-text (with-current-buffer buf (rary-node id))) "\nAfter an empty line")))))))

(ert-deftest toko-format-test-editor-look ()
  "The editor of an Org card aligns its tables and has the look of a card.
The alignment is not a change: Cancel does not ask.  The text is sans,
the tables keep a fixed pitch and the headings use the ink face."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (rary-text-edit-display 'bottom-window)
           (buf (toko-test--open "A"))
           (body "* Plan\n\n| a | bb |\n|---|---|\n| ccc | d |\n")
           (card (toko-card-create :title "Look" :body body :format 'org))
           (id (with-current-buffer buf (toko-place-card card))))
      (switch-to-buffer buf)
      (delete-other-windows)
      (toko-format-test--edit
       buf id
       (lambda ()
         (should (derived-mode-p 'org-mode))
         (should (string-search "| a   | bb |\n|-----+----|\n| ccc | d  |\n" (buffer-string)))
         (should-not (buffer-modified-p))
         (should (memq 'variable-pitch (assq 'default face-remapping-alist)))
         (should (memq 'fixed-pitch (assq 'org-table face-remapping-alist)))
         (should (memq 'toko-editor-heading (cadr (assq 'org-level-1 face-remapping-alist))))
         ;; Cancel closes the editor without a question.
         (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) (error "Asked"))))
           (rary-text-edit-abort t))))
      (with-current-buffer buf
        (should (equal (rary-node-text (rary-node id)) body))))))

(ert-deftest toko-format-test-align-room ()
  "A table that gets wider than the room keeps its text."
  (with-temp-buffer
    (org-mode)
    (insert "| a | bb |\n|---|---|\n")
    (set-buffer-modified-p nil)
    (should (= (toko--align-tables 1) 1))
    (should (equal (buffer-string) "| a | bb |\n|---|---|\n"))
    (should (toko--align-tables nil))
    (should (equal (buffer-string) "| a | bb |\n|---+----|\n"))
    (should-not (buffer-modified-p))))

(ert-deftest toko-format-test-edit-place ()
  "The database keeps the place of the editors that the user chose."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (rary-text-edit-display 'side-window)
           (buf (toko-test--open "A")))
      (switch-to-buffer buf)
      (delete-other-windows)
      (let ((editor (with-current-buffer buf
                      (rary-text-edit (toko-place-card (toko-card-create :title "One"))))))
        (with-current-buffer editor
          (rary-text-edit-to-bottom)
          (rary-text-edit-abort)))
      (should (eq rary-text--edit-place 'bottom-window))
      (should (equal (toko-setting "edit-place") "bottom-window"))
      ;; A new open of the database gives the place back.
      (setq rary-text--edit-place nil)
      (toko-close)
      (toko-db)
      (should (eq rary-text--edit-place 'bottom-window))
      ;; A value that is not a place gives the default of rary.
      (toko-set-setting "edit-place" "nowhere")
      (toko-close)
      (toko-db)
      (should-not rary-text--edit-place))))

(ert-deftest toko-format-test-menus ()
  "The card and background menus have about 10 rows, in groups; all items stay."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (buf (toko-test--open "A")))
      (with-current-buffer buf
        (let* ((id (toko-place-card (toko-card-create :title "Plan")))
               (hit (list 'node id 'body))
               (raw (cl-letf (((symbol-function 'toko--menu-tidy) (lambda (m &rest _) m)))
                      (rary-context-menu hit 0 0)))
               (menu (rary-context-menu hit 0 0)))
          (should (equal (toko-format-test--top menu)
                         '("Edit" "Send to agent..." "Send" "Remind me..." "Tags..." "Color" "Format" "Copy"
                           "Arrange" "Archive" "Move to board..." "More")))
          (should (lookup-key menu [toko-menu-send toko-send-later]))
          (should (lookup-key menu [toko-menu-copy toko-copy-text]))
          (should (equal (nth 2 (assq 'copy (cdr (lookup-key menu [toko-menu-copy])))) "Copy card"))
          (should (lookup-key menu [toko-menu-more delete]))
          ;; Every item of the long menu is in the new menu.
          (should-not (cl-set-difference (toko-format-test--items raw) (toko-format-test--items menu)))
          ;; No separator at the start, at the end or after a separator.
          (let ((seps (mapcar (lambda (kb) (toko--menu-sep-p (cdr kb)))
                              (cl-remove-if-not #'consp (cdr menu)))))
            (should-not (car seps))
            (should-not (car (last seps)))
            (should-not (cl-loop for (x y) on seps thereis (and x y)))))
        (let* ((raw (cl-letf (((symbol-function 'toko--menu-tidy) (lambda (m &rest _) m)))
                      (rary-context-menu nil 0 0)))
               (menu (rary-context-menu nil 0 0)))
          (should (equal (toko-format-test--top menu)
                         '("New card here" "Paste here" "Go to latest card" "Add" "Library..." "Command palette..." "Tag list..." "Search the board..."
                           "Board as text" "Board look..." "Tidy board" "View" "Agents" "More")))
          (should (lookup-key menu [toko-menu-agents toko-runs]))
          (should-not (cl-set-difference (toko-format-test--items raw)
                                         (toko-format-test--items menu))))))))

(provide 'toko-format-test)
;;; toko-format-test.el ends here
