;;; liana-shell.el --- Data for, and actions from, the desktop shell -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-agenda)
(require 'liana-skill)
(require 'liana-stubs)
(require 'liana-sync)

(defconst liana-shell-buttons
  '(("review" "Evening review" liana-agenda-show liana-evening-review)
    ("suggest" "Suggest tasks" liana-suggest-tasks)
    ("resurface" "Resurface" liana-resurface)
    ("related" "Related" liana-related)
    ("replan" "Replan the day" liana-replan)
    ("progress" "Mark progress" liana-mark-progress)
    ("breakdown" "Break down" liana-break-down liana-break-down)
    ("cluster" "Cluster" liana-cluster))
  "Agenda buttons as (ID LABEL COMMAND OPENS-CLAUDE).")

(defconst liana-shell-sorts
  '(("effort" "Effort") ("priority" "Priority") ("deadline" "Deadline")
    ("project" "Project") ("theme" "Theme")))

(defvar liana-shell-run nil
  "Skill run shown in the shell.")

(defvar liana-shell--timer nil)

(defun liana-shell-file ()
  (liana-state-file "shell.json"))

(defun liana-shell--labels (entries)
  (vconcat (mapcar (lambda (entry) `(:id ,(nth 0 entry) :label ,(nth 1 entry))) entries)))

(defun liana-shell--results ()
  (if (null liana-shell-run) '(:skill "" :session "" :status "" :error "" :items [])
    (list :skill (liana-run-skill liana-shell-run)
          :session (liana-run-session liana-shell-run)
          :status (symbol-name (liana-run-status liana-shell-run))
          :error (or (liana-run-error liana-shell-run) "")
          :items (vconcat
                  (mapcar (lambda (item)
                            (list :text (format "%s" (or (plist-get item :text) ""))
                                  :reason (format "%s" (or (plist-get item :reason) ""))))
                          (liana-run-items liana-shell-run))))))

(defun liana-shell-data ()
  (list :time (truncate (float-time))
        :date (format-time-string "%Y-%m-%d")
        :sync (symbol-name (or liana-sync-status 'unknown))
        :items (vconcat (mapcar (lambda (item)
                                  (append (list :group (liana-agenda-group item)) item))
                                (liana-agenda-items)))
        :buttons (liana-shell--labels liana-shell-buttons)
        :sorts (liana-shell--labels liana-shell-sorts)
        :results (liana-shell--results)))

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
      ("sort" (liana-shell--said #'liana-agenda-sort id))
      ("chat" (liana-skill-chat (or (liana-run-by-session id)
                                    (user-error "That session is no longer known")))
       "")
      (other (error "Unknown action: %s" other)))))

(defun liana-shell--press (id &optional claude)
  "Press the button ID, or the CLAUDE symbol beside it."
  (pcase-let ((`(,_ ,_ ,command ,chat) (assoc id liana-shell-buttons)))
    (cond ((and chat (or claude (eq chat command))) (funcall chat) "focus:")
          (chat (concat "focus:" (funcall command)))
          (t (liana-shell--said command)))))

(defun liana-shell--said (command &rest arguments)
  "Run COMMAND with ARGUMENTS and return the text it answers with."
  (let ((answer (apply command arguments)))
    (if (stringp answer) answer "")))

(defun liana-shell-run-skill (skill &optional input)
  "Run SKILL on INPUT, showing its suggestions in the shell."
  (interactive "sskill: ")
  (when liana-shell-run (liana-skill-stop liana-shell-run))
  (setq liana-shell-run
        (liana-skill-run skill :input input
                         :on-item #'liana-shell-refresh-soon
                         :on-done #'liana-shell-refresh-soon))
  (liana-shell-refresh-soon)
  liana-shell-run)

(defun liana-shell-setup ()
  (add-hook 'vulpea-db-updated-functions #'liana-shell-refresh-soon)
  (add-hook 'liana-sync-finished-functions #'liana-shell-refresh-soon)
  (run-at-time "00:01" 86400 #'liana-shell-refresh-soon)
  (run-with-idle-timer 5 nil #'liana-shell-refresh-soon))

(provide 'liana-shell)
;;; liana-shell.el ends here
