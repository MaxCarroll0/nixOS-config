;;; liana-explore.el --- Find notes by word, meaning and link -*- lexical-binding: t; -*-

(require 'liana-note)

(declare-function consult-vulpea-grep "consult-vulpea")
(declare-function org-semantic-search "org-semantic")
(declare-function org-semantic-hits "org-semantic")
(declare-function org-semantic-hit-file "org-semantic")
(declare-function org-semantic-hit-line "org-semantic")
(declare-function org-semantic-index "org-semantic")
(declare-function vulpea-graph "vulpea-graph")

(defcustom liana-explore-limit 20
  "Most notes one search returns."
  :type 'natnum :group 'liana)

(defun liana--notes-at (places)
  "Notes containing PLACES, a list of (FILE . LINE), without repeats."
  (let ((by-file (seq-group-by #'car places))
        found)
    (dolist (group by-file)
      (when-let* ((file (car group))
                  (notes (vulpea-db-query-by-file-paths (list file))))
        (with-temp-buffer
          (insert-file-contents file)
          (dolist (place (cdr group))
            (goto-char (point-min))
            (forward-line (1- (cdr place)))
            (let ((pos (point)) best)
              (dolist (note notes)
                (when (and (<= (vulpea-note-pos note) pos)
                           (or (null best)
                               (> (vulpea-note-pos note) (vulpea-note-pos best))))
                  (setq best note)))
              (when best (push (cons place best) found)))))))
    (seq-uniq (delq nil (mapcar (lambda (place) (cdr (assoc place found))) places))
              (lambda (a b) (equal (vulpea-note-id a) (vulpea-note-id b))))))

(defun liana--keep (notes all)
  (seq-take (if all notes (seq-filter #'liana-visible-p notes)) liana-explore-limit))

(defun liana-explore-words (query &optional all)
  "Notes containing QUERY exactly."
  (let ((default-directory liana-directory) places)
    (with-temp-buffer
      (call-process "rg" nil t nil "--no-config" "--no-heading" "--with-filename"
                    "--line-number" "--null" "--smart-case" "--fixed-strings"
                    "--sort" "path" "--glob" "*.org" "--regexp" query ".")
      (goto-char (point-min))
      (while (re-search-forward "^\\([^\0\n]+\\)\0\\([0-9]+\\):" nil t)
        (push (cons (expand-file-name (match-string 1)) (string-to-number (match-string 2)))
              places)))
    (liana--keep (liana--notes-at (nreverse places)) all)))

(defun liana-explore--indexed-p ()
  "Whether search by meaning has been set up on this machine."
  (file-directory-p (expand-file-name ".org-semantic/semantic" liana-directory)))

(defun liana-explore--standing-out (hits apart own)
  "HITS that stand out from the rest by APART deviations, not counting those in the file OWN.
OWN matches its own words so well that beside it nothing else would seem close."
  (let* ((path (lambda (hit) (expand-file-name (org-semantic-hit-file hit) liana-directory)))
         (score (lambda (hit) (or (plist-get hit :z) 0)))
         (others (seq-remove (lambda (hit) (equal own (funcall path hit))) hits))
         (whole (< (length (seq-uniq (mapcar path hits))) (* 2 liana-explore-limit)))
         (scores (mapcar score others))
         (mean 0) (spread 1))
    (when (and own whole (cdr scores))
      (setq mean (/ (apply #'+ scores) (float (length scores)))
            spread (sqrt (/ (apply #'+ (mapcar (lambda (z) (expt (- z mean) 2)) scores)) (length scores)))))
    (seq-filter (lambda (hit) (>= (- (funcall score hit) mean) (* apart spread))) others)))

(defun liana-explore-meaning (query &optional all apart own)
  "Notes whose text means something close to QUERY.
With APART, only those that stand out from the rest by that many deviations,
leaving out the file OWN."
  (require 'org-semantic)
  (unless (liana-explore--indexed-p)
    (liana-explore-index)
    (user-error "Liana: setting up search by meaning, try again in a minute"))
  (liana--keep
   (liana--notes-at
    (mapcar (lambda (hit)
              (cons (expand-file-name (org-semantic-hit-file hit) liana-directory)
                    (max 1 (or (org-semantic-hit-line hit) 1))))
            (let ((hits (org-semantic-hits
                         (org-semantic-search query :vault liana-directory
                                              :k (* 2 liana-explore-limit)))))
              (if apart (liana-explore--standing-out hits apart own) hits))))
   all))

(defun liana-explore-index ()
  "Build the index `liana-explore-meaning' reads, fetching its model once."
  (interactive)
  (require 'org-semantic)
  (org-semantic-index
   :vault liana-directory
   :success (lambda (_) (message "Liana: search by meaning is ready"))
   :failure (lambda (err) (message "Liana: search by meaning is not ready: %s"
                                   (plist-get err :message)))))

(defun liana-explore-setup ()
  "Index the notes the first time, once Emacs is idle."
  (when (and (executable-find "org-semantic")
             (not (liana-explore--indexed-p)))
    (run-with-idle-timer 30 nil #'liana-explore-index)))

(defun liana-explore-links (id &optional all)
  "Notes that ID links to or that link to it."
  (let ((ids (delete-dups
              (append (mapcar (lambda (l) (plist-get l :dest)) (vulpea-db-query-links-from id))
                      (mapcar (lambda (l) (plist-get l :source)) (vulpea-db-query-links-to id))))))
    (liana--keep (delq nil (mapcar #'vulpea-db-get-by-id (delete id ids))) all)))

(defconst liana-explore-apart 0.4
  "How far a note must stand out to count as close in meaning.")

(defun liana-explore--near (query &optional own)
  "Up to five notes close in meaning to QUERY outside the file OWN, or none before the search is set up."
  (and (liana-explore--indexed-p)
       (seq-take (seq-remove (lambda (note) (equal "tag" (liana-class-of note)))
                             (ignore-errors (liana-explore-meaning query nil liana-explore-apart own)))
                 5)))

(defun liana-explore--mine-p (note)
  "Whether NOTE is one of my own ideas, not a day, plan, tag or list of tasks."
  (and (liana-visible-p note) (vulpea-note-id note)
       (not (member (liana-class-of note) '("tag" "task" "scratch")))
       (not (vulpea-note-todo note))
       (not (seq-intersection '("daily" "tasks" "plan") (vulpea-note-tags note)))))

(defun liana-explore--last-seen (note visits)
  "When NOTE was last opened, or created, according to VISITS."
  (max (or (cdr (gethash (vulpea-note-id note) visits)) 0)
       (if-let* ((created (cdr (assoc "CREATED" (vulpea-note-properties note)))))
           (float-time (org-time-string-to-time created))
         0)))

(defun liana-explore--close-to (queries)
  "Notes close in meaning to one of QUERIES, as (ID . QUERY), closest first."
  (seq-uniq (mapcan (lambda (query)
                      (mapcar (lambda (note) (cons (vulpea-note-id note) query))
                              (liana-explore--near query)))
                    (seq-take queries 6))
            (lambda (a b) (equal (car a) (car b)))))

(defun liana-explore-forgotten (queries &optional busy days)
  "Notes not opened for DAYS (21), as (NOTE . REASON): long unseen, little read or close to QUERIES.
Leave out the files in BUSY."
  (let ((visits (liana-visit-counts))
        (close (liana-explore--close-to queries))
        (now (float-time))
        found)
    (dolist (note (seq-remove (lambda (note) (member (vulpea-note-path note) busy))
                              (vulpea-db-query #'liana-explore--mine-p)))
      (let* ((seen (liana-explore--last-seen note visits))
             (count (or (car (gethash (vulpea-note-id note) visits)) 0))
             (age (/ (- now seen) 86400))
             (near (assoc (vulpea-note-id note) close)))
        (when (> age (or days 21))
          (push (list (+ (/ (min age 365) 365) (/ 1.0 (1+ count)) (if near 1.5 0))
                      note
                      (concat (if (zerop seen) "never opened"
                                (format-time-string (if (zerop count) "never reopened since %-d %b %Y"
                                                      "last opened %-d %b %Y")
                                                    seen))
                              (if near (format ", close to \"%s\"" (cdr near)) "")))
                found))))
    (mapcar (lambda (entry) (cons (nth 1 entry) (nth 2 entry)))
            (sort found :key #'car :reverse t))))

(defun liana-explore-around (note &optional about)
  "Notes and tasks related to NOTE as (NOTE . REASON), linked ones first.
Those close in meaning are close to ABOUT, NOTE's title by default."
  (let* ((id (vulpea-note-id note))
         (linked (liana-explore-links id))
         (found (mapcar (lambda (other) (cons other "linked")) linked)))
    (cl-flet ((add (others reason)
                (dolist (other others)
                  (let ((known (seq-find (lambda (entry) (equal (vulpea-note-id other)
                                                                (vulpea-note-id (car entry))))
                                         found)))
                    (cond ((equal id (vulpea-note-id other)))
                          ((null known) (setq found (append found (list (cons other reason)))))
                          ((not (string-search reason (cdr known)))
                           (setcdr known (concat (cdr known) ", " reason))))))))
      (add (liana-explore--near (or about (vulpea-note-title note)) (vulpea-note-path note)) "close in meaning")
      (dolist (other (seq-take linked 8))
        (add (liana-explore-links (vulpea-note-id other)) (format "through \"%s\"" (vulpea-note-title other)))))
    (seq-remove (lambda (entry) (equal (vulpea-note-path note) (vulpea-note-path (car entry)))) found)))

(defun liana-explore-wider (note known &optional about)
  "My other notes, closest in meaning to ABOUT or NOTE's title first, without those in KNOWN, as (NOTE . \"\")."
  (let ((ids (cons (vulpea-note-id note) (mapcar (lambda (entry) (vulpea-note-id (car entry))) known))))
    (mapcar (lambda (other) (cons other ""))
            (seq-remove (lambda (other) (member (vulpea-note-id other) ids))
                        (seq-uniq (append (and (liana-explore--indexed-p)
                                               (seq-filter #'liana-explore--mine-p
                                                           (ignore-errors (liana-explore-meaning (or about (vulpea-note-title note))))))
                                          (vulpea-db-query #'liana-explore--mine-p))
                                  (lambda (a b) (equal (vulpea-note-id a) (vulpea-note-id b))))))))

(defun liana-explore-current ()
  "The note I last had open."
  (seq-some (lambda (buffer)
              (with-current-buffer buffer
                (when (and (derived-mode-p 'org-mode) (liana-note-file-p))
                  (let ((note (vulpea-db-get-by-id (or (org-entry-get-with-inheritance "ID") ""))))
                    (and note (not (member "plan" (vulpea-note-tags note))) note)))))
            (buffer-list)))

(defun liana-explore-task (note)
  "The title of the task I am on inside NOTE, if any."
  (when-let* ((buffer (get-file-buffer (vulpea-note-path note))))
    (with-current-buffer buffer
      (unless (org-before-first-heading-p)
        (save-excursion
          (org-back-to-heading t)
          (and (org-get-todo-state) (org-link-display-format (org-get-heading t t t t))))))))

(defun liana-explore-excerpt (note &optional length)
  "The start of NOTE's text, up to LENGTH characters (300)."
  (with-temp-buffer
    (insert-file-contents (vulpea-note-path note))
    (delay-mode-hooks (org-mode))
    (goto-char (min (max 1 (vulpea-note-pos note)) (point-max)))
    (if (org-at-heading-p) (org-end-of-meta-data t)
      (while (and (not (eobp)) (looking-at-p ":\\|#\\+\\|[ \t]*$")) (forward-line 1)))
    (let ((text (string-trim (replace-regexp-in-string
                              "[ \n]+" " " (org-link-display-format
                                            (buffer-substring-no-properties
                                             (point) (min (point-max) (+ (point) (* 2 (or length 300))))))))))
      (truncate-string-to-width text (or length 300) nil nil "..."))))

(defun liana--visit-one-of (notes prompt)
  (unless notes (user-error "Liana: no notes found"))
  (let ((completion-ignore-case t))
    (liana-visit (vulpea-note-id (vulpea-select-from prompt notes :require-match t)))))

(defun liana-search-words ()
  "Search the text of every note as I type."
  (interactive)
  (require 'consult-vulpea)
  (consult-vulpea-grep))

(defun liana-search-meaning (query)
  "Go to one of the notes closest in meaning to QUERY."
  (interactive
   (list (let ((line (and (derived-mode-p 'org-mode)
                          (not (org-before-first-heading-p))
                          (org-get-heading t t t t))))
           (read-string "about: " nil nil line))))
  (liana--visit-one-of (liana-explore-meaning query) "close in meaning"))

(defun liana-explore ()
  "Open a note beside the notes that link to it."
  (interactive)
  (liana-visit (vulpea-note-id (liana-read-note "explore")))
  (save-selected-window (liana-backlinks)))

(defun liana-graph ()
  "Open the graph of notes in the browser."
  (interactive)
  (require 'vulpea-graph)
  (vulpea-graph))

(provide 'liana-explore)
;;; liana-explore.el ends here
