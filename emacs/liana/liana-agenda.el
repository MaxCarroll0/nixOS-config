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
              :file buffer-file-name
              :title (org-link-display-format (org-get-heading t t t t))
              :todo (or (org-get-todo-state) "")
              :done (if (org-entry-is-done-p) t :false)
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

(defun liana-agenda-items ()
  "Today's agenda entries, then open tasks without a date for today."
  (let* ((files (liana-agenda-files))
         (today (calendar-current-date))
         (org-agenda-buffer nil)
         (org-select-this-todo-keyword nil)
         (inhibit-message t)
         items)
    (save-window-excursion
      (save-excursion
        (org-agenda-prepare-buffers files)
        (dolist (file files)
          (dolist (entry (org-agenda-get-day-entries
                          file today :deadline :scheduled :timestamp :sexp :todo))
            (push (liana-agenda--item entry) items)))))
    (seq-uniq (sort (nreverse items) :key #'liana-agenda--rank)
              (lambda (a b)
                (and (equal (plist-get a :file) (plist-get b :file))
                     (equal (plist-get a :id) (plist-get b :id))
                     (equal (plist-get a :title) (plist-get b :title)))))))

(defun liana-agenda--goto (id file title)
  "Move to the task with ID, or the one called TITLE in FILE."
  (if-let* ((marker (and (not (string-empty-p id)) (org-id-find id 'marker))))
      (progn (set-buffer (marker-buffer marker))
             (goto-char marker)
             (set-marker marker nil))
    (unless (liana-note-file-p file) (error "Not a note: %s" file))
    (set-buffer (find-file-noselect file))
    (goto-char (or (org-find-exact-headline-in-buffer title nil t)
                   (error "No task called %s" title))))
  (org-back-to-heading t))

(defmacro liana-agenda--edit (id file title &rest body)
  "Run BODY on a task, saving its note unless it already had unsaved edits."
  (declare (indent 3))
  `(save-current-buffer
     (save-window-excursion
       (liana-agenda--goto ,id ,file ,title)
       (let ((unsaved (buffer-modified-p)))
         (save-excursion (org-with-wide-buffer ,@body))
         (unless unsaved (save-buffer))))
     t))

(defun liana-agenda-tick (id file title)
  "Mark a task done, or open again when it already is."
  (liana-agenda--edit id file title
    (org-todo (if (org-entry-is-done-p) "TODO" 'done))))

(defun liana-agenda--time-of-day ()
  "The time or time range the task at point is scheduled for, if any."
  (let ((scheduled (or (org-entry-get (point) "SCHEDULED") "")))
    (and (string-match "[0-9]+:[0-9]+\\(?:-[0-9]+:[0-9]+\\)?" scheduled)
         (match-string 0 scheduled))))

(defun liana-agenda-defer (id file title &optional date)
  "Move a task to DATE, tomorrow by default, at the same time of day."
  (liana-agenda--edit id file title
    (org-schedule nil (string-join
                       (delq nil (list (or date (format-time-string
                                                 "%Y-%m-%d" (time-add nil (days-to-time 1))))
                                       (liana-agenda--time-of-day)))
                       " "))))

(defun liana-agenda--frame ()
  "The window I last worked in, or a new one."
  (or (car (sort (seq-filter (lambda (frame)
                               (and (display-graphic-p frame) (frame-visible-p frame)
                                    (not (frame-parameter frame 'liana))))
                             (frame-list))
                 :key #'frame-use-time :reverse t))
      (make-frame-on-display (liana--display))))

(defun liana-agenda-visit (id file title)
  "Show a task in Emacs and return the name of its buffer."
  (let ((place (save-current-buffer
                 (save-excursion (liana-agenda--goto id file title) (point-marker)))))
    (select-frame-set-input-focus (liana-agenda--frame))
    (switch-to-buffer (marker-buffer place))
    (unless (<= (point-min) place (point-max)) (widen))
    (goto-char place)
    (set-marker place nil)
    (org-fold-show-set-visibility 'lineage)
    (org-fold-show-entry)
    (recenter 2)
    (buffer-name)))

(defun liana-agenda-open ()
  (interactive)
  (liana-sync)
  (org-agenda nil "a"))

(declare-function liana-sync "liana-sync")
(declare-function liana--display "liana-capture")

(provide 'liana-agenda)
;;; liana-agenda.el ends here
