;;; liana.el --- Liana, set up as a whole -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-capture)
(require 'liana-review)
(require 'liana-sync)
(require 'liana-explore)
(require 'liana-agenda)
(require 'liana-skill)
(require 'liana-insert)
(require 'liana-shell)
(require 'liana-agent)
(require 'liana-stubs)

(defun liana-setup ()
  "Start indexing, capture, sync and the desktop shell's data."
  (liana-note-setup)
  (liana-capture-setup)
  (setq org-agenda-files (list (liana-tasks-file) (liana-daily-directory)))
  (unless noninteractive
    (liana-sync-setup)
    (liana-explore-setup)
    (liana-shell-setup)))

(provide 'liana)
;;; liana.el ends here
