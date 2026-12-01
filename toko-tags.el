;;; toko-tags.el --- The tag list and the board legend of toko  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `toko-tags' shows all tags in a list, in their order: the color, the
;; style, the favorite mark and the number of cards of each tag.  The
;; order decides which tag gives a slot of the style when two tags of a
;; card fill the same slot.  A small board under the list shows the
;; style of the tag at point on a sample card.
;;
;; The legend (the tags button of the board toolbar, or "Legend" in the
;; context menu of the board background) lists the tags of the board
;; that have a style or a color.  A click on a tag selects its cards.
;;
;; The table tags, the presets and the style rule are in toko.el.

;;; Code:

(require 'cl-lib)
(require 'tabulated-list)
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
                          (cond ((eq v t) "halo")
                                ((eq (car slot) :mark) (format "%s %s" v (plist-get style :icon)))
                                (t (symbol-name v)))))
                      (cl-remove-if-not (lambda (slot) (and (not (eq (car slot) :icon))
                                                            (plist-get style (car slot))))
                                        toko-tag-slots)
                      ", "))))

(defun toko-tags--square (tag)
  "Return a colored square and the color name of TAG, or \"None\"."
  (if-let* ((hex (toko-tag-hex tag)))
      (concat (propertize "  " 'face `(:background ,hex)) " " (plist-get (toko-tag tag) :color))
    "None"))

(defun toko-tags--count (tag)
  "Return the number of cards with TAG."
  (caar (toko--select "SELECT count(*) FROM cards WHERE instr(tags, ?) > 0"
                      (list (concat ":" tag ":")))))

;;; Changes of the tags

(defun toko-tag-rename (old new)
  "Rename the tag OLD to NEW on all cards, in one transaction.
Signal a `user-error' when NEW exists."
  (interactive (let ((old (toko-tags--at-point)))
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
  (interactive (list (toko-tags--at-point) t))
  (when (or (not confirm)
            (yes-or-no-p (format "Remove the tag %s from %d cards? " tag (toko-tags--count tag))))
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

;;; The tag list

(defvar-local toko-tags--shown nil "The tag of the preview, or nil.")

(defvar-keymap toko-tags-mode-map
  "M-<up>" #'toko-tags-move-up
  "M-<down>" #'toko-tags-move-down
  "p" #'toko-tags-preset
  "s" #'toko-tags-slot
  "c" #'toko-tags-color
  "f" #'toko-tags-favorite
  "RET" #'toko-tags-show
  "r" #'toko-tag-rename
  "D" #'toko-tag-delete
  "q" #'toko-tags-quit)

(define-derived-mode toko-tags-mode tabulated-list-mode "Toko Tags"
  "Major mode of the tag list of toko.
The order of the list is the order of the tags: when two tags of a
card fill the same slot of the style, the upper tag wins.

\\{toko-tags-mode-map}"
  (setq tabulated-list-format [("" 1 nil) ("Tag" 20 nil) ("Color" 12 nil)
                               ("Style" 34 nil) ("Cards" 6 nil :right-align t)]
        tabulated-list-padding 1
        tabulated-list-use-header-line nil)
  ;; The column names are the first line; the header line has the buttons.
  (tabulated-list-init-header)
  (setq header-line-format
        (concat " " (propertize "Tags" 'face 'bold) "  "
                (mapconcat (pcase-lambda (`(,label ,cmd ,help)) (toko-capture--button label cmd help))
                           '(("Up" toko-tags-move-up "Move the tag up (M-<up>)")
                             ("Down" toko-tags-move-down "Move the tag down (M-<down>)")
                             ("Preset" toko-tags-preset "Apply a preset style (p)")
                             ("Slot" toko-tags-slot "Change one slot of the style (s)")
                             ("Color" toko-tags-color "Set the color (c)")
                             ("Favorite" toko-tags-favorite "Favorite on or off (f)")
                             ("Cards" toko-tags-show "Show the cards in the library (RET)")
                             ("Rename" toko-tag-rename "Rename the tag on all cards (r)")
                             ("Delete" toko-tag-delete "Remove the tag from all cards (D)")
                             ("Refresh" revert-buffer "Read the tags again (g)")
                             ("Quit" toko-tags-quit "Close the list (q)"))
                           " ")))
  (add-hook 'tabulated-list-revert-hook #'toko-tags--entries nil t)
  (add-hook 'post-command-hook #'toko-tags--preview nil t))

