;;; toko-emacs-test.el --- Tests of the links of toko with Emacs features  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The tests use the macros of
;; toko-test.el: each test has a new database in a temporary directory.
;; They test the org-protocol capture, the diary sexp `toko-diary' and
;; the completion metadata of the tags and the agents.

;;; Code:

(require 'ert)
(require 'org)
(require 'org-protocol)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-capture)
(require 'toko-remind)
(require 'toko-tags)

;;; org-protocol

(defun toko-emacs-test--card ()
  "Return the plist of the last card."
  (toko-card (caar (toko--select "SELECT id FROM cards ORDER BY rowid DESC LIMIT 1"))))

(ert-deftest toko-emacs-test-protocol-registered ()
  "org-protocol has the handler \"toko\"."
  (should (equal (assoc "toko" org-protocol-protocol-alist)
                 '("toko" :protocol "toko" :function toko-capture-protocol))))

(ert-deftest toko-emacs-test-protocol-org ()
  "The URL of the bookmarklet makes one Org card: a quote and a link, on the board Inbox."
  (toko-test--with-db
    (let ((toko-default-format 'org))
      ;; The encodings of URLSearchParams: + for a space, %XX for the rest.
      (should-not (org-protocol-check-filename-for-protocol
                   "org-protocol://toko?url=https%3A%2F%2Fexample.com%2Fa%3Fq%3D1%2B2&title=A+%5Bb%5D+page&body=Line+one%0ALine+two"
                   nil nil))
      (should (= (caar (toko--select "SELECT count(*) FROM cards")) 1))
      (let ((card (toko-emacs-test--card)))
        (should (equal (plist-get card :title) "A [b] page"))
        (should (eq (plist-get card :format) 'org))
        (should (equal (plist-get card :body)
                       "#+begin_quote\nLine one\nLine two\n#+end_quote\n\n[[https://example.com/a?q=1+2][A [b] page]]"))
        (should (equal (toko-board-name (car (toko-card-boards (plist-get card :id)))) "Inbox"))))))

(ert-deftest toko-emacs-test-protocol-markdown ()
  "In Markdown: each line of the body with \"> \", then a link with escaped brackets."
  (toko-test--with-db
    (let ((toko-default-format 'markdown))
      (should-not (toko-capture-protocol '(:url "https://example.com/a" :title "A [b] page"
                                           :body "Line one\nLine two")))
      (let ((card (toko-emacs-test--card)))
        (should (eq (plist-get card :format) 'markdown))
        (should (equal (plist-get card :body)
                       "> Line one\n> Line two\n\n[A \\[b\\] page](https://example.com/a)"))))))

(ert-deftest toko-emacs-test-protocol-no-body ()
  "An empty body gives only the link.  No title: the URL is the title."
  (toko-test--with-db
    (let ((toko-default-format 'org))
      (toko-capture-protocol '(:url "https://example.com/a" :title "Page" :body ""))
      (should (equal (plist-get (toko-emacs-test--card) :body) "[[https://example.com/a][Page]]"))
      (toko-capture-protocol '(:url "https://example.com/b"))
      (should (equal (plist-get (toko-emacs-test--card) :title) "https://example.com/b"))
      (toko-capture-protocol '(:body "Only text"))
      (let ((card (toko-emacs-test--card)))
        (should (equal (plist-get card :title) "Web capture"))
        (should (equal (plist-get card :body) "#+begin_quote\nOnly text\n#+end_quote"))))))

;;; Diary and Org agenda

(defun toko-emacs-test--at (days hour minute)
  "Return the float time of today plus DAYS at HOUR:MINUTE."
  (pcase-let ((`(,_ ,_ ,_ ,day ,month ,year) (decode-time)))
    (float-time (encode-time (list 0 minute hour (+ day days) month year nil -1 nil)))))

