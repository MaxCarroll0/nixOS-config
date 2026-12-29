;;; liana-agenda.el --- Today's agenda as data -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'org-agenda)
(require 'org-clock)
(require 'org-duration)
(require 'calendar)

(defconst liana-agenda--dated "^\\*+ (TODO|NEXT|WAITING) |<[0-9]{4}-[0-9]{2}-[0-9]{2}")

(defun liana-task-files ()
  "Notes a task can be moved to: those with tasks, indexes, projects and the task list."
  (cons (liana-tasks-file)
        (delete (liana-tasks-file)
                (liana-agenda-files (concat liana-agenda--dated "|^:CLASS: +index|^#\\+filetags:.*:project:")))))

(defun liana-agenda-files (&optional pattern)
  "Notes that can hold a task or a date, or match PATTERN, so the rest are never opened."
  (let ((default-directory liana-directory))
    (mapcar (lambda (file) (expand-file-name file liana-directory))
            (seq-filter
             (lambda (line) (not (string-empty-p line)))
             (with-temp-buffer
               (call-process "rg" nil t nil "--no-config" "--files-with-matches"
                             "--sort" "path" "--glob" "*.org" "--regexp"
                             (or pattern liana-agenda--dated) ".")
               (split-string (buffer-string) "\n"))))))

(defvar org-agenda-show-log-scoped)

(defconst liana-agenda-loose "Tasks"
  "Category of the tasks that belong to no project.")

(defconst liana-agenda-someday-tag "someday"
  "Tag of projects that are not being worked on.")

(defun liana-agenda--projects (categories)
  (seq-uniq (remove liana-agenda-loose categories)))

(defun liana-agenda--blocked-p (entry)
  "Whether the task of ENTRY waits for its parts or another task."
  (org-with-point-at (or (get-text-property 0 'org-hd-marker entry)
                         (get-text-property 0 'org-marker entry))
    (org-back-to-heading t)
    (and (not (org-entry-is-done-p)) (org-entry-blocked-p))))

(defun liana-agenda--worked-today ()
  "Time clocked today on the task at point, 0:00 for only a mark, or an empty string."
  (let ((end (save-excursion (outline-next-heading) (point)))
        (today (concat "^[ \t]*CLOCK: \\[" (format-time-string "%Y-%m-%d"))))
    (if (save-excursion (re-search-forward today end t))
        (org-duration-from-minutes
         (save-restriction
           (narrow-to-region (point) end)
           (org-clock-sum (org-time-string-to-time (format-time-string "<%Y-%m-%d 00:00>")))
           (or (get-text-property (point) :org-clock-minutes) 0)))
      "")))

(defun liana-agenda--timestamp (property)
  (when-let* ((value (org-entry-get (point) property)))
    (format-time-string "%Y-%m-%d" (org-time-string-to-time value))))

(defun liana-agenda--item (entry)
  (let ((time (get-text-property 0 'time-of-day entry))
        (type (get-text-property 0 'type entry)))
    (org-with-point-at (or (get-text-property 0 'org-hd-marker entry)
                           (get-text-property 0 'org-marker entry))
      (org-back-to-heading t)
      (let ((priority (nth 3 (org-heading-components))))
        (list :id (or (org-entry-get (point) "ID") "")
              :pos (point)
              :file buffer-file-name
              :title (org-link-display-format (org-get-heading t t t t))
              :todo (if (equal "repeated" type) "DONE" (or (org-get-todo-state) ""))
              :done (if (or (org-entry-is-done-p) (equal "repeated" type)) t :false)
              :kind (cond ((not (string-prefix-p "todo" type)) "today")
                          ((equal "NEXT" (org-get-todo-state)) "next")
                          ((member liana-agenda-someday-tag (org-get-tags)) "someday")
                          (t "open"))
              :worked (liana-agenda--worked-today)
              :type type
              :category (or (get-text-property 0 'org-category entry) (org-get-category) "")
              :extra (string-trim (replace-regexp-in-string
                                   "(.*" "" (or (get-text-property 0 'extra entry) "")))
              :tags (vconcat (seq-difference (mapcar #'substring-no-properties (org-get-tags nil t))
                                             liana-tagged-classes))
              :time (if (and time (not (member type '("closed" "clock"))))
                        (format "%02d:%02d" (/ time 100) (% time 100)) "")
              :priority (if priority (char-to-string priority) "")
              :effort (or (org-entry-get (point) org-effort-property) "")
              :scheduled (or (liana-agenda--timestamp "SCHEDULED") "")
              :deadline (or (liana-agenda--timestamp "DEADLINE") ""))))))

(defun liana-agenda-group (item)
  "Heading ITEM is listed under, empty for today."
  (pcase (plist-get item :kind)
    ("today" "")
    ("next" "Next")
    ("someday" "Someday")
    (_ (if (equal liana-agenda-loose (plist-get item :category)) "Loose tasks"
         (plist-get item :category)))))

(defun liana-agenda--rank (item)
  "Where ITEM comes: today, Next, active projects, other projects, loose, someday."
  (pcase (plist-get item :kind)
    ("today" (list (if (eq t (plist-get item :done)) 1 0) ""))
    ("next" (list 2 ""))
    ("active" (list 3 (plist-get item :category)))
    ("open" (list (if (equal liana-agenda-loose (plist-get item :category)) 5 4)
                  (plist-get item :category)))
    (_ (list 6 ""))))

(defun liana-agenda--mark-active (items)
  "Mark the open ITEMS of projects that have something for today or Next."
  (let ((active (liana-agenda--projects
                 (mapcar (lambda (item) (plist-get item :category))
                         (seq-filter (lambda (item) (member (plist-get item :kind) '("today" "next")))
                                     items)))))
    (dolist (item items items)
      (when (and (equal "open" (plist-get item :kind)) (member (plist-get item :category) active))
        (plist-put item :kind "active")))))

(defun liana-agenda--repeated-today ()
  "Entries of repeating tasks in this buffer that were done today."
  (let ((case-fold-search t) entries)
    (org-with-wide-buffer
     (goto-char (point-min))
     (while (re-search-forward
             (concat "^[ \t]*:LAST_REPEAT:[ \t]+\\[" (format-time-string "%Y-%m-%d")) nil t)
       (save-excursion
         (org-back-to-heading t)
         (push (propertize (org-get-heading) 'type "repeated" 'org-hd-marker (point-marker))
               entries))))
    entries))

(defun liana-agenda-items ()
  "The daily agenda: today, Next, the rest of their projects, then everything else."
  (let* ((files (liana-agenda-files))
         (today (calendar-current-date))
         (org-agenda-buffer nil)
         (org-select-this-todo-keyword nil)
         (org-agenda-todo-ignore-scheduled 'future)
         (org-agenda-tags-todo-honor-ignore-options t)
         (org-agenda-show-log t)
         (org-agenda-show-log-scoped t)
         (inhibit-message t)
         items)
    (save-window-excursion
      (save-excursion
        (org-agenda-prepare-buffers files)
        (dolist (file files)
          (dolist (entry (org-agenda-get-day-entries
                          file today :deadline :scheduled :timestamp :sexp :closed :todo))
            (unless (liana-agenda--blocked-p entry) (push (liana-agenda--item entry) items)))
          (dolist (entry (with-current-buffer (find-file-noselect file)
                           (liana-agenda--repeated-today)))
            (push (liana-agenda--item entry) items)))))
    (sort (liana-agenda--mark-active
           (seq-uniq (sort (nreverse items) :key #'liana-agenda--rank)
                     (lambda (a b)
                       (and (equal (plist-get a :file) (plist-get b :file))
                            (equal (plist-get a :pos) (plist-get b :pos))))))
          :key #'liana-agenda--rank)))

(defun liana-agenda--task-at-p (pos title)
  (and pos (<= pos (point-max))
       (save-excursion
         (goto-char pos)
         (and (org-at-heading-p)
              (equal title (org-link-display-format (org-get-heading t t t t)))))))

(defun liana-agenda--goto (id file title &optional pos)
  "Move to the task with ID, or the one called TITLE in FILE, at POS if it is still there."
  (if-let* ((marker (and (not (string-empty-p id)) (org-id-find id 'marker))))
      (progn (set-buffer (marker-buffer marker))
             (goto-char marker)
             (set-marker marker nil))
    (unless (liana-note-file-p file) (error "Not a note: %s" file))
    (set-buffer (find-file-noselect file))
    (widen)
    (goto-char (cond ((liana-agenda--task-at-p pos title) pos)
                     ((org-find-exact-headline-in-buffer title nil t))
                     (t (error "No task called %s" title)))))
  (org-back-to-heading t))

(defmacro liana-agenda--edit (place &rest body)
  "Run BODY on the task at PLACE, saving its note unless it already had unsaved edits.
PLACE holds the arguments of `liana-agenda--goto'."
  (declare (indent 1))
  `(save-current-buffer
     (save-window-excursion
       (apply #'liana-agenda--goto ,place)
       (let ((unsaved (buffer-modified-p)))
         (prog1 (save-excursion (org-with-wide-buffer ,@body))
           (unless unsaved (save-buffer)))))))

(defun liana-agenda--done-today-p ()
  "Whether the repeating task at point was already done today."
  (string-prefix-p (format-time-string "[%Y-%m-%d") (or (org-entry-get (point) "LAST_REPEAT") "")))

(defun liana-agenda--undo-repeat ()
  "Bring the repeating task at point back to today."
  (let ((today (format-time-string "%Y-%m-%d")))
    (when (org-entry-get (point) "SCHEDULED")
      (org-schedule nil (string-join (delq nil (list today (liana-agenda--time-of-day))) " ")))
    (when (string-match-p "[+]" (or (org-entry-get (point) "DEADLINE") ""))
      (org-deadline nil today))
    (org-entry-delete (point) "LAST_REPEAT")))

(defun liana-agenda-tick (id file title &optional pos)
  "Mark a task done, or open again when it already is."
  (liana-agenda--edit (list id file title pos)
    (cond ((liana-agenda--done-today-p) (liana-agenda--undo-repeat))
          ((org-entry-is-done-p) (org-todo "TODO"))
          (t (org-todo 'done)))
    ""))

(defun liana-agenda--time-of-day ()
  "The time or time range the task at point is scheduled for, if any."
  (let ((scheduled (or (org-entry-get (point) "SCHEDULED") "")))
    (and (string-match "[0-9]+:[0-9]+\\(?:-[0-9]+:[0-9]+\\)?" scheduled)
         (match-string 0 scheduled))))

(defun liana-agenda--due-p ()
  (when-let* ((deadline (liana-agenda--timestamp "DEADLINE")))
    (not (string< (format-time-string "%Y-%m-%d") deadline))))

(defun liana-agenda-defer (id file title &optional date pos)
  "Move a task to DATE, tomorrow by default, at the same time of day."
  (liana-agenda--edit (list id file title pos)
    (org-schedule nil (string-join
                       (delq nil (list (or date (format-time-string
                                                 "%Y-%m-%d" (time-add nil (days-to-time 1))))
                                       (liana-agenda--time-of-day)))
                       " "))
    (if (liana-agenda--due-p) (format "Moved, but \"%s\" is still due." title) "")))

(defun liana-agenda--frame ()
  "The window I last worked in, or a new one."
  (or (car (sort (seq-filter (lambda (frame)
                               (and (display-graphic-p frame) (frame-visible-p frame)
                                    (not (frame-parameter frame 'liana))))
                             (frame-list))
                 :key #'frame-use-time :reverse t))
      (make-frame-on-display (liana--display))))

(defun liana-agenda-visit (id file title &optional pos)
  "Show a task in Emacs and return the name of its buffer."
  (let ((place (save-current-buffer
                 (save-excursion (liana-agenda--goto id file title pos) (point-marker)))))
    (select-frame-set-input-focus (liana-agenda--frame))
    (switch-to-buffer (marker-buffer place))
    (unless (<= (point-min) place (point-max)) (widen))
    (goto-char place)
    (set-marker place nil)
    (org-fold-show-set-visibility 'lineage)
    (org-fold-show-entry)
    (recenter 2)
    (buffer-name)))

(defun liana-agenda-use-every-task (&rest _)
  "Show tasks from every note in Org's own agenda."
  (setq org-agenda-files (liana-agenda-files)))

(defun liana-agenda--unsaved-notes ()
  (seq-filter (lambda (buffer)
                (and (buffer-modified-p buffer) (buffer-file-name buffer)
                     (liana-note-file-p (buffer-file-name buffer))))
              (buffer-list)))

(defun liana-agenda--save-after-command ()
  "Save the notes this agenda command changes, but none that already had unsaved edits."
  (let ((before (liana-agenda--unsaved-notes))
        (depth (recursion-depth)))
    (letrec ((save (lambda ()
                     (when (<= (recursion-depth) depth)
                       (remove-hook 'post-command-hook save)
                       (dolist (buffer (seq-difference (liana-agenda--unsaved-notes) before #'eq))
                         (with-current-buffer buffer (save-buffer)))))))
      (add-hook 'post-command-hook save))))

(defun liana-agenda-save-changes ()
  (add-hook 'pre-command-hook #'liana-agenda--save-after-command nil t))

(defun liana-agenda-setup ()
  (add-hook 'org-agenda-mode-hook #'liana-agenda-save-changes)
  (dolist (command '(org-agenda org-agenda-redo))
    (advice-add command :before #'liana-agenda-use-every-task)))

(defun liana-agenda--next-categories ()
  "Projects with a task marked Next."
  (mapcan (lambda (file)
            (with-current-buffer (find-file-noselect file)
              (org-with-wide-buffer
               (goto-char (point-min))
               (let ((case-fold-search nil))
                 (when (re-search-forward "^\\*+ NEXT " nil t) (list (org-get-category)))))))
          org-agenda-files))

(defvar liana-agenda--active nil
  "Projects with something for today or Next in the agenda being built.")

(defun liana-agenda-groups ()
  "How `org-super-agenda' groups open tasks, once today's part of the agenda is written."
  (let ((today (save-excursion
                 (goto-char (point-min))
                 (let (found match)
                   (while (setq match (text-property-search-forward 'org-category))
                     (push (prop-match-value match) found))
                   found))))
    (setq liana-agenda--active (liana-agenda--projects
                                (append today (liana-agenda--next-categories)))))
  `((:name "Next" :todo "NEXT" :order 1)
    (:name "Someday" :tag ,liana-agenda-someday-tag :order 5)
    (:name "Loose tasks" :category ,liana-agenda-loose :order 4)
    (:auto-map liana-agenda--active-project :order 2)
    (:auto-map liana-agenda--project :order 3)))

(defun liana-agenda--project (_item)
  (substring-no-properties (org-get-category)))

(defun liana-agenda--active-project (item)
  (car (member (liana-agenda--project item) liana-agenda--active)))

(defun liana-agenda-fold ()
  "Let the groups of the daily agenda fold, and fold those not being worked on."
  (when (text-property-any (point-min) (point-max) 'org-super-agenda-header t)
    (setq-local outline-search-function #'liana-agenda--search-group
                outline-level (lambda () 1))
    (outline-minor-mode 1)
    (save-excursion
      (goto-char (point-min))
      (while (liana-agenda--search-group)
        (goto-char (pos-bol))
        (unless (member (string-trim (buffer-substring-no-properties (point) (pos-eol)))
                        (cons "Next" liana-agenda--active))
          (outline-hide-subtree))
        (goto-char (pos-eol))))))

(defun liana-agenda--search-group (&optional bound move backward looking-at)
  (outline-search-text-property 'org-super-agenda-header t bound move backward looking-at))

(defun liana-agenda-show ()
  "Show the daily agenda in the window I last worked in and return its buffer's name."
  (select-frame-set-input-focus (liana-agenda--frame))
  (liana-agenda-open)
  (buffer-name))

(defun liana-agenda-open ()
  (interactive)
  (liana-sync)
  (org-agenda nil "d"))

(declare-function liana-sync "liana-sync")
(declare-function liana--display "liana-capture")

(provide 'liana-agenda)
;;; liana-agenda.el ends here
