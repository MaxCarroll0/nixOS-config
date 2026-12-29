;;; liana-shell.el --- Data for, and actions from, the desktop shell -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-agenda)
(require 'liana-part)
(require 'liana-panel)
(require 'liana-skill)
(require 'liana-stubs)
(require 'liana-sync)

(defconst liana-shell-buttons
  '(("review" "Evening review" liana-agenda-show liana-evening-review)
    ("suggest" "Suggest tasks" liana-suggest-tasks)
    ("resurface" "Resurface" liana-resurface)
    ("related" "Related" liana-related)
    ("replan" "Replan the day" liana-replan liana-replan-chat)
    ("breakdown" "Break down" liana-break-down liana-break-down)
    ("cluster" "Cluster" liana-cluster))
  "Agenda buttons as (ID LABEL COMMAND OPENS-CLAUDE).")

(defvar liana-shell--greeted 0
  "When the shell was last asked to show the morning plan.")

(defvar liana-shell--timer nil)

(defun liana-shell-file ()
  (liana-state-file "shell.json"))

(defun liana-shell--labels (entries)
  (vconcat (mapcar (lambda (entry) `(:id ,(nth 0 entry) :label ,(nth 1 entry))) entries)))

(defun liana-shell--day-end ()
  "When today is over."
  (time-add (org-time-string-to-time (liana-day nil 1)) (* 3600 org-extend-today-until)))

(defun liana-shell--rows (items)
  "ITEMS as the shell lists them, each with its :group and its :depth in it."
  (if (not (equal "project" liana-agenda-order))
      (mapcar (lambda (item) (liana-shell--row item 0)) items)
    (let ((groups (seq-group-by #'liana-agenda-group
                               (sort (liana-shell--keep-finished items) :key #'liana-agenda--rank))))
      (mapcan (lambda (group)
                (if (member (car group) '("" "Blocked" "Someday" "Plain TODOs"))
                    (mapcar (lambda (item) (liana-shell--row item 0)) (cdr group))
                  (liana-shell--tree (cdr group))))
              (cons (or (assoc "" groups) '("")) (seq-remove (lambda (group) (equal "" (car group))) groups))))))

(defun liana-shell--row (item depth &rest more)
  (append (list :group (liana-agenda-group item) :depth depth) more item))

(defun liana-shell--keep-finished (items)
  "ITEMS with those finished today beside what is still open in their project."
  (let ((kinds (mapcar (lambda (item) (cons (liana-shell--beside item) (plist-get item :kind)))
                       (seq-filter (lambda (item) (member (plist-get item :kind) '("open" "active" "plain"))) items))))
    (mapcar (lambda (item)
              (if-let* ((_ (equal '("today" "closed") (list (plist-get item :kind) (plist-get item :type))))
                        (_ (not (equal (liana-day) (plist-get item :scheduled))))
                        (kind (cdr (assoc (liana-shell--beside item) kinds))))
                  (plist-put (copy-sequence item) :kind kind)
                item))
            items)))

(defun liana-shell--beside (item)
  "What ITEM stays with once it is finished."
  (if (eq t (plist-get item :plain)) 'plain (plist-get item :category)))

(defun liana-shell--place (item)
  (list (plist-get item :file) (plist-get item :pos)))

(defun liana-shell--tree (items)
  "The ITEMS listed under one note or project, each below the notes it is part of."
  (let ((below (make-hash-table :test #'equal)) (known (make-hash-table :test #'equal)) (group (car items)) top)
    (dolist (item items) (puthash (liana-shell--key item) item known))
    (cl-flet ((under (whole item)
                (cl-pushnew item (gethash whole below) :test #'equal :key #'liana-shell--key)))
      (dolist (item items)
        (let ((lower item) (above (append (plist-get item :above) nil)))
          (while (and above (not (liana-shell--project-id-p (car above) item)))
            (let* ((id (pop above))
                   (whole (or (gethash id known) (puthash id (liana-shell--whole id group) known))))
              (when whole
                (under id lower)
                (setq lower whole))))
          (cl-pushnew lower top :test #'equal :key #'liana-shell--key))))
    (cl-labels ((rows (items depth)
                  (seq-mapcat
                   (lambda (item)
                     (let ((parts (gethash (plist-get item :id) below))
                           (heading (liana-shell--head-p item)))
                       (cons (liana-shell--row item depth :heading (if heading t :false))
                             (rows parts (if heading depth (1+ depth))))))
                   (sort items :key #'liana-shell--place))))
      (rows top 0))))

(defun liana-shell--key (item)
  (if (string-empty-p (plist-get item :id)) (liana-shell--place item) (plist-get item :id)))

(defun liana-shell--head-p (item)
  "Whether ITEM is the note its group is called after."
  (equal (plist-get item :id) (plist-get (plist-get item :project) :id)))

(defun liana-shell--project-id-p (id item)
  "Whether ID is the project that ITEM is listed under, whose name is the group's."
  (and (equal id (plist-get (plist-get item :project) :id))
       (liana-part--project-p (liana-part-note id))))

(defun liana-shell--whole (id item)
  "The note with ID as a row beside ITEM, though it is not on the agenda itself."
  (save-current-buffer
    (save-excursion
      (org-with-wide-buffer
       (when (liana-part-go id)
         (if (not (org-before-first-heading-p))
             (plist-put (liana-agenda--item
                         (propertize (org-get-heading) 'type (if (org-get-todo-state) "todo" "note")
                                     'org-hd-marker (point-marker)))
                        :kind (plist-get item :kind))
           (let ((parts (liana-part-count id)))
             (append (list :parts (cdr parts) :finished (- (cdr parts) (car parts)) :todo "" :type "note"
                           :priority "" :effort "" :worked "" :extra "" :blocker "" :time "" :tags [] :done :false
                           :theme "" :scheduled "" :deadline "" :kind (plist-get item :kind)
                           :project (plist-get item :project) :category (plist-get item :category))
                     (liana-agenda--place (liana-part-note id))))))))))

(defun liana-shell-data ()
  (list :time (truncate (float-time))
        :date (liana-day)
        :ends (truncate (float-time (liana-shell--day-end)))
        :sync (symbol-name (or liana-sync-status 'unknown))
        :items (liana-part-remembering (vconcat (liana-shell--rows (liana-agenda-arrange (liana-agenda-items)))))
        :buttons (liana-shell--labels liana-shell-buttons)
        :sorts (liana-shell--labels liana-agenda-orders)
        :order liana-agenda-order
        :panel (liana-panel-data)
        :greeted liana-shell--greeted))

(defun liana-shell-themes ()
  "The theme calendar's data as base64 JSON."
  (base64-encode-string (encode-coding-string (json-serialize (liana-theme-data)) 'utf-8) t))

(defun liana-shell-refresh ()
  "Write what the shell shows."
  (interactive)
  (when (timerp liana-shell--timer) (cancel-timer liana-shell--timer))
  (setq liana-shell--timer nil)
  (let* ((file (liana-shell-file))
         (new (concat file ".new"))
         (coding-system-for-write 'utf-8-unix))
    (write-region (json-serialize (liana-shell-data)) nil new nil 'silent)
    (rename-file new file t)
    t))

(defun liana-shell-refresh-soon (&rest _)
  "Refresh once nothing has been typed for a second."
  (unless (timerp liana-shell--timer)
    (setq liana-shell--timer
          (run-with-idle-timer (time-add (or (current-idle-time) 0) 1) nil
                               #'liana-shell-refresh))))

(defun liana-shell-refresh-next ()
  "Refresh as soon as Emacs is back from what it is doing."
  (run-at-time 0 nil #'liana-shell-refresh))

(defun liana-shell-open ()
  "The shell opened the agenda: refresh it now and fetch new notes."
  (liana-shell-refresh)
  (liana-sync)
  t)

(defun liana-shell--decode (json)
  (json-parse-string (decode-coding-string (base64-decode-string json) 'utf-8)
                     :object-type 'plist :null-object nil :false-object nil))

(defun liana-shell-act (encoded)
  "Do the action ENCODED, base64 JSON, and return what the shell should say.
An answer starting with \"focus:\" names a buffer to go to, or nothing when
another window has opened."
  (let* ((action (liana-shell--decode encoded))
         (id (or (plist-get action :id) ""))
         (file (plist-get action :file))
         (title (plist-get action :title))
         (pos (plist-get action :pos)))
    (pcase (plist-get action :do)
      ("tick" (prog1 (liana-agenda-tick id file title pos) (liana-shell-refresh)))
      ("defer" (prog1 (liana-agenda-defer id file title nil pos) (liana-shell-refresh)))
      ("today" (prog1 (liana-agenda-defer id file title (liana-day) pos) (liana-shell-refresh)))
      ("visit" (concat "focus:" (liana-agenda-visit id file title pos)))
      ("button" (liana-shell--press id))
      ("skill" (liana-shell--press id t))
      ("sort" (prog1 (liana-agenda-sort id) (liana-shell-refresh)))
      ("panel" (prog1 (liana-panel-act id (plist-get action :ref)) (liana-shell-refresh)))
      ("chat" (liana-panel-chat))
      (other (error "Unknown action: %s" other)))))

(defun liana-shell--press (id &optional claude)
  "Press the button ID, or the CLAUDE symbol beside it."
  (pcase-let ((`(,_ ,_ ,command ,chat) (assoc id liana-shell-buttons)))
    (cond ((and chat (or claude (eq chat command))) (funcall chat) "focus:")
          ((eq command #'liana-agenda-show) (concat "focus:" (funcall command)))
          (t (prog1 (liana-shell--said command)
               (when (and claude liana-panel-shown (liana-panel-skill liana-panel-shown)) (liana-panel-ask))
               (liana-shell-refresh))))))

(defun liana-shell-greet ()
  "Have the shell open on the morning plan."
  (liana-suggest-tasks 'morning)
  (setq liana-shell--greeted (truncate (float-time)))
  (liana-shell-refresh))

(defun liana-shell--said (command &rest arguments)
  "Run COMMAND with ARGUMENTS and return the text it answers with."
  (let ((answer (apply command arguments)))
    (if (stringp answer) answer "")))

(defun liana-shell-setup ()
  (add-hook 'liana-panel-changed-functions #'liana-shell-refresh-next)
  (add-hook 'liana-plan-greet-functions #'liana-shell-greet)
  (add-hook 'vulpea-db-updated-functions #'liana-shell-refresh-soon)
  (add-hook 'liana-sync-finished-functions #'liana-shell-refresh-soon)
  (run-at-time (time-add (liana-shell--day-end) 60) 86400 #'liana-shell-refresh-soon)
  (run-with-idle-timer 5 nil #'liana-shell-refresh-soon))

(provide 'liana-shell)
;;; liana-shell.el ends here
