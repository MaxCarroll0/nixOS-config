;;; liana-review.el --- Inbox, evening review and note health -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-capture)
(require 'transient)

(declare-function liana-draft-p "liana-draft")
(declare-function liana-draft-undo "liana-draft")
(declare-function liana-draft--confirm "liana-draft")
(declare-function liana-drafts "liana-draft")
(declare-function org-ql-search "org-ql-search")
(declare-function org-ql-select "org-ql")
(declare-function org-read-date "org")
(declare-function liana-sync "liana-sync")
(declare-function liana-search-meaning "liana-explore")

;;; Inbox

(defun liana--inbox-files ()
  (cons (liana-tasks-file)
        (directory-files (liana-daily-directory) t "\\.org\\'")))

(defconst liana--inbox-query
  '(and (level 1)
        (or (tags "fleeting") (tags "literature") (tags "task"))
        (not (property "LIANA_PROCESSED"))
        (not (done))))

(defun liana-inbox ()
  "Everything unfiled, grouped by class."
  (interactive)
  (require 'org-ql-search)
  (org-ql-search (liana--inbox-files)
    liana--inbox-query
    :title "Inbox"
    :sort '(date)
    :super-groups '((:name "Fleeting"   :tag "fleeting")
                    (:name "Literature" :tag "literature")
                    (:name "Tasks"      :tag "task"))))

(declare-function org-ql-view-refresh "org-ql-view")

(defun liana--refresh-inbox ()
  "Bring a visible inbox up to date."
  (when-let* ((window (get-buffer-window "*Org QL View: Inbox*")))
    (let ((inhibit-message t)) (with-selected-window window (org-ql-view-refresh)))))

;;; Acting on one entry

(defun liana--heading-body ()
  (save-excursion
    (org-back-to-heading t)
    (let ((end (save-excursion (org-end-of-subtree t t) (point))))
      (org-end-of-meta-data)
      (string-trim (buffer-substring-no-properties (min (point) end) end)))))

(defun liana--remove-subtree ()
  (org-back-to-heading t)
  (delete-region (point) (save-excursion (org-end-of-subtree t t) (point)))
  (save-buffer))

(defun liana--check-promotable ()
  (when (liana-draft-p) (user-error "Claude edited this: keep that (C-c C-a) or undo it (C-c C-k) first"))
  (when (member (save-excursion (org-back-to-heading t) (liana-note-class)) liana-unpromotable-classes)
    (user-error "A %s entry stays where it is; make a new note from it instead"
                (save-excursion (org-back-to-heading t) (liana-note-class))))
  (org-back-to-heading t))

