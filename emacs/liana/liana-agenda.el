;;; liana-agenda.el --- Today's agenda as data -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-block)
(require 'liana-part)
(require 'org-agenda)
(require 'org-clock)
(require 'org-duration)
(require 'calendar)
(require 'text-property-search)

(defconst liana-agenda--dated "^\\*+ TODO |<[0-9]{4}-[0-9]{2}-[0-9]{2}")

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

(defconst liana-agenda-someday-tag "someday"
  "Tag of projects that are not being worked on.")

(defun liana-agenda--projects (categories)
  (seq-uniq (remove liana-unassigned categories)))

(defun liana-agenda--clocks ()
  "Clocked time on the heading at point, as (DAY . MINUTES)."
  (let ((end (save-excursion (outline-next-heading) (point))) clocks)
    (save-excursion
      (while (re-search-forward "^[ \t]*CLOCK: \\(\\[[^]]+\\]\\)\\(?:--\\(\\[[^]]+\\]\\)\\)?" end t)
        (let* ((from (match-string-no-properties 1))
               (to (match-string-no-properties 2))
               (from (org-time-string-to-time from)))
          (push (cons (liana-day from)
                      (round (float-time (time-subtract (and to (org-time-string-to-time to)) from)) 60))
                clocks))))
    (nreverse clocks)))

(defun liana-agenda--worked-today ()
  "Time clocked today on the task at point, 0:00 for only a mark, or an empty string."
  (let ((clocks (seq-filter (lambda (clock) (equal (liana-day) (car clock))) (liana-agenda--clocks))))
    (if clocks (org-duration-from-minutes (apply #'+ (mapcar #'cdr clocks))) "")))

(defun liana-agenda--timestamp (property)
  (when-let* ((value (org-entry-get (point) property)))
    (format-time-string "%Y-%m-%d" (org-time-string-to-time value))))

(defvar liana-agenda--late nil
  "Repeating tasks done after the day they were due, as (DAY FILE TITLE).")

(defun liana-agenda--late-key ()
  (list (liana-day) buffer-file-name (org-get-heading t t t t)))

(defun liana-agenda--place (note)
  "NOTE as something to open."
  (list :id (vulpea-note-id note) :title (vulpea-note-title note) :file (vulpea-note-path note)
        :pos (if (zerop (vulpea-note-level note)) 1 (vulpea-note-pos note))))

(defun liana-agenda--project-place ()
  "The project of the task at point, or nil."
  (when-let* ((project (liana-part-project (liana-part-above)))) (liana-agenda--place project)))

(defun liana-agenda--project ()
  "Name of the project the task at point is listed under."
  (or (plist-get (liana-agenda--project-place) :title) liana-unassigned))

(defun liana-agenda-label ()
  "What to say the task at point is from: the note it is part of, its project, or a loose task's file."
  (cond ((not (derived-mode-p 'org-mode)) "")
        ((null (org-id-get)) (or (liana-agenda--file-title) ""))
        ((car (last (seq-remove #'liana-part--project-p (liana-part-above))))
         (vulpea-note-title (car (last (seq-remove #'liana-part--project-p (liana-part-above))))))
        (t (liana-agenda--project))))

(defun liana-agenda--file-title ()
  (cadar (org-collect-keywords '("TITLE"))))

(defun liana-days-until (date)
  "Days from today to DATE."
  (- (org-time-string-to-absolute date) (org-today)))

(defun liana-due-text (date)
  "How DATE, a deadline, reads today."
  (let ((days (liana-days-until date))
        (time (org-time-string-to-time date)))
    (cond ((< days 0) (format "overdue since %s" (string-trim (format-time-string "%e %b" time))))
          ((= days 0) "due today")
          ((= days 1) "due tomorrow")
          ((< days 7) (format-time-string "due %A" time))
          (t (format "due %s" (string-trim (format-time-string "%e %b" time)))))))

(defun liana-agenda--due ()
  "When the task at point is due, if it is still open."
  (if-let* ((deadline (and (not (org-entry-is-done-p)) (liana-agenda--timestamp "DEADLINE"))))
      (liana-due-text deadline)
    ""))

(defun liana-agenda--later ()
  "The day that the task at point is planned for, when that is after today."
  (let ((day (and (not (org-entry-is-done-p)) (liana-agenda--timestamp "SCHEDULED"))))
    (if (and day (string< (liana-day) day))
        (string-trim (format-time-string (if (< (liana-days-until day) 7) "%A" "%e %b") (org-time-string-to-time day)))
      "")))

(defun liana-agenda-due ()
  "When the task at point is due or planned for, for the front of its agenda line."
  (let ((parts (if (derived-mode-p 'org-mode) (remove "" (list (liana-agenda--later) (liana-agenda--due))))))
    (if parts (concat (string-join parts ", ") ": ") "")))

(defun liana-agenda--item (entry)
  (let ((time (get-text-property 0 'time-of-day entry))
        (type (get-text-property 0 'type entry)))
    (org-with-point-at (or (get-text-property 0 'org-hd-marker entry)
                           (get-text-property 0 'org-marker entry))
      (org-back-to-heading t)
      (let ((priority (nth 3 (org-heading-components)))
            (blocker (liana-waits-for))
            (tags (liana-part-tags))
            (project (liana-agenda--project-place))
            (parts (liana-part-count (org-id-get))))
        (list :id (or (org-entry-get (point) "ID") "")
              :pos (point)
              :file buffer-file-name
              :title (org-link-display-format (org-get-heading t t t t))
              :todo (if (equal "repeated" type) "DONE" (or (org-get-todo-state) ""))
              :done (if (or (org-entry-is-done-p) (equal "repeated" type)) t :false)
              :loose (if (org-id-get) :false t)
              :kind (cond ((not (string-prefix-p "todo" type)) "today")
                          ((not (org-id-get)) "loose")
                          (blocker "blocked")
                          ((member liana-agenda-someday-tag tags) "someday")
                          (t "open"))
              :blocker (or blocker "")
              :worked (liana-agenda--worked-today)
              :theme (liana-theme-of tags)
              :type type
              :category (or (plist-get project :title) liana-unassigned)
              :label (liana-agenda-label)
              :project project
              :above (vconcat (mapcar #'vulpea-note-id (liana-part-above)))
              :parts (cdr parts)
              :finished (- (cdr parts) (car parts))
              :extra (string-trim (replace-regexp-in-string
                                   "(.*" "" (or (get-text-property 0 'extra entry) "")))
              :tags (vconcat (seq-difference (mapcar #'substring-no-properties (org-get-tags nil t))
                                             liana-tagged-classes))
              :time (cond ((or (and (equal "repeated" type)
                                    (not (member (liana-agenda--late-key) liana-agenda--late)))
                               (and (equal "closed" type)
                                    (equal (liana-day) (liana-agenda--timestamp "SCHEDULED"))))
                           (liana-agenda--start-time))
                          ((and time (not (member type '("closed" "clock"))))
                           (format "%02d:%02d" (/ time 100) (% time 100)))
                          (t ""))
              :priority (if priority (char-to-string priority) "")
              :effort (or (org-entry-get (point) org-effort-property) "")
              :scheduled (or (liana-agenda--timestamp "SCHEDULED") "")
              :deadline (or (liana-agenda--timestamp "DEADLINE") "")
              :due (liana-agenda--due)
              :later (liana-agenda--later))))))

(defconst liana-agenda-groupings '(("project" "Project") ("theme" "Theme") ("flat" "Flat"))
  "What tasks can be grouped by, as (NAME LABEL).")

(defconst liana-agenda-orders
  '(("deadline" "Deadline" 0 1 2) ("priority" "Priority" 1 0 2) ("effort" "Effort" 2 0 1))
  "Orders within and between groups, as (NAME LABEL FIELD...) with fields of `liana-agenda--values'.")

(defvar liana-agenda-grouping "project"
  "Which of `liana-agenda-groupings' the agenda has, in Emacs and the dashboard.")

(defvar liana-agenda-order "deadline"
  "Which of `liana-agenda-orders' the agenda is in, in Emacs and the dashboard.")

(defun liana-agenda--choose (prompt choices)
  (car (seq-find (let ((label (completing-read prompt (mapcar #'cadr choices) nil t)))
                   (lambda (choice) (equal label (cadr choice))))
                 choices)))

(defun liana-agenda--rearrange (variable value choices)
  (unless (assoc value choices) (user-error "No such choice: %s" value))
  (set variable value)
  (when (derived-mode-p 'org-agenda-mode) (org-agenda-redo))
  "")

(defconst liana-agenda-scopes '(("all" "Everything") ("week" "This week"))
  "What the agenda can be limited to, as (NAME LABEL).")

(defvar liana-agenda-scope "all"
  "Which of `liana-agenda-scopes' the agenda shows, in Emacs and the dashboard.")

(defun liana-agenda-limit (scope)
  "Limit the agenda to SCOPE."
  (interactive (list (liana-agenda--choose "show: " liana-agenda-scopes)))
  (when (and (equal "week" scope) (null (liana-period-plan-on))) (user-error "This week has no plan yet"))
  (liana-agenda--rearrange 'liana-agenda-scope scope liana-agenda-scopes))

(defun liana-agenda--week-p ()
  (and (equal "week" liana-agenda-scope) (liana-period-plan-on) t))

(defun liana-agenda-shown ()
  "The items of the agenda as it is limited."
  (if (liana-agenda--week-p) (liana-period-keep (liana-agenda-items t)) (liana-agenda-items)))

(defun liana-agenda-group-by (grouping)
  "Group the agenda by GROUPING."
  (interactive (list (liana-agenda--choose "group by: " liana-agenda-groupings)))
  (liana-agenda--rearrange 'liana-agenda-grouping grouping liana-agenda-groupings))

(defun liana-agenda-sort (order)
  "Put the agenda's groups, and the tasks in them, in ORDER."
  (interactive (list (liana-agenda--choose "sort by: " liana-agenda-orders)))
  (liana-agenda--rearrange 'liana-agenda-order order liana-agenda-orders))

(defun liana-agenda--embedded-p (item)
  "Whether ITEM is part of another note that is no project."
  (seq-some (lambda (id) (not (liana-part--project-p (liana-part-note id)))) (plist-get item :above)))

(defun liana-agenda-group (item)
  "Heading ITEM is listed under, empty for today and when nothing is grouped."
  (let ((kind (plist-get item :kind)) (theme (plist-get item :theme)))
    (cond ((or (equal "today" kind) (equal "flat" liana-agenda-grouping)) "")
          ((equal "loose" kind) "Loose tasks")
          ((equal "someday" kind) "Someday")
          ((and (equal "blocked" kind) (not (liana-agenda--embedded-p item))) "Blocked")
          ((equal "theme" liana-agenda-grouping) (if (string-empty-p theme) "No theme" theme))
          (t (plist-get item :category)))))

;;; The tree of tasks

(cl-defstruct liana-agenda-node item context values parts)

(defun liana-agenda--values (item)
  "The deadline, priority and effort that ITEM itself has, nil where it has none."
  (cl-flet ((given (key read) (let ((value (plist-get item key))) (unless (string-empty-p value) (funcall read value)))))
    (list (given :deadline #'identity) (given :priority #'string-to-char) (given :effort #'org-duration-to-minutes))))

(defun liana-agenda--first-values (nodes)
  "The first deadline, priority and effort among the open ones of NODES."
  (let ((values (mapcar #'liana-agenda-node-values (seq-remove #'liana-agenda--finished-p nodes))))
    (mapcar (lambda (field) (car (sort (delq nil (mapcar (lambda (each) (nth field each)) values))))) '(0 1 2))))

(defun liana-agenda--finished-p (node)
  (and (eq t (plist-get (liana-agenda-node-item node) :done))
       (seq-every-p #'liana-agenda--finished-p (liana-agenda-node-parts node))))

(defun liana-agenda--key (node)
  "Where NODE comes among others in the chosen order, those without a value last."
  (mapcar (lambda (field) (or (nth field (liana-agenda-node-values node))
                              (nth field (list "9" org-priority-default most-positive-fixnum))))
          (cddr (assoc liana-agenda-order liana-agenda-orders))))

(defun liana-agenda--sorted (nodes)
  "NODES in the chosen order, those that cannot be done yet last."
  (sort nodes :key (lambda (node)
                     (let ((item (liana-agenda-node-item node)))
                       (append (list (if (member (plist-get item :kind) '("blocked" "someday")) 1 0))
                               (liana-agenda--key node)
                               (list (plist-get item :file) (plist-get item :pos)))))))

(defun liana-agenda--name (item)
  (if (string-empty-p (plist-get item :id)) (list (plist-get item :file) (plist-get item :pos)) (plist-get item :id)))

(defun liana-agenda--tree (items)
  "ITEMS as sorted nodes, each below the note it is part of, listed in ITEMS or not.
A note without a value of its own has the first one among its parts."
  (let ((below (make-hash-table :test #'equal)) (known (make-hash-table :test #'equal)) listed top)
    (dolist (item items)
      (push (liana-agenda--name item) listed)
      (puthash (liana-agenda--name item) item known))
    (dolist (item items)
      (let ((lower item) (above (append (plist-get item :above) nil)))
        (while (and above (not (liana-part--project-p (liana-part-note (car above)))))
          (let* ((id (pop above))
                 (whole (or (gethash id known) (puthash id (liana-agenda--whole id) known))))
            (when whole
              (cl-pushnew lower (gethash id below) :test #'equal :key #'liana-agenda--name)
              (setq lower whole))))
        (cl-pushnew lower top :test #'equal :key #'liana-agenda--name)))
    (cl-labels ((node (item)
                  (let ((parts (mapcar #'node (gethash (plist-get item :id) below))))
                    (make-liana-agenda-node
                     :item item :context (not (member (liana-agenda--name item) listed))
                     :values (cl-mapcar (lambda (own first) (or own first))
                                        (liana-agenda--values item) (liana-agenda--first-values parts))
                     :parts (liana-agenda--sorted parts)))))
      (liana-agenda--sorted (mapcar #'node top)))))

(defun liana-agenda--whole (id)
  "The note with ID as an agenda item, though it is not listed itself."
  (save-current-buffer
    (save-excursion
      (org-with-wide-buffer
       (when (liana-part-go id)
         (if (and (not (org-before-first-heading-p)) (org-get-todo-state))
             (liana-agenda--item (propertize (org-get-heading) 'type "todo" 'org-hd-marker (point-marker)))
           (let ((parts (liana-part-count id)))
             (append (list :parts (cdr parts) :finished (- (cdr parts) (car parts)) :todo "" :type "note" :kind "note"
                           :priority "" :effort "" :worked "" :extra "" :blocker "" :time "" :tags [] :done :false
                           :theme "" :scheduled "" :deadline "" :due "" :later "" :category "" :label "")
                     (liana-agenda--place (liana-part-note id))))))))))

(defun liana-agenda--group-key (group)
  "Where GROUP, a name and its nodes, comes: by the first task still open in it."
  (list (seq-position '("Blocked" "Someday" "Loose tasks") (car group))
        (or (car (sort (mapcar #'liana-agenda--key (seq-remove #'liana-agenda--finished-p (cdr group))))) (list "~"))
        (car group)))

(defun liana-agenda--group-before-p (a b)
  (pcase-let ((`(,a-last ,a-key ,a-name) (liana-agenda--group-key a)) (`(,b-last ,b-key ,b-name) (liana-agenda--group-key b)))
    (cond ((not (eql a-last b-last)) (< (or a-last -1) (or b-last -1)))
          ((equal a-key b-key) (string< a-name b-name))
          ((equal '("~") a-key) nil)
          ((equal '("~") b-key) t)
          (t (value< a-key b-key)))))

(defun liana-agenda--keep-finished (items)
  "ITEMS with those finished today beside what is still open in their group."
  (let ((kinds (mapcar (lambda (item) (cons (liana-agenda-group item) (plist-get item :kind)))
                       (seq-filter (lambda (item) (member (plist-get item :kind) '("open" "active" "loose"))) items))))
    (mapcar (lambda (item)
              (if-let* ((_ (equal '("today" "closed") (list (plist-get item :kind) (plist-get item :type))))
                        (_ (or (string-empty-p (plist-get item :scheduled)) (string< (liana-day) (plist-get item :scheduled))))
                        (open (plist-put (copy-sequence item) :kind (if (eq t (plist-get item :loose)) "loose" "open")))
                        (kind (cdr (assoc (liana-agenda-group open) kinds))))
                  (plist-put open :kind kind)
                item))
            items)))

(defun liana-agenda-rows (&optional items)
  "ITEMS, or the whole agenda, as listed: today, then each group, with :group, :depth and :context."
  (liana-part-remembering
    (let* ((items (liana-agenda--keep-finished (or items (liana-agenda-shown))))
           (today-p (lambda (item) (equal "today" (plist-get item :kind))))
           (rest (seq-group-by #'liana-agenda-group (seq-remove today-p items))))
      (cl-labels ((row (item group depth context)
                    (append (list :group group :depth depth :context (if context t :false)) item))
                  (rows (nodes group depth)
                    (seq-mapcat (lambda (node)
                                  (cons (row (liana-agenda-node-item node) group depth (liana-agenda-node-context node))
                                        (rows (liana-agenda-node-parts node) group (1+ depth))))
                                nodes)))
        (append (mapcar (lambda (node) (row (liana-agenda-node-item node) "" 0 nil))
                        (liana-agenda--sorted
                         (mapcar (lambda (item) (make-liana-agenda-node :item item :values (liana-agenda--values item)))
                                 (seq-filter today-p items))))
                (seq-mapcat (lambda (group) (rows (cdr group) (car group) 0))
                            (sort (mapcar (lambda (group) (cons (car group) (liana-agenda--tree (cdr group)))) rest)
                                  #'liana-agenda--group-before-p)))))))

(defun liana-agenda--rank (item)
  "Where ITEM comes: today, active projects, other projects, loose, blocked, someday."
  (pcase (plist-get item :kind)
    ("today" (list 0 (plist-get item :file) (plist-get item :pos)))
    ("active" (list 3 (plist-get item :category)))
    ("open" (list (if (equal liana-unassigned (plist-get item :category)) 5 4)
                  (plist-get item :category)))
    ("blocked" (list 6 ""))
    ("loose" (list 8 ""))
    (_ (list 7 ""))))

(defun liana-agenda--mark-active (items)
  "Mark the open ITEMS of projects that have something for today."
  (let ((active (liana-agenda--projects
                 (mapcar (lambda (item) (plist-get item :category))
                         (seq-filter (lambda (item) (equal "today" (plist-get item :kind)))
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
             (concat "^[ \t]*:LAST_REPEAT:[ \t]+\\[" (liana-day)) nil t)
       (save-excursion
         (org-back-to-heading t)
         (push (propertize (org-get-heading) 'type "repeated" 'org-hd-marker (point-marker))
               entries))))
    entries))

(defun liana-agenda-items (&optional later)
  "The daily agenda: today, the rest of their projects, then everything else.
With LATER, also what is scheduled for a later day."
  (liana-theme-offer)
  (liana-part-remembering (liana-agenda--read later)))

(defun liana-agenda--read (later)
  (let* ((files (liana-agenda-files))
         (today (calendar-gregorian-from-absolute (org-today)))
         (org-agenda-buffer nil)
         (org-select-this-todo-keyword nil)
         (org-agenda-todo-ignore-scheduled (if later nil 'future))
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
                          file today :scheduled :timestamp :sexp :closed :todo))
            (push (liana-agenda--item entry) items))
          (dolist (entry (with-current-buffer (liana-buffer file)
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

(defun liana-agenda--find (id file title &optional pos)
  "Where the task with ID is, or the one called TITLE in FILE, at POS if it is still there.
What part of the file is on screen makes no difference."
  (if-let* ((found (and (not (string-empty-p id)) (org-id-find id))))
      (progn (liana-buffer (car found)) (org-id-find id 'marker))
    (unless (liana-note-file-p file) (error "Not a note: %s" file))
    (with-current-buffer (liana-buffer file)
      (org-with-wide-buffer
       (goto-char (cond ((liana-agenda--task-at-p pos title) pos)
                        ((org-find-exact-headline-in-buffer title nil t))
                        (t (error "No task called %s" title))))
       (org-back-to-heading t)
       (point-marker)))))

(defun liana-agenda--finish-log ()
  "Write the log line that Org would leave until after my next command."
  (when (and (or (memq 'org-add-log-note post-command-hook)
                 (memq 'org-add-log-note (default-value 'post-command-hook)))
             (memq org-log-note-how '(time state)))
    (org-add-log-note)))

(defmacro liana-agenda--edit (place &rest body)
  "Run BODY on the task at PLACE, saving its note unless it already had unsaved edits.
PLACE holds the arguments of `liana-agenda--find'."
  (declare (indent 1))
  `(save-current-buffer
     (save-window-excursion
       (let ((marker (apply #'liana-agenda--find ,place)))
         (set-buffer (marker-buffer marker))
         (let ((unsaved (buffer-modified-p)))
           (prog1 (save-excursion (org-with-wide-buffer (goto-char marker) ,@body))
             (set-marker marker nil)
             (liana-agenda--finish-log)
             (unless unsaved (save-buffer))))))))

(defun liana-agenda--done-today-p ()
  "Whether the repeating task at point was already done today."
  (string-prefix-p (concat "[" (liana-day)) (or (org-entry-get (point) "LAST_REPEAT") "")))

(defun liana-agenda--forget-repeat ()
  "Take today's completion out of the log of the task at point."
  (save-excursion
    (when (re-search-forward (format "^[ \t]*- State \"DONE\" .*\\[%s[^]\n]*\\]\n" (liana-day))
                             (save-excursion (outline-next-heading) (point)) t)
      (replace-match "")
      (org-remove-empty-drawer-at (1- (point))))))

(defun liana-agenda--undo-repeat ()
  "Bring the repeating task at point back to today."
  (let ((today (liana-day)))
    (when (org-entry-get (point) "SCHEDULED")
      (org-schedule nil (string-join (delq nil (list today (liana-agenda--time-of-day))) " ")))
    (when (string-match-p "[+]" (or (org-entry-get (point) "DEADLINE") ""))
      (org-deadline nil today))
    (org-entry-delete (point) "LAST_REPEAT")
    (liana-agenda--forget-repeat)))

(defun liana-agenda--finish ()
  "Mark the task at point done and say what is still open inside it."
  (when (string< (or (liana-agenda--timestamp "SCHEDULED") "9") (liana-day))
    (push (liana-agenda--late-key) liana-agenda--late))
  (org-todo 'done)
  (pcase (car (liana-part-count (org-id-get)))
    (0 "")
    (1 "Done, with one part still open.")
    (open (format "Done, with %d parts still open." open))))

(defun liana-agenda-tick (id file title &optional pos)
  "Mark a task done, whatever is open inside it, or open again when it already is."
  (liana-agenda--edit (list id file title pos)
    (cond ((liana-agenda--done-today-p) (liana-agenda--undo-repeat) "")
          ((org-entry-is-done-p) (org-todo "TODO") "")
          (t (liana-agenda--finish)))))

(defun liana-agenda--time-of-day ()
  "The time or time range the task at point is scheduled for, if any."
  (let ((scheduled (or (org-entry-get (point) "SCHEDULED") "")))
    (and (string-match "[0-9]+:[0-9]+\\(?:-[0-9]+:[0-9]+\\)?" scheduled)
         (match-string 0 scheduled))))

(defun liana-agenda--start-time ()
  (if-let* ((time (liana-agenda--time-of-day)))
      (string-pad (car (split-string time "-")) 5 ?0 t)
    ""))

(defun liana-agenda--due-p ()
  (when-let* ((deadline (liana-agenda--timestamp "DEADLINE")))
    (not (string< (liana-day) deadline))))

(defun liana-agenda-defer (id file title &optional date pos)
  "Move a task to DATE, tomorrow by default, at the same time of day."
  (liana-agenda--edit (list id file title pos)
    (org-schedule nil (string-join
                       (delq nil (list (or date (liana-day nil 1))
                                       (liana-agenda--time-of-day)))
                       " "))
    (if (liana-agenda--due-p) (format "Moved, but \"%s\" is still due." title) "")))

(defun liana-agenda--last-used (frame)
  (window-use-time (frame-selected-window frame)))

(defun liana-agenda--frame ()
  "The window I last worked in, or a new one."
  (or (car (sort (seq-filter (lambda (frame)
                               (and (display-graphic-p frame) (frame-visible-p frame)
                                    (not (frame-parameter frame 'liana))))
                             (frame-list))
                 :key #'liana-agenda--last-used :reverse t))
      (make-frame-on-display (liana--display))))

(defun liana-agenda--note-start (file)
  "Where the note FILE starts."
  (unless (liana-note-file-p file) (error "Not a note: %s" file))
  (with-current-buffer (liana-buffer file) (copy-marker 1)))

(defun liana-agenda-visit (id file title &optional pos)
  "Show only a task in Emacs, or all of the note FILE when POS is its start, and return its buffer's name."
  (let ((place (if (eql 1 pos) (liana-agenda--note-start file) (liana-agenda--find id file title pos))))
    (select-frame-set-input-focus (liana-agenda--frame))
    (switch-to-buffer (marker-buffer place))
    (widen)
    (goto-char place)
    (set-marker place nil)
    (unless (or (org-before-first-heading-p) (liana-lasting-note-p))
      (org-narrow-to-subtree))
    (unless (org-before-first-heading-p)
      (org-fold-show-subtree)
      (org-fold-hide-drawer-all))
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
  (liana-block-setup)
  (advice-add 'org-agenda--mark-blocked-entry :around #'liana-agenda--mark-waiting)
  (add-hook 'org-agenda-finalize-hook #'liana-agenda--show-blockers)
  (add-hook 'org-agenda-mode-hook #'liana-agenda-save-changes)
  (dolist (command '(org-agenda org-agenda-redo))
    (advice-add command :before #'liana-agenda-use-every-task)))

(defun liana-agenda--mark-waiting (mark entry)
  "Note on ENTRY what it waits for, so that MARK does not hide it."
  (let* ((marker (get-text-property 0 'org-hd-marker entry))
         (blocker (and marker (get-text-property 0 'todo-state entry)
                       (org-with-point-at marker (liana-waits-for)))))
    (if (null blocker) (funcall mark entry)
      (put-text-property 0 (length entry) 'liana-blocker blocker entry)
      entry)))

(defun liana-agenda--show-blockers ()
  "Say on each blocked task what it waits for."
  (save-excursion
    (goto-char (point-min))
    (while (not (eobp))
      (when-let* ((blocker (get-text-property (point) 'liana-blocker))
                  (overlay (make-overlay (pos-bol) (pos-eol))))
        (overlay-put overlay 'evaporate t)
        (overlay-put overlay 'after-string (propertize (format "  (blocked by %s)" blocker) 'face 'shadow)))
      (forward-line 1))))

(defvar liana-agenda--active nil
  "Projects with something for today in the agenda being built.")

(defvar liana-agenda--places nil
  "Where each task comes in the agenda being built, as (INDEX KIND GROUP) by its file and position.")

(defun liana-agenda--place-of (entry)
  "Where ENTRY of the agenda comes."
  (let ((marker (get-text-property 0 'org-hd-marker entry)))
    (gethash (list (buffer-file-name (marker-buffer marker)) (marker-position marker)) liana-agenda--places)))

(defun liana-agenda-compare (a b)
  "Whether the agenda entry A comes before B, -1, or after it, 1."
  (let ((a (or (car (liana-agenda--place-of a)) most-positive-fixnum)) (b (or (car (liana-agenda--place-of b)) most-positive-fixnum)))
    (cond ((< a b) -1) ((< b a) 1))))

(defun liana-agenda--among (field value)
  "A named predicate, as `org-super-agenda' wants, for entries whose place has VALUE as its FIELD."
  (let ((name (make-symbol value)))
    (fset name (lambda (entry) (equal value (nth field (liana-agenda--place-of entry)))))
    name))

(defun liana-agenda-groups ()
  "How `org-super-agenda' groups open tasks, in the same order as the dashboard."
  (let ((rows (seq-filter (lambda (row) (eq :false (plist-get row :context))) (liana-agenda-rows))))
    (setq liana-agenda--places (make-hash-table :test #'equal)
          liana-agenda--active (mapcar (lambda (row) (plist-get row :group))
                                       (seq-filter (lambda (row) (equal "active" (plist-get row :kind))) rows)))
    (seq-do-indexed (lambda (row index)
                      (puthash (list (plist-get row :file) (plist-get row :pos))
                               (list index (plist-get row :kind) (plist-get row :group)) liana-agenda--places))
                    rows)
    (append
     (when (liana-agenda--week-p) (list (list :discard (list :pred #'liana-agenda--left-out-p))))
     (unless (and (equal "flat" liana-agenda-grouping) (not (liana-agenda--week-p))) (list (list :discard (list :pred (liana-agenda--among 1 "today")))))
     (unless (equal "flat" liana-agenda-grouping)
       (seq-map-indexed
        (lambda (name index)
          (list :name name :order index :pred (liana-agenda--among 2 name)))
        (seq-uniq (mapcar (lambda (row) (plist-get row :group))
                          (seq-remove (lambda (row) (equal "today" (plist-get row :kind))) rows))))))))

(defun liana-agenda--left-out-p (entry) (null (liana-agenda--place-of entry)))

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
        (when (let ((name (string-trim (buffer-substring-no-properties (point) (pos-eol)))))
                (if (equal "project" liana-agenda-grouping)
                    (not (member name liana-agenda--active))
                  (member name '("Blocked" "Someday" "Loose tasks"))))
          (outline-hide-subtree))
        (goto-char (pos-eol))))))

(defun liana-agenda--search-group (&optional bound move backward looking-at)
  (outline-search-text-property 'org-super-agenda-header t bound move backward looking-at))

(defun liana-agenda-show ()
  "Show the daily agenda in the window I last worked in and return its buffer's name."
  (select-frame-set-input-focus (liana-agenda--frame))
  (liana-agenda)
  (buffer-name))

(defun liana-agenda ()
  "Open today's agenda."
  (interactive)
  (liana-sync)
  (liana-part-remembering (org-agenda nil "d")))

(declare-function liana-sync "liana-sync")
(declare-function liana-period-plan-on "liana-period")
(declare-function liana-period-keep "liana-period")
(declare-function liana-theme-of "liana-theme")
(declare-function liana-theme-offer "liana-theme")
(declare-function liana--display "liana-capture")

(provide 'liana-agenda)
;;; liana-agenda.el ends here
