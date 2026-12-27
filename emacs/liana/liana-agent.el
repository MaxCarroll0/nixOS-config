;;; liana-agent.el --- Notes for Claude sessions, through the liana-notes command -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-capture)
(require 'liana-explore)

(defun liana-agent--line (note)
  (string-join (list (vulpea-note-id note) (or (liana-class-of note) "note")
                     (vulpea-note-title note) (abbreviate-file-name (vulpea-note-path note)))
               "\t"))

(defun liana-agent--listing (notes)
  (if notes (mapconcat #'liana-agent--line notes "\n") "No notes found."))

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

(defun liana-agent--answer (request)
  (let ((text (or (plist-get request :text) "")))
    (when (string-blank-p text) (user-error "Nothing to look for"))
    (pcase (plist-get request :do)
      ("words" (liana-agent--listing (liana-explore-words text)))
      ("meaning" (liana-agent--listing (liana-explore-meaning text)))
      ("links" (unless (vulpea-db-get-by-id text) (user-error "No note with ID %s" text))
       (liana-agent--listing (liana-explore-links text)))
      (other (user-error "Unknown request: %s" other)))))

(defun liana-agent-act (encoded)
  "Answer the request ENCODED, base64 JSON, with base64 text."
  (let ((request (json-parse-string (decode-coding-string (base64-decode-string encoded) 'utf-8)
                                    :object-type 'plist :null-object nil)))
    (base64-encode-string
     (encode-coding-string
      (if (equal "add" (plist-get request :do))
          (liana-agent--add request)
        (liana-agent--answer request))
      'utf-8)
     t)))

(provide 'liana-agent)
;;; liana-agent.el ends here