(defun toko-emacs-test--diary (days)
  "Return the value of `toko-diary' for today plus DAYS."
  (pcase-let ((`(,_ ,_ ,_ ,day ,month ,year) (decode-time (toko-emacs-test--at days 12 0))))
    (cl-progv '(date) (list (list month day year))
      (toko-diary))))

(ert-deftest toko-emacs-test-diary ()
  "`toko-diary': the reminder and the scheduled send of the day, sorted by time."
  (toko-test--with-db
    (let* ((parser (toko-card-create :title "Refactor the parser"))
           (docs (toko-card-create :title "Write the docs"))
           (board (toko-board-create "A")))
      (toko--exec "INSERT INTO reminders (card, at) VALUES (?, ?)"
                  (list parser (toko-emacs-test--at 0 10 30)))
      (toko--exec "INSERT INTO scheduled (card, board, agent, context, clear, at)
                   VALUES (?, ?, 'fake', 'card', 0, ?)"
                  (list docs board (toko-emacs-test--at 0 9 15)))
      (toko--exec "INSERT INTO reminders (card, at) VALUES (?, ?)"
                  (list docs (toko-emacs-test--at 2 8 0)))
      (should (equal (toko-emacs-test--diary 0)
                     "09:15 Send to fake: Write the docs\n10:30 Reminder: Refactor the parser"))
      (should-not (toko-emacs-test--diary 1))
      (should (equal (toko-emacs-test--diary 2) "08:00 Reminder: Write the docs"))
      ;; In an Org buffer: a list, with links to the cards.
      (with-temp-buffer
        (org-mode)
        (should (equal (toko-emacs-test--diary 0)
                       (list (format "09:15 Send to fake: [[toko:%s][Write the docs]]" docs)
                             (format "10:30 Reminder: [[toko:%s][Refactor the parser]]" parser)))))
      ;; A new session: toko has not opened the database.  The diary
      ;; reads it and does not open it.
      (toko-close)
      (should (equal (toko-emacs-test--diary 2) "08:00 Reminder: Write the docs"))
      (should-not toko--db))))

(ert-deftest toko-emacs-test-diary-uncache ()
  "After an agenda, the cache of Org forgets the values of `toko-diary' only."
  (let ((org--diary-sexp-entry-cache (make-hash-table :test #'equal)))
    (puthash '("(toko-diary)" "" (12 4 2026)) '("old") org--diary-sexp-entry-cache)
    (puthash '("(org-anniversary 1990 1 2)" "" (12 4 2026)) nil org--diary-sexp-entry-cache)
    (toko-diary--uncache)
    (should (equal (hash-table-keys org--diary-sexp-entry-cache)
                   '(("(org-anniversary 1990 1 2)" "" (12 4 2026)))))))

;;; Completion metadata

(ert-deftest toko-emacs-test-tag-annotation ()
  "`toko-tag-annotation' counts the cards that are not archived."
  (toko-test--with-db
    (toko-card-create :title "One" :tags '("work" "urgent"))
    (toko-card-create :title "Two" :tags '("work"))
    (toko--exec "UPDATE cards SET archived = 1 WHERE id = ?"
                (list (toko-card-create :title "Old" :tags '("work" "urgent"))))
    (should (equal (toko-tag-annotation "work") "  2 cards"))
    (should (equal (toko-tag-annotation "urgent") "  1 card"))
    (should (eq (get-text-property 1 'face (toko-tag-annotation "work")) 'completions-annotations))
    (let ((metadata (completion-metadata "" (toko-tag-table) nil)))
      (should (eq (completion-metadata-get metadata 'category) 'toko-tag))
      (should (eq (completion-metadata-get metadata 'annotation-function) #'toko-tag-annotation)))))

(ert-deftest toko-emacs-test-agent-read ()
  "The agent read has the category `toko-agent' and the annotation KIND · MODEL · DIRECTORY."
  (toko-test--with-db
    (let ((toko-agents '(("fake" :kind plain :program "cat" :directory "/tmp/fake")
                         ("other" :kind plain :program "cat" :directory "/tmp/other")))
          table)
      (toko-set-setting "send:fake" '(:model "opus"))
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt collection &rest _) (setq table collection) "other")))
        (should (equal (toko-agent--read) "other")))
      (let ((metadata (completion-metadata "" table nil)))
        (should (eq (completion-metadata-get metadata 'category) 'toko-agent))
        (let ((note (funcall (completion-metadata-get metadata 'annotation-function) "fake")))
          (should (equal note "  plain · opus · /tmp/fake"))
          (should (eq (get-text-property 1 'face note) 'completions-annotations)))
        (should (equal (funcall (completion-metadata-get metadata 'annotation-function) "other")
                       "  plain · /tmp/other"))))))

(provide 'toko-emacs-test)
;;; toko-emacs-test.el ends here
