;;; toko-remote-test.el --- Tests of the agents on another machine  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.  An agent with a remote :directory
;; runs on that machine through TRAMP.  The unit tests replace the
;; functions that would connect.  The real run uses the TRAMP method
;; "mock" of the tests of TRAMP: a local shell that TRAMP sees as a
;; remote machine.  Each test has a new database in a temporary
;; directory (the macros of toko-test.el).

;;; Code:

(require 'ert)
(require 'tramp)
(require 'toko-test (expand-file-name "toko-test" (file-name-directory (macroexp-file-name))))

(defmacro toko-remote-test--with-mock (&rest body)
  "Run BODY with the TRAMP method \"mock\": /mock::DIR is DIR on this machine.
Close the connections at the end."
  (declare (indent 0) (debug t))
  `(let ((tramp-methods (cons `("mock"
                                (tramp-login-program ,tramp-default-remote-shell)
                                (tramp-login-args (("-i")))
                                (tramp-remote-shell ,tramp-default-remote-shell)
                                (tramp-remote-shell-args ("-c"))
                                (tramp-connection-timeout 10))
                              tramp-methods))
         (tramp-default-host-alist (cons `("\\`mock\\'" nil ,(system-name)) tramp-default-host-alist))
         (tramp-verbose 0))
     (unwind-protect
         (progn ,@body)
       (tramp-cleanup-all-connections))))

(ert-deftest toko-remote-test-check ()
  "A remote directory: the program is looked for on that machine, the question shows the host."
  (toko-test--with-db
    (let ((toko-agent--confirmed nil)
          (asked nil)
          (found nil))
      (cl-letf (((symbol-function 'file-directory-p) (lambda (_) t))
                ((symbol-function 'executable-find)
                 (lambda (program &optional remote)
                   (push (list program remote default-directory) found)
                   "/usr/bin/pi"))
                ((symbol-function 'yes-or-no-p) (lambda (prompt) (push prompt asked) t)))
        (should (equal (toko-agent--check '(:kind pi :program "pi" :directory "/ssh:tower:/srv/app"))
                       "/ssh:tower:/srv/app/"))
        (should (equal (car found) '("pi" t "/ssh:tower:/srv/app/")))
        (should (string-match-p "in /ssh:tower:/srv/app/" (car asked)))
        ;; The table agents: the program is looked for on that machine too.
        (toko-agent-add "pi-tower" 'pi :directory "/ssh:tower:/srv/app")
        (should (equal (car found) '("pi" t "/ssh:tower:/srv/app/")))
        (should (equal (plist-get (toko-agent--def "pi-tower") :directory) "/ssh:tower:/srv/app")))
      ;; A program that the machine does not have.
      (cl-letf (((symbol-function 'file-directory-p) (lambda (_) t))
                ((symbol-function 'executable-find) (lambda (&rest _) nil)))
        (should (equal (cadr (should-error (toko-agent--check '(:kind pi :program "pi"
                                                                     :directory "/ssh:tower:/srv/app"))
                                           :type 'user-error))
                       "The program pi is not on the PATH of /ssh:tower:"))))))

(ert-deftest toko-remote-test-process ()
  "The process has :file-handler t; a remote run gets no TOKO_DB and reads its prompt from a file."
  (toko-test--with-db
    (pcase-let ((`(,buf ,q) (toko-test--agent-board)))
      (toko-test--with-fake-claude
        (let ((toko-agent-notify 'never)
              (made nil)
              (make (symbol-function 'make-process)))
          (cl-letf (((symbol-function 'make-process)
                     (lambda (&rest args)
                       (push (list args default-directory process-environment) made)
                       (apply make args))))
            (with-current-buffer buf
              (toko-send-to-agent (rary-node q) "fake")
              (should (toko-test--wait (lambda () (toko-thread-children (toko--node-card (rary-node q))))))))
          (pcase-let ((`(,args ,_dir ,env) (car (last made))))
            (should (eq (plist-get args :file-handler) t))
            (should (member (concat "TOKO_DB=" (expand-file-name "toko.db" toko-directory)) env))
            (should (equal (plist-get args :command)
                           (cons toko-test--fake-agent
                                 (toko-agent-command '(:kind claude) nil nil nil))))))))))

(ert-deftest toko-remote-test-run ()
  "A real run of a plain agent through TRAMP: the prompt, no TOKO_DB, the remote folder."
  (toko-remote-test--with-mock
    (toko-test--with-db
      (pcase-let* ((dir (file-name-as-directory (make-temp-file "toko-remote-" t)))
                   (`(,buf ,q) (toko-test--agent-board)))
        (unwind-protect
            (toko-test--with-fake-claude
              (let ((toko-agents `(("mock" :kind plain :program "sh" :directory ,(concat "/mock::" dir)
                                    :args ("-c" "cat; echo; printf '%s|' \"${TOKO_DB-unset}\"; pwd"))))
                    (toko-agent-notify 'never))
                (with-current-buffer buf
                  ;; A remote agent cannot read the images: the link stays.
                  (rary-update-node q :text "Split it.\n[[file:assets/x.png]]")
                  (toko-send-to-agent (rary-node q) "mock")
                  (should (toko-test--wait (lambda () (toko-thread-children (toko--node-card (rary-node q))))
                                           20))
                  (let ((answer (car (toko-thread-children (toko--node-card (rary-node q))))))
                    (should (equal (plist-get (toko-card answer) :body)
                                   (format "Refactor the parser\n\nSplit it.\n[[file:assets/x.png]]\nunset|%s"
                                           (directory-file-name dir))))
                    ;; No snapshot of a remote folder: no Review changes.
                    (should-not (toko-agent-card-changes answer))
                    ;; The prompt file is gone.
                    (should-not (file-expand-wildcards (expand-file-name "toko-prompt-*"
                                                                         temporary-file-directory)))))))
          (delete-directory dir t))))))

(provide 'toko-remote-test)
;;; toko-remote-test.el ends here
