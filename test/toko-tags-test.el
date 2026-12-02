;;; toko-tags-test.el --- Tests of the tag styles of toko  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.

;;; Code:

(require 'ert)
(require 'toko-test)
(require 'toko-tags)
(require 'toko-import)

(defconst toko-tags-test--export
  (expand-file-name "fixtures/toko-export-all.json"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "The fixture of an export of all data.")

(defun toko-tags-test--tag (name position color style)
  "Make the tag NAME at POSITION with COLOR and STYLE."
  (toko--tag-ensure (list name))
  (toko--exec "UPDATE tags SET position = ? WHERE name = ?" (list position name))
  (toko-tag-set name :color color :style style))

(defun toko-tags-test--preset (name)
  "Return a copy of the style of the preset NAME."
  (copy-sequence (nth 2 (assoc name toko-tag-presets))))

(defun toko-tags-test--node-style (buf card)
  "Return the style of the node of CARD on the board BUF."
  (with-current-buffer buf
    (rary-node-style (toko--card-node card))))

(ert-deftest toko-tags-test-resolve ()
  "The rule of Toko: the lower position wins a slot, a faded card has no halo."
  (toko-test--with-db
    (should-not (toko-tag-style-resolve nil))
    (toko-tags-test--tag "plain" 0 "blue" nil)
    (should-not (toko-tag-style-resolve '("plain")))
    (toko-tags-test--tag "urgent" 1 "rose" (toko-tags-test--preset "urgent"))
    (should (equal (toko-tag-style-resolve '("urgent" "plain"))
                   '(:outline rail :halo t :mark sticker :icon exclamation :color "#e11d48")))
    (should (equal (plist-get (toko-tag-style-resolve '("urgent") t) :color) "#fb7185"))
    ;; Two tags on one slot: the lower position wins; the other slots stay per tag.
    (toko-tags-test--tag "low" 5 "blue" '(:silhouette ticket :surface grid))
    (toko-tags-test--tag "high" 2 "violet" '(:silhouette bubble-left))
    (should (equal (toko-tag-style-resolve '("low" "high"))
                   '(:silhouette bubble-left :surface grid :color "#7c3aed")))
    ;; Same position: name order.
    (toko-tags-test--tag "b" 0 "blue" '(:silhouette ticket))
    (toko-tags-test--tag "a" 0 "rose" '(:silhouette note))
    (should (eq (plist-get (toko-tag-style-resolve '("b" "a")) :silhouette) 'note))
    ;; A faded card has no halo.
    (toko-tags-test--tag "done" 6 "emerald" '(:presence faded))
    (let ((style (toko-tag-style-resolve '("urgent" "done"))))
      (should (eq (plist-get style :presence) 'faded))
      (should-not (plist-member style :halo)))
    ;; A tab shows its tag name; a style without a color has no :color.
    (toko-tags-test--tag "ref" 7 nil (toko-tags-test--preset "ref"))
    (should (equal (toko-tag-style-resolve '("ref"))
                   '(:silhouette tab :outline double :label "ref")))))

(ert-deftest toko-tags-test-card-style ()
  "A card with the tags todo and urgent gets the style of both."
  (toko-test--with-db
    (toko-tags-test--tag "todo" 0 "teal" (toko-tags-test--preset "todo"))
    (toko-tags-test--tag "urgent" 1 "rose" (toko-tags-test--preset "urgent"))
    (let* ((card (toko-card-create :title "Fix" :tags '("urgent" "todo")))
           (buf (toko-test--open "B")))
      (with-current-buffer buf (toko-place-card card))
      (should (equal (toko-tags-test--node-style buf card)
                     '(:silhouette ticket :outline rail :halo t :mark sticker :icon exclamation
                                   :color "#0d9488")))
      ;; A tag change gives the new style.
      (with-current-buffer buf
        (toko-set-tags (toko--card-node card) '("todo")))
      (should (equal (toko-tags-test--node-style buf card) '(:silhouette ticket :color "#0d9488")))
      ;; A reload gives the same style.
      (kill-buffer buf)
      (let ((buf (toko-board-buffer (caar (toko-boards)))))
        (should (equal (toko-tags-test--node-style buf card) '(:silhouette ticket :color "#0d9488")))))))

(defun toko-tags-test--click (key value)
  "Set the item KEY of the panel to VALUE as a mouse click does."
  (let ((last-input-event '(mouse-1 (nil))))
    (rary-panel--set key value)))

(defun toko-tags-test--rows (key)
  "Return the rows or the options of the panel item KEY."
  (rary-panel--choices (rary-panel--item key)))

(defun toko-tags-test--items ()
  "Return the items of all sections of the panel that shows."
  (mapcan (lambda (sec) (copy-sequence (plist-get sec :items))) (plist-get (rary-panel) :sections)))

(defun toko-tags-test--text (prefix)
  "Return the text of the first text item of the panel that starts with PREFIX."
  (cl-some (lambda (i) (let ((text (plist-get i :text)))
                         (and text (string-prefix-p prefix text) text)))
           (toko-tags-test--items)))

(defun toko-tags-test--button (key)
  "Return the button KEY of the buttons items of the panel."
  (cl-find key (rary-panel--item-buttons) :key (lambda (b) (plist-get b :key))))

(ert-deftest toko-tags-test-two-boards ()
  "A change of style or order in the tag panel shows on all open boards."
  (toko-test--with-db
    (toko-tags-test--tag "a" 0 "teal" '(:silhouette ticket))
    (toko-tags-test--tag "b" 1 "rose" '(:silhouette note))
    (let* ((rary-animate nil)
           (card (toko-card-create :title "Both" :tags '("a" "b")))
           (one (toko-test--open "One"))
           (two (toko-test--open "Two")))
      (dolist (buf (list one two))
        (with-current-buffer buf (toko-place-card card)))
      (should (eq (plist-get (toko-tags-test--node-style two card) :silhouette) 'ticket))
      (with-current-buffer one
        (toko-tags--show-tag "b")
        ;; The panel is next to the card, so the card shows each change.
        (should (equal (plist-get (rary-panel) :anchor) (rary-node-id (toko--card-node card))))
        ;; Move up, a button in the body: the panel stays and shows the new order.
        (rary-panel--action 'up)
        (should (equal (toko-tag-names) '("b" "a")))
        (should (rary-panel))
        (should (equal (toko-tags-test--text "Priority") "Priority 1 of 2"))
        (should (string-match-p "Above: none, this tag wins over all · Below: #a"
                                (toko-tags-test--text "When two tags")))
        (dolist (buf (list one two))
          (should (equal (toko-tags-test--node-style buf card) '(:silhouette note :color "#e11d48"))))
        (rary-panel--set 'preset "urgent")
        (dolist (buf (list one two))
          (should (equal (toko-tags-test--node-style buf card)
                         '(:silhouette ticket :outline rail :halo t :mark sticker :icon exclamation
                                       :color "#0d9488"))))
        (rary-panel--set :halo nil)
        (should-not (plist-get (toko-tags-test--node-style one card) :halo))
        ;; Move down with its key d, then at the end the button is disabled.
        (let ((last-command-event ?d))
          (rary-panel-hint-key))
        (should (equal (toko-tag-names) '("a" "b")))
        (should (plist-get (toko-tags-test--button 'down) :disabled))
        (should-not (plist-get (toko-tags-test--button 'up) :disabled))))))

(ert-deftest toko-tags-test-list-panel ()
  "The tag list panel: the rows, the filter, a click opens the tag, Back comes back."
  (toko-test--with-db
    (let ((rary-animate nil)
          (c1 (toko-card-create :title "1" :tags '("todo" "plain")))
          (buf (toko-test--open "B")))
      (toko-tag-set "todo" :color "teal" :favorite t :style (toko-tags-test--preset "todo"))
      (with-current-buffer buf
        (toko-place-card c1)
        ;; # opens the panel on the board, and the search field takes the keys at once.
        (let (edited)
          (cl-letf (((symbol-function 'rary-panel-edit) (lambda (key) (push key edited))))
            (should (eq (toko-tags) buf)))
          (should (equal edited '(filter))))
        (should (equal (plist-get (rary-panel) :title) "Tags"))
        (should (eq (plist-get (rary-panel) :focus) 'filter))
        (pcase-let ((`(,todo ,plain) (toko-tags-test--rows 'tag)))
          (should (equal (plist-get todo :title) "#todo"))
          (should (equal (plist-get todo :color) (toko-tag-hex "todo" (toko-dark-p))))
          (should (equal (plist-get todo :detail) "Ticket"))
          (should (equal (plist-get todo :badge) "Favorite · 1 card"))
          (should (equal (plist-get plain :detail) "No style"))
          (should (equal (plist-get plain :badge) "1 card")))
        ;; The search: by name, without case; RET (the :submit of the field)
        ;; opens the first match.
        (should (eq (plist-get (rary-panel--item 'filter) :list) 'tag))
        (rary-panel--set 'filter "PLA")
        (should (equal (mapcar (lambda (r) (plist-get r :value)) (toko-tags-test--rows 'tag)) '("plain")))
        (rary-panel--press 'edit)
        (should (equal (plist-get (rary-panel) :title) "#plain"))
        (rary-panel--press 'back)
        (rary-panel--set 'filter "")
        ;; RET (Edit) opens the selected tag; Back shows the list with that tag.
        (rary-panel--set 'tag "plain")
        (rary-panel-accept)
        (should (equal (plist-get (rary-panel) :title) "#plain"))
        (rary-panel--press 'back)
        (should (equal (plist-get (rary-panel) :title) "Tags"))
        (should (equal (alist-get 'tag (rary-panel-values)) "plain"))
        ;; A click on a row opens its tag; Esc closes.
        (toko-tags-test--click 'tag "todo")
        (should (equal (plist-get (rary-panel) :title) "#todo"))
        (rary-panel-cancel)
        (should-not (rary-panel))
        ;; With many tags, the search filters the rows.
        (toko-card-create :title "2" :tags '("t1" "t2" "t3" "t4" "t5" "t6" "t7"))
        (cl-letf (((symbol-function 'rary-panel-edit) #'ignore))
          (toko-tags))
        (rary-panel--set 'filter "T")
        (should (equal (mapcar (lambda (r) (plist-get r :value)) (toko-tags-test--rows 'tag))
                       '("todo" "t1" "t2" "t3" "t4" "t5" "t6" "t7")))
        (rary-panel--set 'filter "zz")
        (should-not (rary-panel--item 'tag))
        (rary-hide-panel)))
    ;; With no board on the screen, the panel shows on the board of `toko'.
    (with-temp-buffer
      (let ((rary-animate nil))
        (cl-letf (((symbol-function 'toko) (lambda () (toko-test--open "B"))))
          (with-current-buffer (cl-letf (((symbol-function 'rary-panel-edit) #'ignore))
                                 (toko-tags))
            (should (equal (plist-get (rary-panel) :title) "Tags"))
            (rary-hide-panel)))))))

(ert-deftest toko-tags-test-tag-panel ()
  "Each item of the tag panel changes the database and the style of the node."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (card (toko-card-create :title "1" :tags '("bug")))
           (buf (toko-test--open "B")))
      (with-current-buffer buf
        (toko-place-card card)
        (toko-tags--show-tag "bug")
        (should (string-prefix-p "No style yet" (plist-get (rary-panel) :subtitle)))
        ;; Three columns: the preview, the order and the cards first.
        (should (equal (plist-get (rary-panel) :columns) toko-tags--columns))
        (should (equal (toko-tags-test--text "Priority") "Priority 1 of 1"))
        (should (plist-get (toko-tags-test--button 'up) :disabled))
        (should (plist-get (toko-tags-test--button 'down) :disabled))
        (should (equal (toko-tags-test--text "1 card") "1 card has this tag."))
        (should (equal (toko-tags-test--text "· ") "· 1"))
        ;; Each value of a look is a small card in that style.
        (dolist (key '(preset :silhouette :outline :mark :surface :presence))
          (should (cl-every (lambda (o) (plist-get o :node)) (toko-tags-test--rows key))))
        (should (equal (plist-get (plist-get (cadr (toko-tags-test--rows :silhouette)) :node) :style)
                       '(:silhouette note)))
        ;; Color: a swatch, then None.
        (should (equal (mapcar (lambda (o) (plist-get o :value)) (toko-tags-test--rows 'color))
                       (cons 'none (mapcar #'car toko-tag-palette))))
        (rary-panel--set 'color "violet")
        (should (equal (plist-get (toko-tag "bug") :color) "violet"))
        (should (cl-find "Color · Violet" (plist-get (rary-panel) :sections)
                         :key (lambda (sec) (plist-get sec :label)) :test #'equal))
        ;; The tiles take the color of the tag.
        (should (equal (plist-get (plist-get (cadr (toko-tags-test--rows :silhouette)) :node) :style)
                       '(:silhouette note :color "#7c3aed")))
        ;; Preset.
        (rary-panel--set 'preset "todo")
        (should (equal (plist-get (toko-tag "bug") :style) '(:silhouette ticket)))
        ;; The preview is the card of the tag, with the style of the tag only.
        (let ((node (plist-get (cl-find 'preview (toko-tags-test--items)
                                        :key (lambda (i) (plist-get i :type)))
                               :node)))
          (should (equal (plist-get node :title) "1"))
          (should (equal (plist-get node :style) '(:silhouette ticket :color "#7c3aed")))
          (should (equal (plist-get node :data) '(:tags ":bug:"))))
        (should (equal (toko-tags-test--node-style buf card) '(:silhouette ticket :color "#7c3aed")))
        (should (equal (plist-get (rary-panel) :subtitle) "Ticket"))
        ;; A slot: the preset chip goes, the summary gives the slots.
        (rary-panel--set :outline 'dashed)
        (should (equal (plist-get (toko-tag "bug") :style) '(:silhouette ticket :outline dashed)))
        (should-not (alist-get 'preset (rary-panel-values)))
        (should (eq (plist-get (toko-tags-test--node-style buf card) :outline) 'dashed))
        ;; A mark brings the icon slot, with check.
        (should-not (rary-panel--item :icon))
        (rary-panel--set :mark 'sticker)
        (should (eq (plist-get (plist-get (toko-tag "bug") :style) :icon) 'check))
        ;; The mark icons are icons; the mark tiles show the icon of the tag.
        (should (cl-every (lambda (o) (and (equal (plist-get o :label) "") (file-exists-p (plist-get o :icon))))
                          (toko-tags-test--rows :icon)))
        (should (equal (plist-get (plist-get (nth 2 (toko-tags-test--rows :mark)) :node) :style)
                       '(:mark sticker :icon check :color "#7c3aed")))
        (rary-panel--set :icon 'flag)
        (should (eq (plist-get (toko-tags-test--node-style buf card) :icon) 'flag))
        ;; None empties a slot; no mark, no icon.
        (rary-panel--set :mark 'none)
        (should-not (plist-get (plist-get (toko-tag "bug") :style) :icon))
        (should-not (rary-panel--item :icon))
        ;; Halo and favorite.
        (rary-panel--set :halo t)
        (should (plist-get (toko-tags-test--node-style buf card) :halo))
        (rary-panel--set 'favorite t)
        (should (plist-get (toko-tag "bug") :favorite))
        ;; Preset None removes the style.
        (rary-panel--set 'preset 'none)
        (should-not (plist-get (toko-tag "bug") :style))
        (rary-panel--set 'color 'none)
        (should-not (plist-get (toko-tag "bug") :color))
        (should-not (toko-tags-test--node-style buf card))
        (rary-hide-panel)))
    ;; Without a card of the tag on the board, the panel is centered.
    (toko-card-create :title "2" :tags '("away"))
    (with-current-buffer (toko--board-buffer (caar (toko-boards)))
      (let ((rary-animate nil))
        (toko-tags--show-tag "away")
        (should-not (plist-get (rary-panel) :anchor))
        (rary-hide-panel)))))

(declare-function rary-core-render "rary-core" (board canvas width height view-x view-y zoom))
(declare-function rary-core-panel-body "rary-core" (board))

(ert-deftest toko-tags-test-panel-fits ()
  "The tag panel of a tag with a mark fits the canvas of `make run' at 1920x1080: no scroll."
  (skip-unless (fboundp 'rary-core-render))
  (toko-test--with-db
    (let* ((rary-animate nil)
           (tags (cl-loop for i from 1 to 10 collect (format "tag%d" i)))
           (card (toko-card-create :title "Release checklist" :body "- [X] Changelog\n- [ ] Tag"
                                   :tags (cons "urgent" tags))))
      (toko-tag-set "urgent" :color "rose" :style (toko-tags-test--preset "urgent"))
      (with-current-buffer (toko-test--open "B")
        (toko-place-card card)
        (toko-tags--show-tag "urgent")
        (should (rary-panel--item :icon))
        ;; The canvas of the frame of `make run': 85 percent of the screen,
        ;; less the frame border and the echo area.
        (rary-core-render rary--board (list 'image :type 'canvas :id 'toko-tags-test
                                            :data-width 1600 :data-height 860)
                          1600 860 0 0 1)
        (let ((body (rary-core-panel-body rary--board)))
          (should body)
          ;; The body shows in full: its view is its content.
          (should (= (aref body 0) (aref body 1))))
        (rary-hide-panel)))))

(ert-deftest toko-tags-test-tag-actions ()
  "Show cards, Rename and Delete in the tag panel."
  (toko-test--with-db
    (let* ((rary-animate nil)
           (c1 (toko-card-create :title "1" :tags '("old" "keep")))
           (c2 (toko-card-create :title "2" :tags '("old")))
           (buf (toko-test--open "B")))
      (toko-tag-set "old" :color "rose")
      (with-current-buffer buf
        (toko-place-card c1)
        ;; Show cards: the library with the tag filter; the board keeps its nodes.
        (toko-tags--show-tag "old")
        (should (equal (toko-tags-test--text "2 cards") "2 cards have this tag."))
        (should (equal (toko-tags-test--text "· ") "· 1\n· 2"))
        (rary-panel--action 'cards)
        (should toko-library--shown)
        (should (equal toko-library--tag "old"))
        (should (equal (sort (mapcar (lambda (r) (plist-get r :value))
                                     (plist-get (rary-panel--item 'card) :rows))
                             #'string<)
                       (sort (list c1 c2) #'string<)))
        (should (eq major-mode 'toko-board-mode))
        (should (toko--card-node c1))
        (rary-hide-panel)
        ;; Rename: a field with the errors of the name; Cancel comes back.
        (toko-tags--show-tag "old")
        (cl-letf (((symbol-function 'rary-panel-edit) #'ignore))
          (rary-panel--press 'rename))
        (should (rary-panel--item 'name))
        (rary-panel--set 'name "keep")
        (should (equal (plist-get (rary-panel--item 'name) :error) "The tag keep exists"))
        (rary-panel--set 'name "a b")
        (should (plist-get (rary-panel--item 'name) :error))
        (rary-panel--press 'no)
        (should (rary-panel--item 'color))
        (cl-letf (((symbol-function 'rary-panel-edit) #'ignore))
          (rary-panel--press 'rename))
        (rary-panel--set 'name "new")
        (should-not (plist-get (rary-panel--item 'name) :error))
        (rary-panel--press 'rename)
        (should (equal (plist-get (rary-panel) :title) "#new"))
        (should (equal (plist-get (toko-card c1) :tags) ":new:keep:"))
        (should (equal (plist-get (toko-card c2) :tags) ":new:"))
        (should (equal (plist-get (toko-tag "new") :color) "rose"))
        (should (equal (plist-get (rary-node-data (toko--card-node c1)) :tags) ":new:keep:"))
        ;; Delete asks in the panel first; Cancel keeps the tag.
        (rary-panel--press 'delete)
        (should (string-match-p "Remove #new from 2 cards" (plist-get (car (plist-get (car (plist-get (rary-panel) :sections)) :items)) :text)))
        (rary-panel--press 'no)
        (should (toko-tag "new"))
        (rary-panel--press 'delete)
        (rary-panel-accept)
        (should-not (toko-tag "new"))
        (should (equal (plist-get (toko-card c1) :tags) ":keep:"))
        (should (equal (plist-get (toko-card c2) :tags) ""))
        ;; The list shows again, without the tag.
        (should (equal (plist-get (rary-panel) :title) "Tags"))
        (should (equal (mapcar (lambda (r) (plist-get r :value)) (toko-tags-test--rows 'tag)) '("keep")))
        (rary-hide-panel)))))

(ert-deftest toko-tags-test-legend-button ()
  "The button Tag list... of the legend opens the tag list panel."
  (toko-test--with-db
    (let ((rary-animate nil)
          (c1 (toko-card-create :title "1" :tags '("hot"))))
      (toko-tag-set "hot" :color "rose")
      (with-current-buffer (toko-test--open "B")
        (toko-place-card c1)
        (toko-legend)
        (rary-panel--press 'tags)
        (should (equal (plist-get (rary-panel) :title) "Tags"))
        (rary-hide-panel)))))

(ert-deftest toko-tags-test-migration ()
  "An old database gets the tags of its cards in alphabetical order, and the old colors."
  (toko-test--with-db
    (let ((db (sqlite-open (expand-file-name "toko.db" toko-directory))))
      (cl-loop for steps in toko--migrations for n from 1 to 4
               do (dolist (sql steps) (sqlite-execute db sql)))
      (sqlite-execute db "PRAGMA user_version = 4")
      (sqlite-execute db "INSERT INTO cards (id, title, tags, created, updated)
                            VALUES ('c1', 'One', ':zeta:answer:', 1, 1), ('c2', 'Two', ':beta:zeta:', 1, 1)")
      (sqlite-close db))
    (with-suppressed-warnings ((obsolete toko-tag-colors))
      (let ((toko-tag-colors '(("beta" . "#e11d48") ("other" . "#22c3a0"))))
        (toko-db)))
    (should (equal (toko-tag-names) '("answer" "beta" "zeta" "other")))
    (should (equal (plist-get (toko-tag "beta") :color) "rose"))
    (should (equal (plist-get (toko-tag "other") :color) "teal"))
    (should (equal (plist-get (toko-tag "answer") :style)
                   '(:silhouette bubble-left :mark badge :icon bot)))
    (should-not (plist-get (toko-tag "zeta") :style))
    ;; A new tag is last, with no color; reply gets its preset.
    (toko-card-create :title "R" :tags '("reply" "new"))
    (should (equal (last (toko-tag-names) 2) '("reply" "new")))
    (should (equal (plist-get (toko-tag "reply") :style) '(:silhouette bubble-left)))
    (should-not (plist-get (toko-tag "new") :color))))

(ert-deftest toko-tags-test-favorites-first ()
  "Favorite tags come first in the tag completion, and the order holds."
  (toko-test--with-db
    (toko-card-create :title "x" :tags '("delta" "Beta" "alpha" "charlie"))
    (toko-tag-set "Beta" :favorite t)
    (toko-tag-set "charlie" :favorite t)
    (let ((table (toko-tag-completions)))
      (should (equal (all-completions "" table) '("Beta" "charlie" "alpha" "delta")))
      (should (eq (completion-metadata-get (completion-metadata "" table nil)
                                           'display-sort-function)
                  'identity)))))

(ert-deftest toko-tags-test-rename-delete ()
  "Rename and delete change all cards; a rename to an existing tag is refused."
  (toko-test--with-db
    (let ((c1 (toko-card-create :title "1" :tags '("old" "keep")))
          (c2 (toko-card-create :title "2" :tags '("old")))
          (buf (toko-test--open "B")))
      (with-current-buffer buf (toko-place-card c1))
      (toko-tag-set "old" :color "rose")
      (should-error (toko-tag-rename "old" "keep") :type 'user-error)
      (should (equal (cadr (should-error (toko-tag-rename "old" "a b") :type 'user-error))
                     "A tag has letters, digits and _@#%- only: a b"))
      (toko-tag-rename "old" "new")
      (should (equal (plist-get (toko-card c1) :tags) ":new:keep:"))
      (should (equal (plist-get (toko-card c2) :tags) ":new:"))
      (should (equal (plist-get (toko-tag "new") :color) "rose"))
      (should-not (toko-tag "old"))
      (with-current-buffer buf
        (should (equal (plist-get (rary-node-data (toko--card-node c1)) :tags) ":new:keep:")))
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (prompt)
                                                  (should (string-match-p "2 cards" prompt))
                                                  t)))
        (toko-tag-delete "new" t))
      (should (equal (plist-get (toko-card c1) :tags) ":keep:"))
      (should (equal (plist-get (toko-card c2) :tags) ""))
      (should-not (toko-tag "new")))))

(ert-deftest toko-tags-test-legend ()
  "The legend lists the tags of this board with a style or a color; a click selects their cards."
  (toko-test--with-db
    (let* ((c1 (toko-card-create :title "1" :tags '("todo" "plain")))
           (c2 (toko-card-create :title "2" :tags '("hot")))
           (c3 (toko-card-create :title "3" :tags '("todo")))
           (_other (toko-card-create :title "4" :tags '("away")))
           (buf (toko-test--open "B")))
      (toko-tag-set "todo" :style (toko-tags-test--preset "todo"))
      (toko-tag-set "hot" :color "rose")
      (toko-tag-set "away" :color "blue")
      (with-current-buffer buf
        (mapc #'toko-place-card (list c1 c2 c3))
        (should (equal (toko-legend-tags) '("todo" "hot")))
        (let ((rary-animate nil))
          (toko-legend)
          (let ((row (car (plist-get (car (plist-get (car (plist-get (rary-panel) :sections)) :items)) :rows))))
            (should (string-match-p "Ticket" (plist-get row :detail)))
            (should (equal (plist-get row :badge) "2 cards")))
          (rary-panel--set 'tag "todo")
          (rary-panel-accept))
        (should (equal (sort (mapcar #'toko--node-card (mapcar #'rary-node (rary-selected-nodes)))
                             #'string<)
                       (sort (list c1 c3) #'string<)))))))

(ert-deftest toko-tags-test-import ()
  "An import brings the Toko tags with their styles; a local style is kept."
  (toko-test--with-db
    (toko-tag-set "prompt" :style '(:silhouette letter))
    (toko-import-file toko-tags-test--export)
    (should (equal (plist-get (toko-tag "prompt") :style) '(:silhouette letter)))
    (should (equal (plist-get (toko-tag "prompt") :color) "blue"))
    (should (plist-get (toko-tag "prompt") :favorite))
    ;; The Toko icon mail is not a rary icon: the mark keeps its default icon.
    (should (equal (plist-get (toko-tag "code-review") :style)
                   '(:outline rail :halo t :mark sticker)))
    (should (equal (plist-get (toko-tag "code-review") :color) "teal"))
    (should (equal (plist-get (toko-tag "agent-reply") :style)
                   '(:silhouette bubble-left :mark badge :icon bot)))
    (should (equal (toko-tag-names) '("prompt" "code-review" "agent-reply")))))

(provide 'toko-tags-test)
;;; toko-tags-test.el ends here
