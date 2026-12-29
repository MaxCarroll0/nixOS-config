;;; liana-agenda.el --- Today's agenda as data -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'org-agenda)
(require 'calendar)

(defun liana-agenda-files ()
  "Notes that can hold a task or a date, so the rest are never opened."
  (let ((default-directory liana-directory))
    (mapcar (lambda (file) (expand-file-name file liana-directory))
            (seq-filter
             (lambda (line) (not (string-empty-p line)))
             (with-temp-buffer
               (call-process "rg" nil t nil "--no-config" "--files-with-matches"
                             "--sort" "path" "--glob" "*.org" "--regexp"
                             "^\\*+ (TODO|NEXT|WAITING) |<[0-9]{4}-[0-9]{2}-[0-9]{2}" ".")
               (split-string (buffer-string) "\n"))))))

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
              :todo (or (org-get-todo-state) "")
              :done (if (or (org-entry-is-done-p) (equal "repeated" type)) t :false)
              :kind (if (string-prefix-p "todo" type) "open" "today")
              :type type
              :category (or (get-text-property 0 'org-category entry) (org-get-category) "")
              :extra (string-trim (or (get-text-property 0 'extra entry) ""))
              :tags (vconcat (seq-difference (mapcar #'substring-no-properties (org-get-tags nil t))
                                             liana-tagged-classes))
              :time (if time (format "%02d:%02d" (/ time 100) (% time 100)) "")
              :priority (if priority (char-to-string priority) "")
              :effort (or (org-entry-get (point) org-effort-property) "")
              :scheduled (or (liana-agenda--timestamp "SCHEDULED") "")
              :deadline (or (liana-agenda--timestamp "DEADLINE") ""))))))

(defun liana-agenda--rank (item)
  (+ (if (equal "today" (plist-get item :kind)) 0 2)
     (if (eq t (plist-get item :done)) 1 0)))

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
  "Today's agenda entries, then open tasks without a date for today."
  (let* ((files (liana-agenda-files))
         (today (calendar-current-date))
         (org-agenda-buffer nil)
         (org-select-this-todo-keyword nil)
         (org-agenda-todo-ignore-scheduled 'future)
         (org-agenda-tags-todo-honor-ignore-options t)
         (inhibit-message t)
         items)
    (save-window-excursion
      (save-excursion
        (org-agenda-prepare-buffers files)
        (dolist (file files)
          (dolist (entry (org-agenda-get-day-entries
                          file today :deadline :scheduled :timestamp :sexp :todo))
            (push (liana-agenda--item entry) items))
          (dolist (entry (with-current-buffer (find-file-noselect file)
                           (liana-agenda--repeated-today)))
            (push (liana-agenda--item entry) items)))))
    (seq-uniq (sort (nreverse items) :key #'liana-agenda--rank)
              (lambda (a b)
                (and (equal (plist-get a :file) (plist-get b :file))
                     (equal (plist-get a :pos) (plist-get b :pos)))))))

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

(defun liana-agenda-setup ()
  (dolist (command '(org-agenda org-agenda-redo))
    (advice-add command :before #'liana-agenda-use-every-task)))

(defun liana-agenda-open ()
  (interactive)
  (liana-sync)
  (org-agenda nil "a"))

(declare-function liana-sync "liana-sync")
(declare-function liana--display "liana-capture")

(provide 'liana-agenda)
;;; liana-agenda.el ends here
