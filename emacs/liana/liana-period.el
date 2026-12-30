;;; liana-period.el --- Weeks, months and years, and what their plan notes say -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'calendar)
(require 'cal-iso)
(require 'parse-time)
(require 'liana-note)
(require 'liana-part)
(require 'liana-theme)
(require 'liana-goal)

(defconst liana-period-levels '(five-year year month week)
  "Lengths of a longer plan, longest first.")

;;; Names and dates

(defun liana-period--absolute (date) (org-time-string-to-absolute date))

(defun liana-period--date (absolute)
  (pcase-let ((`(,month ,day ,year) (calendar-gregorian-from-absolute absolute))) (format "%04d-%02d-%02d" year month day)))

(defun liana-period-level (name)
  "The level of the period NAME, `day' for a date, or nil."
  (pcase name
    ((rx bos (= 4 digit) "-W" (= 2 digit) eos) 'week)
    ((rx bos (= 4 digit) "-" (= 2 digit) eos) 'month)
    ((rx bos (= 4 digit) eos) 'year)
    ((rx bos (= 4 digit) "-" (= 4 digit) eos) 'five-year)
    ((rx bos (= 4 digit) "-" (= 2 digit) "-" (= 2 digit) eos) 'day)))

(defun liana-period-file (name) (expand-file-name (format "plans/%s.org" name) liana-directory))

(defun liana-period-of-file (file)
  "Name of the period or day whose plan note FILE is, or nil."
  (and file (equal "plans" (file-name-nondirectory (directory-file-name (file-name-directory file))))
       (liana-period-level (file-name-base file)) (file-name-base file)))

(defun liana-period-start (name)
  "The first day of the period NAME."
  (pcase (liana-period-level name)
    ('week (liana-period--date (calendar-iso-to-absolute (list (string-to-number (substring name 6)) 1 (string-to-number name)))))
    ('month (concat name "-01"))
    ((or 'year 'five-year) (concat (substring name 0 4) "-01-01"))
    ('day name)))

(defun liana-period-end (name)
  "The last day of the period NAME."
  (pcase (liana-period-level name)
    ('week (liana-period--date (+ 6 (liana-period--absolute (liana-period-start name)))))
    ('month (pcase-let ((`(,year ,month) (mapcar #'string-to-number (split-string name "-"))))
              (format "%s-%02d" name (calendar-last-day-of-month month year))))
    ('year (concat name "-12-31"))
    ('five-year (concat (substring name 5) "-12-31"))
    ('day name)))

(defun liana-period-plans (level)
  "Periods of LEVEL that have a plan note, latest first."
  (let ((directory (expand-file-name "plans/" liana-directory)))
    (and (file-directory-p directory)
         (seq-filter (lambda (name) (eq level (liana-period-level name)))
                     (nreverse (mapcar #'file-name-base (directory-files directory nil "\\`[0-9].*\\.org\\'")))))))

(defun liana-period-on (level date)
  "The period of LEVEL that has DATE in it."
  (pcase level
    ('week (pcase-let ((`(,week ,_ ,year) (calendar-iso-from-absolute (liana-period--absolute date)))) (format "%04d-W%02d" year week)))
    ('month (substring date 0 7))
    ('year (substring date 0 4))
    ('five-year (or (seq-find (lambda (name) (not (or (string< date (liana-period-start name)) (string< (liana-period-end name) date))))
                              (liana-period-plans 'five-year))
                    (let ((year (string-to-number date))) (format "%04d-%04d" year (+ 4 year)))))
    ('day date)))

(defun liana-period-after (name)
  "The period that follows NAME."
  (liana-period-on (liana-period-level name) (liana-period--date (1+ (liana-period--absolute (liana-period-end name))))))

(defun liana-period-sunday (name)
  "The Sunday before the period NAME, when its plan is due."
  (let ((before (1- (liana-period--absolute (liana-period-start name))))) (liana-period--date (- before (mod before 7)))))

(defun liana-period-to-plan (level &optional date)
  "The latest period of LEVEL whose plan is due by DATE, today by default."
  (let* ((date (or date (liana-day)))
         (now (if (eq level 'five-year) (liana-period-on level (liana-period-start (liana-period-to-plan 'year date))) (liana-period-on level date)))
         (next (liana-period-after now)))
    (if (or (eq level 'five-year) (string< date (liana-period-sunday next))) now next)))

(defun liana-period-above (name)
  "The next longer period that NAME belongs to, by its middle day."
  (let ((middle (/ (+ (liana-period--absolute (liana-period-start name)) (liana-period--absolute (liana-period-end name))) 2)))
    (when-let* ((level (cadr (memq (liana-period-level name) '(day week month year five-year)))))
      (liana-period-on level (liana-period--date middle)))))

(defun liana-period-title (name)
  "How the period NAME reads."
  (let ((today (liana-day)))
    (pcase (liana-period-level name)
      ('week (cond ((equal name (liana-period-on 'week today)) "this week")
                   ((equal name (liana-period-after (liana-period-on 'week today))) "next week")
                   (t (concat "the week of " (string-trim (format-time-string "%e %B" (org-time-string-to-time (liana-period-start name))))))))
      ('month (format-time-string (if (equal (substring name 0 4) (substring today 0 4)) "%B" "%B %Y") (org-time-string-to-time (liana-period-start name))))
      ('day (format-time-string "%A" (org-time-string-to-time name)))
      (_ (string-replace "-" " to " name)))))

;;; Parts of a period

(defun liana-period--parts (name)
  "The shorter periods in NAME that its plan assigns work to, as (NAME . LABEL)."
  (let* ((end (liana-period-end name)) (last (liana-period--absolute end))
         (level (cadr (memq (liana-period-level name) '(five-year year month week day))))
         (part (liana-period-on level (liana-period-start name))) parts)
    (while (<= (liana-period--absolute (liana-period-start part)) last)
      (push (cons part (liana-period-label part)) parts)
      (setq part (liana-period-after part)))
    (nreverse parts)))

(defun liana-period-label (name)
  "What an assignment to the period NAME starts with."
  (pcase (liana-period-level name)
    ('week (substring name 5))
    ('month (format-time-string "%B" (org-time-string-to-time (liana-period-start name))))
    ('day (format-time-string "%A" (org-time-string-to-time name)))
    (_ name)))

(defun liana-period--find-part (text parts)
  "The one of PARTS that TEXT means, in full or in short."
  (let* ((text (downcase (string-trim text)))
         (week (and (string-match "\\`w\\(?:eek\\)? *\\([0-9]+\\)\\'" text) (format "w%02d" (string-to-number (match-string 1 text))))))
    (car (seq-find (pcase-lambda (`(,name . ,label))
                     (let ((label (downcase label)))
                       (or (equal text (downcase name)) (equal (or week text) label)
                           (and (<= 3 (length text)) (string-match-p "\\`[a-z]+\\'" text) (string-prefix-p text label)))))
                   parts))))

(defconst liana-period--word "w\\(?:eek\\)? *[0-9]+\\_>\\|[0-9]\\{4\\}\\(?:-w?[0-9]\\{2\\}\\)*\\_>\\|[a-z]+")

(defun liana-period--when (text parts)
  "The PARTS that TEXT starts with, one, several or a range, or nil when it starts with anything else.
Other words may follow, but not after a shortened name."
  (with-temp-buffer
    (insert (downcase text))
    (goto-char (point-min))
    (looking-at "[ \t]*\\(?:on +\\|early +\\|late +\\)?")
    (goto-char (match-end 0))
    (let ((names (mapcar #'car parts)) (go t) found through short)
      (while (and go (looking-at liana-period--word))
        (let* ((word (match-string 0)) (end (match-end 0)) (part (liana-period--find-part word parts)))
          (if (null part) (setq go nil)
            (setq found (if through (append (reverse (seq-take-while (lambda (name) (not (string< part name))) (cdr (member (car found) names)))) found)
                          (cons part found))
                  short (or short (and (string-match-p "\\`[a-z]+\\'" word) (not (equal word (downcase (cdr (assoc part parts))))))))
            (goto-char end)
            (if (looking-at "[ \t]*\\(?:,\\|/\\|&\\|\\_<and\\_>\\|\\(-\\|–\\|\\_<to\\_>\\)\\)[ \t]*")
                (let ((next (match-end 0)) (range (match-beginning 1)))
                  (if (save-excursion (goto-char next) (and (looking-at liana-period--word) (liana-period--find-part (match-string 0) parts)))
                      (progn (goto-char next) (setq through range))
                    (setq go nil)))
              (setq go nil)))))
      (skip-chars-forward " \t")
      (unless (and short (not (eobp))) (nreverse found)))))

;;; Reading a plan note

(defconst liana-period-line
  "^[ \t]*[-+] \\(?:\\(\\(?:[0-9]:[0-9]\\|[^][:\n]\\)+\\): \\)?\\(?:\\([A-Z]\\{4,\\}\\) \\)?\\(\\[\\[id:\\([^]\n]+\\)\\]\\[\\(.*?\\)\\]\\]\\)\\( (moved to [0-9-]+)\\)?"
  "A line of a plan with a link: label, state, link, id, title and where the task has gone.")

(defun liana-period--number (text)
  "The first amount in TEXT as (NUMBER . PERCENT-P)."
  (cond ((string-match "\\([0-9]+\\):\\([0-9][0-9]\\)" text)
         (list (+ (string-to-number (match-string 1 text)) (/ (string-to-number (match-string 2 text)) 60.0))))
        ((string-match "\\([0-9]+\\(?:\\.[0-9]+\\)?\\) *\\(%\\)?" text)
         (cons (string-to-number (match-string 1 text)) (and (match-string 2 text) t)))))

(defun liana-period--theme-notes ()
  "Themes as (ID TAG . TITLE)."
  (mapcar (lambda (note) (cons (vulpea-note-id note) (cons (liana-theme--tag-of (vulpea-note-title note)) (vulpea-note-title note))))
          (liana-theme-notes)))

(defun liana-period--read-line (parts themes)
  "What the line at point says, as plists with :id, :when, :theme, :amount and :words."
  (let* ((line (buffer-substring-no-properties (pos-bol) (pos-eol)))
         (label (and (string-match "\\`[ \t]*[-+] \\(\\(?:[0-9]:[0-9]\\|[^][:\n]\\)+\\):\\(?: \\|\\'\\)" line) (match-string 1 line)))
         (after (and label (match-end 0)))
         (when (and label (liana-period--when label parts)))
         (rest (if when (substring line after) line)) (start 0) found)
    (while (string-match "\\[\\[id:\\([^]\n]+\\)\\]\\[\\(.*?\\)\\]\\]" rest start)
      (push (list :id (match-string 1 rest) :when when :beg (match-beginning 0) :end (match-end 0)) found)
      (setq start (match-end 0)))
    (cond (found
           (mapcar (lambda (entry)
                     (when-let* ((theme (cadr (assoc (plist-get entry :id) themes))))
                       (setq entry (append (list :theme theme) entry))
                       (unless when
                         (let ((after (string-trim (substring rest (plist-get entry :end)))))
                           (setq entry (append (list :amount (or (liana-period--number after)
                                                                 (liana-period--number (substring rest 0 (plist-get entry :beg))))
                                                     :words after)
                                               entry)))))
                     entry)
                   (nreverse found)))
          ((string-match-p "\\`[ \t]*[-+] " line)
           (let ((text (downcase (replace-regexp-in-string "\\`[ \t]*[-+] +" "" rest))))
             (when-let* ((theme (car (sort (seq-filter (lambda (theme) (string-match-p (concat "\\`" (regexp-quote (downcase (cddr theme))) "\\_>") text)) themes)
                                           :key (lambda (theme) (length (cddr theme))) :reverse t)))
                         (after (string-trim (substring text (length (cddr theme))) "[ \t:,]+")))
               (list (append (list :id (car theme) :theme (cadr theme) :when when)
                             (unless when (list :amount (liana-period--number after) :words after))))))))))

(defun liana-period-read (name)
  "What the plan note of the period NAME says, line by line, or nil without one."
  (let ((file (liana-period-file name)))
    (when (file-exists-p file)
      (let ((parts (liana-period--parts name)) (themes (liana-period--theme-notes)) entries)
        (with-temp-buffer
          (if-let* ((buffer (find-buffer-visiting file)) (_ (buffer-modified-p buffer)))
              (insert (with-current-buffer buffer (save-restriction (widen) (buffer-substring-no-properties (point-min) (point-max)))))
            (insert-file-contents file))
          (goto-char (point-min))
          (while (re-search-forward "^[ \t]*[-+] " nil t)
            (setq entries (append (nreverse (liana-period--read-line parts themes)) entries))
            (forward-line 1)))
        (nreverse entries)))))

(defun liana-period-plan-on (&optional date)
  "The shortest period longer than a day that has a plan note and DATE in it, a week or a month."
  (let ((week (liana-period-on 'week (or date (liana-day)))) (month (liana-period-on 'month (or date (liana-day)))))
    (seq-find (lambda (name) (file-exists-p (liana-period-file name))) (list week month))))

(defun liana-period-weights (entries)
  "Shares of my time that ENTRIES of a plan want for themes, as (TAG . FRACTION).
Percentages are of all my time, other numbers of the time for themes that have one."
  (let* ((amounts (seq-filter (lambda (entry) (car (plist-get entry :amount))) entries))
         (percent (seq-some (lambda (entry) (cdr (plist-get entry :amount))) amounts))
         (total (if percent 100.0 (float (apply #'+ (mapcar (lambda (entry) (car (plist-get entry :amount))) amounts))))))
    (and (> total 0)
         (mapcar (lambda (entry) (cons (plist-get entry :theme) (/ (car (plist-get entry :amount)) total))) amounts))))

(defun liana-period-shares (entries work start end)
  "Each weighted theme of ENTRIES as (TAG WANTED HAD MINUTES), HAD being its share of WORK from START to END.
HAD is nil before an hour is recorded."
  (when-let* ((weights (liana-period-weights entries)))
    (let* ((work (seq-filter (lambda (entry) (not (or (string< (plist-get entry :day) start) (string< end (plist-get entry :day))))) work))
           (totals (liana-theme-totals work))
           (percent (seq-some (lambda (entry) (cdr (plist-get entry :amount))) entries))
           (all (apply #'+ (mapcar #'cdr (if percent totals (seq-filter (lambda (total) (assoc (car total) weights)) totals))))))
      (mapcar (lambda (weight)
                (let ((minutes (alist-get (car weight) totals 0 nil #'equal)))
                  (list (car weight) (cdr weight) (and (>= all 60) (/ minutes (float all))) minutes)))
              weights))))

;;; What a plan covers

(defun liana-period-matcher (entries)
  "A function giving the ENTRIES of a plan that an agenda item belongs to."
  (let ((goals (mapcar (lambda (note) (cons (vulpea-note-id note) note)) (seq-filter #'liana-part-goal-p (liana-part--projects))))
        (known (make-hash-table :test #'equal)))
    (dolist (entry entries)
      (dolist (id (if-let* ((goal (cdr (assoc (plist-get entry :id) goals)))) (liana-goal--ids goal (liana-goal--linked goal))
                    (list (plist-get entry :id))))
        (push entry (gethash id known))))
    (lambda (item)
      (delete-dups
       (append (seq-mapcat (lambda (id) (copy-sequence (gethash id known)))
                           (delq nil (append (list (plist-get item :id) (plist-get (plist-get item :project) :id)) (plist-get item :above) nil)))
               (seq-filter (lambda (entry) (and (plist-get entry :when) (plist-get entry :theme) (equal (plist-get entry :theme) (plist-get item :theme))))
                           entries))))))

(defun liana-period-context (work &optional date)
  "What the plan for DATE, today by default, says about tasks, given WORK, or nil without a plan.
A plist with the :name of the period, its :entries, a :matcher for items and the theme :shares so far."
  (when-let* ((date (or date (liana-day))) (name (liana-period-plan-on date)) (entries (liana-period-read name)))
    (list :name name :entries entries :matcher (liana-period-matcher entries)
          :now (if (eq 'month (liana-period-level name)) (liana-period-on 'week date) date)
          :shares (liana-period-shares entries work (liana-period-start name) date))))

(defun liana-period-place (item context)
  "How the plan of CONTEXT has ITEM: `now', `pool', `later' for another day only, or nil."
  (when-let* ((found (funcall (plist-get context :matcher) item)))
    (cond ((seq-some (lambda (entry) (member (plist-get context :now) (plist-get entry :when))) found) 'now)
          ((seq-some (lambda (entry) (null (plist-get entry :when))) found) 'pool)
          (t 'later))))

(defun liana-period-keep (items)
  "ITEMS that are for today or in the plan for this week."
  (liana-part-remembering
    (if-let* ((context (liana-period-context nil)))
        (let ((end (liana-period-end (liana-period-on 'week (liana-day)))))
          (seq-filter (lambda (item)
                        (let ((day (plist-get item :scheduled)))
                          (or (equal "today" (plist-get item :kind))
                              (and (or (string-empty-p day) (not (string< end day)))
                                   (or (not (string-empty-p day)) (liana-period-place item context))))))
                      items))
      items)))

(provide 'liana-period)
;;; liana-period.el ends here
