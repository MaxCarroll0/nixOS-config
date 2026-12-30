;;; liana-theme.el --- Themes of tasks, and the time spent on each -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-agenda)
(require 'liana-part)

(defconst liana-theme-tag "theme"
  "Tag of the tag notes that are themes.")

(defconst liana-theme-first
  '("coding prep" "composition" "music exercises" "projects" "config" "academic learning"
    "job search")
  "Themes a new store starts with.")

(defcustom liana-practice-theme "coding_prep"
  "Theme that recorded interview practice counts towards."
  :type 'string :group 'liana)

(defun liana-theme--tag-of (title)
  (replace-regexp-in-string "[^[:alnum:]_@]+" "_" (downcase (string-trim title))))

(defun liana-theme-notes ()
  "The tag notes that are themes, oldest first."
  (sort (seq-filter (lambda (note) (equal "tag" (liana-class-of note)))
                    (vulpea-db-query-by-tags-some (list liana-theme-tag)))
        :key (lambda (note) (list (or (cdr (assoc "CREATED" (vulpea-note-properties note))) "")
                                  (vulpea-note-path note)))))

(defun liana-themes ()
  "Every theme as (TAG . TITLE), oldest first."
  (mapcar (lambda (note) (cons (liana-theme--tag-of (vulpea-note-title note)) (vulpea-note-title note)))
          (liana-theme-notes)))

(defun liana-new-theme (title)
  "Make TITLE a theme."
  (interactive "snew theme: ")
  (when (assoc (liana-theme--tag-of title) (liana-themes))
    (user-error "\"%s\" is already a theme" title))
  (prog1 (liana-create title "tag" :tags (list liana-theme-tag)
                       :body (format "Tasks and projects tagged =%s=." (liana-theme--tag-of title)))
    (liana-theme-offer)))

