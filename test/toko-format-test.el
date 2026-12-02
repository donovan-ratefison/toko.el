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
                  (should (equal (buffer-string) "New Text"))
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
            (rary-text-edit-abort)))))))

(ert-deftest toko-format-test-new-card-title ()
  "The first line of the text of a new card becomes its title at the save.
The Org or Markdown heading mark goes.  A card with an other title
keeps it.  The title and the text are one undo step and one version."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (rary-text-edit-display 'bottom-window)
           (buf (toko-test--open "A")))
      (switch-to-buffer buf)
      (delete-other-windows)
      (cl-flet ((new (text &optional title)
                  ;; `n', then TEXT in the editor and C-c C-c.  TITLE renames the card first.
                  (set-buffer buf)
                  (execute-kbd-macro "n")
                  ;; The editor has the focus: it is the current buffer now.
                  (set-buffer buf)
                  (let ((id (car (rary-selected-nodes))))
                    (when title
                      (rary-update-node id :title title))
                    (with-current-buffer (rary-text--editor buf id)
                      (insert text)
                      (rary-text-edit-ctrl-c-ctrl-c))
                    (set-buffer buf)
                    (rary-node id))))
        (let ((n (new "  Plan the CSV export  ")))
          (should (equal (rary-node-title n) "Plan the CSV export"))
          (should (equal (rary-node-text n) "")))
        (let* ((n (new "\nLine one\nLine two\nLine three"))
               (card (toko--node-card n)))
          (should (equal (rary-node-title n) "Line one"))
          (should (equal (rary-node-text n) "Line two\nLine three"))
          (toko-flush)
          (should (equal (plist-get (toko-card card) :title) "Line one"))
          (should (= (length (toko-card-history card)) 1))
          ;; One undo step gives back the empty new card.
          (rary-undo)
          (should (equal (rary-node-title n) toko--new-title))
          (should-not (rary-node-text n)))
        (should (equal (rary-node-title (new "* Org title\nBody")) "Org title"))
        (let ((toko-default-format 'markdown))
          (should (equal (rary-node-title (new "# Markdown title\nBody")) "Markdown title")))
        (let ((n (new "First line\nBody" "Mine")))
          (should (equal (rary-node-title n) "Mine"))
          (should (equal (rary-node-text n) "First line\nBody")))))))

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
                         '("Edit" "Send to agent..." "Send" "Tags..." "Color" "Format" "Copy"
                           "Arrange" "Archive" "More")))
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
                         '("New card here" "Paste here" "Add" "Library..." "Command palette..." "Tags..."
                           "Board look..." "Tidy board" "View" "Agents" "More")))
          (should (lookup-key menu [toko-menu-agents toko-runs]))
          (should-not (cl-set-difference (toko-format-test--items raw)
                                         (toko-format-test--items menu))))))))

(provide 'toko-format-test)
;;; toko-format-test.el ends here
