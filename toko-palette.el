;;; toko-palette.el --- The command palette of a toko board  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Donovan
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `toko-palette' (C-k on a board, or "Command palette..." in the
;; context menu of the board background) shows a panel with a search
;; field over the actions of the board, the boards, the cards and the
;; agents.  The rows come in groups in a fixed order: actions, agents,
;; boards, then cards.  A row has its title and a badge (the key of an
;; action, the card count of a board); a card also has its excerpt under
;; it.  The field filters as you type, the arrows move, RET runs, Esc
;; closes.
;;
;; The cards come from the FTS5 search of toko (`toko-search').

;;; Code:

(require 'cl-lib)
(require 'toko)
(require 'rary-panel)

(declare-function toko-agent-list "toko-agent" ())
(declare-function toko-agent-selected-cards "toko-agent" ())

(defconst toko-palette-commands
  '((rary-new-node "New card")
    (toko-send-to-agent "Send to agent...")
    (toko-send-now "Send with the last choices")
    (toko-send-later "Send later...")
    (toko-send-each "Send each card to the agent of its tag...")
    (toko-set-tags "Tags of the card...")
    (toko-tags "Tags: colors and styles")
    (toko-legend "Tag legend")
    (toko-library "Library")
    (toko-find "Find a card...")
    (toko-boards-panel "Boards")
    (toko-look "Board look")
    (toko-tidy-board "Tidy the board")
    (toko-toggle-appearance "Light or dark appearance")
    (toko-thread "View thread")
    (toko-threads "Threads of the agents")
    (toko-runs "Running sends")
    (toko-scheduled "Scheduled sends")
    (toko-history "History of the card")
    (toko-review-changes "Review changes of the selected answer")
    (toko-agent-open-terminal "Open the conversation in a terminal")
    (toko-stack-collapse "Collapse the chain into a stack")
    (toko-copy-text "Copy text")
    (toko-copy-image "Copy image")
    (toko-paste-image "Paste image into the card")
    (toko-archive "Archive")
    (toko-restore "Restore")
    (toko-toggle-archived "Show or hide the archived cards")
    (toko-toggle-minimap "Show or hide the minimap")
    (toko-archive-done "Archive the done cards")
    (toko-remove-from-board "Remove from the board")
    (toko-capture "Capture text")
    (toko-import "Import from Toko")
    (toko-set-board-directory "Agent directory of this board...")
    (toko-help "Help")
    (toko-agent-guide "Open the agent guide"))
  "The actions of the palette: (COMMAND TITLE), in their order.
The key of a command is its key in `toko-board-mode-map'.")

(defconst toko-palette-card-limit 8 "The number of cards that the palette shows at most.")

(defconst toko-palette--icon (expand-file-name "search.svg" toko--icons)
  "Icon of the palette panel.")

(defvar-local toko-palette--query ""
  "In a board buffer, the text of the search field of the palette.")

(defun toko-palette--match (query text)
  "Return non-nil when each word of QUERY starts a word of TEXT, without case.
For example \"tag col\" matches \"Tags: colors and styles\"."
  (let ((words (split-string (downcase text) "[^[:alnum:]]+" t)))
    (cl-every (lambda (q) (cl-some (lambda (w) (string-prefix-p q w)) words))
              (split-string (downcase query) "[^[:alnum:]]+" t))))

(defun toko-palette--key-label (keys)
  "Return the key sequence KEYS as a badge text: \"Shift Del\" for S-<delete>.
A simple key such as \"n\" or \"#\" stays as it is."
  (let ((case-fold-search nil)
        (s (key-description keys)))
    (dolist (re '(("\\_<C-" . "Ctrl ") ("\\_<M-" . "Alt ") ("\\_<S-" . "Shift ") ("\\_<s-" . "Super ")
                  ("<delete>" . "Del") ("<backspace>" . "Backspace") ("<return>" . "Return")))
      (setq s (replace-regexp-in-string (car re) (cdr re) s t)))
    (replace-regexp-in-string "<\\([^>]+\\)>" (lambda (m) (capitalize (match-string 1 m))) s t)))

(defun toko-palette--rows (query)
  "Return the rows of the palette for the text QUERY.
The groups come in this order: actions, agents, boards, cards.  A row
value is (KIND . X): (action . COMMAND), (agent . NAME),
\(board . ID) or (card . ID)."
  (let ((selected (length (toko-agent-selected-cards))))
    (append
     (cl-loop for (command title) in toko-palette-commands
              when (toko-palette--match query title)
              collect (list :value (cons 'action command) :title title
                            :badge (when-let* ((keys (where-is-internal command toko-board-mode-map t)))
                                     (toko-palette--key-label keys))))
     (cl-loop for (name) in (toko-agent-list)
              for title = (concat "Send to " name)
              when (toko-palette--match query title)
              collect (list :value (cons 'agent name) :title title
                            ;; No detail: the rows of the list stay one line high.
                            :badge (if (> selected 0)
                                       (format "%d %s" selected (if (= selected 1) "card" "cards"))
                                     "Select a card first")
                            :disabled (= selected 0)))
     (cl-loop for (id name count)
              in (toko--select "SELECT b.id, b.name, count(p.card) FROM boards b
                                  LEFT JOIN placements p ON p.board = b.id
                                GROUP BY b.id ORDER BY b.opened DESC, b.id")
              when (toko-palette--match query name)
              collect (list :value (cons 'board id) :title name
                            :badge (concat (format "%d %s" count (if (= count 1) "card" "cards"))
                                           (and (eql id toko--board) " · Open"))))
     (unless (string-blank-p query)
       (mapcar (lambda (c)
                 (let ((excerpt (toko-excerpt c))
                       (tags (toko-tags-list (plist-get c :tags))))
                   (list :value (cons 'card (plist-get c :id))
                         :title (if (string-empty-p (plist-get c :title)) "(no title)" (plist-get c :title))
                         :detail (cond ((not (string-empty-p excerpt)) excerpt)
                                       (tags (mapconcat (lambda (tag) (concat "#" tag)) tags " ")))
                         :badge (and (toko--card-node (plist-get c :id)) "On this board"))))
               (toko-search query :limit toko-palette-card-limit))))))

(defun toko-palette--spec ()
  "Return the panel spec of the palette for `toko-palette--query'."
  (let ((rows (toko-palette--rows toko-palette--query)))
    (list :title "Command palette"
          :icon toko-palette--icon
          :width 560
          :focus 'query
          :sections
          `((:items ((:type field :key query :list pick :submit t :prompt "Search"
                      :value ,toko-palette--query
                      :placeholder "Search actions, boards, cards and agents")
                     ,(if rows
                          `(:type choice :key pick :radio nil
                            :value ,(plist-get (cl-find-if-not (lambda (r) (plist-get r :disabled)) rows)
                                               :value)
                            :rows ,rows)
                        '(:type text :face dim :text "Nothing matches.")))))
          :buttons '((:key close :label "Close" :hint "Esc")
                     (:key run :label "Run" :hint "RET" :primary t)))))

(defun toko-palette-run (value)
  "Run the palette row VALUE, a cons (KIND . X), on the current board.
An action runs its command.  An agent gets the selected cards.  A
board opens.  A card shows: on this board it is selected, else it is
placed (`toko-place-card')."
  ;; A run after a click must not open a dialog box (`yes-or-no-p').
  (let ((use-dialog-box nil))
    (pcase value
      (`(action . ,command) (call-interactively command))
      (`(agent . ,name)
       (require 'toko-agent)
       (let ((nodes (toko-agent-selected-cards)))
         (unless nodes
           (user-error "Select a card"))
         (toko-flush)
         (toko-send-to-agent (if (cdr nodes) nodes (car nodes)) name)))
      (`(board . ,id) (toko-switch-board id))
      (`(card . ,id) (toko-place-card id)))))

(defun toko-palette--callback (action values)
  "Answer the ACTION of the palette with its VALUES.
A new search text filters the rows.  A click on a row runs it; a key
that moves in the list only selects it, and RET runs it."
  (let ((pick (alist-get 'pick values))
        (query (or (alist-get 'query values) "")))
    (pcase action
      ('change (cond ((not (equal query toko-palette--query))
                      (setq toko-palette--query query)
                      (rary-panel-update (toko-palette--spec)))
                     ((and pick (mouse-event-p last-input-event))
                      (rary-hide-panel)
                      (toko-palette-run pick))))
      ('run (when pick (toko-palette-run pick))))))

;;;###autoload
(defun toko-palette ()
  "Show the command palette of the board: actions, boards, cards and agents.
Type to filter, move with the arrows, RET runs the selected row, Esc
closes."
  (interactive)
  (toko--board-check)
  ;; The card counts of the boards come from the database.
  (toko-flush)
  (setq toko-palette--query "")
  (rary-show-panel (toko-palette--spec) #'toko-palette--callback)
  (rary-panel-edit 'query))

(provide 'toko-palette)
;;; toko-palette.el ends here
