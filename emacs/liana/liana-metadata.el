;;; liana-metadata.el --- One prompt for the project, theme and tags of a note -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-part)
(require 'liana-theme)

(declare-function vulpea-buffer-tags-get "vulpea-buffer")
(declare-function vulpea-buffer-tags-set "vulpea-buffer")
(declare-function meow-insert "meow-command")

(defconst liana-metadata-special
  '(("a project" . "project") ("a goal" . "goal") ("a milestone" . "milestone")
    ("finished" . "finished") ("for someday" . "someday"))
  "Tags that mean something to Liana, as (CHOICE . TAG).")

;;; The note at point

(defun liana-metadata--start ()
  "Go to the start of the note or heading at point."
  (if (org-before-first-heading-p) (goto-char (point-min)) (org-back-to-heading t)))

(defun liana-metadata--text ()
  "Where the text of the note starting at point begins and ends."
  (let ((next (save-excursion (outline-next-heading) (point))))
    (save-excursion
      (when (org-at-heading-p) (org-end-of-meta-data))
      (while (and (< (point) next) (looking-at "[ \t]*:[[:alpha:]_]+:[ \t]*$\\|#\\+[[:alpha:]_]+:"))
        (unless (looking-at-p "#") (re-search-forward "^[ \t]*:END:[ \t]*$" next t))
        (forward-line 1))
      (cons (min next (point)) next))))

