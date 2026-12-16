;;; ewm-distro-tests.el --- EWM starts in the Emacs of a distribution  -*- lexical-binding: t; -*-

;; Run by nix/distro-test.nix inside a container of each distribution, in the
;; Emacs that the launcher started:
;;
;;   resources/ewm -l tests/ewm-distro-tests.el -f ewm-distro-tests-run

(require 'lisp-mnt)
(require 'seq)

(defvar ewm--compositor-ready)
(declare-function ewm-version "ewm-core")
(declare-function ewm-get-active-outputs "ewm-core")
(declare-function ewm--strip-frames "ewm-frame")

(defun ewm-distro-tests--say (format &rest args)
  "Print FORMAT with ARGS to stderr, `message' goes to the frame once one exists."
  (princ (concat (apply #'format format args) "\n") #'external-debugging-output))

(defun ewm-distro-tests-run ()
  "Check that EWM started and put a frame on an output, then exit with the verdict."
  (condition-case err
      (let ((lisp (lm-version (locate-library "ewm.el"))))
        (unless (version= lisp (ewm-version))
          (error "The Lisp is %s and the module %s" lisp (ewm-version)))
        (unless ewm--compositor-ready
          (error "The compositor did not start"))
        (with-timeout (30 (error "No output got a frame"))
          (while (not (seq-some #'ewm--strip-frames (ewm-get-active-outputs)))
            (sleep-for 0.1)))
        (ewm-distro-tests--say "PASS EWM %s starts in Emacs %s" (ewm-version) emacs-version)
        (kill-emacs 0))
    (error
     (ewm-distro-tests--say "FAIL %s" (error-message-string err))
     (kill-emacs 1))))

;;; ewm-distro-tests.el ends here
