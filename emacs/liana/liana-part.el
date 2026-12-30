;;; liana-part.el --- What a note is part of, by its links -*- lexical-binding: t; -*-

(require 'seq)
(require 'org)
(require 'liana-note)

(declare-function vulpea-db-get-by-id "vulpea-db-query")
(declare-function vulpea-db-query-by-tags-some "vulpea-db-query")
(declare-function vulpea-db-query-by-property "vulpea-db-query")
(declare-function vulpea-db-query-links-to "vulpea-db-query")
(declare-function liana--embedded-p "liana-capture")

(defconst liana-part-regexp "\\[\\[partof:\\([^]:]+\\)\\]")

;;; Writing the link

(defun liana-part-of ()
  "ID of the note that the entry at point says it is part of."
  (save-excursion
    (unless (org-before-first-heading-p) (org-back-to-heading t))
    (let ((end (save-excursion (outline-next-heading) (point))))
      (when (re-search-forward liana-part-regexp end t) (match-string-no-properties 1)))))

(defun liana-part-link (id title)
  "Link the entry at point to the note with ID and TITLE as a part of it."
  (save-excursion
    (org-back-to-heading t)
    (org-end-of-meta-data)
    (unless (bolp) (insert "\n"))
    (insert (format ":LINKS:\n[[partof:%s][%s]]\n:END:\n" id
                    (replace-regexp-in-string "[][\n]" "" (org-link-display-format title))))))

(defun liana-part--written-in ()
  "The note that the entry at point is being written in, as (ID . TITLE)."
  (org-with-wide-buffer
   (let (found)
     (while (and (not found) (org-up-heading-safe))
       (when-let* ((id (org-id-get))) (setq found (cons id (org-get-heading t t t t)))))
     (or found
         (when-let* ((_ (liana-lasting-note-p)) (id (org-entry-get (point-min) "ID")))
           (cons id (or (cadar (org-collect-keywords '("TITLE"))) "")))))))

(defun liana-part-link-embedded ()
  "Link each embedded note in this buffer that has no such link yet to the note it was written in."
  (when (and (derived-mode-p 'org-mode) (liana-note-file-p))
    (org-with-wide-buffer
     (goto-char (point-max))
     (while (re-search-backward org-outline-regexp-bol nil t)
       (when-let* ((_ (org-id-get))
                   (_ (liana--embedded-p))
                   (_ (not (liana-part-of)))
                   (whole (liana-part--written-in)))
         (liana-part-link (car whole) (cdr whole)))))))

;;; Following it

(defvar liana-part--memo nil
  "What was looked up while one agenda is built, or nil to look everything up again.")

(defmacro liana-part-remembering (&rest body)
  "Run BODY, looking each note and link up once."
  (declare (indent 0))
  `(let ((liana-part--memo (or liana-part--memo (make-hash-table :test #'equal)))) ,@body))

(defmacro liana-part--once (key &rest body)
  (declare (indent 1))
  `(let ((key ,key))
     (if (null liana-part--memo) (progn ,@body)
       (let ((old (gethash key liana-part--memo 'none)))
         (if (eq old 'none) (puthash key (progn ,@body) liana-part--memo) old)))))

(defun liana-part-note (id)
  (liana-part--once (list 'note id) (vulpea-db-get-by-id id)))

(defun liana-part-go (id)
  "Move to the note with ID as it is in Emacs now, and return whether it is there."
  (when-let* ((note (liana-part-note id))
              (_ (file-exists-p (vulpea-note-path note))))
    (set-buffer (liana-buffer (vulpea-note-path note)))
    (widen)
    (when-let* ((place (org-find-property "ID" id))) (goto-char place) t)))

(defun liana-part--up (id)
  "ID of the note that the note with ID is part of."
  (liana-part--once (list 'up id)
    (save-current-buffer (save-excursion (org-with-wide-buffer (and (liana-part-go id) (liana-part-of)))))))

(defun liana-part-above ()
  "The notes that the entry at point is part of, nearest first."
  (let ((id (and (org-id-get) (liana-part-of))) (seen (list (org-id-get))) found)
    (while (and id (not (member id seen)))
      (push id seen)
      (when-let* ((note (liana-part-note id))) (push note found))
      (setq id (liana-part--up id)))
    (nreverse found)))

(defun liana-part-ids (id)
  "IDs of the parts of the note with ID."
  (and id (liana-part--once (list 'parts id)
            (delete-dups (mapcar (lambda (link) (plist-get link :source))
                                 (seq-filter (lambda (link) (equal "partof" (plist-get link :type)))
                                             (vulpea-db-query-links-to id)))))))

(defun liana-part-count (id)
  "How many tasks are part of the note with ID, in turn too, as (OPEN . ALL)."
  (let ((open 0) (all 0) (seen (list id)) (left (liana-part-ids id)))
    (while left
      (let ((part (pop left)))
        (unless (member part seen)
          (push part seen)
          (setq left (append left (liana-part-ids part)))
          (pcase (liana-part--state part)
            ('open (setq open (1+ open) all (1+ all)))
            ('done (setq all (1+ all)))))))
    (cons open all)))

(defun liana-part--state (id)
  (liana-part--once (list 'state id)
    (save-current-buffer
      (save-excursion
        (org-with-wide-buffer
         (and (liana-part-go id) (not (org-before-first-heading-p)) (org-get-todo-state)
              (if (org-entry-is-done-p) 'done 'open)))))))

;;; Projects

(defun liana-part-tagged-p (note tag)
  "Whether NOTE has TAG itself, not from what it is written in."
  (and (member tag (vulpea-note-tags note))
       (or (zerop (vulpea-note-level note))
           (liana-part--once (list 'tagged tag (vulpea-note-id note))
             (save-current-buffer
               (save-excursion
                 (org-with-wide-buffer
                  (and (liana-part-go (vulpea-note-id note)) (member tag (org-get-tags nil t)) t))))))))

(defun liana-part-goal-p (note) (liana-part-tagged-p note "goal"))

(defun liana-part-finished-p (note)
  "Whether NOTE, a project or goal, is one I have finished."
  (or (liana-part-tagged-p note "finished")
      (member (vulpea-note-todo note) '("DONE" "CANCELLED"))))

(defun liana-part--project-p (note)
  "Whether NOTE is a project: an index, or tagged as a project or a goal."
  (or (equal "index" (liana-class-of note)) (liana-part-tagged-p note "project") (liana-part-goal-p note)))

(defun liana-part--projects ()
  "Project notes, those tagged so before other indexes, and goals last."
  (liana-part--once 'projects
    (let ((notes (seq-filter #'liana-part--project-p
                             (seq-uniq (append (vulpea-db-query-by-tags-some '("project" "goal"))
                                               (vulpea-db-query-by-property "CLASS" "index"))
                                       (lambda (a b) (equal (vulpea-note-id a) (vulpea-note-id b)))))))
      (append (seq-remove #'liana-part-goal-p notes) (seq-filter #'liana-part-goal-p notes)))))

(defun liana-part--linked-projects (id)
  "The projects that the note with ID links to, or that link to it."
  (when id
    (let ((to (when-let* ((note (liana-part-note id)))
                (mapcar (lambda (link) (plist-get link :dest)) (vulpea-note-links note)))))
      (seq-filter (lambda (project)
                    (or (member (vulpea-note-id project) to)
                        (seq-some (lambda (link) (equal id (plist-get link :dest))) (vulpea-note-links project))))
                  (liana-part--projects)))))

(defun liana-part-project (above)
  "The project of the entry at point, which is part of the notes ABOVE, or else its goal."
  (let ((found (append (liana-part--linked-projects (org-id-get))
                       (seq-mapcat (lambda (note)
                                     (if (liana-part--project-p note) (list note) (liana-part--linked-projects (vulpea-note-id note))))
                                   above))))
    (or (seq-find (lambda (project) (not (liana-part-goal-p project))) found) (car found))))

(defun liana-part-project-of (note)
  "The project that NOTE is, or belongs to."
  (if (liana-part--project-p note) note
    (save-current-buffer
      (save-excursion
        (org-with-wide-buffer
         (and (liana-part-go (vulpea-note-id note)) (liana-part-project (liana-part-above))))))))

(defun liana-part-tags ()
  "Tags of the entry at point, those of what it is part of first.
A loose task, which is no note, has only its own."
  (if (null (org-id-get)) (mapcar #'substring-no-properties (org-get-tags nil t))
    (liana-part--all-tags)))

(defun liana-part--all-tags ()
  (let* ((above (liana-part-above)) (project (liana-part-project above)))
    (append (and project (vulpea-note-tags project))
            (seq-mapcat #'vulpea-note-tags (reverse above))
            (mapcar #'substring-no-properties org-file-tags)
            (mapcar #'substring-no-properties (org-get-tags nil t)))))

(defun liana-part-setup ()
  (add-hook 'before-save-hook #'liana-part-link-embedded))

(provide 'liana-part)
;;; liana-part.el ends here
