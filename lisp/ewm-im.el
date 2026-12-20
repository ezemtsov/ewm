;;; ewm-im.el --- Input methods for EWM -*- lexical-binding: t -*-

;; Copyright (C) 2026 Evgeny Zemtsov
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Text input protocol support for EWM.
;; Handles input method integration for Wayland clients.

;;; Code:

(require 'ewm-module)
(ewm-module--declare)
(require 'ewm-surface)

(define-obsolete-variable-alias 'ewm-text-input-provider 'ewm-im-provider "2026-12")
(defcustom ewm-im-provider 'emacs
  "Who serves text input for Wayland clients.
`emacs' routes client text fields through Emacs input methods.
`external' leaves the seat to an input method such as fcitx5 or
ibus, which then serves Emacs frames as well."
  :type '(choice (const :tag "Emacs input methods" emacs)
                 (const :tag "External input method (fcitx5, ibus)" external))
  :set (ewm--send-on-set #'ewm-im--send-provider)
  :group 'ewm-input-methods)
(put 'ewm-text-input-provider 'custom-set (get 'ewm-im-provider 'custom-set))

(defun ewm-im--send-provider ()
  "Tell the compositor who serves client text input."
  (ewm-configure-im-module ewm-im-provider))

(defvar ewm-im--composing nil
  "Surface id whose input method is reading keys, else nil.")

(defvar ewm-im--raw nil
  "Compositor keys queued for the input method, oldest first.")

(defvar ewm-im--preedit ""
  "Text last shown as preedit for the composing field.")

(defvar ewm-im--depth 0
  "Minibuffer depth the composition started at.")

(defvar ewm-im--client-active nil
  "Non-nil while a Wayland client text field is active.")

(define-obsolete-variable-alias 'ewm-text-input-auto-mode 'ewm-im-auto-mode "2026-12")
(defvar ewm-im-auto-mode)

(defvar ewm-im-functions nil
  "Functions tried before text input, non-nil means one delivered to its surface.
Called with `commit', `preedit' or `forward', the text or key, the surface id.")

(defun ewm--handle-text-input-activated ()
  "Note that a client text field gained focus."
  (setq ewm-im--client-active t)
  ;; The field shows no preedit sent while it was away.
  (setq ewm-im--preedit "")
  (ewm-im--preedit-sync)
  (when ewm-im-auto-mode (ewm-im--refresh-auto-state)))

(defun ewm--handle-text-input-deactivated ()
  "Note that the client text field lost focus, aborting any composition."
  (setq ewm-im--client-active nil)
  ;; A minibuffer of the input method takes the keyboard for a while.
  (unless (ewm-im--reading-p)
    (ewm-im-stop ewm-im--composing))
  (when ewm-im-auto-mode (ewm-im--refresh-auto-state)))

(defun ewm-im-stop (surface-id)
  "Abort the composition running on SURFACE-ID, discarding its text."
  (when (and surface-id (eql surface-id ewm-im--composing))
    (setq ewm-im--composing nil)
    (setq unread-command-events
          (nconc unread-command-events (list '(no-record . ewm-im-abort))))))

(defun ewm-im-commit (text surface-id)
  "Commit TEXT to the client text field on SURFACE-ID."
  (or (run-hook-with-args-until-success 'ewm-im-functions 'commit text surface-id)
      (ewm-im-commit-module text surface-id)))

(defun ewm-im-preedit (text surface-id)
  "Show TEXT as the composing text in the client field on SURFACE-ID."
  (or (run-hook-with-args-until-success 'ewm-im-functions 'preedit text surface-id)
      (ewm-im-preedit-module text surface-id)))

(defun ewm-im-replace (text surface-id)
  "Replace the whole content of the field on SURFACE-ID with TEXT."
  (ewm-im-replace-module text surface-id))

(defun ewm-im-surrounding ()
  "Return the active field's surrounding text, or nil.
Value is (SURFACE-ID TEXT CURSOR ANCHOR); CURSOR/ANCHOR are byte offsets."
  (ewm-im-surrounding-module))

(defun ewm-im-forward (event)
  "Hand EVENT's key back to its client."
  (let ((surface-id (alist-get 'surface_id event))
        (keycode (alist-get 'keycode event)))
    (or (run-hook-with-args-until-success 'ewm-im-functions 'forward event surface-id)
        (when-let* ((keys (alist-get 'emulate event)))
          (ewm-send-key-module surface-id keys)
          t)
        (when (and (numberp surface-id) (numberp keycode))
          (apply #'ewm-im-forward-module surface-id keycode
                 (mapcar (lambda (mod) (and (memq mod (alist-get 'mods event)) t))
                         '(control meta shift super)))))))

(define-minor-mode ewm-im-mode
  "Mode-line indicator for active Wayland text-input relay."
  :global t
  :group 'ewm-input-methods
  :lighter " IM")

(defun ewm-im--active-input-method ()
  "Return the input method of the focused text-input surface, if any."
  (when-let* ((buf (ewm--surface-buffer (ewm-get-focused-id))))
    (buffer-local-value 'current-input-method buf)))

(defun ewm-im--refresh-auto-state ()
  "Intercept keys only in auto mode with an active field and input method."
  (let ((enabled (and ewm-im-auto-mode
                      ewm-im--client-active
                      (ewm-im--active-input-method))))
    (ewm-im-intercept (and enabled t))
    (ewm-im-mode (if enabled 1 -1))))

(defun ewm-im--input-method-deactivated ()
  "Refresh interception after the current buffer's input method turns off."
  ;; Emacs runs the deactivate hook before clearing this variable.
  (let ((current-input-method nil))
    (ewm-im--refresh-auto-state)))

(define-obsolete-function-alias 'ewm-text-input-auto-mode #'ewm-im-auto-mode "2026-12")
(define-minor-mode ewm-im-auto-mode
  "Automatically relay input methods to active Wayland text fields."
  :global t
  :group 'ewm-input-methods
  (let ((hook-function (if ewm-im-auto-mode #'add-hook #'remove-hook)))
    (funcall hook-function 'input-method-activate-hook #'ewm-im--refresh-auto-state)
    (funcall hook-function 'input-method-deactivate-hook
             #'ewm-im--input-method-deactivated))
  (ewm-im--refresh-auto-state))

(defun ewm-im-intercept (enabled)
  "Enable or disable text input key interception."
  (ewm-im-intercept-module enabled))

;;; Composition

;; A text key runs the surface buffer's input method in the command loop,
;; exwm-xim style.

(defconst ewm-im--keysym-events
  '((#xff08 . backspace) (#xff09 . tab) (#xff0d . return) (#xff1b . escape)
    (#xffff . delete) (#xff50 . home) (#xff51 . left) (#xff52 . up)
    (#xff53 . right) (#xff54 . down) (#xff55 . prior) (#xff56 . next)
    (#xff57 . end) (#xff63 . insert) (#xff8d . kp-enter) (#xfe20 . iso-lefttab))
  "Emacs events for the non-text keysyms an input method may want.")

(defun ewm-im--event (key)
  "Return the Emacs event for compositor KEY, or nil for keys Emacs cannot name."
  (let* ((utf8 (alist-get 'utf8 key))
         (base (if utf8
                   (string-to-char utf8)
                 (alist-get (alist-get 'keysym key) ewm-im--keysym-events)))
         ;; A character already carries its shift.
         (mods (remq (and (integerp base) 'shift) (alist-get 'mods key))))
    (and base (event-convert-list (append mods (list base))))))

(defun ewm-im--text-p (event)
  "Non-nil for an EVENT an input method reads as text."
  (and (characterp event) (>= event ?\s) (/= event 127)))

(defun ewm-im--pending-p ()
  "Non-nil when a queued text key has yet to start its input method."
  (seq-some (lambda (event) (eq (car-safe event) 'ewm-im--key))
            unread-command-events))

(defun ewm--handle-key (event)
  "Queue compositor key EVENT for the surface's input method, else forward it."
  (let* ((surface-id (alist-get 'surface_id event))
         (key (ewm-im--event event))
         (surface-buf (ewm--surface-buffer surface-id)))
    (cond
     ;; Keys may arrive before the command loop starts the first composition.
     ((or ewm-im--composing (ewm-im--pending-p))
      (when key
        (setq ewm-im--raw (nconc ewm-im--raw (list event)))
        (setq unread-command-events
              (nconc unread-command-events (list (cons 'no-record key))))))
     ;; An emulated character starts no composition.
     ((and (ewm-im--text-p key) surface-buf (not (alist-get 'emulate event)))
      (setq unread-command-events
            (nconc unread-command-events
                   (list (list 'ewm-im--key surface-id key)))))
     (t (ewm-im-forward event)))))

(defalias 'ewm-im-key #'ewm--handle-key)

(defun ewm-im--reading-p ()
  "Non-nil while the input method reads from a minibuffer of its own."
  (> (minibuffer-depth) ewm-im--depth))

(defun ewm-im--shown-text ()
  "Return the buffer text with the strings its overlays show around it."
  (let ((text (buffer-substring-no-properties (point-min) (point-max)))
        strings)
    (dolist (overlay (overlays-in (point-min) (point-max)))
      (pcase-dolist (`(,prop . ,pos) `((before-string . ,(overlay-start overlay))
                                       (after-string . ,(overlay-end overlay))))
        (when-let* ((string (overlay-get overlay prop)))
          (push (cons (- pos (point-min)) string) strings))))
    ;; From the end, so earlier offsets stay valid.
    (pcase-dolist (`(,at . ,string) (sort strings (lambda (a b) (> (car a) (car b)))))
      (setq text (concat (substring text 0 at)
                         (substring-no-properties string)
                         (substring text at))))
    text))

(defun ewm-im--preedit-sync (&rest _)
  "Show the client what the input method composed so far."
  (when-let* ((surface-id ewm-im--composing)
              (buf (ewm--surface-buffer surface-id)))
    ;; A client losing the keyboard to the method's minibuffer may keep the preedit as text.
    (let ((text (if (ewm-im--reading-p)
                    ""
                  (with-current-buffer buf (ewm-im--shown-text)))))
      (unless (equal text ewm-im--preedit)
        (setq ewm-im--preedit text)
        (ewm-im-preedit text surface-id)))))

(defun ewm-im--input (surface-id key)
  "Give KEY to SURFACE-ID's input method and commit what it makes of it."
  (when-let* ((buf (ewm--surface-buffer surface-id)))
    (with-current-buffer buf
      (let ((ewm-im--composing surface-id)
            (ewm-im--preedit "")
            (ewm-im--depth (minibuffer-depth))
            (minibuffer-setup-hook (cons #'ewm-im--preedit-sync minibuffer-setup-hook))
            ;; The method's scratch text is preedit, not an insertion to commit.
            (after-change-functions nil)
            ;; Quail may compose under with-silent-modifications, so after-change misses it.
            (pre-redisplay-functions
             (cons #'ewm-im--preedit-sync pre-redisplay-functions))
            (text ""))
        ;; A prior composition cut short could have left scratch text.
        (erase-buffer)
        (unwind-protect
            (let ((result (funcall (or input-method-function #'list) key)))
              ;; Nil once the field deactivated under the input method.
              (when ewm-im--composing
                (setq text (concat (seq-filter #'characterp result)))))
          ;; A commit replaces the preedit.
          (if (string-empty-p text)
              (unless (string-empty-p ewm-im--preedit)
                (ewm-im-preedit "" surface-id))
            (ewm-im-commit text surface-id)))))))

(defun ewm-im--raw-key (event)
  "Pop the queued compositor keys up to EVENT's and return that key, or nil."
  (while (and ewm-im--raw
              (not (eql (ewm-im--event (car ewm-im--raw)) event)))
    (pop ewm-im--raw))
  (pop ewm-im--raw))

(defun ewm-im--drain (surface-id)
  "Type the keys the input method handed back into SURFACE-ID's client."
  (while (eq (car-safe (car unread-command-events)) 'no-record)
    (let ((ev (cdr (pop unread-command-events))))
      ;; Abort and C-g are the method's own, with no pressed key to forward.
      (cond ((memq ev '(ewm-im-abort ?\C-g)))
            ((ewm-im--text-p ev) (ewm-im--input surface-id ev))
            (t (when-let* ((raw (ewm-im--raw-key ev)))
                 (ewm-im-forward raw))))))
  (setq ewm-im--raw nil))

(defun ewm-im--compose ()
  "Run the input method for `last-input-event', then type back what it hands over."
  (interactive)
  (pcase-let ((`(,_ ,surface-id ,key) last-input-event))
    (ewm-im--input surface-id key)
    (ewm-im--drain surface-id)))

(define-key special-event-map [ewm-im--key] #'ewm-im--compose)

;;; Edit a field's content in an Emacs buffer.

;; Only for clients that report surrounding text, bounded by its 4000-byte window.

(defvar-local ewm-edit--surface-id nil
  "Surface id of the field this `ewm-edit' buffer replaces.")

;; Survive a major-mode change in the edit buffer.
(put 'ewm-edit--surface-id 'permanent-local t)

(defun ewm-edit--buffer-name (surface-id)
  "Buffer name for editing the field on SURFACE-ID."
  (let ((client (ewm--surface-buffer surface-id)))
    (format "*ewm-edit %s*" (if client (buffer-name client) surface-id))))

(defvar ewm-edit-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'ewm-edit-finish)
    (define-key map (kbd "C-c C-k") #'ewm-edit-cancel)
    map)
  "Keymap for `ewm-edit-mode'.")

(define-minor-mode ewm-edit-mode
  "Minor mode for buffers editing a Wayland field via `ewm-edit'."
  :lighter " ewm-edit")

(put 'ewm-edit-mode 'permanent-local t)

(defvar ewm-edit--pending (make-hash-table :test 'eql)
  "Surface id -> edit buffer awaiting a replace ack from the compositor.")

(defun ewm-edit ()
  "Edit the focused Wayland text field's content in an Emacs buffer."
  (interactive)
  (let* ((surrounding (or (ewm-im-surrounding)
                          (user-error "Editing unsupported")))
         (surface-id (nth 0 surrounding))
         (text (nth 1 surrounding))
         (cursor (nth 2 surrounding))
         (buffer (get-buffer-create (ewm-edit--buffer-name surface-id))))
    ;; A late ack for a prior replace must not kill this fresh buffer.
    (remhash surface-id ewm-edit--pending)
    (with-current-buffer buffer
      (erase-buffer)
      (insert text)
      (goto-char (or (ignore-errors (byte-to-position (1+ cursor))) (point-max)))
      (ewm-edit-mode 1)
      (setq ewm-edit--surface-id surface-id)
      (setq header-line-format
            (substitute-command-keys
             "Edit, then \\[ewm-edit-finish] to replace or \\[ewm-edit-cancel] to cancel")))
    (pop-to-buffer buffer)))

(defun ewm-edit-finish ()
  "Send this buffer's contents to replace the originating field."
  (interactive)
  (unless ewm-edit-mode
    (user-error "Not in an ewm-edit buffer"))
  (let ((text (buffer-string))
        (surface-id ewm-edit--surface-id))
    (puthash surface-id (current-buffer) ewm-edit--pending)
    (setq header-line-format "Replacing…")
    ;; Return to the field, keeping the edit buffer until the replace is acked.
    (quit-windows-on (current-buffer))
    (ewm-im-replace text surface-id)))

(defun ewm-edit-cancel ()
  "Abandon the edit, leaving the field untouched."
  (interactive)
  (unless ewm-edit-mode
    (user-error "Not in an ewm-edit buffer"))
  (when ewm-edit--surface-id
    (remhash ewm-edit--surface-id ewm-edit--pending))
  (quit-windows-on (current-buffer) t))

(defun ewm-edit--take-pending (event)
  "Pop the live edit buffer awaiting EVENT's surface, else nil."
  (let* ((surface-id (alist-get 'surface_id event))
         (buffer (gethash surface-id ewm-edit--pending)))
    (remhash surface-id ewm-edit--pending)
    (and (buffer-live-p buffer) buffer)))

(defun ewm--handle-text-input-replaced (event)
  "Drop the edit buffer whose replace the compositor delivered."
  (when-let* ((buffer (ewm-edit--take-pending event)))
    (kill-buffer buffer)))

(defun ewm--handle-text-input-replace-dropped (event)
  "Re-surface the edit buffer whose replace the compositor dropped."
  (when-let* ((buffer (ewm-edit--take-pending event)))
    (with-current-buffer buffer
      (setq header-line-format
            (substitute-command-keys
             "Replace not applied; edit kept. \\[ewm-edit-finish] retries, \\[ewm-edit-cancel] discards")))
    (pop-to-buffer buffer)))

(provide 'ewm-im)
;;; ewm-im.el ends here
