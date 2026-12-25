;;; ewm-distro-tests.el --- EWM starts in the Emacs of a distribution  -*- lexical-binding: t; -*-

;; Loaded and called through emacsclient by nix/distro-test.nix in the session of each distribution.

(require 'dbus)
(require 'lisp-mnt)
(require 'seq)

(defvar ewm--compositor-ready)
(declare-function ewm-version "ewm-core")
(declare-function ewm-get-active-outputs "ewm-core")
(declare-function ewm--strip-frames "ewm-frame")

(defun ewm-distro-tests-run ()
  "Return the PASS line once EWM started and put a frame on an output, or signal."
  (let ((lisp (lm-version (locate-library "ewm.el"))))
    (unless (version= lisp (ewm-version))
      (error "The Lisp is %s and the module %s" lisp (ewm-version)))
    (unless ewm--compositor-ready
      (error "The compositor did not start"))
    (with-timeout (30 (error "No output got a frame"))
      (while (not (seq-some #'ewm--strip-frames (ewm-get-active-outputs)))
        (sleep-for 0.1)))
    (format "PASS EWM %s starts in Emacs %s" (ewm-version) emacs-version)))

;; The portal asks the user for the source in a dialog, hence the service behind it.
(defun ewm-distro-tests-cast ()
  "Return the PASS line once a cast of an output gives frames, or signal."
  (let* ((cast "org.gnome.Mutter.ScreenCast")
         (interface (concat cast ".Session"))
         (output (car (ewm-get-active-outputs)))
         (buffer (window-buffer (frame-root-window (car (ewm--strip-frames output)))))
         (session (dbus-call-method :session cast "/org/gnome/Mutter/ScreenCast" cast "CreateSession"
                                    '(:array :signature "{sv}")))
         (stream (dbus-call-method :session cast session interface "RecordMonitor"
                                   output '(:array :signature "{sv}")))
         (node nil)
         (signal (dbus-register-signal :session cast stream (concat cast ".Stream") "PipeWireStreamAdded"
                                       (lambda (id) (setq node id)))))
    (unwind-protect
        (with-temp-buffer
          (dbus-call-method :session cast session interface "Start")
          (with-timeout (10 (error "The cast got no PipeWire node"))
            (while (not node)
              (read-event nil nil 0.1)))
          (let ((reader (make-process :name "ewm-distro-tests-cast" :buffer (current-buffer) :noquery t
                                      ;; The session manager links only a stream that names its media.
                                      :command (list "gst-launch-1.0" "pipewiresrc" (format "path=%d" node)
                                                     "stream-properties=p,media.type=Video,media.category=Capture"
                                                     "num-buffers=3" "!" "fakesink"))))
            ;; A frame follows a change on the output.
            (with-timeout (30 (error "The cast gave no frames: %s" (buffer-string)))
              (while (process-live-p reader)
                (with-current-buffer buffer
                  (insert "."))
                (sit-for 0.05)))
            (unless (zerop (process-exit-status reader))
              (error "The reader of the cast failed: %s" (buffer-string)))))
      (dbus-unregister-object signal)
      (dbus-call-method :session cast session interface "Stop"))
    (format "PASS a cast of %s gives frames" output)))

(defun ewm-distro-tests-portal ()
  "Return the PASS line if the portal offers the screen cast, or signal."
  ;; `dbus-get-property' gives up before the portal and its backends start.
  (let ((sources (car (dbus-call-method :session "org.freedesktop.portal.Desktop"
                                        "/org/freedesktop/portal/desktop" dbus-interface-properties "Get"
                                        :timeout 60000
                                        "org.freedesktop.portal.ScreenCast" "AvailableSourceTypes"))))
    (unless (> sources 0)
      (error "The portal offers no source of a screen cast"))
    "PASS the portal offers the screen cast"))

;;; ewm-distro-tests.el ends here