(defun toko-tags--entries ()
  "Fill `tabulated-list-entries' from the table tags."
  (setq toko--tags nil
        tabulated-list-entries
        (mapcar (lambda (tag)
                  (let ((row (toko-tag tag)))
                    (list tag (vector (if (plist-get row :favorite) "*" " ") tag
                                      (toko-tags--square tag)
                                      (toko-tags--summary (plist-get row :style))
                                      (number-to-string (toko-tags--count tag))))))
                (toko-tag-names))))

(defun toko-tags--refresh ()
  "Show the new state in the tag list, with point on the same tag."
  (when-let* ((buf (get-buffer "*toko tags*")))
    (with-current-buffer buf
      (let ((tag (tabulated-list-get-id)))
        (toko-tags--entries)
        (tabulated-list-print t)
        (when tag (toko-tags--goto tag))
        (setq toko-tags--shown nil)
        (toko-tags--preview)))))

(add-hook 'toko-tags-changed-hook #'toko-tags--refresh)

(defun toko-tags--goto (tag)
  "Move point to the row of TAG."
  (goto-char (point-min))
  (while (and (not (eobp)) (not (equal (tabulated-list-get-id) tag)))
    (forward-line 1)))

;;;###autoload
(defun toko-tags ()
  "Show the list of the tags: order, color, style and favorite."
  (interactive)
  (let ((buf (get-buffer-create "*toko tags*")))
    (with-current-buffer buf
      (toko-tags-mode)
      (toko-tags--entries)
      (tabulated-list-print))
    (pop-to-buffer buf)
    (toko-tags--preview)
    buf))

