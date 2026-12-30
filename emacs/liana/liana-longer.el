;;; liana-longer.el --- Plan notes of weeks, months and years -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-agenda)
(require 'liana-goal)
(require 'liana-period)
(require 'liana-plan)
(require 'liana-metadata)
(require 'liana-skill)

;;; Which plans are due

(defun liana-longer--skipped-file () (liana-state-file "skipped-plans"))

(defun liana-longer--skipped ()
  (let ((file (liana-longer--skipped-file)))
    (and (file-exists-p file)
         (with-temp-buffer (insert-file-contents file) (split-string (buffer-string) "\n" t)))))

(defun liana-longer-due ()
  "Periods whose plan is due and neither made nor skipped, longest first."
  (seq-remove (lambda (name) (or (file-exists-p (liana-period-file name)) (member name (liana-longer--skipped))))
              (mapcar #'liana-period-to-plan (remq 'five-year liana-period-levels))))

(defun liana-longer-skip (name)
  "Go without a plan for the period NAME."
  (write-region (concat name "\n") nil (liana-longer--skipped-file) t 'silent))

;;; Lines of a plan

(defun liana-longer--link (id title)
  (org-link-make-string (concat "id:" id) (org-link-display-format title)))

(defun liana-longer--state (id until)
  "The line for the note with ID in a plan where it belongs before the end of UNTIL."
  (when-let* ((note (liana-part-note id)))
    (or (and (liana-part--state id) (liana-plan--state id until))
        (liana-longer--link id (vulpea-note-title note)))))

(defun liana-longer--schedule (id day)
  "Do the task with ID on DAY, unless it repeats."
  (let ((note (liana-part-note id)))
    (liana-agenda--edit (list id (vulpea-note-path note) (vulpea-note-title note) nil)
      (unless (or (org-entry-is-done-p) (org-get-repeat))
        (org-schedule nil (string-join (delq nil (list day (liana-agenda--time-of-day))) " "))))))

(defun liana-longer--settle (name)
  "Bring each line of the plan for the period NAME in this buffer up to date.
A task newly given a day, which shows no state yet, is scheduled on it."
  (let ((parts (liana-period--parts name)))
    (save-excursion
      (org-with-wide-buffer
       (goto-char (point-min))
       (while (re-search-forward liana-period-line nil t)
         (let* ((id (match-string-no-properties 4)) (new (null (match-string 2)))
                (beg (or (match-beginning 2) (match-beginning 3))) (end (match-end 0))
                (day (seq-find (lambda (part) (eq 'day (liana-period-level part)))
                               (and (match-string 1) (liana-period--when (match-string-no-properties 1) parts)))))
           (when (save-match-data (liana-part--state id))
             (when (and new day) (save-match-data (liana-longer--schedule id day)))
             (when-let* ((state (save-match-data (liana-longer--state id (or day (liana-period-end name))))))
               (unless (equal state (buffer-substring-no-properties beg end))
                 (goto-char beg)
                 (delete-region beg end)
                 (insert state)))
             (goto-char (pos-eol)))))))))

(defun liana-longer--settle-buffer ()
  "Bring the plan in this buffer up to date before it is saved."
  (when-let* ((name (liana-period-of-file buffer-file-name))) (liana-longer--settle name)))

(defun liana-longer-update (name)
  "Show the present state of each task in the plan for the period NAME."
  (liana-plan--edit (liana-period-file name) (liana-longer--settle name)))

(defun liana-longer--opened ()
  "Keep the longer plan note in this buffer up to date."
  (when-let* ((_ (liana-note-file-p)) (name (liana-period-of-file buffer-file-name))
              (_ (not (eq 'day (liana-period-level name)))))
    (add-hook 'before-save-hook #'liana-longer--settle-buffer nil t)
    (add-hook 'window-buffer-change-functions #'liana-longer--shown nil t)
    (liana-longer-update name)))

(defun liana-longer--shown (window)
  "Bring the plan that WINDOW has just come to show up to date."
  (when (window-live-p window)
    (let ((buffer (window-buffer window)))
      (run-at-time 0 nil (lambda ()
                           (when-let* ((_ (buffer-live-p buffer)) (name (liana-period-of-file (buffer-file-name buffer)))
                                       (_ (file-exists-p (liana-period-file name))))
                             (liana-longer-update name)))))))

(defvar liana-longer--timer nil)

(defun liana-longer-follow ()
  "Bring the plans on screen up to date, except one I am editing."
  (setq liana-longer--timer nil)
  (dolist (buffer (seq-uniq (mapcar #'window-buffer (seq-mapcat #'window-list (frame-list)))))
    (when-let* ((file (buffer-file-name buffer)) (_ (not (buffer-modified-p buffer))) (_ (file-exists-p file))
                (_ (with-current-buffer buffer (liana-note-file-p))) (name (liana-period-of-file file)))
      (if (eq 'day (liana-period-level name)) (liana-plan-update file) (liana-longer-update name)))))

(defun liana-longer-follow-soon (&rest _)
  "Follow what changed once nothing has been typed for a second."
  (unless (timerp liana-longer--timer)
    (setq liana-longer--timer (run-with-idle-timer (time-add (or (current-idle-time) 0) 1) nil #'liana-longer-follow))))

;;; Filling in a new plan

(defun liana-longer--last (name)
  "The latest plan of the same length before the period NAME."
  (seq-find (lambda (other) (string< other name)) (liana-period-plans (liana-period-level name))))

(defun liana-longer--reviewed (name)
  "The days that planning the period NAME looks back on, as (START . END)."
  (let* ((today (liana-day))
         (start (liana-period-start (or (liana-longer--last name)
                                        (liana-period-on (liana-period-level name)
                                                         (liana-period--date (1- (liana-period--absolute (liana-period-start name))))))))
         (end (liana-period--date (1- (liana-period--absolute (liana-period-start name))))))
    (cons start (if (string< today end) today end))))

(defun liana-longer--time (minutes) (org-duration-from-minutes minutes 'h:mm))

(defun liana-longer--titles (notes) (string-join (seq-uniq notes) ", "))

(defun liana-longer--progress (name work goals)
  "What was done before the period NAME, according to WORK and GOALS."
  (pcase-let* ((`(,start . ,end) (liana-longer--reviewed name))
               (within-p (lambda (day) (not (or (string< day start) (string< end day)))))
               (work (seq-filter (lambda (entry) (funcall within-p (plist-get entry :day))) work))
               (shares (when-let* ((last (liana-longer--last name))) (liana-period-shares (liana-period-read last) work start end)))
               (totals (liana-theme-totals work))
               (idle (seq-filter #'liana-goal-idle-p goals))
               (finished (seq-filter (lambda (task) (funcall within-p (plist-get task :day))) (liana-theme-finished)))
               (reached (seq-filter (lambda (task) (plist-get task :milestone)) finished))
               (titles (lambda (tasks) (liana-longer--titles (mapcar (lambda (task) (plist-get task :title)) tasks)))))
    (concat
     (and idle (format "Nothing active for: %s.\n" (liana-longer--titles (mapcar (lambda (goal) (vulpea-note-title (liana-goal-note goal))) idle))))
     (if (null totals) (format "Nothing recorded from %s to %s.\n" start end)
       (format "From %s to %s: %s.\n" start end
               (mapconcat (lambda (theme)
                            (pcase-let ((`(,_ ,wanted ,had ,_) (assoc (car theme) shares)))
                              (concat (if (string-empty-p (car theme)) "no theme" (or (cdr (assoc (car theme) liana-theme--known)) (car theme)))
                                      " " (liana-longer--time (cdr theme))
                                      (if (and wanted had) (format " (%d%%, wanted %d%%)" (round (* 100 had)) (round (* 100 wanted)))
                                        (if wanted (format " (wanted %d%%)" (round (* 100 wanted))) "")))))
                          (append totals (mapcar (lambda (share) (cons (car share) 0))
                                                 (seq-remove (lambda (share) (assoc (car share) totals)) shares)))
                          ", ")))
     (and reached (format "Milestones reached: %s.\n" (funcall titles reached)))
     (when-let* ((others (seq-difference finished reached))) (format "Finished: %s.\n" (funcall titles others))))))

(defun liana-longer--left (entries)
  "IDs of what ENTRIES of an older plan name and is not finished."
  (seq-filter (lambda (id)
                (and-let* ((note (liana-part-note id)))
                  (pcase (liana-part--state id) ('open t) ('done nil) (_ (not (liana-part-finished-p note))))))
              (delete-dups (mapcar (lambda (entry) (plist-get entry :id))
                                   (seq-remove (lambda (entry) (plist-get entry :theme)) entries)))))

(defun liana-longer--active (items)
  "IDs of the projects that have something to do among ITEMS."
  (delete-dups (delq nil (mapcar (lambda (item)
                                   (and (liana-plan--open-p item) (not (equal "someday" (plist-get item :kind)))
                                        (plist-get (plist-get item :project) :id)))
                                 items))))

(defun liana-longer--pool (name items goals)
  "IDs of the work that the plan for the period NAME starts with, from ITEMS and GOALS."
  (let* ((level (liana-period-level name)) (end (liana-period-end name))
         (above (liana-period-above name))
         (assigned (mapcar (lambda (entry) (plist-get entry :id))
                           (seq-filter (lambda (entry) (and (member name (plist-get entry :when)) (null (plist-get entry :theme))))
                                       (and above (liana-period-read above)))))
         (last (liana-longer--last name)))
    (delete-dups
     (append assigned
             (if last (liana-longer--left (liana-period-read last))
               (unless assigned
                 (if (memq level '(week month)) (liana-longer--active items)
                   (mapcar (lambda (goal) (vulpea-note-id (liana-goal-note goal))) goals))))
             (when (memq level '(week month))
               (mapcar (lambda (item) (plist-get item :id))
                       (seq-filter (lambda (item)
                                     (let ((due (plist-get item :deadline)))
                                       (and (liana-plan--open-p item) (not (string-empty-p (plist-get item :id)))
                                            (not (string-empty-p due)) (not (string< end due))
                                            (or (string< due (liana-day)) (not (string< due (liana-period-start name)))))))
                                   items)))))))

(defun liana-longer--themes (name)
  "Lines for each theme in the plan for the period NAME, weighted as in the last one."
  (let* ((above (liana-period-above name))
         (weights (seq-some (lambda (plan)
                              (and plan (seq-filter (lambda (entry) (car (plist-get entry :amount))) (liana-period-read plan))))
                            (list (liana-longer--last name) above))))
    (mapconcat (lambda (theme)
                 (let ((amount (plist-get (seq-find (lambda (entry) (equal (vulpea-note-id theme) (plist-get entry :id))) weights) :amount)))
                   (concat "- " (liana-longer--link (vulpea-note-id theme) (vulpea-note-title theme))
                           (if amount (format " %s%s" (string-remove-suffix ".0" (format "%.4g" (car amount))) (if (cdr amount) "%" "")) "")
                           "\n")))
               (liana-theme-notes) "")))

(defun liana-longer--scheduled (name items)
  "Lines for what ITEMS already have on a day of the week NAME."
  (when (eq 'week (liana-period-level name))
    (mapconcat (lambda (part)
                 (mapconcat (lambda (item) (format "- %s: %s\n" (cdr part) (liana-longer--state (plist-get item :id) (car part))))
                            (seq-filter (lambda (item) (and (equal (car part) (plist-get item :scheduled)) (liana-plan--open-p item)
                                                            (not (string-empty-p (plist-get item :id)))))
                                        items)
                            ""))
               (liana-period--parts name) "")))

(defun liana-longer-create (name)
  "The plan note of the period NAME, filled in when it is new."
  (let ((file (liana-period-file name)))
    (unless (file-exists-p file)
      (liana-part-remembering
        (let* ((items (liana-agenda-items t)) (work (liana-theme-work)) (goals (liana-goal-read items work)))
          (liana-create
           (concat "Plan " name) "document" :tags '("plan") :file file
           :body (concat "* Progress\n" (liana-longer--progress name work goals)
                         "\n* Pool\n"
                         (mapconcat (lambda (id) (if-let* ((line (liana-longer--state id (liana-period-end name)))) (concat "- " line "\n") ""))
                                    (liana-longer--pool name items goals) "")
                         "\n* Themes\n" (liana-longer--themes name)
                         "\n* Assignments\n" (liana-longer--scheduled name items)
                         "\n* Misc\n")))))
    file))

;;; Changing a plan

(defun liana-longer--find (what)
  "ID of the note that WHAT, an id or a title, names."
  (if (liana-part-note what) what
    (let* ((notes (seq-filter (lambda (note) (and (liana-visible-p note) (string-equal-ignore-case what (vulpea-note-title note))))
                              (vulpea-db-search-by-title what)))
           (best (or (seq-filter (lambda (note) (or (vulpea-note-todo note) (liana-part--project-p note) (member liana-theme-tag (vulpea-note-tags note)))) notes)
                     notes)))
      (pcase (length best)
        (0 (user-error "No note is called \"%s\"" what))
        (1 (vulpea-note-id (car best)))
        (_ (user-error "Several notes are called \"%s\": %s" what
                       (mapconcat (lambda (note) (concat (vulpea-note-id note) " in " (file-name-nondirectory (vulpea-note-path note)))) best ", ")))))))

(defun liana-longer--insert (heading line)
  "Insert LINE at the end of the list under HEADING, or of the note without one."
  (goto-char (point-min))
  (if (re-search-forward (format "^\\* %s *$" (regexp-quote heading)) nil t)
      (progn (forward-line 1)
             (let ((next (save-excursion (if (re-search-forward "^\\* " nil t) (pos-bol) (point-max)))) (last (point)))
               (while (re-search-forward "^[ \t]*[-+] .*$" next t) (setq last (min (point-max) (1+ (point)))))
               (goto-char last)))
    (goto-char (point-max)))
  (unless (bolp) (insert "\n"))
  (insert line "\n"))

(defun liana-longer--lines (id &optional labelled)
  "Go to the next line of the plan with ID, and only one with a label when LABELLED."
  (let (found)
    (while (and (not found) (re-search-forward liana-period-line nil t))
      (setq found (and (equal id (match-string-no-properties 4)) (or (not labelled) (match-string 1)) t)))
    found))

(defun liana-longer-add (name what &optional label)
  "Put WHAT, a title or id, in the plan for the period NAME, assigned to LABEL if given.
LABEL is a shorter period such as \"Monday\" or \"W02\"; a task given a day is scheduled."
  (let* ((id (liana-longer--find what)) (link (liana-longer--link id (vulpea-note-title (liana-part-note id))))
         (part (and label (or (liana-period--find-part label (liana-period--parts name)) (user-error "\"%s\" is not in %s" label name))))
         (line (concat "- " (if part (concat (liana-period-label part) ": ") "") link)))
    (liana-plan--edit (liana-longer-create name)
      (goto-char (point-min))
      (cond ((and part (liana-part--state id) (liana-longer--lines id t))
             (delete-region (pos-bol) (pos-eol)) (insert line))
            ((and (null part) (liana-longer--lines id)))
            ((progn (goto-char (point-min)) (re-search-forward (concat "^" (regexp-quote line)) nil t)))
            (t (liana-longer--insert (if part "Assignments" "Pool") line)))
      (liana-longer--settle name))))

(defun liana-longer-drop (name what)
  "Take WHAT, a title or id, out of the plan for the period NAME."
  (let ((id (liana-longer--find what)))
    (liana-plan--edit (liana-period-file name)
      (while (liana-longer--lines id)
        (delete-region (pos-bol) (min (point-max) (1+ (pos-eol))))
        (goto-char (point-min))))))

(defun liana-longer-weigh (name theme words)
  "Give THEME, a title, the weight in WORDS, such as \"3, more than last week\", in the plan for the period NAME."
  (let* ((id (liana-longer--find theme)) (line (concat "- " (liana-longer--link id (vulpea-note-title (liana-part-note id))) " " words)) found)
    (liana-plan--edit (liana-longer-create name)
      (while (and (not found) (liana-longer--lines id)) (setq found (null (match-string 1))))
      (if found (progn (delete-region (pos-bol) (pos-eol)) (insert line))
        (liana-longer--insert "Themes" line)))))

(defun liana-longer-remark (name text)
  "Add TEXT, in my words, to the plan for the period NAME."
  (liana-plan--edit (liana-longer-create name)
    (goto-char (if (re-search-forward "^\\* Misc *\n" nil t)
                   (if (re-search-forward "^\\* " nil t) (pos-bol) (point-max))
                 (point-max)))
    (unless (bolp) (insert "\n"))
    (insert text "\n")))

;;; What a plan says, in words

(defun liana-longer-share (share)
  "SHARE, a theme's wanted and recorded time, in words."
  (pcase-let ((`(,tag ,wanted ,had ,minutes) share))
    (format "%s %d%% wanted, %s" (or (cdr (assoc tag liana-theme--known)) tag) (round (* 100 wanted))
            (if had (format "%d%% so far (%s)" (round (* 100 had)) (liana-longer--time minutes)) "nothing to compare yet"))))

(defun liana-longer-misc (name)
  "My remarks in the plan of the day or period NAME."
  (let ((file (liana-period-file name)))
    (if (not (file-exists-p file)) ""
      (with-temp-buffer
        (insert-file-contents file)
        (if (re-search-forward "^\\* Misc *\n" nil t)
            (string-trim (buffer-substring (point) (if (re-search-forward "^\\* " nil t) (pos-bol) (point-max))))
          "")))))

(defun liana-longer-summary (work)
  "The plan for this week or month, given WORK, as Claude reads it, or an empty string."
  (if-let* ((context (liana-part-remembering (liana-period-context work))))
      (let ((title (lambda (entry) (if-let* ((note (liana-part-note (plist-get entry :id)))) (vulpea-note-title note) "?")))
            (name (plist-get context :name))
            (wanted (seq-remove (lambda (share) (zerop (nth 1 share))) (plist-get context :shares)))
            (unwanted (seq-filter (lambda (share) (zerop (nth 1 share))) (plist-get context :shares))))
        (string-join
         (seq-remove
          #'string-empty-p
          (append
           (list (mapconcat #'liana-longer-share wanted "; ")
                 (if unwanted (format "I want none of: %s" (mapconcat (lambda (share) (cdr (assoc (car share) liana-theme--known))) unwanted ", ")) ""))
           (mapcar (lambda (part)
                     (let ((mine (seq-filter (lambda (entry) (member (car part) (plist-get entry :when))) (plist-get context :entries))))
                       (if mine (format "%s: %s" (cdr part) (liana-longer--titles (mapcar title mine))) "")))
                   (liana-period--parts name))
           (list (liana-longer-misc name))))
         "\n"))
    ""))

(defun liana-longer--plain (text)
  "TEXT of a plan without the ids in its links."
  (replace-regexp-in-string "\\[\\[id:[^]]+\\]\\[\\(.*?\\)\\]\\]" "[\\1]" text))

(defun liana-longer--text (name &optional heading)
  "The plan for the period NAME, or only what is under HEADING, without what every note starts with."
  (with-temp-buffer
    (insert-file-contents (liana-period-file name))
    (re-search-forward "^\\(?:#\\+.*\n\\)+" nil t)
    (when heading
      (if (re-search-forward (format "^\\* %s *\n" heading) nil t)
          (narrow-to-region (point) (save-excursion (if (re-search-forward "^\\* " nil t) (pos-bol) (point-max))))
        (goto-char (point-max))))
    (string-trim (liana-longer--plain (buffer-substring-no-properties (point) (point-max))))))

(defun liana-longer--describe (item)
  "ITEM in a few words, for Claude."
  (concat (plist-get item :title)
          (let ((details (remove "" (list (if (string-empty-p (plist-get item :priority)) "" (concat "#" (plist-get item :priority)))
                                          (plist-get item :effort) (plist-get item :due)
                                          (if (string-empty-p (plist-get item :scheduled)) "" (concat "scheduled " (plist-get item :scheduled)))
                                          (if (string-empty-p (plist-get item :blocker)) "" (concat "blocked by " (plist-get item :blocker)))
                                          (if (seq-contains-p (plist-get item :tags) "milestone") "milestone" "")))))
            (if details (format " (%s)" (string-join details ", ")) ""))))

(defun liana-longer--work-left (items level)
  "What is open in ITEMS by project, every task for a week and only how many for LEVELs above."
  (let* ((open (seq-filter (lambda (item) (and (equal "TODO" (plist-get item :todo)) (not (eq t (plist-get item :done))) (not (eq t (plist-get item :loose))))) items))
         (someday-p (lambda (item) (equal "someday" (plist-get item :kind)))))
    (concat
     (mapconcat (lambda (group)
                  (let ((theme (plist-get (cadr group) :theme)))
                    (format "%s%s: %s\n" (car group) (if (string-empty-p theme) "" (format " [%s]" theme))
                            (if (eq 'week level) (mapconcat #'liana-longer--describe (cdr group) "; ")
                              (string-join (cons (format "%d open" (length (cdr group)))
                                                 (mapcar #'liana-longer--describe
                                                         (seq-filter (lambda (item) (or (seq-contains-p (plist-get item :tags) "milestone") (not (string-empty-p (plist-get item :deadline)))))
                                                                     (cdr group))))
                                           "; ")))))
                (seq-group-by (lambda (item) (plist-get item :category)) (seq-remove someday-p open)) "")
     (when-let* ((someday (seq-filter someday-p open)))
       (format "Someday: %s\n" (liana-longer--titles (mapcar (lambda (item) (plist-get item :category)) someday)))))))

(defun liana-longer--above (name)
  "The nearest longer period with NAME in it that has a plan."
  (let ((above (liana-period-above name)))
    (while (and above (not (file-exists-p (liana-period-file above)))) (setq above (liana-period-above above)))
    above))

(defun liana-longer--lower-progress (name)
  "What the shorter plans say was done in the days that planning NAME looks back on."
  (pcase-let ((`(,start . ,end) (liana-longer--reviewed name))
              (level (pcase (liana-period-level name) ('month 'week) ('year 'month) ('five-year 'year))))
    (if (null level) ""
      (mapconcat (lambda (plan) (format "%s: %s\n" plan (string-replace "\n" " " (liana-longer--text plan "Progress"))))
                 (reverse (seq-filter (lambda (plan) (and (not (string< (liana-period-end plan) start)) (not (string< end (liana-period-start plan)))))
                                      (liana-period-plans level)))
                 ""))))

(defun liana-longer-brief (name)
  "Everything about the plan for the period NAME that Claude needs to talk about it."
  (liana-part-remembering
    (let* ((items (liana-agenda-items t)) (work (liana-theme-work)) (goals (liana-goal-read items work (car (liana-longer--reviewed name))))
           (level (liana-period-level name)) (above (liana-longer--above name)) (last (liana-longer--last name))
           (date (lambda (day) (format-time-string "%A %-d %B %Y" (org-time-string-to-time day)))))
      (liana-longer-create name)
      (cl-flet ((section (title text) (if (string-blank-p text) "" (format "## %s\n%s\n\n" title (string-trim text)))))
        (concat
         (format "# %s, %s to %s. Today is %s.\n\n" name (funcall date (liana-period-start name)) (funcall date (liana-period-end name)) (funcall date (liana-day)))
         (section "My plan note as it is now" (liana-longer--text name))
         (if (null above) (section "Longer plans" "None yet.")
           (section (format "The longer plan it belongs to, %s%s" above
                            (if-let* ((part (seq-find (lambda (part) (let ((middle (liana-period-start name))) (not (or (string< middle (liana-period-start part)) (string< (liana-period-end part) middle)))))
                                                      (mapcar #'car (liana-period--parts above)))))
                                (format ", where this is in %s" (liana-period-label part)) ""))
                    (replace-regexp-in-string "\\`\\* Progress\\(?:.\\|\n\\)*?\\(\n\\* \\|\\'\\)" "\\1" (liana-longer--text above))))
         (section "Progress in the shorter plans" (liana-longer--lower-progress name))
         (section "Goals" (mapconcat (lambda (goal)
                                       (format "%s: %s%s\n" (vulpea-note-title (liana-goal-note goal)) (liana-goal-reason goal)
                                               (if (zerop (liana-goal-minutes goal)) "" (format ", %s in this time" (liana-longer--time (liana-goal-minutes goal))))))
                                     goals ""))
         (section "Open work by project" (liana-longer--work-left items level))
         (section "My remarks in the last plan" (if last (liana-longer-misc last) "")))))))

(defun liana-longer--place (id home &rest tags)
  "Add TAGS to the note ID, and put it in the project or goal HOME, a note, unless it is there."
  (when (or home tags)
    (with-current-buffer (liana-buffer (vulpea-note-path (vulpea-db-get-by-id id)))
      (org-with-wide-buffer
       (goto-char (org-find-property "ID" id))
       (when tags (org-set-tags (append (org-get-tags nil t) tags)))
       (cond ((or (null home) (liana-metadata-serves-p home)))
             ((liana-part-goal-p home) (liana-metadata-put-goal home))
             (t (liana-metadata-put-project home))))
      (save-buffer)
      (vulpea-db-update-file buffer-file-name))))

(defun liana-longer--titled (text)
  "TEXT, \"TITLE[ | HOME]\", as (TITLE HOME), HOME being the note of a project or goal."
  (pcase-let ((`(,title ,home) (split-string text " | ")))
    (list title (and home (liana-part-note (liana-longer--find home))))))

(defun liana-longer--new-task (name text)
  "Create the task that TEXT describes as \"[LABEL: ]TITLE[ | PROJECT]\" and put it in the plan for the period NAME."
  (pcase-let* ((`(,label . ,text) (liana-longer--labelled name text)) (`(,title ,home) (liana-longer--titled text))
               (id (liana-add-heading (string-remove-suffix " :milestone:" title) "task")))
    (apply #'liana-longer--place id home (and (string-suffix-p " :milestone:" title) '("milestone")))
    (liana-longer-add name id label)))

(defun liana-longer--old-note (name text)
  "Put the note that TEXT describes as \"[LABEL: ]TITLE[ | PROJECT]\" in the plan for the period NAME."
  (pcase-let* ((`(,label . ,text) (liana-longer--labelled name text)) (`(,title ,home) (liana-longer--titled text))
               (id (liana-longer--find title)))
    (liana-longer--place id home)
    (liana-longer-add name id label)))

(defun liana-longer--labelled (name text)
  "TEXT as (LABEL . REST), LABEL being a part of the period NAME that it starts with, or nil."
  (pcase-let ((`(,label ,rest) (and (string-match "\\`\\([^:]+\\): +\\(.*\\)\\'" text) (list (match-string 1 text) (match-string 2 text)))))
    (if (and label (liana-period--find-part label (liana-period--parts name))) (cons label rest) (cons nil text))))

(defun liana-longer--new-project (name text)
  "Create the project or goal that TEXT describes as \"TITLE[ :goal:][ | GOAL]\", a fleeting note, and put it in the plan for the period NAME."
  (pcase-let* ((`(,title ,home) (liana-longer--titled text)) (id (liana-add-heading (string-remove-suffix " :goal:" title) "fleeting")))
    (liana-longer--place id home (if (string-suffix-p " :goal:" title) "goal" "project"))
    (liana-longer-add name id)))

(defun liana-longer--change (name change)
  (unless (string-match "\\`\\([-+=>*#]\\) +\\(.+\\)\\'" change) (user-error "Start with + - * # = or >"))
  (let ((text (match-string 2 change)) (kind (match-string 1 change)))
    (pcase kind
      ("+" (liana-longer--old-note name text))
      ("*" (liana-longer--new-task name text))
      ("#" (liana-longer--new-project name text))
      ("-" (liana-longer-drop name text))
      (">" (liana-longer-remark name text))
      ("=" (let ((theme (or (car (sort (seq-filter (lambda (theme) (string-prefix-p (concat theme " ") text t)) (mapcar #'cdr (liana-themes))) :key #'length :reverse t))
                            (user-error "No theme starts this line"))))
             (liana-longer-weigh name theme (substring text (1+ (length theme)))))))))

(defun liana-longer-change (name changes)
  "Make CHANGES, each a line, to the plan for the period NAME, and say how that went."
  (let ((made 0) problems)
    (dolist (change changes)
      (condition-case problem (progn (liana-longer--change name change) (cl-incf made))
        (error (push (format "Not done: %s (%s)" change (error-message-string problem)) problems))))
    (string-join (cons (format "%d of %d changes made." made (length changes)) (nreverse problems)) "\n")))

;;; Opening one

(defun liana-longer-visit (name)
  "Open the plan note of the period NAME."
  (pop-to-buffer-same-window (liana-buffer (liana-longer-create name)))
  (liana-longer-update name))

(defun liana-plan-week () "Open this week's plan, or next week's when it is due." (interactive) (liana-longer-visit (liana-period-to-plan 'week)))
(defun liana-plan-month () "Open the plan of the month." (interactive) (liana-longer-visit (liana-period-to-plan 'month)))
(defun liana-plan-year () "Open the plan of the year." (interactive) (liana-longer-visit (liana-period-to-plan 'year)))
(defun liana-plan-five-years () "Open the plan of the next five years." (interactive) (liana-longer-visit (liana-period-to-plan 'five-year)))

(defconst liana-longer-skills '((week . "week-plan") (month . "month-plan") (year . "year-plan") (five-year . "five-year-plan"))
  "The skill that each length of plan is made with.")

(defun liana-longer-open (name)
  "Make the plan for the period NAME with Claude beside its note, and return the note's buffer's name."
  (select-frame-set-input-focus (liana-agenda--frame))
  (liana-longer-visit name)
  (liana-skill-open (format "%s %s" (alist-get (liana-period-level name) liana-longer-skills) name) (buffer-name))
  (buffer-name))

(defun liana-longer-chat ()
  "Talk to Claude about the plan in this buffer, or the next one that is due."
  (interactive)
  (liana-longer-open (or (when-let* ((name (liana-period-of-file buffer-file-name))) (and (memq (liana-period-level name) liana-period-levels) name))
                         (car (liana-longer-due)) (liana-period-to-plan 'week))))

(defun liana-longer-show ()
  "Show the week's plan in the window I last worked in and return its buffer's name."
  (select-frame-set-input-focus (liana-agenda--frame))
  (liana-plan-week)
  (buffer-name))

(defun liana-longer-chat-week () "Talk to Claude about the week's plan." (interactive) (liana-longer-open (liana-period-to-plan 'week)))

(defun liana-plan-put (name label)
  "Add the note or task at point to the plan for the period NAME, assigned to LABEL if any."
  (interactive
   (let* ((plans (mapcar (lambda (level) (let ((name (liana-period-to-plan level))) (cons (liana-period-title name) name))) (reverse liana-period-levels)))
          (completion-ignore-case t)
          (name (cdr (assoc (completing-read "add to the plan for: " plans nil t) plans)))
          (label (completing-read "when (empty for any time): " (mapcar #'cdr (liana-period--parts name)) nil t)))
     (list name (unless (string-empty-p label) label))))
  (liana-longer-add name (if-let* ((marker (and (derived-mode-p 'org-agenda-mode) (org-get-at-bol 'org-hd-marker))))
                             (or (org-entry-get marker "ID") (user-error "A loose task is no note. Make it one first"))
                           (vulpea-note-id (liana-note-at-point)))
                    label)
  (message "Added to the plan for %s." (liana-period-title name)))

(defun liana-longer-setup ()
  (add-hook 'find-file-hook #'liana-longer--opened)
  (add-hook 'vulpea-db-updated-functions #'liana-longer-follow-soon))

(provide 'liana-longer)
;;; liana-longer.el ends here
