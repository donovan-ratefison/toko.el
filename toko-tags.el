;;; toko-tags.el --- The tag list and the board legend of toko  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `toko-tags' shows all tags in a panel on the board, in their order:
;; the color, the style, the favorite mark and the number of cards of
;; each tag.  The order decides which tag gives a slot of the style when
;; two tags of a card fill the same slot.  A tag opens its own panel:
;; color swatches, the preset, each slot of the style, the favorite
;; switch and the actions.  The panel is next to a card with the tag,
;; so each change shows on the real card at once.
;;
;; The legend (the tags button of the board toolbar, or "Legend" in the
;; context menu of the board background) lists the tags of the board
;; that have a style or a color.  A click on a tag selects its cards.
;;
;; The table tags, the presets and the style rule are in toko.el.

;;; Code:

(require 'cl-lib)
(require 'toko)
(require 'toko-capture)
(require 'rary-panel)

(declare-function toko-library-filter-tag "toko-library" (tag))

(defun toko-tags--summary (style &optional long)
  "Return the text of the tag STYLE: its preset name, its slots, or \"None\".
With LONG non-nil, a preset gives its summary, for example \"Ticket\"."
  (cond ((null style) "None")
        ((when-let* ((p (cl-find-if (lambda (p) (equal (nth 2 p) style)) toko-tag-presets)))
           (if long (nth 1 p) (car p))))
        (t (mapconcat (lambda (slot)
                        (let ((v (plist-get style (car slot))))
                          (cond ((eq v t) "Halo")
                                ((eq (car slot) :mark)
                                 (format "%s %s" (toko-tags--label v) (or (plist-get style :icon) 'check)))
                                (t (toko-tags--label v)))))
                      (cl-remove-if-not (lambda (slot) (and (not (eq (car slot) :icon))
                                                            (plist-get style (car slot))))
                                        toko-tag-slots)
                      ", "))))

(defun toko-tags--count (tag)
  "Return the number of cards with TAG."
  (caar (toko--select "SELECT count(*) FROM cards WHERE instr(tags, ?) > 0"
                      (list (concat ":" tag ":")))))

;;; Changes of the tags

(defun toko-tag-rename (old new)
  "Rename the tag OLD to NEW on all cards, in one transaction.
Signal a `user-error' when NEW exists."
  (interactive (let ((old (completing-read "Rename tag: " (toko-tag-completions) nil t)))
                 (list old (string-trim (read-string (format "Rename %s to: " old) old)))))
  (unless (string-match-p "\\`[[:alnum:]_@#%-]+\\'" new)
    (user-error "A tag has letters, digits and _@#%%- only: %s" new))
  (when (toko-tag new)
    (user-error "The tag %s exists" new))
  (toko--change-cards old (lambda (tags) (cl-substitute new old tags :test #'equal))
                      (lambda () (toko--exec "UPDATE tags SET name = ? WHERE name = ?"
                                             (list new old)))))

(defun toko-tag-delete (tag &optional confirm)
  "Remove TAG from all cards and delete its row.
With CONFIRM non-nil (always for an interactive call), ask first."
  (interactive (list (completing-read "Delete tag: " (toko-tag-completions) nil t) t))
  (when (or (not confirm)
            (yes-or-no-p (format "Remove the tag %s from %s? "
                                 tag (toko-tags--cards-text (toko-tags--count tag)))))
    (toko--change-cards tag (lambda (tags) (remove tag tags))
                        (lambda () (toko--exec "DELETE FROM tags WHERE name = ?" (list tag))))))

(defun toko--change-cards (tag fn row-fn)
  "Give each card with TAG the tags (FN TAGS), and run ROW-FN first.
All changes are one transaction.  Then show the cards on the boards."
  (mapc #'toko--flush-buffer (toko--boards))
  (let ((cards (toko--select "SELECT id, tags FROM cards WHERE instr(tags, ?) > 0"
                             (list (concat ":" tag ":")))))
    (toko--transaction
      (funcall row-fn)
      (setq toko--tags nil)
      (pcase-dolist (`(,id ,tags) cards)
        (toko-card-update id :tags (funcall fn (toko-tags-list tags)))))
    (dolist (row cards)
      (toko--show-card (car row)))
    (toko--tags-changed)
    (run-hooks 'toko-cards-changed-hook)))

;;; The tag panels

(defconst toko-tags--icon (expand-file-name "tags.svg" toko--icons) "Icon of the tag panels.")

(defvar-local toko-tags--filter ""
  "In a board buffer, the text of the filter field of the tag list panel.")

(defvar-local toko-tags--mode nil
  "In a board buffer, the state of the tag panel: nil, `rename' or `delete'.")

(defun toko-tags--counts ()
  "Return a hash table from a tag to the number of its cards."
  (let ((counts (make-hash-table :test #'equal)))
    (pcase-dolist (`(,tags) (toko--select "SELECT tags FROM cards WHERE tags != ''"))
      (dolist (tag (toko-tags-list tags))
        (cl-incf (gethash tag counts 0))))
    counts))

(defun toko-tags--cards-text (n)
  "Return \"N card\" or \"N cards\"."
  (format "%d %s" n (if (= n 1) "card" "cards")))

(defun toko-tags--list-spec (&optional focus)
  "Return the spec of the tag list panel, with the row of FOCUS selected.
With more than 8 tags, a filter field comes first: the rows are the
tags whose name contains its text, without case."
  (let* ((all (toko-tag-names))
         (filter (and (> (length all) 8) toko-tags--filter))
         (tags (if filter
                   (cl-remove-if-not (lambda (tag) (string-search (downcase filter) (downcase tag))) all)
                 all))
         (counts (toko-tags--counts))
         (dark (toko--dark-p)))
    (list :title "Tags"
          :subtitle "The upper tag wins a style slot. Click a tag to edit it."
          :icon toko-tags--icon
          :width 480
          :focus (if filter 'filter 'tag)
          :sections
          (list (list :items
                      (append
                       (and filter (list (list :type 'field :key 'filter :list 'tag :submit t
                                               :prompt "Filter tags" :value filter
                                               :placeholder "Filter tags")))
                       (list (if tags
                                 (list :type 'choice :key 'tag :radio nil
                                       :value (if (member focus tags) focus (car tags))
                                       :rows (mapcar
                                              (lambda (tag)
                                                (let ((row (toko-tag tag)))
                                                  (list :value tag :title (concat "#" tag)
                                                        :color (toko-tag-hex tag dark)
                                                        :detail (if-let* ((style (plist-get row :style)))
                                                                    (toko-tags--summary style t)
                                                                  "No style")
                                                        :badge (concat (if (plist-get row :favorite) "Favorite · " "")
                                                                       (toko-tags--cards-text (gethash tag counts 0))))))
                                              tags))
                               (list :type 'text :face 'dim
                                     :text (if all "No tag matches the filter."
                                             "No tag yet. Give tags to a card with t: they show here.")))))))
          :buttons '((:key close :label "Close" :hint "Esc")
                     (:key edit :label "Edit" :hint "RET" :primary t)))))

(defun toko-tags--list-callback (action values)
  "Answer the ACTION of the tag list panel with its VALUES.
A new filter text filters the rows.  A click on a tag, or Edit, shows
the panel of the tag."
  (let ((tag (alist-get 'tag values)))
    (pcase action
      ('change (let ((filter (or (alist-get 'filter values) "")))
                 (cond ((not (equal filter toko-tags--filter))
                        (setq toko-tags--filter filter)
                        (rary-panel-update (toko-tags--list-spec tag)))
                       ((and tag (mouse-event-p last-input-event))
                        (toko-tags--show-tag tag)))))
      ('edit (when tag (toko-tags--show-tag tag))))))

(defun toko-tags--label (value)
  "Return the label of VALUE, a symbol or a string: bubble-left is \"Bubble left\"."
  (let ((s (string-replace "-" " " (format "%s" value))))
    (concat (upcase (substring s 0 1)) (substring s 1))))

(defun toko-tags--preset (style)
  "Return the name of the preset whose style is STYLE, `none' for no style, or nil."
  (cond ((null style) 'none)
        ((car (cl-find style toko-tag-presets :key #'caddr :test #'equal)))))

(defun toko-tags--anchor (tag)
  "Return the node ID of the first card of this board with TAG, or nil.
The first card is the upper one, then the left one."
  (when-let* ((nodes (cl-remove-if-not
                      (lambda (n) (and (toko--node-card n)
                                       (member tag (toko-tags-list (plist-get (rary-node-data n) :tags)))))
                      (rary-nodes))))
    (rary-node-id (car (sort nodes (lambda (a b) (or (< (rary-node-y a) (rary-node-y b))
                                                     (and (= (rary-node-y a) (rary-node-y b))
                                                          (< (rary-node-x a) (rary-node-x b))))))))))

(defun toko-tags--tag-spec (tag &optional error act name)
  "Return the spec of the panel of TAG.
The panel is next to the first card of the board with TAG, so that
the card shows each change; without such a card, it is centered and
its subtitle gives the style.  `toko-tags--mode' `rename' shows a name
field with the text NAME (default TAG) and ERROR, `delete' a
question.  ACT is the selected action: the primary button runs it."
  (let* ((row (toko-tag tag))
         (style (plist-get row :style))
         (names (toko-tag-names))
         (pos (cl-position tag names :test #'equal))
         (count (gethash tag (toko-tags--counts) 0))
         (dark (toko--dark-p))
         (base (list :title (concat "#" tag)
                     :subtitle (format "%s · %s · position %d of %d"
                                       (if style (toko-tags--summary style t) "No style")
                                       (toko-tags--cards-text count) (1+ pos) (length names))
                     :icon toko-tags--icon
                     :width 560
                     :anchor (toko-tags--anchor tag))))
    (pcase toko-tags--mode
      ('delete
       (append base
               (list :sections
                     (list (list :items (list (list :type 'text
                                                    :text (format "Remove #%s from %s? The cards stay. The color and the style of the tag go."
                                                                  tag (toko-tags--cards-text count))))))
                     :buttons '((:key no :label "Cancel" :hint "Esc")
                                (:key delete :label "Delete" :hint "RET" :primary t)))))
      ('rename
       (append base
               (list :sections
                     (list (list :items (list (list :type 'field :key 'name :label "New name"
                                                    :value (or name tag) :submit t :error error
                                                    :detail "The tag changes on all its cards."))))
                     :buttons '((:key no :label "Cancel" :hint "Esc")
                                (:key rename :label "Rename" :hint "RET" :primary t)))))
      (_
       (append
        base
        (list
         :sections
         (append
          (list (list :label (concat "Color" (if-let* ((c (plist-get row :color))) (concat " · " (capitalize c)) ""))
                      :items (list (list :type 'chips :key 'color :value (or (plist-get row :color) 'none)
                                         :options (cons '(:value none :label "None")
                                                        (mapcar (lambda (e)
                                                                  (list :value (car e) :label ""
                                                                        :color (nth (if dark 2 1) e)))
                                                                toko-tag-palette)))))
                (list :label "Preset"
                      :items (list (list :type 'chips :key 'preset :value (toko-tags--preset style)
                                         :options (cons '(:value none :label "None")
                                                        (mapcar (lambda (p) (list :value (car p)
                                                                                  :label (toko-tags--label (car p))))
                                                                toko-tag-presets))))))
          (cl-loop for (slot . values) in toko-tag-slots
                   unless (or (eq slot :halo) (and (eq slot :icon) (not (plist-get style :mark))))
                   collect (list :label (if (eq slot :icon) "Mark icon"
                                          (toko-tags--label (intern (substring (symbol-name slot) 1))))
                                 :items (list (list :type 'chips :key slot
                                                    :value (or (plist-get style slot) 'none)
                                                    :options (cons '(:value none :label "None")
                                                                   (mapcar (lambda (v) (list :value v :label (toko-tags--label v)))
                                                                           values))))))
          (list (list :items (list (list :type 'toggle :key :halo :label "Halo"
                                         :detail "A soft glow around the card."
                                         :value (and (plist-get style :halo) t))
                                   (list :type 'toggle :key 'favorite :label "Favorite"
                                         :detail "The tag comes first when you type tags."
                                         :value (plist-get row :favorite))))
                (list :label "Order and cards"
                      :items (list (list :type 'choice :key 'action :radio nil :value act
                                         :rows (toko-tags--actions pos (length names)))))))
         :buttons `((:key back :label "Back")
                    (:key rename :label "Rename...")
                    (:key delete :label "Delete...")
                    (:key done :label ,(if act (plist-get (cl-find act (toko-tags--actions pos (length names))
                                                                    :key #'cadr)
                                                           :title)
                                         "Done")
                          :hint "RET" :primary t))))))))

(defun toko-tags--actions (pos n)
  "Return the rows of the actions of a tag at the position POS of N tags."
  (list (list :value 'up :title "Move up" :disabled (= pos 0))
        (list :value 'down :title "Move down" :disabled (= pos (1- n)))
        (list :value 'cards :title "Show cards in the library")))

(defun toko-tags--set-slot (tag slot value)
  "Set SLOT (a key of `toko-tag-slots') of the style of TAG to VALUE.
VALUE nil empties the slot.  A mark gets the icon check when it has
none; without a mark, the icon goes."
  (let ((style (copy-sequence (plist-get (toko-tag tag) :style))))
    (setq style (if value (plist-put style slot value)
                  (cl-remf style slot) style))
    (when (and (eq slot :mark) value (not (plist-get style :icon)))
      (setq style (plist-put style :icon 'check)))
    (unless (plist-get style :mark)
      (cl-remf style :icon))
    (toko-tag-set tag :style style)))

(defun toko-tags--apply (tag values)
  "Apply to TAG the panel VALUES that differ from its row.
Return non-nil when something changed."
  (let* ((row (toko-tag tag))
         (style (plist-get row :style))
         (color (let ((c (alist-get 'color values))) (and (not (eq c 'none)) c)))
         (preset (alist-get 'preset values)))
    (cond ((not (equal color (plist-get row :color)))
           (toko-tag-set tag :color color))
          ((and preset (not (equal preset (toko-tags--preset style))))
           (toko-tag-set tag :style (copy-sequence (nth 2 (assoc preset toko-tag-presets)))))
          ((not (eq (alist-get 'favorite values) (plist-get row :favorite)))
           (toko-tag-set tag :favorite (alist-get 'favorite values)))
          ((cl-loop for (slot) in toko-tag-slots
                    for v = (let ((v (alist-get slot values))) (and (not (eq v 'none)) v))
                    when (and (assq slot values) (not (eq v (plist-get style slot))))
                    return (progn (toko-tags--set-slot tag slot v) t))))))

(defun toko-tags--action (tag action)
  "Run the ACTION of the panel of TAG: up, down or cards."
  (pcase action
    ('up (toko-tag-move tag -1) (toko-tags--refresh tag))
    ('down (toko-tag-move tag 1) (toko-tags--refresh tag))
    ('cards (rary-hide-panel) (toko-tags-show tag))))

(defun toko-tags--rename-error (tag name)
  "Return why TAG cannot get the NAME, or nil."
  (cond ((equal name tag) nil)
        ((not (string-match-p "\\`[[:alnum:]_@#%-]+\\'" name))
         "A tag has letters, digits and _@#%- only")
        ((toko-tag name) (format "The tag %s exists" name))))

(defun toko-tags--tag-callback (tag)
  "Return the callback of the panel of TAG."
  (lambda (action values)
    (pcase action
      ('change
       (pcase toko-tags--mode
         ('rename (let ((name (string-trim (alist-get 'name values))))
                    (rary-panel-update (toko-tags--tag-spec tag (toko-tags--rename-error tag name) nil name))))
         ('nil
          (let ((act (alist-get 'action values)))
            (cond ((toko-tags--apply tag values)
                   (rary-panel-update (toko-tags--tag-spec tag nil act)))
                  ;; A click runs an action; a key only selects it, and RET runs it.
                  ((and act (mouse-event-p last-input-event))
                   (toko-tags--action tag act))
                  (t (rary-panel-update (toko-tags--tag-spec tag nil act))))))))
      ;; RET runs the selected action, else closes the panel.
      ('done (when-let* ((act (alist-get 'action values)))
               (toko-tags--action tag act)))
      ('back (toko-tags--show-list tag))
      ('no (setq toko-tags--mode nil)
           (toko-tags--show-tag tag))
      ((guard (and (memq action '(rename delete)) (not toko-tags--mode)))
       (setq toko-tags--mode action)
       (toko-tags--show-tag tag)
       (when (eq action 'rename)
         (rary-panel-edit 'name)))
      ('delete (setq toko-tags--mode nil)
               (toko-tag-delete tag)
               (toko-tags--show-list))
      ('rename (let ((name (string-trim (alist-get 'name values))))
                 (if-let* ((err (toko-tags--rename-error tag name)))
                     (progn (toko-tags--show-tag tag err name)
                            (user-error "%s" err))
                   (setq toko-tags--mode nil)
                   (unless (equal name tag)
                     (toko-tag-rename tag name))
                   (toko-tags--show-tag name))))
      (_ (setq toko-tags--mode nil)))))

(defun toko-tags--show-tag (tag &optional error name)
  "Show the panel of TAG on this board.
ERROR and NAME are the error and the text of a refused rename."
  (let ((spec (toko-tags--tag-spec tag error nil name)))
    (when-let* ((id (plist-get spec :anchor)))
      (rary-reveal-node id))
    (rary-show-panel spec (toko-tags--tag-callback tag))))

(defun toko-tags--refresh (tag)
  "Show the new state of TAG in its panel, in place, or show the panel.
The panel that shows, if any, is the panel of TAG."
  (if (rary-panel)
      (rary-panel-update (toko-tags--tag-spec tag))
    (toko-tags--show-tag tag)))

(defun toko-tags--show-list (&optional focus)
  "Show the tag list panel on this board, with the row of FOCUS selected."
  (setq toko-tags--mode nil)
  (rary-show-panel (toko-tags--list-spec focus) #'toko-tags--list-callback))

;;;###autoload
(defun toko-tags ()
  "Show the tags in a panel: order, color, style and favorite.
The panel shows on the current board, else on a board that a window
shows, else on the board of `toko'.  A tag opens its own panel: each
change shows at once on the cards of the boards.  Return the board
buffer."
  (interactive)
  (let ((buf (cond (toko--board (current-buffer))
                   ((cl-find-if #'get-buffer-window (toko--boards)))
                   (t (toko)))))
    (when-let* ((win (get-buffer-window buf)))
      (select-window win))
    (with-current-buffer buf
      (setq toko-tags--filter "")
      (toko-tags--show-list))
    buf))

(defun toko-tags-show (tag)
  "Show the library with the cards of TAG."
  (toko-library-filter-tag tag))

;;; Legend

(defun toko-legend-tags ()
  "Return the tags of the cards of this board that have a style or a color.
The list is in position order."
  (let ((used (delete-dups (mapcan (lambda (n) (and (toko--node-card n)
                                                    (toko-tags-list (plist-get (rary-node-data n) :tags))))
                                   (rary-nodes)))))
    (cl-remove-if-not (lambda (tag) (and (member tag used)
                                         (or (plist-get (toko-tag tag) :style)
                                             (plist-get (toko-tag tag) :color))))
                      (toko-tag-names))))

(defun toko-legend-select (tag)
  "Select the cards of TAG on this board."
  (rary-select (cl-loop for n in (rary-nodes)
                        when (member tag (toko-tags-list (plist-get (rary-node-data n) :tags)))
                        collect (rary-node-id n))))

(defvar-local toko-legend--filter ""
  "In a board buffer, the text of the filter field of the legend.")

(defun toko-legend--spec ()
  "Return the panel spec of the legend of this board.
With more than 8 tags, a filter field comes first: the rows are the
tags whose name contains its text, without case."
  (let* ((all (toko-legend-tags))
         (filter (and (> (length all) 8) toko-legend--filter))
         (tags (if filter
                   (cl-remove-if-not (lambda (tag) (string-search (downcase filter) (downcase tag))) all)
                 all)))
    (list :title "Legend"
          :subtitle "Tags with a style or a color. A tag selects its cards."
          :icon (expand-file-name "tags.svg" toko--icons)
          :width 440
          :sections
          (list (list :items
                      (append
                       (and filter (list (list :type 'field :key 'filter :prompt "Filter tags" :value filter
                                               :placeholder "Filter tags")))
                       (list (if tags
                                 (list :type 'choice :key 'tag :radio nil
                                       :rows (mapcar
                                              (lambda (tag)
                                                (let ((n (cl-count-if
                                                          (lambda (n) (member tag (toko-tags-list (plist-get (rary-node-data n) :tags))))
                                                          (rary-nodes))))
                                                  (list :value tag :title (concat "#" tag)
                                                        :color (toko-tag-hex tag (toko--dark-p))
                                                        :detail (if-let* ((style (plist-get (toko-tag tag) :style)))
                                                                    (toko-tags--summary style t)
                                                                  "No style")
                                                        :badge (format "%d %s" n (if (= n 1) "card" "cards")))))
                                              tags))
                               (list :type 'text :face 'dim
                                     :text (if all "No tag matches the filter."
                                             "No tag of this board has a style or a color. Set them in the tag list.")))))))
          :buttons '((:key tags :label "Tag list...")
                     (:key close :label "Close" :hint "RET" :primary t)))))

(defun toko-legend--callback (action values)
  "Answer the ACTION of the legend panel with its VALUES.
A new filter text filters the rows; a tag selects its cards."
  (pcase action
    ('change (let ((filter (or (alist-get 'filter values) "")))
               (if (equal filter toko-legend--filter)
                   (toko-legend-select (alist-get 'tag values))
                 (setq toko-legend--filter filter)
                 (rary-panel-update (toko-legend--spec)))))
    ('tags (toko-tags--show-list))))

;;;###autoload
(defun toko-legend ()
  "Show the legend of the board in a panel: its tags with a style or a color.
A tag of the list selects its cards."
  (interactive)
  (toko--board-check)
  (setq toko-legend--filter "")
  (rary-show-panel (toko-legend--spec) #'toko-legend--callback))

(provide 'toko-tags)
;;; toko-tags.el ends here