(defun liana--own-task ()
  "The task at point as a heading with its dates, or nil when tasks inside stand for it."
  (let ((dated (or (org-entry-get (point) "DEADLINE") (org-entry-get (point) "SCHEDULED"))))
    (when (and (org-get-todo-state) (or dated (not (liana--tasks-inside-p))))
      (concat "* " (org-get-todo-state) " " (org-get-heading t t t t) "\n"
              (if dated (save-excursion (forward-line 1) (string-trim (thing-at-point 'line t))) "")))))

(defun liana--tasks-inside-p ()
  "Whether the entry at point holds other tasks."
  (save-excursion
    (let ((end (save-excursion (org-end-of-subtree t t) (point))) found)
      (while (and (not found) (outline-next-heading) (< (point) end))
        (setq found (org-get-todo-state)))
      found)))

(defun liana-promote (&optional plain)
  "Move the entry at point into its own final note, keeping its ID.
Its embedded notes take its metadata and become tasks, unless PLAIN.  A task
stays one, unless the tasks inside stand for it."
  (interactive "P")
  (liana--check-promotable)
  (liana--take-metadata "final")
  (liana--settle-embedded "final" plain)
  (let* ((title (org-get-heading t t t t))
         (source buffer-file-name)
         (id (or (org-id-get) (org-id-new)))
         (created (org-entry-get (point) "CREATED"))
         (tags (seq-difference (org-get-tags nil t) liana-tagged-classes))
         (body (string-join (delete "" (delq nil (list (liana--heading-body) (liana--own-task)))) "\n\n"))
         (file (liana--file-for title)))
    (liana-write-new-file
     file (liana-note-text id "final" title :created created :tags tags :body body))
    (liana--remove-subtree)
    (vulpea-db-update-file source)
    (org-id-add-location id file)
    (vulpea-db-update-file file)
    (liana-visit id)))

(defun liana-route-to-task ()
  "Move the entry at point to the task list, its embedded notes becoming tasks too."
  (interactive)
  (liana--check-promotable)
  (liana--take-metadata "task")
  (liana--settle-embedded "task")
  (liana-set-class "task")
  (org-todo "TODO")
  (org-id-get-create)
  (let ((text (buffer-substring-no-properties
               (point) (save-excursion (org-end-of-subtree t t) (point))))
        (source buffer-file-name))
    (with-current-buffer (find-file-noselect (liana-tasks-file))
      (save-excursion
        (liana-next-entry)
        (org-paste-subtree 1 text)
        (save-buffer)))
    (liana--remove-subtree)
    (vulpea-db-update-file source)
    (vulpea-db-update-file (liana-tasks-file))))

(defun liana-mark-processed ()
  "Keep the entry at point as history and drop it from the inbox."
  (interactive)
  (org-back-to-heading t)
  (org-entry-put (point) "LIANA_PROCESSED" "t")
  (save-buffer))

(defun liana-discard ()
  "Delete the entry at point."
  (interactive)
  (when (yes-or-no-p "discard subtree? ")
    (liana--remove-subtree)))

(defun liana-archive-scratch ()
  "Archive every scratch entry in the current daily note."
  (save-excursion
    (goto-char (point-min))
    (while (outline-next-heading)
      (when (and (equal "scratch" (liana-note-class))
                 (not (member org-archive-tag (org-get-tags nil t))))
        (org-toggle-tag org-archive-tag 'on)
        (org-entry-put (point) "LIANA_PROCESSED" "t")))
    (when (buffer-modified-p) (save-buffer))))

;;; The walk

(defun liana--review-goto (classes)
  (goto-char (point-min))
  (catch 'found
    (while (outline-next-heading)
      (when (and (member (liana-note-class) classes)
                 (not (org-entry-get (point) "LIANA_PROCESSED")))
        (org-fold-show-subtree)
        (org-fold-hide-drawer-all)
        (when (equal "scratch" (liana-note-class)) (org-end-of-meta-data t))
        (throw 'found t)))))

(defvar liana--review-day nil
  "Buffer of the daily note under review.")

(defvar liana--review-drafts nil
  "Notes edited by Claude that are still to be reviewed.")

(defun liana--review-goto-draft ()
  (when-let* ((note (pop liana--review-drafts))) (liana-visit (vulpea-note-id note)) t))

(defun liana--review-goto-next ()
  "Go to the next edit by Claude, then the next unsorted entry, ending on the scratchpad."
  (or (liana--review-goto-draft)
      (when (buffer-live-p liana--review-day) (switch-to-buffer liana--review-day) nil)
      (liana--review-goto '("fleeting" "literature"))
      (liana--review-goto '("scratch"))
      (progn (message "Liana: nothing left to review") nil)))

(defun liana-review-next ()
  (interactive)
  (if (liana-draft-p) (liana--review-goto-next) (org-next-visible-heading 1)))
(defun liana-review-prev () (interactive) (org-previous-visible-heading 1))

(defun liana--review-line (step)
  "Go STEP lines at a time to the next written line of the scratchpad."
  (let ((start (point)))
    (while (and (zerop (forward-line step)) (not (eobp))
                (or (looking-at-p "\\s-*$") (not (liana-scratch-line-p)))))
    (unless (liana-scratch-line-p) (goto-char start))))

(defun liana-review-line-down () (interactive) (liana--review-line 1))
(defun liana-review-line-up () (interactive) (liana--review-line -1))

(defmacro liana--define-review-step (name &rest body)
  (declare (indent 1))
  `(defun ,name ()
     (interactive)
     (save-window-excursion ,@body)
     (liana--refresh-inbox)
     (liana--review-goto-next)))

(defun liana--review-take (class)
  "Make a note of CLASS from this line of the scratchpad and go to the next."
  (save-excursion (liana-new-from-scratch class))
  (liana--refresh-inbox)
  (liana--review-line 1))

(liana--define-review-step liana--review-promote-entry (liana-promote))
(liana--define-review-step liana--review-route-entry (liana-route-to-task))
(liana--define-review-step liana--review-keep-edit (liana-draft--confirm))
(liana--define-review-step liana--review-undo-edit (liana-draft-undo))
(liana--define-review-step liana--review-discard-entry (liana-discard))

(defun liana-review-promote ()
  "Keep Claude's edit, or make a final note of this entry or line of the scratchpad."
  (interactive)
  (cond ((liana-scratch-line-p) (liana--review-take "final"))
        ((liana-draft-p) (liana--review-keep-edit))
        (t (liana--review-promote-entry))))

(defun liana-review-route ()
  "Make a task of this entry, or of this line of the scratchpad."
  (interactive)
  (if (liana-scratch-line-p) (liana--review-take "task") (liana--review-route-entry)))

(liana--define-review-step liana-review-archive (liana-mark-processed))
(defun liana-review-discard ()
  "Undo Claude's edit, or delete this entry."
  (interactive)
  (if (liana-draft-p) (liana--review-undo-edit) (liana--review-discard-entry)))

(defun liana-review-from-scratch ()
  (interactive)
  (save-excursion (call-interactively #'liana-new-from-scratch))
  (liana--refresh-inbox)
  (liana--review-line 1))

(defun liana-review-finish ()
  "Finish the review and archive the day's scratchpad."
  (interactive)
  (liana-archive-scratch)
  (message "Liana: review finished"))

(transient-define-prefix liana-review-menu ()
  "Liana daily review."
  [["Move"
    ("n" "next" liana-review-next :transient t)
    ("N" "prev" liana-review-prev :transient t)
    ("j" "line down" liana-review-line-down :transient t)
    ("J" "line up" liana-review-line-up :transient t)]
   ["Act"
    ("p" "promote, keep edit" liana-review-promote :transient t)
    ("r" "route -> task"    liana-review-route :transient t)
    ("a" "keep (archive)"   liana-review-archive :transient t)
    ("k" "discard, undo edit" liana-review-discard :transient t)]
   ["Scratch"
    ("c" "new note from line" liana-review-from-scratch :transient t)]
   ["Surface"
    ("s" "surface related" liana-search-meaning :transient t)]]
  [("q" "finish, archive scratch" liana-review-finish)
   ("Q" "leave unfinished" transient-quit-one)])

(defun liana-review (&optional time)
  "Review today's notes; with a prefix argument, choose the day."
  (interactive (list (and current-prefix-arg (org-read-date nil t))))
  (liana-sync)
  (delete-other-windows)
  (find-file (liana-daily-file time))
  (widen)
  (setq liana--review-day (current-buffer) liana--review-drafts (liana-drafts))
  (liana--review-goto-next)
  (save-selected-window (liana-inbox))
  (liana-review-menu))

;;; Dashboard

(defvar liana-fleeting-stale-days 3)

(defun liana--days-since (timestamp)
  (when timestamp
    (/ (float-time (time-subtract nil (org-time-string-to-time timestamp))) 86400.0)))

(defun liana--stale-fleeting ()
  (delq nil
        (org-ql-select (liana--inbox-files)
          '(and (tags "fleeting") (not (property "LIANA_PROCESSED")) (property "CREATED"))
          :action (lambda ()
                    (let ((days (liana--days-since (org-entry-get (point) "CREATED"))))
                      (when (> days liana-fleeting-stale-days)
                        (format "%s (%dd)" (org-get-heading t t t t) (floor days))))))))

(defun liana-linkless-finals ()
  "Final notes that link to no other note."
  (vulpea-db-query
   (lambda (note)
     (and (equal "final" (liana-class-of note))
          (equal 0 (vulpea-note-level note))
          (not (seq-some (lambda (link)
                           (member (plist-get link :type) (cons "id" liana-link-kinds)))
                         (vulpea-note-links note)))))))

(defun liana-health ()
  "Show what needs attention: unfiled, stale and unlinked notes."
  (interactive)
  (require 'org-ql)
  (cl-flet ((count (query) (length (org-ql-select (liana--inbox-files) query))))
    (let ((lines
           (append
            (list "#+title: Liana Dashboard\n" "* Inbox"
                  (format "- Edited by Claude: %d" (length (liana-drafts)))
                  (format "- Fleeting: %d" (count '(and (tags "fleeting") (not (property "LIANA_PROCESSED")))))
                  (format "- Literature: %d" (count '(and (tags "literature") (not (property "LIANA_PROCESSED")))))
                  (format "- Tasks: %d" (count '(and (tags "task") (not (done)))))
                  "\n* Stale fleeting")
            (mapcar (lambda (line) (concat "- " line)) (liana--stale-fleeting))
            (list "\n* Smells (final, no links)")
            (mapcar (lambda (note) (concat "- " (liana-link-string "id" note)))
                    (liana-linkless-finals)))))
      (with-current-buffer (get-buffer-create "*Liana Dashboard*")
        (let ((inhibit-read-only t))
          (erase-buffer)
          (org-mode)
          (insert (string-join lines "\n") "\n"))
        (goto-char (point-min))
        (pop-to-buffer (current-buffer))))))

(provide 'liana-review)
;;; liana-review.el ends here
