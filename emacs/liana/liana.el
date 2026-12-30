;;; liana.el --- Liana, set up as a whole -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-part)
(require 'liana-capture)
(require 'liana-review)
(require 'liana-sync)
(require 'liana-explore)
(require 'liana-agenda)
(require 'liana-draft)
(require 'liana-theme)
(require 'liana-plan)
(require 'liana-skill)
(require 'liana-panel)
(require 'liana-insert)
(require 'liana-shell)
(require 'liana-agent)
(require 'liana-tidy)
(require 'liana-stubs)
(require 'liana-commands)

(defun liana-setup ()
  "Start indexing, capture, sync and the desktop shell's data."
  (liana-note-setup)
  (liana-part-setup)
  (liana-capture-setup)
  (liana-agenda-setup)
  (liana-draft-setup)
  (liana-theme-setup)
  (liana-plan-setup)
  (liana-commands-setup)
  (liana-tidy-setup)
  (unless noninteractive
    (liana-sync-setup)
    (liana-explore-setup)
    (liana-shell-setup)))

(provide 'liana)
;;; liana.el ends here
