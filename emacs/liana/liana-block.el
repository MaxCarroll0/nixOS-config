;;; liana-block.el --- Task states, and what a blocked task waits for -*- lexical-binding: t; -*-

(require 'seq)
(require 'org)
(require 'org-edna)
(require 'transient)
(require 'liana-note)
(require 'liana-part)

(declare-function liana-add-heading "liana-capture")
(declare-function liana-agenda-items "liana-agenda")
(declare-function liana-agenda--goto "liana-agenda")
(declare-function org-agenda-todo "org-agenda")
(declare-function org-agenda-redo "org-agenda")

;;; Being blocked

(defun liana-block--open-p ()
  "Whether the task or note at point is unfinished.
A note is while one of its tasks is, or always when it has none."
  (if (and (not (org-before-first-heading-p)) (org-get-todo-state)) (not (org-entry-is-done-p))
    (pcase-let ((`(,open . ,all) (liana-part-count (org-id-get))))
      (when (org-before-first-heading-p)
        (org-map-entries (lambda ()
                           (when (and (org-get-todo-state) (not (org-id-get)))
                             (setq all (1+ all))
                             (unless (org-entry-is-done-p) (setq open (1+ open)))))))
      (or (zerop all) (> open 0)))))

(defun org-edna-condition/liana-open? (neg)
  "Block while a target, a task or a whole note, is unfinished, or with NEG finished."
  (let ((open (liana-block--open-p)))
    (when (if neg (not open) open)
      (or (and (not (org-before-first-heading-p)) (org-get-heading t t t t)) (buffer-name)))))

(defun liana-block--target ()
  "ID of what the task at point was told to wait for."
  (let ((blocker (or (org-entry-get (point) "BLOCKER") "")))
    (when (string-match "ids(\"?\\(?:id:\\)?\\([^\") ]+\\)" blocker) (match-string 1 blocker))))

(defun liana-waits-for ()
  "Title of what the task at point still waits for, or nil when it is free."
  (when (and (org-entry-get (point) "BLOCKER")
             (org-get-todo-state)
             (not (org-entry-is-done-p))
             (let ((org-blocker-hook '(org-edna-blocker-function))) (org-entry-blocked-p)))
    (let ((note (when-let* ((id (liana-block--target))) (vulpea-db-get-by-id id))))
      (if note (vulpea-note-title note) "another task"))))

;;; Choosing what to wait for

(defun liana-block--candidates ()
  "Open tasks and notes to wait for, as (LABEL . TASK-OR-NOTE)."
  (let ((title (org-get-heading t t t t)))
    (append
     (delq nil (mapcar (lambda (item)
                         (unless (or (eq t (plist-get item :done)) (equal title (plist-get item :title)))
                           (cons (format "%s  (task, %s)" (plist-get item :title) (plist-get item :category)) item)))
                       (liana-agenda-items)))
     (mapcar (lambda (note) (cons (format "%s  (note)" (vulpea-note-title note)) note))
             (vulpea-db-query (lambda (note) (and (equal 0 (vulpea-note-level note)) (liana-visible-p note))))))))

(defun liana-block--task-id (item)
  "ID of the task ITEM, given one when it has none."
  (save-current-buffer
    (save-window-excursion
      (liana-agenda--goto (plist-get item :id) (plist-get item :file) (plist-get item :title) (plist-get item :pos))
      (org-with-wide-buffer
       (or (org-id-get)
           (prog1 (org-id-get-create)
             (save-buffer)
             (vulpea-db-update-file buffer-file-name)))))))

(defun liana-block--read ()
  "Ask what to wait for and return its ID, making a task of a new name."
  (let* ((candidates (save-excursion (liana-block--candidates)))
         (choice (string-trim (completing-read "waits for (a task, a note, or a new task): " candidates)))
         (found (cdr (assoc choice candidates))))
    (cond ((string-empty-p choice) (user-error "Nothing to wait for"))
          ((vulpea-note-p found) (vulpea-note-id found))
          (found (liana-block--task-id found))
          (t (liana-add-heading choice "task")))))

(defun liana-block--set (id)
  "Make the task at point wait for the task or note ID."
  (org-back-to-heading t)
  (let ((mine (org-entry-get (point) "ID"))
        (marker (or (org-id-find id 'marker) (user-error "Not found: %s" id))))
    (when (or (equal id mine)
              (and mine (org-with-point-at marker (equal mine (liana-block--target)))))
      (user-error "These two would wait for each other"))
    (org-entry-put (point) "BLOCKER" (format "ids(\"id:%s\") liana-open?" id))
    (unless (org-get-todo-state) (org-todo "TODO"))
    (message "Blocked until \"%s\" is done" (liana-waits-for))))

;;; States

(defmacro liana-block--in-task (&rest body)
  "Run BODY at the task at point, also from the agenda."
  `(if (derived-mode-p 'org-agenda-mode)
       (progn (org-with-point-at (or (get-text-property (pos-bol) 'org-hd-marker) (user-error "No task here"))
                ,@body)
              (org-agenda-redo))
     (save-excursion ,@body)))

(defun liana-todo--set (state)
  (if (derived-mode-p 'org-agenda-mode) (org-agenda-todo state) (org-todo state)))

(defun liana-todo-open ()
  "Make this a task to do, waiting for nothing."
  (interactive)
  (liana-block--in-task
    (org-back-to-heading t)
    (org-entry-delete (point) "BLOCKER")
    (org-todo "TODO"))
  (liana-block-refresh))

(defun liana-todo-done () "Finish this task." (interactive) (liana-todo--set "DONE"))
(defun liana-todo-cancel () "Decide against this task." (interactive) (liana-todo--set "CANCELLED"))
(defun liana-todo-none () "Make this no task." (interactive) (liana-todo--set 'none))

(defun liana-block ()
  "Make this task wait for another task or a note, new or old."
  (interactive)
  (liana-block--in-task
    (org-back-to-heading t)
    (liana-block--set (save-excursion (save-restriction (liana-block--read)))))
  (liana-block-refresh))

(transient-define-prefix liana-todo ()
  "Set the state of this task."
  [["This is"
    ("t" "TODO" liana-todo-open)
    ("b" "TODO (blocked) by..." liana-block)
    ("d" "DONE" liana-todo-done)
    ("c" "CANCELLED" liana-todo-cancel)
    ("SPC" "not a task" liana-todo-none)]
   ["With"
    ("p" "priority" org-priority)]])

;;; Showing it

(defun liana-block--mark-buffer ()
  "Write what each blocked task in this note waits for beside its state."
  (when (derived-mode-p 'org-mode)
    (remove-overlays nil nil 'liana-block t)
    (org-with-wide-buffer
     (goto-char (point-min))
     (while (re-search-forward "^[ \t]*:BLOCKER:" nil t)
       (save-excursion
         (org-back-to-heading t)
         (when-let* ((title (liana-waits-for))
                     (_ (looking-at org-todo-line-regexp))
                     (end (match-end 2))
                     (overlay (make-overlay (match-beginning 2) end nil t)))
           (overlay-put overlay 'liana-block t)
           (overlay-put overlay 'evaporate t)
           (overlay-put overlay 'after-string
                        (propertize (format " (blocked by %s)" title) 'face 'shadow))))))))

(defun liana-block-refresh ()
  "Bring the marks of blocked tasks up to date in the notes on screen."
  (dolist (window (window-list-1 nil 'no-minibuffer 'visible))
    (with-current-buffer (window-buffer window) (liana-block--mark-buffer))))

(defun liana-block--mark-later ()
  (when (and (not noninteractive) (liana-note-file-p))
    (run-with-idle-timer 0.3 nil (lambda (buffer)
                                   (when (buffer-live-p buffer)
                                     (with-current-buffer buffer (liana-block--mark-buffer))))
                         (current-buffer))))

(defun liana-block-setup ()
  (add-hook 'org-mode-hook #'liana-block--mark-later)
  (add-hook 'org-after-todo-state-change-hook #'liana-block-refresh))

(provide 'liana-block)
;;; liana-block.el ends here
