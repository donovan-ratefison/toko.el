;;; toko-tidy-test.el --- Tests of the edge states  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  The colors of the edges of the
;; sends (`toko-agent--color-edges').  Each test has a new database in
;; a temporary directory (the macros of toko-test.el).

;;; Code:

(require 'ert)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))
(require 'toko-send-test (expand-file-name "toko-send-test" (file-name-directory (macroexp-file-name))))

;;; The state of a send on its edge

(defun toko-tidy-test--color (state)
  "Return the color of STATE in the current look."
  (toko-agent--status-color (nth 2 (assq state toko-agent--status-looks)) (toko-dark-p)))

(defun toko-tidy-test--edge-to (node)
  "Return the first edge to NODE."
  (cl-find node (rary-edges) :key #'rary-edge-to :test #'equal))

(ert-deftest toko-tidy-test-answered-color ()
  "A running send has the accent on its flow edge; the answer edge is green, also in the database."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((live (toko-send-to-agent (rary-node q) "fake"))
                 (edge (toko-tidy-test--edge-to live)))
            (should (eq (rary-edge-kind edge) 'flow))
            (should (eql (rary-edge-color edge) (toko-tidy-test--color 'running)))
            (should (toko-test--wait (lambda () (null (rary-node live)))))
            (let ((edge (toko-tidy-test--edge-to (rary-node-id (toko-test--answer-node q)))))
              (should (eql (rary-edge-color edge) (toko-tidy-test--color 'answered)))
              (should (eql (plist-get (rary-edge-data edge) :toko-color) (rary-edge-color edge)))
              (toko-flush)
              (should (eql (caar (toko--select "SELECT color FROM edges")) (rary-edge-color edge))))))))))

(ert-deftest toko-tidy-test-choose-color ()
  "An answer with choices is amber; it is green after a choice."
  (toko-send-test--with-choice-answer
    (let ((edge (toko-tidy-test--edge-to answer)))
      (should (eql (rary-edge-color edge) (toko-tidy-test--color 'choose)))
      (let ((reply (toko-agent-choose answer 1)))
        (should (eql (rary-edge-color edge) (toko-tidy-test--color 'answered)))
        (should (toko-send-test--wait-answers reply 1))))))

(ert-deftest toko-tidy-test-failed-color ()
  "A failed send has a red dashed edge."
  (toko-test--with-db
    (pcase-let* ((`(,buf ,q) (toko-test--agent-board))
                 (toko-agents `(("fake" :kind plain :program ,toko-test--fake-agent)))
                 (toko-agent--confirmed nil)
                 (process-environment (append '("FAKE_AGENT_DELAY=0" "FAKE_AGENT_FAIL=1")
                                              process-environment)))
      (with-current-buffer buf
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
          (let* ((live (toko-send-to-agent (rary-node q) "fake"))
                 (run (gethash live toko-agent--runs))
                 (edge (toko-tidy-test--edge-to live)))
            (should (toko-test--wait (lambda () (eq (rary-edge-kind edge) 'dashed))))
            (should-not (process-live-p (plist-get run :process)))
            (should (eql (rary-edge-color edge) (toko-tidy-test--color 'failed)))
            (toko-agent-stop live)))))))

(ert-deftest toko-tidy-test-user-color ()
  "A color of the user stays; a toko color follows the light or dark look."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (with-current-buffer buf
          (let* ((a (toko--card-node (toko-test--send q)))
                 (edge (toko-tidy-test--edge-to (rary-node-id a))))
            (toko-set-appearance 'dark)
            (should (eql (rary-edge-color edge) (toko-agent--status-color "emerald" t)))
            (toko-set-appearance 'light)
            (should (eql (rary-edge-color edge) (toko-agent--status-color "emerald" nil)))
            (rary-update-edge (rary-edge-id edge) :color #x123456)
            (toko-agent--color-edges)
            (toko-set-appearance 'dark)
            (should (eql (rary-edge-color edge) #x123456))
            (let ((toko-agent-status-colors nil))
              (toko-agent--color-edges))
            (should (eql (rary-edge-color edge) #x123456))))))))

(ert-deftest toko-tidy-test-option-and-reopen ()
  "With `toko-agent-status-colors' nil an answer edge has no color; a board that opens gets the colors."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (let ((board (buffer-local-value 'toko--board buf))
              (a nil))
          (with-current-buffer buf
            (let ((toko-agent-status-colors nil))
              (setq a (toko-test--send q))
              (should-not (rary-edge-color (toko-tidy-test--edge-to (rary-node-id (toko--card-node a)))))))
          (let ((kill-buffer-query-functions nil))
            (kill-buffer buf))
          (should-not (caar (toko--select "SELECT color FROM edges")))
          (with-current-buffer (toko-open-board board)
            (should (eql (rary-edge-color (toko-tidy-test--edge-to (rary-node-id (toko--card-node a))))
                         (toko-tidy-test--color 'answered)))))))))

(provide 'toko-tidy-test)
;;; toko-tidy-test.el ends here