(defun liana-metadata-tags ()
  "Tags that the note at point has itself."
  (save-excursion
    (liana-metadata--start)
    (if (org-at-heading-p) (mapcar #'substring-no-properties (org-get-tags nil t)) (vulpea-buffer-tags-get))))

(defun liana-metadata--toggle-tag (tag)
  (let* ((here (liana-metadata-tags)) (tags (if (member tag here) (remove tag here) (append here (list tag)))))
    (save-excursion
      (liana-metadata--start)
      (if (org-at-heading-p) (org-set-tags tags) (apply #'vulpea-buffer-tags-set tags)))))

;;; Its project

(defconst liana-metadata--links "^:LINKS:\n\\(\\(?:\\[\\[.*\\]\\]\n\\)*\\):END:\n")

(defun liana-metadata--links ()
  "Lines of the LINKS drawer of the note starting at point."
  (save-excursion
    (when (re-search-forward liana-metadata--links (save-excursion (outline-next-heading) (point)) t)
      (split-string (match-string-no-properties 1) "\n" t))))

(defun liana-metadata--put-links (links)
  (save-excursion
    (let ((drawer (if links (concat ":LINKS:\n" (string-join links "\n") "\n:END:\n") "")))
      (if (re-search-forward liana-metadata--links (save-excursion (outline-next-heading) (point)) t) (replace-match drawer t t)
        (goto-char (car (liana-metadata--text)))
        (unless (bolp) (insert "\n"))
        (insert drawer)))))

(defun liana-metadata--link-to-p (link project)
  (string-search (concat "[[partof:" (vulpea-note-id project) "]") link))

(defun liana-metadata-put-project (project)
  "Make the note at point part of PROJECT, a note, in place of another, or no longer if it is."
  (save-excursion
    (liana-metadata--start)
    (let* ((links (liana-metadata--links)) (projects (seq-remove #'liana-part-goal-p (liana-part--projects)))
           (others (seq-remove (lambda (link) (seq-some (lambda (each) (liana-metadata--link-to-p link each)) (cons project projects)))
                               links)))
      (when (equal (vulpea-note-id project) (org-entry-get (point) "ID")) (user-error "A project is not part of itself"))
      (liana-metadata--put-links
       (if (seq-some (lambda (link) (liana-metadata--link-to-p link project)) links) others
         (append others (list (liana-link-string "partof" project))))))))

(defun liana-metadata--goal-link-p (link goal)
  (string-match-p (format "\\[\\[[a-z]+:%s\\]" (regexp-quote (vulpea-note-id goal))) link))

(defun liana-metadata-put-goal (goal)
  "Link the note at point with GOAL, a note it serves, or no longer if it is."
  (save-excursion
    (liana-metadata--start)
    (when (equal (vulpea-note-id goal) (org-entry-get (point) "ID")) (user-error "A goal does not serve itself"))
    (let* ((links (liana-metadata--links))
           (others (seq-remove (lambda (link) (liana-metadata--goal-link-p link goal)) links)))
      (liana-metadata--put-links
       (if (length= others (length links)) (append links (list (liana-link-string "id" goal))) others)))))

(defun liana-metadata-serves-p (note)
  "Whether the note at point is linked as part of the project, or as serving the goal, NOTE."
  (save-excursion
    (liana-metadata--start)
    (seq-some (lambda (link) (if (liana-part-goal-p note) (liana-metadata--goal-link-p link note) (liana-metadata--link-to-p link note)))
              (liana-metadata--links))))

;;; The prompt

(cl-defstruct (liana-metadata-choice (:conc-name liana-metadata--choice-)) name group note set function argument)

(defun liana-metadata--choices ()
  "What the note at point can be given, by group."
  (let* ((tags (liana-metadata-tags))
         (links (save-excursion (liana-metadata--start) (liana-metadata--links)))
         (themes (liana-themes))
         (projects (liana-part--projects))
         (goals (seq-filter #'liana-part-goal-p projects))
         (known (append (mapcar #'cdr liana-metadata-special) (mapcar #'car themes) liana-tagged-classes)))
    (cl-flet ((tag (group name tag)
                (make-liana-metadata-choice :name name :group group :note (format ":%s:" tag) :set (and (member tag tags) t)
                                            :function #'liana-metadata--toggle-tag :argument tag))
              (link (group note linked-p function)
                (let ((set (and (seq-some (lambda (link) (funcall linked-p link note)) links) t)))
                  (and (or set (not (liana-part-finished-p note)))
                       (make-liana-metadata-choice :name (vulpea-note-title note) :group group :note (liana-class-of note)
                                                   :set set :function function :argument note)))))
      (liana-metadata--distinct
       (append (mapcar (lambda (special) (tag "This note is" (car special) (cdr special))) liana-metadata-special)
               (delq nil (mapcar (lambda (project) (link "Project" project #'liana-metadata--link-to-p #'liana-metadata-put-project))
                                 (seq-difference projects goals)))
               (delq nil (mapcar (lambda (goal) (link "Goal" goal #'liana-metadata--goal-link-p #'liana-metadata-put-goal)) goals))
               (mapcar (lambda (theme) (tag "Theme" (cdr theme) (car theme))) themes)
               (mapcar (lambda (tag) (tag "Tag" tag tag)) (seq-difference tags known)))))))

(defun liana-metadata--distinct (choices)
  "CHOICES with their group in the names that an earlier one has too."
  (let (names)
    (dolist (choice choices choices)
      (let ((name (liana-metadata--choice-name choice)))
        (when (member name names)
          (setf (liana-metadata--choice-name choice)
                (format "%s (%s)" name (downcase (liana-metadata--choice-group choice)))))
        (push name names)))))

(defun liana-metadata--find (name choices)
  (seq-find (lambda (choice) (equal name (liana-metadata--choice-name choice))) choices))

(defun liana-metadata--affixate (names choices)
  "NAMES of CHOICES with a mark on what the note has, and aligned annotations."
  (let ((width (apply #'max 0 (mapcar (lambda (choice) (string-width (liana-metadata--choice-name choice))) choices))))
    (mapcar (lambda (name)
              (let ((choice (liana-metadata--find name choices)))
                (list name
                      (if (liana-metadata--choice-set choice) (propertize "✓ " 'face 'success) "  ")
                      (concat (make-string (+ 4 (- width (string-width name))) ?\s)
                              (propertize (or (liana-metadata--choice-note choice) "") 'face 'completions-annotations)))))
            names)))

(defun liana-metadata--table (choices)
  (let ((names (mapcar #'liana-metadata--choice-name choices)))
    (lambda (string predicate action)
      (if (eq action 'metadata)
          `(metadata (category . liana-metadata)
                     (display-sort-function . identity)
                     (cycle-sort-function . identity)
                     (group-function . ,(lambda (name transform)
                                          (if transform name (liana-metadata--choice-group (liana-metadata--find name choices)))))
                     (affixation-function . ,(lambda (names) (liana-metadata--affixate names choices))))
        (complete-with-action action names string predicate)))))

(defun liana-metadata--new-tag (name)
  "Add NAME, which was not offered, as a tag if I say so."
  (let ((tag (replace-regexp-in-string "[^[:alnum:]_@]+" "_" (string-trim name "[ \t:#]+" "[ \t:]+"))))
    (when (string-empty-p tag) (user-error "Nothing chosen"))
    (unless (y-or-n-p (format "No project, theme or tag \"%s\".  Add the new tag :%s:? " name tag)) (user-error "Nothing changed"))
    (liana-metadata--toggle-tag tag)))

(defun liana-metadata (name)
  "Give the note at point the project, theme or tag NAME, or take it away, and go on writing its text."
  (interactive (list (let ((completion-ignore-case t))
                       (completing-read "Project, theme or tag: " (liana-metadata--table (liana-metadata--choices))))))
  (if-let* ((choice (liana-metadata--find name (liana-metadata--choices))))
      (funcall (liana-metadata--choice-function choice) (liana-metadata--choice-argument choice))
    (liana-metadata--new-tag name))
  (liana-metadata-go-to-text))

(defun liana-metadata-go-to-text ()
  "Go to where the text of the note at point is written, unless point is in it already."
  (pcase-let ((`(,start . ,end) (save-excursion (liana-metadata--start) (liana-metadata--text))))
    (unless (and (<= start (point)) (< start end) (< (point) end))
      (goto-char end)
      (skip-chars-backward " \t\n" start)
      (when (= start (point))
        (unless (bolp) (insert "\n"))
        (unless (or (eobp) (looking-at-p "\n")) (save-excursion (insert "\n")))))
    (when (bound-and-true-p meow-mode) (meow-insert))))

(defun liana-metadata-or-org-tags (&optional argument)
  "Set the metadata of a note of mine, and the tags of any other heading as Org does."
  (interactive "P")
  (if (liana-note-file-p (buffer-file-name (buffer-base-buffer))) (call-interactively #'liana-metadata)
    (org-set-tags-command argument)))

(defun liana-metadata-setup ()
  (define-key org-mode-map [remap org-set-tags-command] #'liana-metadata-or-org-tags))

(provide 'liana-metadata)
;;; liana-metadata.el ends here
