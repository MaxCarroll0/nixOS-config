;;; liana-note.el --- Liana notes, links and references over Vulpea -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'org)
(require 'org-id)
(require 'seq)
(require 'subr-x)
(require 'vulpea)

(defgroup liana nil
  "Zettelkasten, agenda and assistant in one graph of Org notes."
  :group 'org)

(defcustom liana-directory (expand-file-name "~/org/roam/")
  "Directory holding every note."
  :type 'directory)

(defcustom liana-state-directory
  (expand-file-name "liana/" (or (getenv "XDG_STATE_HOME") "~/.local/state"))
  "Directory holding local state that is not a note."
  :type 'directory)

(defconst liana-classes
  '("fleeting" "literature" "final" "content" "task" "index" "relation"
    "tag" "document" "help" "principle" "scratch" "ai"))

(defconst liana-tagged-classes '("fleeting" "literature" "task" "scratch" "ai")
  "Classes that also show as a tag.")

(defconst liana-unpromotable-classes '("scratch" "ai"))

(defconst liana-link-kinds
  '("relates" "informs" "follows" "supports" "contradicts" "priority" "partof"))

(defconst liana-quiet-tags (list "ai" "plan" org-archive-tag)
  "Tags of notes left out of ordinary search and the graph.")

(defun liana-daily-directory ()
  (expand-file-name "daily/" liana-directory))

(defun liana-tasks-file ()
  (expand-file-name "tasks.org" liana-directory))

(defun liana-bib-file ()
  (expand-file-name "references.bib" liana-directory))

(defun liana-state-file (name)
  (make-directory liana-state-directory t)
  (expand-file-name name liana-state-directory))

(defun liana-day (&optional time days)
  "The date of TIME, DAYS later, where a day lasts until `org-extend-today-until'."
  (let ((time (decode-time (time-subtract time (* 3600 org-extend-today-until)))))
    (setf (decoded-time-hour time) 12)
    (cl-incf (decoded-time-day time) (or days 0))
    (format-time-string "%Y-%m-%d" (encode-time time))))

(defun liana-timestamp (&optional time)
  (format-time-string "[%Y-%m-%d %a %H:%M]" time))

(defun liana-note-file-p (&optional file)
  "Whether FILE, or the current buffer's file, is in the store."
  (when-let* ((file (or file buffer-file-name)))
    (string-prefix-p (file-name-as-directory (file-truename liana-directory))
                     (file-truename file))))

(defun liana--open-directory-p (directory)
  "Whether DIRECTORY is not in a hidden one of the store, such as .git."
  (not (string-match-p "\\(?:\\`\\|/\\)\\.[^./]"
                       (file-relative-name directory liana-directory))))

(defun liana-write-new-file (file text)
  "Write TEXT to FILE, refusing to replace an existing one."
  (make-directory (file-name-directory file) t)
  (let ((coding-system-for-write 'utf-8-unix))
    (write-region text nil file nil 'silent nil 'excl))
  file)

(defun liana-ensure-store ()
  "Create the store's fixed files where they are missing."
  (make-directory (liana-daily-directory) t)
  (unless (file-exists-p (liana-tasks-file))
    (liana-write-new-file (liana-tasks-file)
                          "#+title: Tasks\n#+filetags: :tasks:\n\n"))
  (unless (file-exists-p (liana-bib-file))
    (liana-write-new-file (liana-bib-file) ""))
  (let ((ignore (expand-file-name ".gitignore" liana-directory)))
    (unless (file-exists-p ignore)
      (liana-write-new-file ignore "/.org-semantic/\n.#*\n\\#*#\n*~\n"))))

;;; Classes

(defun liana-note-class (&optional pom)
  (org-entry-get (or pom (point)) "CLASS"))

(defun liana-class-of (note)
  "Class of NOTE, a `vulpea-note'."
  (cdr (assoc "CLASS" (vulpea-note-properties note))))

(defun liana-quiet-p (note)
  "Whether NOTE is machine-written or archived."
  (or (equal "ai" (liana-class-of note))
      (seq-intersection liana-quiet-tags (vulpea-note-tags note))))

(defun liana-visible-p (note)
  (not (liana-quiet-p note)))

(defun liana-set-class (class)
  "Give the heading at point CLASS and the tag that shows it."
  (unless (member class liana-classes)
    (user-error "No such note class: %s" class))
  (org-entry-put (point) "CLASS" class)
  (org-set-tags
   (delete-dups
    (append (seq-remove (lambda (tag) (member tag liana-tagged-classes))
                        (org-get-tags nil t))
            (and (member class liana-tagged-classes) (list class))))))

;;; Reading and creating notes

(cl-defun liana-read-note (prompt &key filter (require-match t) all)
  "Read a note with PROMPT, among those FILTER accepts.
Machine-written and archived notes are offered only when ALL is non-nil."
  (let* ((completion-ignore-case t)
         (note (vulpea-select
                prompt
                :require-match require-match
                :expand-aliases t
                :filter-fn (lambda (note)
                             (and (or all (liana-visible-p note))
                                  (or (null filter) (funcall filter note)))))))
    (if (vulpea-note-id note) note
      (and (not require-match) note))))

(defun liana--file-for (title)
  (expand-file-name
   (format "%s-%s.org" (format-time-string "%Y%m%d%H%M%S")
           (vulpea-title-to-slug title))
   liana-directory))

(cl-defun liana-note-text (id class title &key created properties tags body)
  "Text of a file note."
  (concat
   ":PROPERTIES:\n"
   (mapconcat (lambda (p) (format "%-10s %s\n" (format ":%s:" (car p)) (cdr p)))
              (append `(("ID" . ,id) ("CLASS" . ,class)
                        ("CREATED" . ,(or created (liana-timestamp))))
                      properties))
   ":END:\n#+title: " (replace-regexp-in-string "[\n\r]+" " " title) "\n"
   (if tags (format "#+filetags: :%s:\n" (string-join tags ":")) "")
   "\n"
   (if (or (null body) (string-empty-p body)) ""
     (concat (string-trim-right body) "\n"))))

(cl-defun liana-create (title class &key body properties tags file)
  "Create a file note called TITLE of CLASS and return its ID."
  (unless (member class liana-classes)
    (user-error "No such note class: %s" class))
  (let ((id (org-id-new))
        (file (or file (liana--file-for title))))
    (liana-write-new-file
     file
     (liana-note-text id class title :properties properties :body body
                      :tags (delete-dups
                             (append (and (member class '("scratch" "ai")) (list class))
                                     tags))))
    (org-id-add-location id file)
    (vulpea-db-update-file file)
    id))

(defun liana-visit (id)
  (vulpea-visit id)
  (current-buffer))

(declare-function meow-insert "meow-command")

(defun liana-write (id)
  "Visit the new note ID, ready to type its text."
  (liana-visit id)
  (goto-char (point-max))
  (when (bound-and-true-p meow-mode) (meow-insert)))

(defun liana-find (&optional all)
  "Find a note by title; with ALL, machine-written and archived ones too."
  (interactive "P")
  (when-let* ((note (liana-read-note "note" :all all)))
    (let ((current-prefix-arg nil))
      (liana-visit (vulpea-note-id note)))))

(defun liana-new-note (title)
  "Write a lasting note whose TITLE states its point."
  (interactive "sFinal note (claim title): ")
  (liana-write (liana-create title "final")))

(defun liana-note-at-point ()
  "The innermost note containing point."
  (save-buffer)
  (let ((id (org-entry-get-with-inheritance "ID")))
    (or (and id (progn (vulpea-db-update-file buffer-file-name)
                       (vulpea-db-get-by-id id)))
        (user-error "Not on a note"))))

;;; Typed links

(defun liana--kind-follow (path _)
  (if (vulpea-db-get-by-id path)
      (vulpea-visit path)
    (org-id-goto path)))

(defun liana-register-links ()
  "Make every link kind a real Org link type."
  (dolist (kind liana-link-kinds)
    (org-link-set-parameters kind :follow #'liana--kind-follow :face 'org-link)))

(liana-register-links)

(defun liana-link-string (kind note)
  (org-link-make-string (concat kind ":" (vulpea-note-id note))
                        (vulpea-note-title note)))

(defun liana-link (&optional kind)
  "Link to another note, saying how it relates."
  (interactive)
  (let ((note (liana-read-note "link to"))
        (kind (or kind (completing-read "kind: " liana-link-kinds nil t nil nil "relates"))))
    (insert (liana-link-string kind note))))

(defun liana-link-count ()
  "Number of links to other notes in the buffer."
  (save-excursion
    (goto-char (point-min))
    (let ((re (concat "\\[\\[" (regexp-opt (cons "id" liana-link-kinds)) ":"))
          (n 0))
      (while (re-search-forward re nil t) (cl-incf n))
      n)))

(defun liana-new-relation (a b claim)
  "Write a note making a CLAIM about how notes A and B relate."
  (interactive (list (liana-read-note "endpoint A")
                     (liana-read-note "endpoint B")
                     (read-string "relation claim: ")))
  (liana-write
   (liana-create claim "relation"
                 :body (format "%s and %s." (liana-link-string "relates" a)
                               (liana-link-string "relates" b)))))

(defun liana-backlink-groups (id)
  "Notes linking to ID, as an alist from link kind to notes.
Machine-written notes form their own group, last."
  (let (groups ai)
    (dolist (link (vulpea-db-query-links-to id))
      (when-let* ((note (vulpea-db-get-by-id (plist-get link :source))))
        (if (equal "ai" (liana-class-of note))
            (cl-pushnew note ai :key #'vulpea-note-id :test #'equal)
          (cl-pushnew note (alist-get (plist-get link :type) groups nil nil #'equal)
                      :key #'vulpea-note-id :test #'equal))))
    (append (nreverse groups) (and ai (list (cons "ai" ai))))))

(defun liana-backlinks ()
  "List the notes that link to this one."
  (interactive)
  (let* ((note (liana-note-at-point))
         (groups (liana-backlink-groups (vulpea-note-id note))))
    (with-current-buffer (get-buffer-create "*Liana Backlinks*")
      (let ((inhibit-read-only t))
        (erase-buffer)
        (org-mode)
        (insert (format "#+title: Backlinks: %s\n\n" (vulpea-note-title note)))
        (unless groups (insert "No backlinks.\n"))
        (pcase-dolist (`(,kind . ,notes) groups)
          (insert (format "* %s\n" (if (equal "id" kind) "mentions" kind)))
          (dolist (source notes)
            (insert "- " (liana-link-string "id" source) "\n"))
          (insert "\n")))
      (goto-char (point-min))
      (pop-to-buffer (current-buffer)))))

;;; Tags, indices, embeds

(defun liana-new-tag (tag)
  "Write a note about TAG."
  (interactive "sTag: ")
  (liana-write (liana-create tag "tag" :body (format "Notes about =%s=." tag))))

(defun liana-new-index (title)
  "Start an index: a list of notes to begin reading a topic from."
  (interactive "sIndex title: ")
  (liana-write (liana-create (concat title " (index)") "index"
                             :body "Start here to explore:\n")))

(defun liana-new-project (title)
  "Start a project: a note that tasks and other notes are part of."
  (interactive "sProject title: ")
  (liana-write (liana-create title "index" :tags '("project"))))

(defun liana-buffer (file)
  "The buffer visiting FILE as it is on disk, or as I left it if it has unsaved edits."
  (let ((buffer (find-file-noselect file t)))
    (with-current-buffer buffer
      (unless (or (buffer-modified-p) (verify-visited-file-modtime) (not (file-exists-p file)))
        (revert-buffer t t t)))
    buffer))

(defun liana-index-add (index why)
  "Add the note at point to INDEX, saying WHY."
  (interactive
   (list (liana-read-note "add to index"
                          :filter (lambda (n) (equal "index" (liana-class-of n))))
         (read-string "why (optional): ")))
  (let ((note (liana-note-at-point)))
    (with-current-buffer (liana-buffer (vulpea-note-path index))
      (goto-char (point-max))
      (unless (bolp) (insert "\n"))
      (insert "- " (liana-link-string "id" note)
              (if (string-empty-p why) "" (concat " - " why)) "\n")
      (save-buffer)
      (vulpea-db-update-file buffer-file-name))))

(defun liana-embed ()
  "Show the text of another note inside this one."
  (interactive)
  (insert (format "#+transclude: %s :only-contents\n"
                  (liana-link-string "id" (liana-read-note "embed")))))

(declare-function org-transclusion-mode "org-transclusion")
(declare-function org-transclusion-add-all "org-transclusion")

(defun liana-toggle-embeds ()
  "Show or hide the text of embedded notes."
  (interactive)
  (require 'org-transclusion)
  (if (bound-and-true-p org-transclusion-mode)
      (org-transclusion-mode -1)
    (org-transclusion-mode 1)
    (org-transclusion-add-all)))

;;; References and literature

(defun liana-reference-note (key)
  "The content note for citation KEY."
  (car (vulpea-db-query-by-property "REFERENCES" (concat "@" key))))

(defun liana-new-reference (key title author year)
  "Add a book, paper or other source as a note, cited as KEY."
  (interactive (list (read-string "citekey: ") (read-string "title: ")
                     (read-string "author: ") (read-string "year: ")))
  (if-let* ((existing (liana-reference-note key)))
      (progn (vulpea-visit existing)
             (message "Liana: reference @%s already exists" key))
    (with-current-buffer (find-file-noselect (liana-bib-file))
      (goto-char (point-max))
      (insert (format "\n@misc{%s,\n  title = {%s},\n  author = {%s},\n  year = {%s}\n}\n"
                      key title author year))
      (save-buffer))
    (liana-write
     (liana-create title "content"
                   :tags '("bib")
                   :properties `(("REFERENCES" . ,(concat "@" key))
                                 ("AUTHOR" . ,author) ("YEAR" . ,year)
                                 ("READ_STATUS" . "unread"))
                   :file (expand-file-name (format "ref-%s.org" key)
                                           liana-directory)))))

(declare-function pdf-view-current-page "pdf-view")

(defun liana--reading-page ()
  (when (and (derived-mode-p 'pdf-view-mode) (fboundp 'pdf-view-current-page))
    (number-to-string (pdf-view-current-page))))

(declare-function citar-select-ref "citar")

(defun liana--reading-source ()
  (and (derived-mode-p 'org-mode)
       (or (org-entry-get (point) "REFERENCES" t) (org-entry-get (point) "SOURCE" t))))

(defun liana--cite-page (source page)
  (when (string-prefix-p "@" source)
    (format "[cite:%s%s]\n" source (if (string-blank-p page) "" (concat " p. " page)))))

(defun liana-new-literature-note (title source page section)
  "Write a note on what I am reading: TITLE, from PAGE and SECTION of SOURCE."
  (interactive
   (list (read-string "literature note (claim): ")
         (or (liana--reading-source) (concat "@" (citar-select-ref)))
         (or (liana--reading-page) (read-string "page: "))
         (read-string "section: ")))
  (liana-write
   (liana-create title "literature"
                 :tags '("literature")
                 :body (liana--cite-page source page)
                 :properties `(("SOURCE" . ,source) ("PAGE" . ,page)
                               ("SECTION" . ,section))))
  (liana-literature-nudge))

(defun liana-literature-nudge ()
  (when (equal (org-entry-get (point-min) "CLASS") "literature")
    (when-let* ((missing (seq-filter
                          (lambda (p) (string-blank-p (or (org-entry-get (point-min) p) "")))
                          '("PAGE" "SECTION"))))
      (message "Liana: literature note missing %s" (string-join missing ", ")))))

;;; Length and atomicity

(defvar liana-word-limits '(("final" . 120) ("literature" . 250) ("relation" . 120)))

(declare-function org-word-count-aux "org-wc")

(defun liana-word-count ()
  "Words in the note at point, drawers and links excluded."
  (require 'org-wc)
  (if (org-before-first-heading-p)
      (org-word-count-aux (point-min) (point-max))
    (save-excursion
      (org-back-to-heading t)
      (org-word-count-aux (point) (progn (org-end-of-subtree t t) (point))))))

(defvar-local liana--wc-modeline nil)

(defun liana--wc-update ()
  (when (derived-mode-p 'org-mode)
    (setq liana--wc-modeline
          (ignore-errors
            (let ((n (liana-word-count))
                  (limit (cdr (assoc (liana-note-class) liana-word-limits))))
              (cond ((and limit (> n limit))
                     (propertize (format " wc %d/%d" n limit) 'face 'warning))
                    (limit (format " wc %d/%d" n limit))
                    (t (format " wc %d" n))))))
    (force-mode-line-update)))

(define-minor-mode liana-word-count-mode
  "Show the note's word count against its class limit in the mode line."
  :lighter (:eval (or liana--wc-modeline ""))
  (if liana-word-count-mode
      (add-hook 'post-command-hook #'liana--wc-update nil t)
    (remove-hook 'post-command-hook #'liana--wc-update t)))

(defun liana-atomicity-warnings ()
  (let ((limit (cdr (assoc "final" liana-word-limits)))
        warnings)
    (unless (org-entry-get (point-min) "IGNORE_LENGTH_LIMIT")
      (let ((n (save-excursion (goto-char (point-min))
                               (ignore-errors (liana-word-count)))))
        (when (and n (> n limit))
          (push (format "over word limit (%d/%d)" n limit) warnings))))
    (when (zerop (liana-link-count)) (push "no links" warnings))
    (nreverse warnings)))

(defun liana-atomicity-lint ()
  "Say what makes this final note too long or unconnected."
  (interactive)
  (when (and (derived-mode-p 'org-mode)
             (equal (org-entry-get (point-min) "CLASS") "final"))
    (let ((warnings (liana-atomicity-warnings)))
      (cond (warnings (message "Liana: final note %s" (string-join warnings "; ")))
            ((called-interactively-p 'any) (message "Liana: atomic"))))))

(defun liana-atomicity-dismiss ()
  "Let this note be longer than its limit."
  (interactive)
  (org-entry-put (point-min) "IGNORE_LENGTH_LIMIT" "t"))

;;; Visits

(defun liana--record-visit (note &rest _)
  "Append a visit to NOTE to the local log."
  (when-let* ((id (if (vulpea-note-p note) (vulpea-note-id note) note)))
    (let ((coding-system-for-write 'utf-8-unix))
      (write-region (concat (json-serialize
                             `(:time ,(truncate (float-time)) :id ,id))
                            "\n")
                    nil (liana-state-file "visits.jsonl") t 'silent))))

(defun liana-visit-counts ()
  "Hash table from note ID to (COUNT . LAST-TIME)."
  (let ((counts (make-hash-table :test 'equal))
        (file (liana-state-file "visits.jsonl")))
    (when (file-exists-p file)
      (with-temp-buffer
        (insert-file-contents file)
        (while (not (eobp))
          (when-let* ((visit (ignore-errors
                               (json-parse-buffer :object-type 'plist))))
            (let ((old (gethash (plist-get visit :id) counts)))
              (puthash (plist-get visit :id)
                       (cons (1+ (or (car old) 0)) (plist-get visit :time))
                       counts)))
          (forward-line 1))))
    counts))

(defun liana-lasting-note-p ()
  "Whether this file is one note, rather than a day's entries or the task list."
  (and buffer-file-name (liana-note-file-p)
       (not (file-in-directory-p buffer-file-name (liana-daily-directory)))
       (not (file-equal-p buffer-file-name (liana-tasks-file)))))

(defconst liana-unassigned "No project"
  "Category of the tasks that belong to no project.")

(defun liana--note-buffer-setup ()
  (when (liana-note-file-p)
    (visual-line-mode 1)
    (unless org-category (setq-local org-category (cadar (org-collect-keywords '("TITLE")))))
    (add-hook 'after-save-hook #'liana-atomicity-lint nil t)
    (add-hook 'after-save-hook #'liana-literature-nudge nil t)))

;; fswatch names the directory, first "Removed" then "Created", when a file in it is renamed.
(defun liana--really-removed-p (path)
  "Whether PATH is gone from disk; what is still there is checked for changes."
  (cond ((not (file-exists-p path)) t)
        ((file-directory-p path) (liana--recheck-directory path) nil)
        ((string-suffix-p ".org" path) (vulpea-db-sync--enqueue path) nil)))

(defun liana--recheck-directory (directory)
  "Index the notes in DIRECTORY that were changed, added or taken away."
  (when (liana--open-directory-p directory)
    (let ((prefix (file-name-as-directory directory))
          (known (make-hash-table :test #'equal)))
      (pcase-dolist (`(,path ,mtime) (emacsql (vulpea-db) [:select [path mtime] :from files]))
        (when (string-prefix-p prefix path) (puthash path mtime known)))
      (maphash (lambda (path _)
                 (unless (file-exists-p path) (vulpea-db-sync--handle-removed-file path)))
               known)
      (dolist (path (vulpea-db-sync--list-org-files directory))
        (unless (equal (gethash path known)
                       (float-time (file-attribute-modification-time (file-attributes path))))
          (vulpea-db-sync--enqueue path))))))

(defun liana--store-p (path)
  "Whether PATH is the store itself, which Vulpea does not count as watched."
  (equal path (directory-file-name liana-directory)))

(defun liana--skip-hidden-directories (list-files directory)
  "Call LIST-FILES on DIRECTORY without entering hidden directories."
  (when (liana--open-directory-p directory)
    (let ((walk (symbol-function 'directory-files-recursively)))
      (cl-letf (((symbol-function 'directory-files-recursively)
                 (lambda (dir regexp &rest _)
                   (funcall walk dir regexp nil #'liana--open-directory-p))))
        (funcall list-files directory)))))

(declare-function vulpea-db-sync--enqueue "vulpea-db-sync")
(declare-function vulpea-db-sync--handle-removed-file "vulpea-db-sync")
(declare-function vulpea-db-sync--list-org-files "vulpea-db-sync")

(defun liana-note-setup ()
  "Index the store and start watching it."
  (liana-ensure-store)
  (setq vulpea-default-notes-directory liana-directory
        vulpea-db-sync-directories (list (directory-file-name liana-directory))
        vulpea-db-exclude-archived nil
        vulpea-find-default-filter #'liana-visible-p
        vulpea-insert-default-filter #'liana-visible-p)
  (liana-register-links)
  (advice-add 'vulpea-visit :after #'liana--record-visit)
  (advice-add 'vulpea-db-sync--handle-removed-file :before-while
              #'liana--really-removed-p)
  (advice-add 'vulpea-db-sync--fswatch-path-valid-p :before-until #'liana--store-p)
  (dolist (list-files '(vulpea-db-sync--list-org-files
                        vulpea-db-sync--list-dir-locals-files))
    (advice-add list-files :around #'liana--skip-hidden-directories))
  (add-hook 'org-mode-hook #'liana--note-buffer-setup)
  (vulpea-db-autosync-mode 1))

(provide 'liana-note)
;;; liana-note.el ends here
