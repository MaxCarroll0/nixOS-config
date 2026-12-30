;;; liana-plan.el --- What to do today: suggestions, the plan note and replanning -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-agenda)
(require 'liana-capture)
(require 'liana-theme)
(require 'liana-goal)
(require 'liana-period)
(require 'liana-sync)

(defcustom liana-plan-suggestions 5
  "Suggestions shown at a time."
  :type 'natnum :group 'liana)

(defcustom liana-plan-forget-days 30
  "Days until a rejected suggestion counts as if it never was."
  :type 'natnum :group 'liana)

;;; Decisions

(defun liana-plan-key (item)
  "What ITEM, an agenda item, is known by in the decision log."
  (if (string-empty-p (plist-get item :id))
      (concat (file-relative-name (plist-get item :file) liana-directory) "#" (plist-get item :title))
    (plist-get item :id)))

(defun liana-decide (choice key title)
  "Log CHOICE (today, later, reject or defer) about KEY, called TITLE."
  (let ((coding-system-for-write 'utf-8-unix))
    (write-region (concat (json-serialize (list :time (truncate (float-time)) :choice choice
                                                :key key :title title))
                          "\n")
                  nil (liana-state-file "decisions.jsonl") t 'silent)))

(defun liana-decisions ()
  "Decisions still remembered, oldest first."
  (let ((file (liana-state-file "decisions.jsonl"))
        (since (- (float-time) (* 86400 liana-plan-forget-days)))
        decisions)
    (when (file-exists-p file)
      (with-temp-buffer
        (insert-file-contents file)
        (while (not (eobp))
          (when-let* ((decision (ignore-errors (json-parse-buffer :object-type 'plist)))
                      ((> (plist-get decision :time) since)))
            (push decision decisions))
          (forward-line 1))))
    (nreverse decisions)))

(defun liana-plan-disfavour (key decisions)
  "How much of a rejection of KEY remains, from 0 to 1, or t if put off for today."
  (let ((mine (seq-filter (lambda (decision) (equal key (plist-get decision :key))) decisions)))
    (or (seq-some (lambda (decision)
                    (and (equal "later" (plist-get decision :choice))
                         (equal (liana-day) (liana-day (plist-get decision :time)))))
                  mine)
        (if-let* ((rejected (seq-find (lambda (decision) (equal "reject" (plist-get decision :choice)))
                                      (reverse mine))))
            (max 0.0 (- 1.0 (/ (- (float-time) (plist-get rejected :time))
                               (* 86400.0 liana-plan-forget-days))))
          0.0))))

;;; Suggestions

(defun liana-plan--open-p (item)
  (and (not (eq t (plist-get item :done))) (equal "TODO" (plist-get item :todo))
       (string-empty-p (or (plist-get item :blocker) ""))))

(defun liana-plan--planned-p (item)
  "Whether ITEM is already meant for today."
  (let ((date (plist-get item :scheduled)))
    (not (or (string-empty-p date) (string< (liana-day) date)))))

(defun liana-plan--idle-days (work)
  "Days since each theme was last worked on in WORK, 30 when longer ago."
  (when work
    (mapcar (lambda (theme)
              (let ((last (seq-reduce (lambda (last entry)
                                        (if (and (equal (car theme) (plist-get entry :theme))
                                                 (string< last (plist-get entry :day)))
                                            (plist-get entry :day) last))
                                      work "")))
                (cons (car theme)
                      (if (string-empty-p last) 30 (min 30 (- (liana-days-until last)))))))
            liana-theme--known)))

(defun liana-plan--score (item decisions work idle &optional plan)
  "Score ITEM for today as (SCORE . REASONS), or nil when it was put off.
PLAN is the context of the plan for this week or month, if there is one."
  (let ((disfavour (liana-plan-disfavour (liana-plan-key item) decisions))
        (score (org-get-priority (if (string-empty-p (plist-get item :priority)) ""
                                   (format "[#%s] " (plist-get item :priority)))))
        reasons)
    (unless (eq t disfavour)
      (cl-flet ((add (points reason) (cl-incf score points) (when reason (push reason reasons))))
        (unless (string-empty-p (plist-get item :deadline))
          (let ((days (liana-days-until (plist-get item :deadline))))
            (when (< days 30) (add (* 100 (- 30 days)) (liana-due-text (plist-get item :deadline))))))
        (when (equal "A" (plist-get item :priority)) (add 0 "priority A"))
        (when (equal "active" (plist-get item :kind)) (add 200 nil))
        (when (seq-some (lambda (entry) (and (equal (plist-get item :title) (plist-get entry :title))
                                             (<= -3 (liana-days-until (plist-get entry :day)))))
                        work)
          (add 600 "started this week"))
        (when plan
          (pcase (liana-period-place item plan)
            ('now (add 1500 (format "planned for %s" (liana-period-title (plist-get plan :now)))))
            ('pool (add 800 (format "in the plan for %s" (liana-period-title (plist-get plan :name)))))))
        (pcase-let ((`(,_ ,wanted ,had ,_) (assoc (plist-get item :theme) (plist-get plan :shares))))
          (when wanted
            (when (zerop wanted) (add -1000 nil))
            (let ((behind (- wanted (or had 0))))
              (when (> behind 0.05)
                (add (round (* 1500 behind))
                     (and had (format "%s is behind" (cdr (assoc (plist-get item :theme) liana-theme--known)))))))))
        (let ((days (alist-get (plist-get item :theme) idle 0 nil #'equal))
              (theme (cdr (assoc (plist-get item :theme) liana-theme--known))))
          (when (> days 3)
            (add (* 25 days) (if (>= days 30) (format "no %s for a month" theme)
                               (format "no %s for %d days" theme days)))))
        (cl-incf score (* -3000 disfavour)))
      (cons score (nreverse reasons)))))

(defun liana-plan-candidates (&optional items)
  "Open tasks not yet planned for today as (ITEM SCORE REASON), best first."
  (let* ((decisions (liana-decisions))
         (items (or items (liana-agenda-items)))
         (work (seq-filter (lambda (entry) (< (- (liana-days-until (plist-get entry :day))) 30))
                           (liana-theme-work)))
         (plan (liana-part-remembering (liana-period-context work)))
         (idle (seq-remove (lambda (theme) (assoc (car theme) (plist-get plan :shares))) (liana-plan--idle-days work))))
    (sort (delq nil
                (mapcar (lambda (item)
                          (when (and (liana-plan--open-p item) (not (liana-plan--planned-p item))
                                     (not (eq t (plist-get item :loose)))
                                     (= (plist-get item :parts) (plist-get item :finished))
                                     (or (not (equal "someday" (plist-get item :kind)))
                                         (and plan (memq (liana-period-place item plan) '(now pool)))))
                            (when-let* ((scored (liana-plan--score item decisions work idle plan)))
                              (list item (car scored) (string-join (cdr scored) ", ")))))
                        items))
          :key #'cadr :reverse t)))

(defun liana-plan-vary (candidates count)
  "The best COUNT of CANDIDATES, each less likely the more of its project or theme is chosen."
  (let ((left candidates) chosen)
    (while (and left (< (length chosen) count))
      (let ((best (car (sort left :key (lambda (candidate)
                                         (let ((item (car candidate)))
                                           (- (cadr candidate)
                                              (* 500 (seq-count
                                                      (lambda (other)
                                                        (or (equal (plist-get item :category) (plist-get (car other) :category))
                                                            (and (not (string-empty-p (plist-get item :theme)))
                                                                 (equal (plist-get item :theme) (plist-get (car other) :theme)))))
                                                      chosen)))))
                             :reverse t))))
        (push best chosen)
        (setq left (remq best left))))
    (nreverse chosen)))

;;; The plan note

(defun liana-plan-file (&optional day)
  (expand-file-name (format "plans/%s.org" (or day (liana-day))) liana-directory))

(defun liana-plan-days ()
  "Days that have a plan note, latest first."
  (let ((directory (file-name-directory (liana-plan-file))))
    (when (file-directory-p directory)
      (mapcar #'file-name-base
              (nreverse (directory-files directory nil "\\`[0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}\\.org\\'"))))))

(defun liana-plan-last-day ()
  "The last day before today with a plan, or yesterday."
  (or (seq-find (lambda (day) (string< day (liana-day))) (liana-plan-days))
      (liana-day nil -1)))

(defun liana-plan--progress ()
  "What was done since the last plan."
  (let* ((since (liana-plan-last-day))
         (work (seq-filter (lambda (entry) (not (string< (plist-get entry :day) since))) (liana-theme-work)))
         (totals (liana-theme-totals work)))
    (if (null work) (format "Nothing recorded since %s.\n" since)
      (concat (format "Since %s: %s.\n" since
                      (mapconcat (lambda (total)
                                   (format "%s %s" (or (cdr (assoc (car total) liana-theme--known)) "no theme")
                                           (org-duration-from-minutes (cdr total) 'h:mm)))
                                 totals ", "))
              (mapconcat (lambda (group)
                           (format "- %s (%s)\n" (car group)
                                   (org-duration-from-minutes
                                    (apply #'+ (mapcar (lambda (entry) (plist-get entry :minutes)) (cdr group)))
                                    'h:mm)))
                         (seq-group-by (lambda (entry) (plist-get entry :title)) (reverse work)) "")))))

(defun liana-plan-create ()
  "Today's plan note, created when missing."
  (let ((file (liana-plan-file)))
    (unless (file-exists-p file)
      (liana-create (concat "Plan " (liana-day)) "document" :tags '("plan") :file file
                    :body (concat "* Progress\n" (liana-plan--progress) "\n* Tasks\n\n* Misc\n")))
    file))

(defconst liana-plan--line "^- [A-Z]+ \\(\\[\\[id:\\([^]]+\\)\\]\\[.*?\\]\\]\\)\\(?: (.*)\\)?$")

(defun liana-plan--state (id &optional until)
  "State of the task with ID as it is shown in a plan, or nil when it is gone.
It has moved when it is scheduled after UNTIL, today by default."
  (when-let* ((marker (org-id-find id 'marker)))
    (org-with-point-at marker
      (let ((scheduled (liana-agenda--timestamp "SCHEDULED")))
        (concat (if (liana-agenda--done-today-p) "DONE" (or (org-get-todo-state) "TODO"))
                " " (org-link-make-string (concat "id:" id)
                                          (org-link-display-format (org-get-heading t t t t)))
                (if (and scheduled (string< (or until (liana-day)) scheduled) (not (org-entry-is-done-p))
                         (not (liana-agenda--done-today-p)))
                    (format " (moved to %s)" scheduled) ""))))))

(defmacro liana-plan--edit (file &rest body)
  "Run BODY in the plan note FILE, saving it if BODY changed it and nothing else was unsaved."
  (declare (indent 1))
  `(with-current-buffer (liana-buffer ,file)
     (let ((unsaved (buffer-modified-p))
           (before (buffer-string)))
       (save-excursion (org-with-wide-buffer (goto-char (point-min)) ,@body))
       (cond ((equal before (buffer-string)) (unless unsaved (set-buffer-modified-p nil)))
             ((not unsaved) (save-buffer))))))

(defun liana-plan--collect ()
  "List the tasks I put on today myself in today's plan note."
  (dolist (item (liana-agenda-items))
    (when (and (not (eq t (plist-get item :loose))) (not (string-empty-p (plist-get item :todo)))
               (liana-plan--planned-p item))
      (liana-plan-add (plist-get item :id)))))

(defun liana-plan-update (&optional file)
  "Show the present state of each task in the plan note FILE."
  (let ((day (if file (file-name-base file) (liana-day))))
    (when (equal day (liana-day)) (liana-plan--collect))
    (liana-plan--edit (liana-plan-file day)
      (while (re-search-forward liana-plan--line nil t)
        (let ((beg (pos-bol)) (end (pos-eol)))
          (when-let* ((state (save-match-data (liana-plan--state (match-string-no-properties 2) day))))
            (unless (equal (concat "- " state) (buffer-substring-no-properties beg end))
              (delete-region beg end)
              (goto-char beg)
              (insert "- " state))))))))

(defun liana-plan--opened ()
  "Update a day's plan note as it is opened."
  (when-let* ((_ (liana-note-file-p)) (name (liana-period-of-file buffer-file-name)) (_ (eq 'day (liana-period-level name))))
    (liana-plan-update buffer-file-name)))

(defun liana-plan-add (id)
  "List the task with ID in today's plan note."
  (liana-plan--edit (liana-plan-create)
    (unless (save-excursion (search-forward (concat "[[id:" id "]") nil t))
      (if (re-search-forward "^\\* Tasks *$" nil t) (forward-line 1)
        (goto-char (point-max))
        (unless (bolp) (insert "\n"))
        (insert "* Tasks\n"))
      (while (looking-at-p "- ") (forward-line 1))
      (unless (bolp) (insert "\n"))
      (insert "- " (or (liana-plan--state id) (error "No task %s" id)) "\n"))))

(defun liana-plan-day ()
  "Open today's plan note."
  (interactive)
  (pop-to-buffer-same-window (liana-buffer (liana-plan-create)))
  (liana-plan-update)
  (goto-char (point-max)))

(defun liana-plan-show ()
  "Show today's plan note in the window I last worked in and return its buffer's name."
  (select-frame-set-input-focus (liana-agenda--frame))
  (liana-plan-day)
  (buffer-name))

;;; Taking a task

(cl-defun liana-plan-take (item &key effort theme)
  "Do ITEM, an agenda item, today. EFFORT and THEME fill in what it lacks."
  (let (id)
    (liana-agenda--edit (list (plist-get item :id) (plist-get item :file) (plist-get item :title)
                              (plist-get item :pos))
      (org-schedule nil (liana-day))
      (unless (or (null effort) (org-entry-get (point) org-effort-property)
                  (zerop (liana-theme--minutes effort)))
        (org-entry-put (point) org-effort-property effort))
      (when (and theme (assoc theme liana-theme--known) (string-empty-p (liana-theme-of (org-get-tags))))
        (liana-theme-put theme))
      (setq id (org-id-get-create)))
    (liana-plan-add id)
    id))

(defun liana-plan--project-file (project)
  "The note called PROJECT that can hold tasks, if any."
  (and project
       (seq-find (lambda (file)
                   (seq-some (lambda (note) (and (zerop (vulpea-note-level note))
                                                 (string-equal-ignore-case project (vulpea-note-title note))))
                             (vulpea-db-query-by-file-paths (list file))))
                 (liana-task-files))))

(cl-defun liana-plan-new (title &key effort theme project)
  "Add the task TITLE to PROJECT, or to the task list, and do it today."
  (let* ((file (or (liana-plan--project-file project) (liana-tasks-file)))
         (buffer (liana-buffer file))
         (unsaved (buffer-modified-p buffer))
         (title (string-trim (replace-regexp-in-string "[\n\r]+" " " title)))
         pos)
    (with-current-buffer buffer
      (org-with-wide-buffer
       (if (equal file (liana-tasks-file)) (goto-char (point-max))
         (goto-char (or (org-find-exact-headline-in-buffer "Tasks" nil t)
                        (progn (goto-char (point-max))
                               (unless (bolp) (insert "\n"))
                               (insert "* Tasks\n")
                               (forward-line -1)
                               (point))))
         (org-end-of-subtree t))
       (unless (bolp) (insert "\n"))
       (setq pos (point))
       (insert (if (equal file (liana-tasks-file)) "* TODO " "** TODO ") title "\n")
       (goto-char pos)
       (liana-stamp "task" nil))
      (unless unsaved (save-buffer)))
    (liana-plan-take (list :id "" :file file :title title :pos pos) :effort effort :theme theme)))

;;; Replanning

(defun liana-plan--effort (item)
  "Minutes ITEM is expected to take."
  (let ((minutes (liana-theme--minutes (plist-get item :effort))))
    (if (zerop minutes) liana-theme-little minutes)))

(defun liana-plan-fit (minutes &optional items)
  "Split what is planned for today into (FITS . REST), given MINUTES left."
  (let ((left minutes) fits rest)
    (dolist (item (sort (seq-filter (lambda (item) (and (liana-plan--open-p item) (liana-plan--planned-p item)))
                                    (or items (liana-agenda-items)))
                        :key (lambda (item)
                               (list (if (string-empty-p (plist-get item :time)) 1 0)
                                     (if (or (string-empty-p (plist-get item :deadline))
                                             (string< (liana-day) (plist-get item :deadline)))
                                         1 0)
                                     (if (string-empty-p (plist-get item :priority)) org-priority-default
                                       (string-to-char (plist-get item :priority)))
                                     (liana-plan--effort item)))))
      (let ((effort (liana-plan--effort item)))
        (if (and (> effort left) (string-empty-p (plist-get item :time))) (push item rest)
          (cl-decf left effort)
          (push item fits))))
    (cons (nreverse fits) (nreverse rest))))

;;; The morning

(defvar liana-plan-greet-functions nil
  "Called when the morning plan is due.")

(defvar liana-plan--timer nil)

(defun liana-plan--read-morning ()
  (let ((file (liana-state-file "morning.json")))
    (or (and (file-exists-p file)
             (ignore-errors
               (with-temp-buffer (insert-file-contents file)
                                 (json-parse-buffer :object-type 'plist :null-object nil))))
        nil)))

(defun liana-plan--write-morning (&optional again)
  "Remember that the plan was offered today, to be offered AGAIN at that time."
  (write-region (json-serialize (list :day (liana-day) :again (or again :null))) nil
                (liana-state-file "morning.json") nil 'silent))

(defun liana-plan-due-p ()
  "Whether to offer the plan now."
  (let ((morning (liana-plan--read-morning)))
    (and (equal (liana-day) (format-time-string "%Y-%m-%d"))
         (not (file-exists-p (liana-plan-file)))
         (or (not (equal (liana-day) (plist-get morning :day)))
             (and (plist-get morning :again) (>= (float-time) (plist-get morning :again)))))))

(defun liana-plan--offer (&rest _)
  (remove-hook 'liana-sync-finished-functions #'liana-plan--offer)
  (when (timerp liana-plan--timer) (cancel-timer liana-plan--timer))
  (setq liana-plan--timer nil)
  (if (liana-plan-due-p)
      (progn (liana-plan--write-morning)
             (run-hooks 'liana-plan-greet-functions))
    (liana-plan--wait-again)))

(defun liana-plan--wait-again ()
  "Come back when a plan put off for some minutes is due."
  (let* ((morning (liana-plan--read-morning))
         (again (plist-get morning :again)))
    (when (and again (equal (liana-day) (plist-get morning :day)) (> again (float-time)))
      (setq liana-plan--timer (run-at-time (seconds-to-time again) nil #'liana-plan--offer)))))

(defun liana-plan-unlocked ()
  "The screen was unlocked: offer the plan if it is due, once notes are up to date."
  (when (liana-plan-due-p)
    (when (timerp liana-plan--timer) (cancel-timer liana-plan--timer))
    (setq liana-plan--timer (run-at-time 8 nil #'liana-plan--offer))
    (add-hook 'liana-sync-finished-functions #'liana-plan--offer)
    (unless (liana-sync-available-p) (liana-plan--offer))
    (liana-sync))
  t)

(defun liana-plan-later (&optional minutes)
  "Offer the plan again in MINUTES, 15 by default."
  (interactive)
  (liana-plan--write-morning (+ (truncate (float-time)) (* 60 (or minutes 15))))
  (liana-plan--wait-again))

(defun liana-plan-skip ()
  "Go without a plan today."
  (interactive)
  (liana-plan--write-morning))

(defun liana-plan-setup ()
  (add-hook 'find-file-hook #'liana-plan--opened)
  (unless noninteractive (liana-plan--wait-again)))

(provide 'liana-plan)
;;; liana-plan.el ends here
