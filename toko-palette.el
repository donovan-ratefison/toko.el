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
;; The cards come from the FTS5 search of toko (`toko-search').  The
;; agents are the agents of toko, then the agent terminals of hc
;; ("Send to herdr-core · WHERE") of the last list of hc: the palette
;; lists the terminals again in the background when it opens.

;;; Code:

(require 'cl-lib)
(require 'toko)
(require 'rary-panel)

(declare-function toko-agent-list "toko-agent" ())
(declare-function toko-agent-selected-cards "toko-agent" ())
(declare-function toko-herdr-agent-terminals "toko-herdr-agent" ())
(declare-function toko-herdr-agent-refresh "toko-herdr-agent" (&optional then))
(declare-function toko-herdr-agent-key "toko-herdr-agent" (address))
(declare-function toko-herdr-agent--where "toko-herdr-agent" (term))

(defconst toko-palette-commands
  `((rary-new-node "New card")
    ,@(cl-loop for (_ label command _ . props) in toko--actions
               unless (memq 'palette (plist-get props :not))
               collect (list command label (plist-get props :key)))
    (toko-paste-image "Paste image into the card")
    (toko-yank "Paste")
    (toko-tags "Tag list...")
    (toko-legend "Tag legend")
    (toko-library "Library")
    (toko-find "Find a card...")
    (toko-board-text "Board as text")
    (rary-search "Search the board...")
    (toko-goto-latest "Go to latest card")
    (toko-boards-panel "Boards")
    (toko-look "Board look")
    (toko-tidy-board "Tidy board")
    (toko-toggle-appearance "Light or dark appearance")
    (toko-threads "Threads of the agents")
    (toko-runs "Running sends")
    (toko-scheduled "Scheduled sends")
    (toko-tasks "Show the tasks")
    (toko-tasks-next "Open the next answer or reminder")
    (toko-toggle-archived "Show or hide the archived cards")
    (toko-toggle-minimap "Show or hide the minimap")
    (toko-archive-done "Archive done cards")
    (toko-capture "Capture text")
    (toko-capture-buffer "New card from a buffer...")
    (toko-capture-file "New card from a file...")
    (toko-import "Import board (toko.el or Toko app)...")
    (toko-export-board "Export this board...")
    (toko-backup-now "Back up the database now")
    (toko-set-board-directory "Agent directory of this board...")
    (toko-help "Help")
    (toko-agent-guide "Open the agent guide"))
  "The actions of the palette: (COMMAND TITLE KEYS), in their order.
The card actions come from `toko--actions'.  The badge is the key of
KEYS, else of COMMAND, in `toko-board-mode-map' (see `toko--key').")

(defvar-local toko-palette--query ""
  "In a board buffer, the text of the search field of the palette.")

(defun toko-palette--match (query text)
  "Return non-nil when each word of QUERY starts a word of TEXT, without case.
For example \"tag li\" matches \"Tag list...\"."
  (let ((words (split-string (downcase text) "[^[:alnum:]]+" t)))
    (cl-every (lambda (q) (cl-some (lambda (w) (string-prefix-p q w)) words))
              (split-string (downcase query) "[^[:alnum:]]+" t))))

(defun toko-palette--rows (query)
  "Return the rows of the palette for QUERY: actions, agents, boards, cards.
A row value is (action . COMMAND), (agent . NAME), (board . ID) or
\(card . ID).  NAME can be the key of a terminal of hc (see
toko-herdr-agent.el)."
  (let ((selected (length (toko-agent-selected-cards))))
    (append
     (cl-loop for (command title keys) in toko-palette-commands
              when (toko-palette--match query title)
              collect (list :value (cons 'action command) :title title
                            :badge (toko--key (or keys command))))
     (cl-loop for (name) in (toko-agent-list)
              for title = (concat "Send to " name)
              when (toko-palette--match query title)
              collect (list :value (cons 'agent name) :title title
                            ;; No detail: the rows of the list stay one line high.
                            :badge (if (> selected 0) (toko--count selected "card") "Select a card first")
                            :disabled (= selected 0)))
     ;; The agent terminals of the last list of hc: the palette never waits for hc.
     (cl-loop for term in (toko-herdr-agent-terminals)
              for title = (concat "Send to herdr-core · " (toko-herdr-agent--where term))
              when (toko-palette--match query title)
              collect (list :value (cons 'agent (toko-herdr-agent-key (plist-get term :address)))
                            :title title
                            :badge (if (> selected 0) (toko--count selected "card") "Select a card first")
                            :disabled (= selected 0)))
     (cl-loop for (id name count) in (toko--board-counts)
              when (toko-palette--match query name)
              collect (list :value (cons 'board id) :title name
                            :badge (concat (toko--count count "card") (and (eql id toko--board) " · Open"))))
     (unless (string-blank-p query)
       (mapcar (lambda (c)
                 (let ((excerpt (toko-excerpt c))
                       (tags (toko-tags-list (plist-get c :tags))))
                   (list :value (cons 'card (plist-get c :id))
                         :title (if (string-empty-p (plist-get c :title)) "(no title)" (plist-get c :title))
                         :detail (cond ((not (string-empty-p excerpt)) excerpt)
                                       (tags (mapconcat (lambda (tag) (concat "#" tag)) tags " ")))
                         :badge (and (toko--card-node (plist-get c :id)) "On this board"))))
               (toko-search query :limit 8))))))

(defun toko-palette--spec ()
  "Return the panel spec of the palette for `toko-palette--query'."
  (let ((rows (toko-palette--rows toko-palette--query)))
    (list :title "Command palette"
          :icon (toko--icon "search")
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
  ;; The terminals of hc come later: the rows change while the palette shows.
  (let ((board (current-buffer)))
    (toko-herdr-agent-refresh
     (lambda ()
       (when (buffer-live-p board)
         (with-current-buffer board
           (when (equal (plist-get (rary-panel) :title) "Command palette")
             (rary-panel-update (toko-palette--spec))))))))
  (rary-panel-edit 'query))

(provide 'toko-palette)
;;; toko-palette.el ends here
