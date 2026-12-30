;;; liana-agent.el --- Notes for Claude sessions, through the liana-notes command -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-draft)
(require 'liana-capture)
(require 'liana-explore)
(require 'liana-agenda)
(require 'liana-longer)

(defun liana-agent--line (note)
  (string-join (list (vulpea-note-id note) (or (liana-class-of note) "note")
                     (vulpea-note-title note) (abbreviate-file-name (vulpea-note-path note)))
               "\t"))

(defconst liana-agent-most 6
  "Most notes, and most tasks, that one search lists.")

(defun liana-agent--stems (text)
  (seq-uniq (mapcar (lambda (word) (replace-regexp-in-string "\\(?:ing\\|ed\\|es\\|s\\)\\'" "" word))
                    (seq-filter (lambda (word) (< 3 (length word)))
                                (split-string (downcase text) "[^[:alnum:]]+" t)))))

(defun liana-agent--tasks (text)
  "Open tasks that share words with TEXT, closest first."
  (let ((stems (liana-agent--stems text)) found)
    (dolist (item (liana-agenda-items))
      (let* ((title (downcase (concat (plist-get item :category) " " (plist-get item :title))))
             (shared (seq-count (lambda (stem) (string-search stem title)) stems)))
        (when (and (< 0 shared) (not (eq t (plist-get item :done)))) (push (cons shared item) found))))
    (let ((best (apply #'max 0 (mapcar #'car found))))
      (mapcar #'cdr (seq-take (sort (seq-filter (lambda (task) (< best (* 2 (car task)))) (nreverse found))
                                    :key #'car :reverse t)
                              liana-agent-most)))))

(defun liana-agent--task-line (item)
  (string-join (list (if (string-empty-p (plist-get item :id)) "-" (plist-get item :id)) "task"
                     (format "%s%s %s: %s" (plist-get item :todo)
                             (if (string-empty-p (plist-get item :blocker)) ""
                               (format " (blocked by %s)" (plist-get item :blocker)))
                             (plist-get item :category) (plist-get item :title))
                     (abbreviate-file-name (plist-get item :file)))
               "\t"))

(defun liana-agent--listing (notes &optional tasks)
  (let ((lines (append (mapcar #'liana-agent--line
                               (seq-take (seq-remove (lambda (note) (equal "tag" (liana-class-of note))) notes)
                                         liana-agent-most))
                       (mapcar #'liana-agent--task-line tasks))))
    (if lines (string-join lines "\n") "No notes found.")))

(defun liana-agent--add (request)
  (let ((class (plist-get request :class))
        (title (string-trim (or (plist-get request :title) ""))))
    (unless (member class '("fleeting" "task"))
      (user-error "Add a fleeting note or a task, not %s" class))
    (when (string-empty-p title) (user-error "A note needs a title"))
    (liana-agent--line
     (vulpea-db-get-by-id
      (liana-add-heading
       title class
       :body (plist-get request :body)
       :context (seq-filter (lambda (field) (not (string-blank-p (or (cdr field) ""))))
                            `(("APP" . "claude")
                              ("FROM" . ,(plist-get request :from))
                              ("DIRECTORY" . ,(plist-get request :directory))
                              ("SYSTEM" . ,(system-name)))))))))

(defun liana-agent--edit (request)
  (let ((id (plist-get request :id)))
    (liana-draft-edit id (or (plist-get request :old) "") (or (plist-get request :new) ""))
    (concat (liana-agent--line (vulpea-db-get-by-id id)) "\nEdited as a draft, for me to keep or undo in Emacs.")))

(defun liana-agent--plan (request)
  (let* ((name (plist-get request :period)) (level (car (memq (intern name) liana-period-levels)))
         (name (if level (liana-period-to-plan level) name))
         (changes (split-string (plist-get request :changes) "\n" t "[ \t]+")))
    (unless (memq (liana-period-level name) liana-period-levels) (user-error "No such period: %s" name))
    (if changes (liana-longer-change name changes) (liana-longer-brief name))))

(defun liana-agent--answer (request)
  (let ((text (or (plist-get request :text) "")))
    (when (string-blank-p text) (user-error "Nothing to look for"))
    (pcase (plist-get request :do)
      ("words" (liana-agent--listing (liana-explore-words text) (liana-agent--tasks text)))
      ("meaning" (liana-agent--listing (liana-explore-meaning text nil liana-explore-apart)
                                        (liana-agent--tasks text)))
      ("links" (unless (vulpea-db-get-by-id text) (user-error "No note with ID %s" text))
       (liana-agent--listing (liana-explore-links text)))
      (other (user-error "Unknown request: %s" other)))))

(defun liana-agent-act (encoded)
  "Answer the request ENCODED, base64 JSON, with base64 text."
  (let ((request (json-parse-string (decode-coding-string (base64-decode-string encoded) 'utf-8)
                                    :object-type 'plist :null-object nil)))
    (base64-encode-string
     (encode-coding-string
      (pcase (plist-get request :do)
        ("add" (liana-agent--add request))
        ("edit" (liana-agent--edit request))
        ("plan" (liana-agent--plan request))
        (_ (liana-agent--answer request)))
      'utf-8)
     t)))

(provide 'liana-agent)
;;; liana-agent.el ends here
