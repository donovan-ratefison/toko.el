;;; toko-import-test.el --- Tests of the import of Toko exports  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The fixtures in test/fixtures/ are
;; small Toko exports written by hand.

;;; Code:

(require 'ert)
(require 'toko-test)
(require 'toko-import)

(defconst toko-import-test--fixtures
  (expand-file-name "fixtures/" (file-name-directory (or load-file-name buffer-file-name)))
  "Directory of the fixture exports.")

(defun toko-import-test--file (name)
  "Return the file name of the fixture NAME."
  (expand-file-name name toko-import-test--fixtures))

(defun toko-import-test--card (title)
  "Return the card plist with TITLE."
  (toko-card (caar (toko--select "SELECT id FROM cards WHERE title = ?" (list title)))))

(defun toko-import-test--board (name)
  "Return the ID of the board NAME."
  (caar (toko--select "SELECT id FROM boards WHERE name = ?" (list name))))

(defun toko-import-test--count (table)
  "Return the number of rows of TABLE (a name of this file)."
  (caar (toko--select (format "SELECT count(*) FROM %s" table))))

(defun toko-import-test--state ()
  "Return the row counts of the tables that an import changes."
  (mapcar #'toko-import-test--count
          '("cards" "boards" "placements" "edges" "history" "threads" "imports")))

(ert-deftest toko-import-test-all-data ()
  "An export of all data gives the boards, cards, tags, places, group, edges and history."
  (toko-test--with-db
    (let* ((result (toko-import-file (toko-import-test--file "toko-export-all.json")))
           (counts (plist-get result :counts))
           (work (toko-import-test--board "Work"))
           (ideas (toko-import-test--board "Ideas"))
           (plan (toko-import-test--card "Plan"))
           (notes (toko-import-test--card "Notes")))
      (should (and work ideas))
      (should (= (alist-get 'boards-made counts) 2))
      (should (= (alist-get 'cards-new counts) 5))
      ;; One card on both boards.
      (should (equal (sort (toko-card-boards (plist-get plan :id)) #'<) (sort (list work ideas) #'<)))
      (should (equal (plist-get plan :tags) ":prompt:code-review:"))
      (should (eq (plist-get plan :format) 'markdown))
      (should (equal (plist-get plan :body) "Plan the **release**."))
      (should (= (plist-get plan :color) (cdr (assoc "Green" rary-colors))))
      (should (= (plist-get plan :created) (float-time (date-to-time "2026-11-02T09:00:00Z"))))
      (should (= (plist-get plan :updated) (float-time (date-to-time "2026-11-05T09:00:00Z"))))
      ;; The history: the old texts, the newest first.
      (should (equal (mapcar #'car (toko-card-history (plist-get plan :id)))
                     '("Plan the work." "Plan.")))
      (should (equal (mapcar #'car (toko-card-history (plist-get notes :id))) '("First notes.")))
      (should (= (alist-get 'revisions counts) 3))
      ;; The archived card.
      (should (plist-get (toko-import-test--card "Old idea") :archived))
      (should-not (plist-get plan :archived))
      ;; The group and its member, at the absolute place.
      (pcase-let ((`(,node ,title ,data ,color)
                   (car (toko--select "SELECT node, title, data, color FROM placements
                                        WHERE board = ? AND kind = 'frame'" (list work)))))
        (should (equal node "f-group"))
        (should (equal title "Reading"))
        (should (equal (toko--json-data data) '(:group t)))
        (should (= color (cdr (assoc "Blue" rary-colors)))))
      (should (equal (car (toko--select "SELECT x, y, data FROM placements WHERE board = ? AND card = ?"
                                        (list work (plist-get notes :id))))
                     '(120.0 440.0 "{\"parent\":\"f-group\"}")))
      ;; The image of the card is in assets/ and at the end of its text.
      (should (string-suffix-p "![](assets/toko-im-1.png)" (plist-get notes :body)))
      (should (file-exists-p (expand-file-name "assets/toko-im-1.png" toko-directory)))
      (should (= (alist-get 'board-images counts) 1))
      ;; The edges: two card links on Work, one board link on Ideas.
      (should (equal (toko--select "SELECT label, kind FROM edges WHERE board = ? ORDER BY id"
                                   (list work))
                     '(("variant of" "dashed") ("copied from" "dashed"))))
      (should (equal (toko--select "SELECT src, dst, label, kind FROM edges WHERE board = ?"
                                   (list ideas))
                     '(("p-ask" "p-reply" "reply" "arrow"))))
      ;; Skipped parts.
      (should (= (alist-get 'labels counts) 1))
      ;; The boards show the cards.
      ;; The archived card keeps its placement, off the board.
      (with-current-buffer (toko-board-buffer work)
        (should (= (length (rary-nodes)) 3))
        (should (rary-group-p "f-group"))
        (should (equal (rary-group-parent "p-notes") "f-group"))
        ;; The link of the archived card shows with the card only.
        (should (= (length (rary-edges)) 1))))))

(ert-deftest toko-import-test-board-export ()
  "An export of one board is imported; a card without a height fits its text."
  (toko-test--with-db
    (let* ((counts (plist-get (toko-import-file (toko-import-test--file "toko-board-solo.json"))
                              :counts))
           (solo (toko-import-test--board "Solo")))
      (should solo)
      (should (= (alist-get 'cards-new counts) 2))
      (should (= (alist-get 'placements counts) 2))
      ;; The automatic title of Toko leaves the body; another first line stays.
      (should (equal (plist-get (toko-import-test--card "First") :body) "One line."))
      (should (string-prefix-p "Line 1\n" (plist-get (toko-import-test--card "Second") :body)))
      (should (= (plist-get (toko-import-test--card "First") :color)
                 (cdr (assoc "Yellow" rary-colors))))
      (let ((hs (toko--select "SELECT h FROM placements WHERE board = ? ORDER BY x" (list solo))))
        (should (cl-every (lambda (r) (and (numberp (car r)) (> (car r) 0))) hs))
        ;; The long text is higher than the short one, at most 200 high.
        (should (< (car (nth 0 hs)) toko-import--max-height))
        (should (= (car (nth 1 hs)) toko-import--max-height)))
      ;; The measure buffer is gone and the view stays empty: the board fits at its first open.
      (should-not (toko--board-buffer solo))
      (should-not (nth 1 (toko--board-row solo))))))

(ert-deftest toko-import-test-reimport ()
  "A second import makes no duplicates; a newer card in the file is updated."
  (toko-test--with-db
    (let ((file (toko-import-test--file "toko-export-all.json")))
      (toko-import-file file)
      (let* ((before (toko-import-test--state))
             (counts (plist-get (toko-import-file file) :counts)))
        (should (equal (toko-import-test--state) before))
        (should (= (alist-get 'cards-unchanged counts) 5))
        (should (= (alist-get 'boards-updated counts) 2))
        (should-not (alist-get 'cards-new counts)))
      ;; A changed export: the card Plan is newer and has a new text.
      (let ((changed (make-temp-file "toko-import-" nil ".json")))
        (unwind-protect
            (progn
              (with-temp-file changed
                (insert-file-contents file)
                (goto-char (point-min))
                (search-forward "Plan the **release**.")
                (replace-match "Plan the **next** release." t t)
                (search-forward "\"updatedAt\": \"2026-11-05T09:00:00.000Z\"")
                (replace-match "\"updatedAt\": \"2026-11-10T09:00:00.000Z\"" t t))
              (let* ((cards (toko-import-test--count "cards"))
                     (counts (plist-get (toko-import-file changed) :counts))
                     (plan (toko-import-test--card "Plan")))
                (should (= (alist-get 'cards-updated counts) 1))
                (should (= (toko-import-test--count "cards") cards))
                (should (equal (plist-get plan :body) "Plan the **next** release."))
                (should (equal (car (car (toko-card-history (plist-get plan :id))))
                               "Plan the **release**."))))
          (delete-file changed))))))

(ert-deftest toko-import-test-name-taken ()
  "A board name that exists gives \"NAME (Toko)\", then \"NAME (Toko 2)\"."
  (toko-test--with-db
    (toko-board-create "Work")
    (toko-board-create "Work (Toko)")
    (toko-import-file (toko-import-test--file "toko-export-all.json"))
    (should (toko-import-test--board "Work (Toko 2)"))
    (should (toko-import-test--board "Ideas"))
    ;; The board of the user does not change.
    (should (= (caar (toko--select "SELECT count(*) FROM placements WHERE board = ?"
                                   (list (toko-import-test--board "Work"))))
               0))))

(ert-deftest toko-import-test-bad-file ()
  "A file that is not a Toko export signals a user error and changes nothing."
  (toko-test--with-db
    (toko-card-create :title "Mine")
    (let ((before (toko-import-test--state))
          (file (make-temp-file "toko-import-" nil ".json")))
      (unwind-protect
          (dolist (text '("not json {" "{\"version\": 1, \"boards\": []}" "[1, 2]"
                          "{\"app\": \"toko\", \"version\": 2, \"boards\": [], \"cards\": []}"))
            (with-temp-file file (insert text))
            (should (equal (cadr (should-error (toko-import-file file) :type 'user-error))
                           "The file is not a Toko export"))
            (should (equal (toko-import-test--state) before)))
        (delete-file file)))))

(ert-deftest toko-import-test-error-rolls-back ()
  "An error in the middle of an import leaves no partial data and no image file."
  (toko-test--with-db
    (toko-card-create :title "Mine")
    (let ((before (toko-import-test--state))
          (place (symbol-function 'toko-import--place))
          (n 0))
      (cl-letf (((symbol-function 'toko-import--place)
                 (lambda (&rest args)
                   (when (= (cl-incf n) 3)
                     (error "Simulated failure"))
                   (apply place args))))
        (should-error (toko-import-file (toko-import-test--file "toko-export-all.json"))))
      (should (= n 3))
      (should (equal (toko-import-test--state) before))
      (should-not (file-exists-p (expand-file-name "assets/toko-im-1.png" toko-directory))))))

(ert-deftest toko-import-test-jpeg-image ()
  "A JPEG image of a card becomes a PNG file in assets/."
  (skip-unless (executable-find "convert"))
  (toko-test--with-db
    (let ((file (make-temp-file "toko-import-" nil ".json")))
      (unwind-protect
          (progn
            (with-temp-file file
              (insert (json-serialize
                       '(:app "toko" :version 1 :boards [] :placements [] :frames []
                         :tags [] :cardTags [] :comments [] :revisions [] :links []
                         :cards [(:id "c-1" :title "Photo" :bodyMd "" :status "draft"
                                  :createdAt "2026-11-02T09:00:00.000Z"
                                  :updatedAt "2026-11-02T09:00:00.000Z")]
                         :images [(:id "im-j" :cardId "c-1"
                                   :dataUrl "data:image/jpeg;base64,/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAACAAIDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAb/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEBAQAAAAAAAAAAAAAAAAAABgf/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwCLAGVxf//Z")]))))
            (toko-import-file file)
            (let ((png (expand-file-name "assets/toko-im-j.png" toko-directory)))
              (should (file-exists-p png))
              (should (equal (with-temp-buffer
                               (set-buffer-multibyte nil)
                               (insert-file-contents-literally png nil 0 8)
                               (buffer-string))
                             "\x89PNG\r\n\x1a\n")))
            (should (equal (plist-get (toko-import-test--card "Photo") :body)
                           "![](assets/toko-im-j.png)")))
        (delete-file file)))))

(ert-deftest toko-import-test-markdown ()
  "The Markdown of Toko becomes the text as typed, except in code blocks."
  ;; Headings, bold, and the escapes of the serializer.
  (should (equal (toko-import--markdown "# Release\n\nThe **main** file is my\\_file.el &amp; 1 &lt; 2.")
                 "# Release\n\nThe **main** file is my_file.el & 1 < 2."))
  ;; A list with a link.
  (should (equal (toko-import--markdown "- read [the docs](https://example.com/a\\_b)\n- run \\*all\\* tests")
                 "- read [the docs](https://example.com/a_b)\n- run *all* tests"))
  ;; A code block keeps its text.
  (should (equal (toko-import--markdown "Run:\n\n```sh\necho a\\_b &amp;\n```\n\nDone\\.")
                 "Run:\n\n```sh\necho a\\_b &amp;\n```\n\nDone.")))

(ert-deftest toko-import-test-answer-thread ()
  "A Herdr reply of Toko gets a thread row: an answer that follows its question."
  (toko-test--with-db
    (toko-import-file (toko-import-test--file "toko-export-all.json"))
    (let ((ask (plist-get (toko-import-test--card "Ask the agent") :id))
          (reply (toko-import-test--card "Reply: Ask the agent")))
      (should (equal (plist-get (toko-thread-row ask) :role) "question"))
      (let ((row (toko-thread-row (plist-get reply :id))))
        (should (equal (plist-get row :role) "answer"))
        (should (equal (plist-get row :parent) ask))
        (should (equal (plist-get row :agent) "claude"))
        (should-not (plist-get row :session)))
      ;; The comment of the reply is at the end of its text.
      (should (string-match-p "## Comments\n\n\\*2026-11-04 [0-9:]+\\*\n\nReply from claude"
                              (plist-get reply :body)))
      ;; The other cards have no thread row.
      (should-not (toko-thread-row (plist-get (toko-import-test--card "Plan") :id))))))

(ert-deftest toko-import-test-open-board-reloads ()
  "An open board of an imported board shows the new cards."
  (toko-test--with-db
    (toko-import-file (toko-import-test--file "toko-board-solo.json"))
    (let ((buf (toko-board-buffer (toko-import-test--board "Solo"))))
      (with-current-buffer buf
        (should (= (length (rary-nodes)) 2)))
      (toko--exec "DELETE FROM placements WHERE node = 'p-solo-2'")
      (toko-import-file (toko-import-test--file "toko-board-solo.json"))
      (with-current-buffer buf
        (should (= (length (rary-nodes)) 2))
        (should (rary-node "p-solo-2"))))))

(ert-deftest toko-import-test-open-board-stack ()
  "An import into an open board keeps its stack collapsed."
  (toko-test--with-db
    (toko-import-file (toko-import-test--file "toko-board-solo.json"))
    (with-current-buffer (toko-board-buffer (toko-import-test--board "Solo"))
      (rary-add-edge "p-solo-1" "p-solo-2")
      (let* ((cards (mapcar (lambda (n) (toko--node-card (rary-node n))) '("p-solo-1" "p-solo-2")))
             (id (toko-stack-collapse "p-solo-1")))
        (toko-import-file (toko-import-test--file "toko-board-solo.json"))
        ;; The reload itself shows the stack, before `toko-cards-changed-hook'.
        (toko-import--refresh (list toko--board) nil)
        (should (rary-node (car (toko-stack--row id))))
        (should (equal (toko-stack-members id) cards))
        (should-not (rary-node "p-solo-1"))
        (should (rary-node "p-solo-2"))
        ;; The edge from the hidden card shows from the stack node.
        (should (cl-find-if (lambda (e) (equal (rary-edge-to e) "p-solo-2")) (rary-edges)))))))

(ert-deftest toko-import-test-summary ()
  "The summary buffer shows the counts and a button per board."
  (toko-test--with-db
    (let* ((file (toko-import-test--file "toko-export-all.json"))
           (result (toko-import-file file)))
      (toko-import--summary file result)
      (with-current-buffer "*toko import*"
        (should (string-match-p "New cards +5" (buffer-string)))
        (should (string-match-p "Labels +1" (buffer-string)))
        (goto-char (point-min))
        (search-forward "Ideas")
        (let ((button (button-at (1- (point)))))
          (should button)
          (button-activate button)))
      (kill-buffer "*toko import*")
      ;; The button opened the board: it is the last opened one.
      (should (toko--board-buffer (toko-import-test--board "Ideas")))
      (should (equal (caar (toko-boards)) (toko-import-test--board "Ideas"))))))

(provide 'toko-import-test)
;;; toko-import-test.el ends here
