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

(ert-deftest toko-tags-test-two-boards ()
  "A change of style or order in the tag list shows on all open boards."
  (toko-test--with-db
    (toko-tags-test--tag "a" 0 "teal" '(:silhouette ticket))
    (toko-tags-test--tag "b" 1 "rose" '(:silhouette note))
    (let* ((card (toko-card-create :title "Both" :tags '("a" "b")))
           (one (toko-test--open "One"))
           (two (toko-test--open "Two")))
      (dolist (buf (list one two))
        (with-current-buffer buf (toko-place-card card)))
      (should (eq (plist-get (toko-tags-test--node-style two card) :silhouette) 'ticket))
      (with-current-buffer (toko-tags)
        (toko-tags--goto "b")
        (toko-tags-move-up)
        (should (equal (tabulated-list-get-id) "b")))
      (should (equal (toko-tag-names) '("b" "a")))
      (dolist (buf (list one two))
        (should (equal (toko-tags-test--node-style buf card) '(:silhouette note :color "#e11d48"))))
      (with-current-buffer "*toko tags*"
        (toko-tags-preset "b" "urgent"))
      (dolist (buf (list one two))
        (should (equal (toko-tags-test--node-style buf card)
                       '(:silhouette ticket :outline rail :halo t :mark sticker :icon exclamation
                                     :color "#0d9488"))))
      (toko-tags-slot "b" :halo nil)
      (should-not (plist-get (toko-tags-test--node-style one card) :halo))
      (kill-buffer "*toko tags*"))))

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
          (should (string-match-p "Ticket" (plist-get (car (plist-get (car (plist-get (car (plist-get (rary-panel) :sections)) :items)) :rows)) :detail)))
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
