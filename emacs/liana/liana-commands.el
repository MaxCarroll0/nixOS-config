;;; liana-commands.el --- The commands M-x offers, and where -*- lexical-binding: t; -*-

(require 'seq)
(require 'liana-note)
(require 'liana-sync)

(defvar liana-scratch-mode)

(defconst liana-commands
  '((anywhere
     liana-menu
     liana-capture liana-scratch liana-daily liana-inbox liana-review
     liana-find liana-search-words liana-search-meaning liana-explore liana-graph liana-old-notes
     liana-new-note liana-new-reference liana-new-literature-note liana-new-index liana-new-project
     liana-new-tag liana-new-relation liana-new-theme
     liana-agenda liana-plan-day liana-suggest-task liana-fit-day liana-theme-tasks
     liana-plan-week liana-plan-month liana-plan-year liana-plan-five-years liana-longer-chat liana-my-goals
     liana-evening-review liana-brainstorm
     liana-sync liana-health)
    (note
     liana-new-embedded liana-link liana-embed liana-toggle-embeds liana-draft-keep liana-draft-undo liana-backlinks liana-related-notes liana-cluster
     liana-index-add liana-insert-skill liana-word-count-mode
     liana-promote liana-note-here liana-metadata liana-route-to-task liana-mark-processed liana-discard
     liana-new-from-scratch liana-theme-set liana-break-down liana-todo liana-block liana-plan-put)
    (agenda liana-agenda-group-by liana-agenda-sort liana-agenda-limit liana-plan-put liana-theme-set liana-break-down liana-todo liana-block)
    (suggestion liana-suggestion-keep liana-suggestion-undo liana-suggestion-chat)
    (conflict liana-sync-resolve))
  "Commands for me to run, by where they apply.")

(defun liana-commands--in-p (place)
  "Whether the current buffer is a PLACE of `liana-commands'."
  (pcase place
    ('anywhere t)
    ('note (and (derived-mode-p 'org-mode)
                (or (bound-and-true-p liana-scratch-mode)
                    (bound-and-true-p org-capture-mode)
                    (liana-note-file-p (buffer-file-name (buffer-base-buffer))))))
    ('agenda (derived-mode-p 'org-agenda-mode))
    ('suggestion (seq-some (lambda (overlay) (overlay-get overlay 'liana-suggestion))
                           (overlays-in (point-min) (point-max))))
    ('conflict (eq 'conflict liana-sync-status))))

(defun liana-command-offered-p (command buffer)
  "Whether completion should offer COMMAND in BUFFER."
  (with-current-buffer buffer
    (seq-some (lambda (group) (and (memq command (cdr group)) (liana-commands--in-p (car group))))
              liana-commands)))

(defvar liana-commands-prefix "C-c C-n"
  "Key of `liana-menu'.")

(defun liana-commands--menu-key (command)
  "Key of COMMAND in `liana-menu', or nil."
  (named-let find ((layout (get 'liana-menu 'transient--layout)))
    (cond ((and (consp layout) (plistp (cdr layout)) (eq command (plist-get (cdr layout) :command)))
           (plist-get (cdr layout) :key))
          ((or (vectorp layout) (proper-list-p layout)) (seq-some #'find layout)))))

(defun liana-commands--annotate-key (annotate candidate)
  "ANNOTATE the command CANDIDATE with its key, in `liana-menu' if it has no other."
  (or (funcall annotate candidate)
      (when-let* ((command (intern-soft candidate)) (key (liana-commands--menu-key command)))
        (propertize (format " (%s %s)" liana-commands-prefix key) 'face 'marginalia-key))))

(defun liana-commands-setup ()
  "Offer only `liana-commands' in M-x, with their keys."
  (with-eval-after-load 'marginalia
    (advice-add 'marginalia-annotate-binding :around #'liana-commands--annotate-key))
  (mapatoms (lambda (symbol)
              (when (string-prefix-p "liana-" (symbol-name symbol))
                (put symbol 'completion-predicate #'liana-command-offered-p)))))

(provide 'liana-commands)
;;; liana-commands.el ends here