(defun liana-theme-start ()
  "Create the first themes, unless there are some already."
  (interactive)
  (unless (liana-themes) (mapc #'liana-new-theme liana-theme-first)))

(defvar liana-theme--known nil
  "The themes when they were last read.")

(defun liana-theme-offer (&rest _)
  "Read the themes again and offer them wherever Org asks for a tag."
  (setq liana-theme--known (liana-themes)
        org-tag-persistent-alist (mapcar (lambda (theme) (list (car theme))) liana-theme--known)))

(defun liana-theme-of (tags)
  "The closest of TAGS that is a theme, or an empty string."
  (or (seq-find (lambda (tag) (assoc tag liana-theme--known)) (reverse tags)) ""))

(defun liana-theme--read (prompt)
  (let ((themes (liana-themes)))
    (car (rassoc (completing-read prompt (mapcar #'cdr themes) nil t) themes))))

(defun liana-theme-put (theme)
  "Give the heading at point THEME in place of the one it has itself."
  (org-back-to-heading t)
  (org-set-tags (append (seq-remove (lambda (tag) (assoc tag (liana-themes))) (org-get-tags nil t))
                        (and theme (list theme)))))

(defun liana-theme-set (theme)
  "Give the task at point, in a note or the agenda, THEME."
  (interactive (list (liana-theme--read "theme: ")))
  (if (not (derived-mode-p 'org-agenda-mode)) (liana-theme-put theme)
    (let ((marker (or (org-get-at-bol 'org-hd-marker) (org-agenda-error))))
      (org-with-point-at marker (liana-theme-put theme))
      (org-agenda-redo))))

(defun liana-theme-tasks (theme)
  "List the open tasks of THEME."
  (interactive (list (liana-theme--read "tasks of theme: ")))
  (liana-agenda-use-every-task)
  (let ((org-agenda-overriding-header (format "Tasks of %s" theme))
        (org-agenda-skip-function
         (lambda ()
           (unless (equal theme (liana-theme-of (liana-part-tags)))
             (save-excursion (outline-next-heading) (point))))))
    (org-todo-list)))

;;; Time

(defconst liana-theme-little 15
  "Minutes counted for work with neither a clock nor an estimate.")

(defconst liana-theme--work "CLOCK: \\[|CLOSED: \\[|- State \"DONE\"")

(defvar liana-theme--read-files (make-hash-table :test #'equal)
  "What was read from each note, as (TICK . TASKS).")

(defun liana-theme--minutes (text)
  (condition-case nil (round (org-duration-to-minutes text)) (error 0)))

(defun liana-theme--task ()
  "Work recorded on the heading at point: known minutes by day, and days it is only known of."
  (let ((end (save-excursion (outline-next-heading) (point)))
        known marked finished)
    (pcase-dolist (`(,day . ,minutes) (liana-agenda--clocks))
      (if (> minutes 0) (cl-incf (alist-get day known 0 nil #'equal) minutes)
        (push day marked)))
    (save-excursion
      (while (re-search-forward "\\(?:CLOSED: \\|- State \"DONE\" .*?\\)\\(\\[[^]]+\\]\\)" end t)
        (push (liana-day (org-time-string-to-time (match-string-no-properties 1))) finished)))
    (when (or known marked finished)
      (list :title (org-link-display-format (org-get-heading t t t t))
            :id (org-id-get)
            :project (plist-get (liana-agenda--project-place) :id)
            :tags (liana-part-tags)
            :known known
            :finished (delete-dups (copy-sequence finished))
            :milestone (and (member "milestone" (org-get-tags nil t)) t)
            :only (seq-remove (lambda (day) (assoc day known))
                              (delete-dups
                               (append marked (and (null (liana-part-ids (org-id-get))) finished))))
            :estimate (liana-theme--minutes (or (org-entry-get (point) org-effort-property) ""))))))

(defun liana-theme--tasks-in (file)
  (with-current-buffer (liana-buffer file)
    (let ((tick (list (buffer-chars-modified-tick) (current-buffer)))
          (old (gethash file liana-theme--read-files)))
      (if (and (equal tick (car old)) (not (eq (current-buffer) (org-clocking-buffer)))) (cdr old)
        (let (tasks (case-fold-search nil))
          (org-with-wide-buffer
           (goto-char (point-min))
           (while (outline-next-heading)
             (when-let* ((task (liana-theme--task))) (push task tasks))))
          (puthash file (cons tick tasks) liana-theme--read-files)
          tasks)))))

(defun liana-theme--worked (task)
  "The days TASK was worked on as (DAY . MINUTES).
Without clocked time, its estimate is shared over the days it was marked."
  (let* ((known (plist-get task :known))
         (only (plist-get task :only))
         (left (- (plist-get task :estimate) (apply #'+ (mapcar #'cdr known))))
         (share (and only (max liana-theme-little (round left (length only))))))
    (append known (mapcar (lambda (day) (cons day share)) only))))

(defvar liana-theme--practice nil
  "Interview practice as (LOG-TIME . ((DAY . MINUTES) ...)).")

(defun liana-theme--practice ()
  (let* ((log (expand-file-name "interview/log.jsonl" (or (getenv "XDG_STATE_HOME") "~/.local/state")))
         (time (file-attribute-modification-time (file-attributes log))))
    (when (and time (executable-find "interview"))
      (unless (equal time (car liana-theme--practice))
        (setq liana-theme--practice
              (cons time
                    (ignore-errors
                      (with-temp-buffer
                        (call-process "interview" nil '(t nil) nil "log" "--json" "--days" "400")
                        (goto-char (point-min))
                        (let (days)
                          (maphash (lambda (day log)
                                     (let ((minutes (round (gethash "total" log 0) 60)))
                                       (when (> minutes 0) (push (cons day minutes) days))))
                                   (gethash "days" (json-parse-buffer)))
                          days))))))
      (cdr liana-theme--practice))))

(defun liana-theme-work ()
  "All recorded work, as entries with :day, :minutes, :theme, :title, :id and :project."
  (liana-theme-offer)
  (liana-part-remembering (liana-theme--read-work)))

(defun liana-theme--read-work ()
  (let (work)
    (dolist (file (liana-agenda-files liana-theme--work))
      (dolist (task (liana-theme--tasks-in file))
        (let ((theme (liana-theme-of (plist-get task :tags))))
          (pcase-dolist (`(,day . ,minutes) (liana-theme--worked task))
            (push (list :day day :minutes minutes :theme theme :title (plist-get task :title)
                        :id (or (plist-get task :id) "") :project (or (plist-get task :project) "")) work)))))
    (pcase-dolist (`(,day . ,minutes) (and (assoc liana-practice-theme liana-theme--known) (liana-theme--practice)))
      (push (list :day day :minutes minutes :theme liana-practice-theme :title "Interview practice"
                  :id "" :project "")
            work))
    work))

(defun liana-theme-finished ()
  "Tasks I have finished, as entries with :title, :milestone and :day."
  (liana-part-remembering
    (seq-mapcat (lambda (file)
                  (seq-mapcat (lambda (task)
                                (mapcar (lambda (day) (list :title (plist-get task :title) :milestone (plist-get task :milestone) :day day))
                                        (plist-get task :finished)))
                              (liana-theme--tasks-in file)))
                (liana-agenda-files liana-theme--work))))

(defun liana-theme-totals (work)
  "Minutes in WORK for each theme, most first."
  (sort (mapcar (lambda (group)
                  (cons (car group)
                        (apply #'+ (mapcar (lambda (entry) (plist-get entry :minutes)) (cdr group)))))
                (seq-group-by (lambda (entry) (plist-get entry :theme)) work))
        :key #'cdr :reverse t))

(defun liana-theme-data ()
  "What the theme calendar shows."
  (let ((days (make-hash-table :test #'equal)))
    (dolist (group (seq-group-by (lambda (entry) (plist-get entry :day)) (liana-theme-work)))
      (let ((totals (liana-theme-totals (cdr group))))
        (puthash (car group)
                 (list :total (apply #'+ (mapcar #'cdr totals))
                       :themes (vconcat (mapcar (lambda (total)
                                                  (list :tag (car total) :minutes (cdr total)))
                                                totals))
                       :tasks (vconcat (sort (cdr group) :key (lambda (entry) (plist-get entry :minutes))
                                             :reverse t)))
                 days)))
    (list :today (liana-day)
          :themes (vconcat (mapcar (lambda (theme) (list :tag (car theme) :title (cdr theme)))
                                   (liana-themes)))
          :days days)))

(defun liana-theme-setup ()
  (liana-theme-offer)
  (advice-add 'liana-agenda-use-every-task :after #'liana-theme-offer))

(provide 'liana-theme)
;;; liana-theme.el ends here
