;;; liana-shell.el --- Data for, and actions from, the desktop shell -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-agenda)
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
                (if (member (car group) '("" "Blocked" "Someday"))
                    (mapcar (lambda (item) (liana-shell--row item 0)) (cdr group))
                  (liana-shell--tree (cdr group))))
              (cons (or (assoc "" groups) '("")) (seq-remove (lambda (group) (equal "" (car group))) groups))))))

(defun liana-shell--row (item depth &rest more)
  (append (list :group (liana-agenda-group item) :depth depth) more item))

(defun liana-shell--keep-finished (items)
  "ITEMS with those finished today beside what is still open in their project."
  (let ((kinds (mapcar (lambda (item) (cons (plist-get item :category) (plist-get item :kind)))
                       (seq-filter (lambda (item) (member (plist-get item :kind) '("open" "active"))) items))))
    (mapcar (lambda (item)
              (if-let* ((_ (equal '("today" "closed") (list (plist-get item :kind) (plist-get item :type))))
                        (_ (not (equal (liana-day) (plist-get item :scheduled))))
                        (kind (cdr (assoc (plist-get item :category) kinds))))
                  (plist-put (copy-sequence item) :kind kind)
                item))
            items)))

(defun liana-shell--place (item)
  (list (plist-get item :file) (plist-get item :pos)))

(defun liana-shell--tree (items)
  "The ITEMS of one project in the order they are written, each below the tasks it is part of."
  (let (rows seen)
    (dolist (item (sort items :key #'liana-shell--place))
      (org-with-file-buffer (plist-get item :file)
        (org-with-wide-buffer
         (goto-char (plist-get item :pos))
         (let ((tasks (list item)) (project (plist-get item :project)))
           (while (org-up-heading-safe)
             (when (org-get-todo-state)
               (push (plist-put (liana-agenda--item
                                 (propertize (org-get-heading) 'type "todo" 'org-hd-marker (point-marker)))
                                :kind (plist-get item :kind))
                     tasks)))
           (let ((depth 0))
             (dolist (task tasks)
               (let ((heading (equal (liana-shell--place task) (liana-shell--place project))))
                 (unless (member (liana-shell--place task) seen)
                   (push (liana-shell--place task) seen)
                   (goto-char (plist-get task :pos))
                   (pcase-let ((`(,open . ,all) (liana-agenda--parts)))
                     (push (liana-shell--row task depth :heading (if heading t :false)
                                             :parts all :finished (- all open))
                           rows)))
                 (unless heading (setq depth (1+ depth))))))))))
    (nreverse rows)))

(defun liana-shell-data ()
  (list :time (truncate (float-time))
        :date (liana-day)
        :ends (truncate (float-time (liana-shell--day-end)))
        :sync (symbol-name (or liana-sync-status 'unknown))
        :items (vconcat (liana-shell--rows (liana-agenda-arrange (liana-agenda-items))))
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
