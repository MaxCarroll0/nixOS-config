;;; liana-metadata.el --- One prompt for the project, theme and tags of a note -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-part)
(require 'liana-theme)

(declare-function vulpea-buffer-tags-get "vulpea-buffer")
(declare-function vulpea-buffer-tags-set "vulpea-buffer")
(declare-function meow-insert "meow-command")

(defconst liana-metadata-special
  '(("this is a project" . "project") ("this is a goal" . "goal") ("someday, not now" . "someday"))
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
    (let* ((links (liana-metadata--links)) (projects (liana-part--projects))
           (others (seq-remove (lambda (link) (seq-some (lambda (each) (liana-metadata--link-to-p link each)) (cons project projects)))
                               links)))
      (when (equal (vulpea-note-id project) (org-entry-get (point) "ID")) (user-error "A project is not part of itself"))
      (liana-metadata--put-links
       (if (seq-some (lambda (link) (liana-metadata--link-to-p link project)) links) others
         (append others (list (liana-link-string "partof" project))))))))

;;; The prompt

(defun liana-metadata--choices ()
  "What the note at point can be given, as (CHOICE CHOSEN FUNCTION ARGUMENT)."
  (let ((tags (liana-metadata-tags))
        (links (save-excursion (liana-metadata--start) (liana-metadata--links)))
        (known (append (mapcar #'cdr liana-metadata-special) (mapcar #'car (liana-themes)) liana-tagged-classes)))
    (cl-flet ((tag (choice tag) (list choice (member tag tags) #'liana-metadata--toggle-tag tag)))
      (append (mapcar (lambda (special) (tag (car special) (cdr special))) liana-metadata-special)
              (mapcar (lambda (project)
                        (list (concat "project: " (vulpea-note-title project))
                              (seq-some (lambda (link) (liana-metadata--link-to-p link project)) links)
                              #'liana-metadata-put-project project))
                      (liana-part--projects))
              (mapcar (lambda (theme) (tag (concat "theme: " (cdr theme)) (car theme))) (liana-themes))
              (mapcar (lambda (tag) (tag (concat "tag: " tag) tag)) (seq-difference tags known))))))

(defun liana-metadata--read ()
  (let* ((choices (liana-metadata--choices))
         (completion-extra-properties
          (list :display-sort-function #'identity
                :annotation-function (lambda (choice) (if (nth 1 (assoc choice choices)) "  (set, choose to remove)" "")))))
    (completing-read "project, theme or tag: " choices nil 'confirm)))

(defun liana-metadata--new (choice)
  "Add CHOICE, which was not offered, as a tag; projects and themes have to exist."
  (pcase (car (split-string choice ":"))
    ("project" (user-error "There is no such project: write its note first and choose \"this is a project\" there"))
    ("theme" (user-error "There is no such theme: create it with `liana-new-theme'"))
    (_ (let ((tag (replace-regexp-in-string "[^[:alnum:]_@]+" "_" (string-trim (string-remove-prefix "tag:" choice)))))
         (when (string-empty-p tag) (user-error "Nothing chosen"))
         (liana-metadata--toggle-tag tag)))))

(defun liana-metadata (choice)
  "Give the note at point the project, theme or tag of CHOICE, or take it away, and go on writing its text."
  (interactive (list (liana-metadata--read)))
  (pcase (assoc choice (liana-metadata--choices))
    (`(,_ ,_ ,function ,argument) (funcall function argument))
    (_ (liana-metadata--new choice)))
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
