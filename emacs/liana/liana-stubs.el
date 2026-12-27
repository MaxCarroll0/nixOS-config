;;; liana-stubs.el --- Named places for what later stages build -*- lexical-binding: t; -*-

(require 'cl-lib)

(defvar liana-stubs nil
  "Placeholders as (NAME STAGE DESCRIPTION).")

(defun liana-not-built (description stage)
  (message "%s is not built yet (stage %d)" (concat (upcase (substring description 0 1)) (substring description 1)) stage))

(defmacro liana-define-stubs (stage &rest stubs)
  "Define each of STUBS, a (NAME DESCRIPTION), as a command built in STAGE."
  (declare (indent 1))
  `(progn
     ,@(mapcan (lambda (stub)
                 (pcase-let ((`(,name ,description) stub))
                   `((defun ,name (&rest _)
                       ,(format "Placeholder: %s." description)
                       (interactive)
                       (liana-not-built ,description ,stage))
                     (add-to-list 'liana-stubs '(,name ,stage ,description) t))))
               stubs)))

(liana-define-stubs 3
  (liana-suggest-tasks "suggesting tasks")
  (liana-resurface "resurfacing old notes")
  (liana-related "finding related notes and tasks")
  (liana-replan "replanning the day")
  (liana-mark-progress "marking progress")
  (liana-break-down "breaking a task down")
  (liana-agenda-sort "sorting the agenda")
  (liana-themes "themes")
  (liana-theme-graph "the theme graph")
  (liana-effort "effort tracking")
  (liana-decision-log "logging deferred and rejected suggestions")
  (liana-plan-day "the daily plan"))

(liana-define-stubs 4
  (liana-plan-week "the weekly plan")
  (liana-plan-month "the monthly plan")
  (liana-plan-year "the yearly plan")
  (liana-pool "the pool of work")
  (liana-theme-weights "theme weights")
  (liana-goals "goals"))

(liana-define-stubs 5
  (liana-explore-ranked "combined ranking")
  (liana-unusual-links "finding unusual links")
  (liana-cluster "clustering notes")
  (liana-elaborate "elaborating a note")
  (liana-infer "inferring tags and links")
  (liana-maintain "note maintenance")
  (liana-split-note "splitting a note")
  (liana-summarise "summarising notes"))

(liana-define-stubs 6
  (liana-companion-write "writing AI companions")
  (liana-offer-agenda "offering agenda changes from a session")
  (liana-compare-memory "comparing notes with Claude memory"))

(liana-define-stubs 7
  (liana-source-fetch "reading an outside source")
  (liana-source-github "GitHub")
  (liana-source-calendar "the calendar")
  (liana-source-slack "Slack")
  (liana-source-email "email")
  (liana-source-browser-url "the browser's current page"))

(liana-define-stubs 8
  (liana-phone-inbox "the phone inbox"))

(liana-define-stubs 9
  (liana-source-bookshelf "bookshelf")
  (liana-source-interviews "interview tasks"))

(liana-define-stubs 10
  (liana-source-activity "browsing and listening history")
  (liana-source-phone-notifications "phone notifications"))

(defun liana-blacklisted-p (_source _value)
  "Whether VALUE from SOURCE must be kept from Claude (nothing yet)."
  nil)

(defun liana-stub-menu ()
  "Choose among the features still to be built."
  (interactive)
  (let* ((choices (mapcar (lambda (stub) (cons (nth 2 stub) (car stub))) liana-stubs))
         (choice (completing-read "not built yet: " choices nil t)))
    (funcall (cdr (assoc choice choices)))))

(provide 'liana-stubs)
;;; liana-stubs.el ends here
