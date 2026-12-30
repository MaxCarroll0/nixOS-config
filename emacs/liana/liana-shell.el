;;; liana-shell.el --- Data for, and actions from, the desktop shell -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-agenda)
(require 'liana-part)
(require 'liana-longer)
(require 'liana-panel)
(require 'liana-shape)
(require 'liana-skill)
(require 'liana-stubs)
(require 'liana-sync)

(defconst liana-shell-buttons
  '(("review" "Evening review" liana-agenda-show liana-evening-review)
    ("suggest" "Suggest tasks" liana-suggest-tasks)
    ("resurface" "Resurface" liana-resurface)
    ("related" "Related" liana-related)
    ("replan" "Replan the day" liana-replan liana-replan-chat)
    ("breakdown" "Break down" liana-shape-break-down)
    ("cluster" "Cluster" liana-shape-cluster)
    ("goals" "Goals" liana-goals)
    ("week" "Week plan" liana-longer-show liana-longer-chat-week))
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

(defun liana-shell-data ()
  (list :time (truncate (float-time))
        :date (liana-day)
        :ends (truncate (float-time (liana-shell--day-end)))
        :sync (symbol-name (or liana-sync-status 'unknown))
        :items (vconcat (liana-agenda-rows))
        :buttons (vconcat (mapcar (lambda (button) (append (list :claude (if (equal "goals" (car button)) :false t)) (aref (liana-shell--labels (list button)) 0)))
                                  liana-shell-buttons))
        :plans (vconcat (mapcar (lambda (name) (list :id name :label (concat "plan " (liana-period-title name)))) (liana-longer-due)))
        :scopes (if (liana-period-plan-on) (liana-shell--labels liana-agenda-scopes) [])
        :scope (if (liana-agenda--week-p) "week" "all")
        :groupings (liana-shell--labels liana-agenda-groupings)
        :grouping liana-agenda-grouping
        :sorts (liana-shell--labels liana-agenda-orders)
        :order liana-agenda-order
        :panel (liana-panel-data)
        :greeted liana-shell--greeted))

(defun liana-shell--shares ()
  "How the plan for this week or month compares with my time so far."
  (vconcat (when-let* ((context (liana-part-remembering (liana-period-context (liana-theme-work)))))
             (mapcar (pcase-lambda (`(,tag ,wanted ,had ,_))
                       (list :tag tag :wanted wanted :had (or had :null) :level (symbol-name (liana-period-level (plist-get context :name)))))
                     (plist-get context :shares)))))

(defun liana-shell-themes ()
  "The theme calendar's data as base64 JSON."
  (base64-encode-string (encode-coding-string (json-serialize (append (list :shares (liana-shell--shares)) (liana-theme-data))) 'utf-8) t))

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
      ("group" (prog1 (liana-agenda-group-by id) (liana-shell-refresh)))
      ("sort" (prog1 (liana-agenda-sort id) (liana-shell-refresh)))
      ("show" (prog1 (liana-agenda-limit id) (liana-shell-refresh)))
      ("longer" (liana-longer-open id) (liana-shell-refresh) "focus:")
      ("skip" (liana-longer-skip id) (liana-shell-refresh) "")
      ("panel" (prog1 (liana-panel-act id (plist-get action :ref)) (liana-shell-refresh)))
      ("chat" (liana-panel-chat))
      (other (error "Unknown action: %s" other)))))

(defun liana-shell--press (id &optional claude)
  "Press the button ID, or the CLAUDE symbol beside it."
  (pcase-let ((`(,_ ,_ ,command ,chat) (assoc id liana-shell-buttons)))
    (cond ((and chat (or claude (eq chat command))) (funcall chat) "focus:")
          ((memq command '(liana-agenda-show liana-longer-show)) (concat "focus:" (funcall command)))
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
