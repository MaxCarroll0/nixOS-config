;;; liana-block.el --- Task states, and what a blocked task waits for -*- lexical-binding: t; -*-

(require 'seq)
(require 'org)
(require 'org-edna)
(require 'transient)
(require 'liana-note)

(declare-function liana-add-heading "liana-capture")
(declare-function liana-agenda-items "liana-agenda")
(declare-function liana-agenda-files "liana-agenda")
(declare-function liana-agenda--goto "liana-agenda")
(declare-function org-agenda-todo "org-agenda")
(declare-function org-agenda-redo "org-agenda")

;;; Being blocked

(defun org-edna-condition/liana-open? (neg)
  "Block while a target task is unfinished, or with NEG finished."
  (let ((open (and (org-get-todo-state) (not (org-entry-is-done-p)))))
    (when (if neg (not open) open) (org-get-heading t t t t))))

(defun org-edna-finder/liana-loose (key)
  "Find the loose task with KEY as its CUSTOM_ID, in whatever file it is."
  (when-let* ((file (car (liana-agenda-files (format "^[ \t]*:CUSTOM_ID:[ \t]+%s[ \t]*$" (regexp-quote key))))))
    (with-current-buffer (liana-buffer file)
      (org-with-wide-buffer
       (when-let* ((place (org-find-property "CUSTOM_ID" key))) (list (copy-marker place)))))))

(defun liana-block--target ()
  "Where the task is that the one at point was told to wait for."
  (let ((blocker (or (org-entry-get (point) "BLOCKER") "")))
    (cond ((string-match "ids(\"?\\(?:id:\\)?\\([^\") ]+\\)" blocker) (org-id-find (match-string 1 blocker) 'marker))
          ((string-match "liana-loose(\"\\([^\"]+\\)\")" blocker) (car (org-edna-finder/liana-loose (match-string 1 blocker)))))))

(defun liana-waits-for ()
  "Title of what the task at point still waits for, or nil when it is free."
  (when (and (org-entry-get (point) "BLOCKER")
             (org-get-todo-state)
             (not (org-entry-is-done-p))
             (let ((org-blocker-hook '(org-edna-blocker-function))) (org-entry-blocked-p)))
    (if-let* ((target (liana-block--target)))
        (org-with-point-at target (org-link-display-format (org-get-heading t t t t)))
      "another task")))

;;; Choosing what to wait for

(defun liana-block--candidates ()
  "Open tasks to wait for, as (LABEL . TASK)."
  (let ((file buffer-file-name) (title (org-get-heading t t t t)))
    (delq nil (mapcar (lambda (item)
                        (unless (or (eq t (plist-get item :done)) (equal "" (plist-get item :todo))
                                    (and (equal file (plist-get item :file)) (equal title (plist-get item :title))))
                          (cons (format "%s  (%s)" (plist-get item :title)
                                        (if (eq t (plist-get item :loose)) (concat "loose, " (plist-get item :file_title))
                                          (plist-get item :category)))
                                item)))
                      (liana-agenda-items)))))

(defun liana-block--place (item)
  "Where the task ITEM is."
  (save-current-buffer
    (save-excursion
      (liana-agenda--goto (plist-get item :id) (plist-get item :file) (plist-get item :title) (plist-get item :pos))
      (point-marker))))

(defun liana-block--read ()
  "Ask what to wait for and return where it is, making a task of a new name."
  (let* ((candidates (save-excursion (liana-block--candidates)))
         (choice (string-trim (completing-read "waits for (a task, or the name of a new one): " candidates)))
         (found (cdr (assoc choice candidates))))
    (cond ((string-empty-p choice) (user-error "Nothing to wait for"))
          (found (liana-block--place found))
          (t (org-id-find (liana-add-heading choice "task") 'marker)))))

(defun liana-block--finder ()
  "How a blocked task finds the one at point, which stays loose if it is."
  (if-let* ((id (org-id-get))) (format "ids(\"id:%s\")" id)
    (format "liana-loose(\"%s\")"
            (or (org-entry-get (point) "CUSTOM_ID")
                (let ((key (org-id-new)) (unsaved (buffer-modified-p)))
                  (org-entry-put (point) "CUSTOM_ID" key)
                  (unless unsaved (save-buffer))
                  key)))))

(defun liana-block--set (target)
  "Make the task at point wait for the task at TARGET, a marker or an ID."
  (org-back-to-heading t)
  (let ((here (point-marker))
        (target (if (markerp target) target (or (org-id-find target 'marker) (user-error "Not found: %s" target)))))
    (org-with-point-at target
      (unless (and (not (org-before-first-heading-p)) (org-get-todo-state)) (user-error "Only a task can be waited for"))
      (when (or (equal here target) (equal here (liana-block--target)))
        (user-error "These two would wait for each other")))
    (org-entry-put (point) "BLOCKER" (concat (org-with-point-at target (liana-block--finder)) " liana-open?"))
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
  "Make this task wait for another task, new or old."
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
