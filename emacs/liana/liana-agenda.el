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

(defun liana-agenda--whole ()
  "What the task at point is listed under: its project, or else the note it is part of in the end."
  (let ((above (liana-part-above)))
    (when-let* ((note (or (liana-part-project above) (car (last above))
                          (and (liana-part-ids (org-id-get)) (liana-part-note (org-id-get))))))
      (liana-agenda--place note))))

(defun liana-agenda-label ()
  "Name of what the task at point is listed under, or the file of a loose task."
  (or (if (org-id-get) (plist-get (liana-agenda--whole) :title) (liana-agenda--file-title)) liana-unassigned))

(defun liana-agenda--file-title ()
  (cadar (org-collect-keywords '("TITLE"))))

(defun liana-agenda--item (entry)
  (let ((time (get-text-property 0 'time-of-day entry))
        (type (get-text-property 0 'type entry)))
    (org-with-point-at (or (get-text-property 0 'org-hd-marker entry)
                           (get-text-property 0 'org-marker entry))
      (org-back-to-heading t)
      (let ((priority (nth 3 (org-heading-components)))
            (blocker (liana-waits-for))
            (tags (liana-part-tags))
            (whole (liana-agenda--whole))
            (parts (liana-part-count (org-id-get))))
        (list :id (or (org-entry-get (point) "ID") "")
              :pos (point)
              :file buffer-file-name
              :title (org-link-display-format (org-get-heading t t t t))
              :todo (if (equal "repeated" type) "DONE" (or (org-get-todo-state) ""))
              :done (if (or (org-entry-is-done-p) (equal "repeated" type)) t :false)
              :loose (if (org-id-get) :false t)
              :file_title (or (liana-agenda--file-title) "")
              :kind (cond ((not (string-prefix-p "todo" type)) "today")
                          ((not (org-id-get)) "loose")
                          (blocker "blocked")
                          ((member liana-agenda-someday-tag tags) "someday")
                          (t "open"))
              :blocker (or blocker "")
              :worked (liana-agenda--worked-today)
              :theme (liana-theme-of tags)
              :type type
              :category (or (plist-get whole :title) liana-unassigned)
              :project whole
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
              :deadline (or (liana-agenda--timestamp "DEADLINE") ""))))))

(defconst liana-agenda-orders
  '(("project" "Project") ("theme" "Theme") ("effort" "Effort" effort-up priority-down)
    ("priority" "Priority" priority-down effort-up) ("deadline" "Deadline" deadline-up priority-down))
  "Orders of the agenda as (NAME LABEL SORTING...); those without SORTING are groups.")

(defvar liana-agenda-order "project"
  "Which of `liana-agenda-orders' the agenda is in, in Emacs and the dashboard.")

(defun liana-agenda-sorting ()
  "How Org sorts the open tasks of the daily agenda."
  (append (cddr (assoc liana-agenda-order liana-agenda-orders)) '(urgency-down category-keep)))

(defun liana-agenda-sorted-p ()
  "Whether the agenda is one sorted list instead of groups."
  (cddr (assoc liana-agenda-order liana-agenda-orders)))

(defun liana-agenda-sort (order)
  "Put the agenda in ORDER."
  (interactive (list (car (rassoc (assoc (completing-read "order by: " (mapcar #'cadr liana-agenda-orders) nil t)
                                         (mapcar #'cdr liana-agenda-orders))
                                  liana-agenda-orders))))
  (unless (assoc order liana-agenda-orders) (user-error "No such order: %s" order))
  (setq liana-agenda-order order)
  (when (derived-mode-p 'org-agenda-mode) (org-agenda-redo))
  "")

(defun liana-agenda--sort-key (item)
  "Where ITEM comes within its group, in the same order as Org's own sorting."
  (let ((effort (if (string-empty-p (plist-get item :effort)) most-positive-fixnum
                  (org-duration-to-minutes (plist-get item :effort))))
        (priority (if (string-empty-p (plist-get item :priority)) org-priority-default
                    (string-to-char (plist-get item :priority))))
        (deadline (if (string-empty-p (plist-get item :deadline)) "9" (plist-get item :deadline))))
    (pcase liana-agenda-order
      ("effort" (list effort priority))
      ("priority" (list priority effort))
      ("deadline" (list deadline priority))
      (_ nil))))

(defun liana-agenda-group (item)
  "Heading ITEM is listed under, empty for today."
  (pcase (plist-get item :kind)
    ("today" "")
    ("blocked" "Blocked")
    ("loose" "Loose tasks")
    ((and "someday" (guard (not (equal "project" liana-agenda-order)))) "Someday")
    ((guard (liana-agenda-sorted-p)) (concat "By " liana-agenda-order))
    ((guard (equal "theme" liana-agenda-order))
     (let ((theme (plist-get item :theme))) (if (string-empty-p theme) "No theme" theme)))
    ("someday" "Someday")
    (_ (if (equal liana-unassigned (plist-get item :category)) "No project"
         (plist-get item :category)))))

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

(defun liana-agenda-arrange (items)
  "ITEMS in the chosen order, today's first."
  (if (equal "project" liana-agenda-order) items
    (sort items :key (lambda (item)
                       (if (equal "today" (plist-get item :kind))
                           (append (list 0 0 "") (liana-agenda--sort-key item))
                         (append (list 1 (pcase (plist-get item :kind) ("blocked" 1) ("someday" 2) ("loose" 3) (_ 0))
                                       (if (liana-agenda-sorted-p) ""
                                             (let ((theme (plist-get item :theme)))
                                               (if (string-empty-p theme) "~" theme))))
                                 (liana-agenda--sort-key item)))))))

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

(defun liana-agenda-items ()
  "The daily agenda: today, the rest of their projects, then everything else."
  (liana-theme-offer)
  (liana-part-remembering (liana-agenda--read)))

(defun liana-agenda--read ()
  (let* ((files (liana-agenda-files))
         (today (calendar-gregorian-from-absolute (org-today)))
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

(defun liana-agenda--goto (id file title &optional pos)
  "Move to the task with ID, or the one called TITLE in FILE, at POS if it is still there."
  (if-let* ((place (and (not (string-empty-p id)) (org-id-find id)))
            (marker (progn (liana-buffer (car place)) (org-id-find id 'marker))))
      (progn (set-buffer (marker-buffer marker))
             (goto-char marker)
             (set-marker marker nil))
    (unless (liana-note-file-p file) (error "Not a note: %s" file))
    (set-buffer (liana-buffer file))
    (widen)
    (goto-char (cond ((liana-agenda--task-at-p pos title) pos)
                     ((org-find-exact-headline-in-buffer title nil t))
                     (t (error "No task called %s" title)))))
  (org-back-to-heading t))

(defun liana-agenda--finish-log ()
  "Write the log line that Org would leave until after my next command."
  (when (and (or (memq 'org-add-log-note post-command-hook)
                 (memq 'org-add-log-note (default-value 'post-command-hook)))
             (memq org-log-note-how '(time state)))
    (org-add-log-note)))

(defmacro liana-agenda--edit (place &rest body)
  "Run BODY on the task at PLACE, saving its note unless it already had unsaved edits.
PLACE holds the arguments of `liana-agenda--goto'."
  (declare (indent 1))
  `(save-current-buffer
     (save-window-excursion
       (apply #'liana-agenda--goto ,place)
       (let ((unsaved (buffer-modified-p)))
         (prog1 (save-excursion (org-with-wide-buffer ,@body))
           (liana-agenda--finish-log)
           (unless unsaved (save-buffer)))))))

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
  "Move to the start of the note FILE."
  (unless (liana-note-file-p file) (error "Not a note: %s" file))
  (set-buffer (liana-buffer file))
  (widen)
  (goto-char (point-min)))

(defun liana-agenda-visit (id file title &optional pos)
  "Show a task in Emacs, or the whole note FILE when POS is its start, and return its buffer's name."
  (let ((place (save-current-buffer
                 (save-excursion
                   (if (eql 1 pos) (liana-agenda--note-start file)
                     (liana-agenda--goto id file title pos))
                   (point-marker)))))
    (select-frame-set-input-focus (liana-agenda--frame))
    (switch-to-buffer (marker-buffer place))
    (unless (<= (point-min) place (point-max)) (widen))
    (goto-char place)
    (set-marker place nil)
    (unless (org-before-first-heading-p)
      (org-fold-show-set-visibility 'lineage)
      (org-fold-show-entry)
      (org-fold-show-children))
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

(defun liana-agenda--waiting-p (entry)
  (get-text-property 0 'liana-blocker entry))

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

(defun liana-agenda-groups ()
  "How `org-super-agenda' groups open tasks, once today's part of the agenda is written."
  (pcase liana-agenda-order
    ("project" (liana-agenda--project-groups))
    ("theme" `((:name "Blocked" :pred liana-agenda--waiting-p :order 8)
               (:name "Loose tasks" :pred liana-agenda--loose-p :order 10)
               (:name "Someday" :pred liana-agenda--someday-p :order 9)
               (:auto-map liana-agenda--theme-group)))
    (_ `((:name "Blocked" :pred liana-agenda--waiting-p :order 8)
         (:name "Loose tasks" :pred liana-agenda--loose-p :order 10)
         (:name "Someday" :pred liana-agenda--someday-p :order 9)
         (:name ,(concat "By " liana-agenda-order) :anything t)))))

(defun liana-agenda--theme-group (_item)
  (let ((theme (liana-theme-of (liana-part-tags)))) (if (string-empty-p theme) "No theme" theme)))

(defun liana-agenda--project-groups ()
  (let (today)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when-let* ((marker (get-text-property (point) 'org-hd-marker)))
          (unless (liana-agenda--loose-p (buffer-substring (point) (1+ (point))))
            (push (org-with-point-at marker (liana-agenda-label)) today)))
        (forward-line 1)))
    (setq liana-agenda--active (liana-agenda--projects today)))
  `((:name "Blocked" :pred liana-agenda--waiting-p :order 5)
    (:name "Someday" :pred liana-agenda--someday-p :order 6)
    (:name "Loose tasks" :pred liana-agenda--loose-p :order 7)
    (:name "No project" :pred liana-agenda--unassigned-p :order 4)
    (:auto-map liana-agenda--active-project :order 2)
    (:auto-map liana-agenda--project :order 3)))

(defun liana-agenda--someday-p (entry)
  (org-with-point-at (get-text-property 0 'org-hd-marker entry)
    (member liana-agenda-someday-tag (liana-part-tags))))

(defun liana-agenda--loose-p (entry)
  "Whether ENTRY is a loose task: a TODO that is no note."
  (null (org-id-get (get-text-property 0 'org-hd-marker entry))))

(defun liana-agenda--unassigned-p (entry)
  (org-with-point-at (get-text-property 0 'org-hd-marker entry) (equal liana-unassigned (liana-agenda-label))))

(defun liana-agenda--project (_item)
  (liana-agenda-label))

(defun liana-agenda--active-project (_item)
  (car (member (liana-agenda-label) liana-agenda--active)))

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
                (if (equal "project" liana-agenda-order)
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
  (org-agenda nil "d"))

(declare-function liana-sync "liana-sync")
(declare-function liana-theme-of "liana-theme")
(declare-function liana-theme-offer "liana-theme")
(declare-function liana--display "liana-capture")

(provide 'liana-agenda)
;;; liana-agenda.el ends here