(defun toko-tags--at-point ()
  "Return the tag at point, or signal a `user-error'."
  (or (and (derived-mode-p 'toko-tags-mode) (tabulated-list-get-id))
      (user-error "No tag here")))

(defun toko-tags-move-up ()
  "Move the tag at point up: it wins the slots over the tags below it."
  (interactive)
  (toko-tag-move (toko-tags--at-point) -1))

(defun toko-tags-move-down ()
  "Move the tag at point down."
  (interactive)
  (toko-tag-move (toko-tags--at-point) 1))

(defun toko-tags-preset (tag preset)
  "Give TAG the style of PRESET (a name of `toko-tag-presets', or \"None\")."
  (interactive
   (let ((tag (toko-tags--at-point)))
     (list tag (completing-read
                (format "Preset of %s: " tag)
                (lambda (string pred action)
                  (if (eq action 'metadata)
                      '(metadata (display-sort-function . identity)
                                 (annotation-function
                                  . (lambda (name)
                                      (when-let* ((p (assoc name toko-tag-presets)))
                                        (concat "  " (propertize (nth 1 p) 'face 'shadow))))))
                    (complete-with-action action (append (mapcar #'car toko-tag-presets) '("None"))
                                          string pred)))
                nil t))))
  (toko-tag-set tag :style (copy-sequence (nth 2 (assoc preset toko-tag-presets)))))

(defun toko-tags-slot (tag slot value)
  "Set SLOT (a key of `toko-tag-slots') of the style of TAG to VALUE.
VALUE nil empties the slot."
  (interactive
   (let* ((tag (toko-tags--at-point))
          (style (plist-get (toko-tag tag) :style))
          (slots (mapcar (lambda (s) (substring (symbol-name (car s)) 1))
                         (if (plist-get style :mark) toko-tag-slots
                           (assq-delete-all :icon (copy-sequence toko-tag-slots)))))
          (slot (intern (concat ":" (completing-read (format "Slot of %s: " tag) slots nil t))))
          (values (if (eq slot :halo) '("on" "off")
                    (cons "none" (mapcar #'symbol-name (cdr (assq slot toko-tag-slots))))))
          (value (completing-read (format "%s: " (substring (symbol-name slot) 1)) values nil t)))
     (list tag slot (cond ((member value '("none" "off")) nil)
                          ((equal value "on") t)
                          (t (intern value))))))
  (let ((style (copy-sequence (plist-get (toko-tag tag) :style))))
    (setq style (if value (plist-put style slot value)
                  (cl-remf style slot) style))
    (when (and (eq slot :mark) value (not (plist-get style :icon)))
      (setq style (plist-put style :icon 'check)))
    (unless (plist-get style :mark)
      (cl-remf style :icon))
    (toko-tag-set tag :style style)))

(defun toko-tags-color (tag color)
  "Set the COLOR of TAG: a name of `toko-tag-palette', or nil."
  (interactive
   (let ((tag (toko-tags--at-point)))
     (list tag (let ((c (completing-read
                         (format "Color of %s: " tag)
                         (cons "none" (mapcar (lambda (e)
                                                (concat (propertize "  " 'face `(:background ,(nth 1 e)))
                                                        " " (car e)))
                                              toko-tag-palette))
                         nil t)))
                 (unless (equal c "none") (substring c 3))))))
  (toko-tag-set tag :color color))

(defun toko-tags-favorite (tag)
  "Turn the favorite mark of TAG on or off."
  (interactive (list (toko-tags--at-point)))
  (toko-tag-set tag :favorite (not (plist-get (toko-tag tag) :favorite))))

(defun toko-tags-show (tag)
  "Show the library with the cards of TAG."
  (interactive (list (toko-tags--at-point)))
  (require 'toko-library)
  (toko-library-filter-tag tag))

(defun toko-tags-quit ()
  "Close the tag list and its preview."
  (interactive)
  (when-let* ((win (get-buffer-window " *toko tag preview*")))
    (delete-window win))
  (quit-window))

;;; Preview

(defun toko-tags--preview-buffer ()
  "Return the board of the preview: one sample card.  Make it when necessary."
  (or (get-buffer " *toko tag preview*")
      (with-current-buffer (get-buffer-create " *toko tag preview*")
        (rary-mode)
        ;; The look of a toko board: the card face, no mode line.
        (setq-local rary-text-face 'toko-card
                    mode-line-format nil)
        (let ((rary-inhibit-undo t))
          (rary-add-node :id "sample" :x 0 :y 0 :w 260 :h 100 :title "Sample card"
                         :text "The first line of the card.\nThe second line." :format 'org))
        (current-buffer))))

(defun toko-tags--preview ()
  "Show the style of the tag at point on the sample card, under the list.
This is in `post-command-hook' of the tag list.  It does nothing when
the tag at point did not change."
  (let ((tag (tabulated-list-get-id)))
    (when (and tag (not (equal tag toko-tags--shown)) (get-buffer-window))
      (setq toko-tags--shown tag)
      (let* ((buf (toko-tags--preview-buffer))
             (win (or (get-buffer-window buf)
                      (display-buffer buf '((display-buffer-in-side-window)
                                            (side . bottom) (window-height . 12)
                                            (inhibit-same-window . t))))))
        (with-current-buffer buf
          (let ((rary-inhibit-undo t))
            (rary-update-node "sample" :style (toko-tag-style-resolve (list tag) (toko--dark-p))
                              :title (format "Sample card: %s" tag)))
          (when win
            (with-selected-window win
              (redisplay)
              (apply #'rary-set-view (rary-fit-target 32 1.0)))))))))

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
    ('tags (toko-tags))))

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
