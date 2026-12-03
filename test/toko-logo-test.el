;;; toko-logo-test.el --- Tests of the animated logo of toko  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run in batch with `make test'.

;;; Code:

(require 'ert)
(require 'dom)
(require 'toko-logo)

(defun toko-logo-test--dom (svg)
  "Return the DOM of the text SVG, read as XML."
  (with-temp-buffer
    (insert svg)
    (libxml-parse-xml-region (point-min) (point-max))))

(defun toko-logo-test--fire (dom)
  "Return the opacities of the fire group and of the heat group of DOM."
  (mapcar (lambda (g) (string-to-number (dom-attr g 'opacity)))
          (dom-search dom (lambda (n) (and (eq (dom-tag n) 'g) (dom-attr n 'opacity)
                                           (dom-by-tag n 'ellipse))))))

(defun toko-logo-test--pupils (dom)
  "Return the opacities of the pupils of DOM."
  (mapcar (lambda (c) (string-to-number (dom-attr c 'opacity)))
          (dom-search dom (lambda (n) (and (eq (dom-tag n) 'circle) (equal (dom-attr n 'r) "11"))))))

(ert-deftest toko-logo-test-svg ()
  "The logo is good XML, violet, at rest without fire, and with eyes in the swap."
  (skip-unless (libxml-available-p))
  (let ((rest (toko-logo-svg 0 0 0 0 nil "#09090b"))
        (lit (toko-logo-svg 1 1 1 0.3 nil "#fafafa"))
        (swap (toko-logo-svg 1 1 1 0.3 1.3 "#09090b")))
    (dolist (svg (list rest lit swap))
      (let ((dom (toko-logo-test--dom svg)))
        (should (eq (dom-tag dom) 'svg))
        (should (equal (dom-attr dom 'viewBox) "-4 -9 119 34"))
        (should (equal (length (dom-by-tag dom 'circle)) 4)))
      (should (string-search "#6b3fa0" svg))
      (dolist (old '("#b8502b" "#c4602f" "#df8a3e" "#f0c06a" "#f7dc9a" "#f5a54a"
                     "#a5432a" "#d9793a" "#f7c66a" "#f29a45"))
        (should-not (string-search old svg))))
    ;; At rest: no fire, no heat, no pupils.
    (should (equal (toko-logo-test--fire (toko-logo-test--dom rest)) '(0.0 0.0)))
    (should (equal (toko-logo-test--pupils (toko-logo-test--dom rest)) '(0 0)))
    (should (string-search "stroke=\"#09090b\"" rest))
    ;; Full fire, in the ink of a dark board.
    (should (equal (toko-logo-test--fire (toko-logo-test--dom lit)) '(1.0 1.0)))
    (should (string-search "stroke=\"#fafafa\"" lit))
    ;; 1.3 s in the swap: the two O look left, with their pupils.
    (should (equal (toko-logo-test--pupils (toko-logo-test--dom swap)) '(1.0 1.0)))
    (should (string-search "translate(130.00 0.00)" swap))))

(ert-deftest toko-logo-test-bezier ()
  "The cubic-bezier curves give the values of CSS."
  (should (= (toko-logo--bezier toko-logo--ease -1) 0))
  (should (= (toko-logo--bezier toko-logo--ease 0) 0))
  (should (= (toko-logo--bezier toko-logo--ease 1) 1))
  (should (= (toko-logo--bezier toko-logo--ease 2) 1))
  (should (< (abs (- (toko-logo--bezier '(0 0 1 1) 0.3) 0.3)) 1e-4))
  (should (< (abs (- (toko-logo--bezier toko-logo--ease-in-out 0.5) 0.5)) 1e-4))
  ;; CSS `ease' at the half time.
  (should (< (abs (- (toko-logo--bezier toko-logo--ease 0.5) 0.8024)) 1e-3)))

(defmacro toko-logo-test--with-panel (&rest body)
  "Run BODY in a buffer with the welcome panel, a clock `now' and no rary.
`spec' is the spec of the panel that shows, `frames' the number of
images that the logo sent."
  (declare (indent 0) (debug t))
  `(with-temp-buffer
     (let* ((now 0.0)
            (frames 0)
            (spec (list :title "Welcome" :banner (list :svg (toko-logo-svg 0 0 0 0 nil "#000000") :height 88)))
            (toko-logo--clock (lambda () now)))
       (ignore now frames spec)
       (cl-letf (((symbol-function 'rary-panel) (lambda () spec))
                 ((symbol-function 'rary-panel-set-banner) (lambda (_svg) (cl-incf frames))))
         (unwind-protect (progn ,@body)
           (toko-logo-reset))))))

(ert-deftest toko-logo-test-fire ()
  "The fire grows on the banner, stays 0.8 s, then goes down in 25 s."
  (toko-logo-test--with-panel
    ;; Another element of the panel does nothing.
    (toko-logo--hover-fn '(panel button close) 1 1)
    (should (eq toko-logo--fire 'out))
    (should-not toko-logo--timer)
    ;; On the banner: the fire is lit and the letters swap.
    (toko-logo--hover-fn '(panel banner) 1 1)
    (should (eq toko-logo--fire 'lit))
    (should (equal toko-logo--swap 0.0))
    (should (timerp toko-logo--timer))
    (setq now 0.5)
    (toko-logo--tick)
    (should (= frames 1))
    ;; The pointer leaves: the fire stays lit 0.8 s.
    (setq now 1.0)
    (toko-logo--hover-fn nil nil nil)
    (setq now 1.7)
    (toko-logo--tick)
    (should (eq toko-logo--fire 'lit))
    ;; A new hover in the 0.8 s: it stays lit, and the swap does not start again.
    (toko-logo--hover-fn '(panel banner) 1 1)
    (should (eq toko-logo--fire 'lit))
    (should (equal toko-logo--swap 0.0))
    (setq now 2.0)
    (toko-logo--hover-fn nil nil nil)
    (setq now 2.7)
    (toko-logo--tick)
    (should (eq toko-logo--fire 'lit))
    (should (< (abs (- (car (toko-logo--values now)) 1)) 1e-6))
    ;; 0.8 s after the pointer left: the fire goes down.
    (setq now 2.9)
    (toko-logo--tick)
    (should (eq toko-logo--fire 'dying))
    (should (> (car (toko-logo--values now)) 0.9))
    (setq now 27.7)
    (toko-logo--tick)
    (should (eq toko-logo--fire 'dying))
    (should (timerp toko-logo--timer))
    ;; 25.8 s after the pointer left: the fire is out and the timer stops.
    (setq now 27.9)
    (toko-logo--tick)
    (should (eq toko-logo--fire 'out))
    (should (equal (toko-logo--values now) '(0.0 0.0 0.0)))
    (should-not toko-logo--timer)))

(ert-deftest toko-logo-test-stop ()
  "The animation stops when the panel changes, and after an error."
  (toko-logo-test--with-panel
    (toko-logo--hover-fn '(panel banner) 1 1)
    (should (timerp toko-logo--timer))
    (setq spec (list :title "Boards"))
    (toko-logo--tick)
    (should-not toko-logo--timer)
    (should (eq toko-logo--fire 'out))
    (should-not toko-logo--swap))
  (toko-logo-test--with-panel
    (toko-logo--hover-fn '(panel banner) 1 1)
    (cl-letf (((symbol-function 'rary-panel-set-banner) (lambda (_svg) (error "No banner")))
              ((symbol-function 'message) #'ignore))
      (toko-logo--tick))
    (should-not toko-logo--timer)))

(provide 'toko-logo-test)
;;; toko-logo-test.el ends here
