;;; liana-draft.el --- Claude's edits to my notes, until I confirm them -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-agenda)

(declare-function vulpea-db-query-by-property-key "vulpea-db-query")

(defconst liana-draft-lasting '("final" "literature" "relation" "content" "document" "principle" "help")
  "Classes of notes that are fleeting again until I confirm an edit.")

(defface liana-draft '((t :inherit secondary-selection))
  "Text that Claude wrote and I have not confirmed.")

(defface liana-draft-before '((t :inherit shadow :strike-through t))
  "My text that Claude replaced.")

;;; The note at point

(defun liana-draft--goto ()
  "Go to the start of the note at point."
  (unless (org-before-first-heading-p)
    (org-back-to-heading t)
    (while (and (null (org-id-get)) (org-up-heading-safe))))
  (when (or (org-before-first-heading-p) (null (org-id-get))) (goto-char (point-min))))

(defun liana-draft--end ()
  "Where the note starting at point ends, without the notes written in it."
  (let ((level (if (org-before-first-heading-p) 0 (org-current-level))))
    (save-excursion
      (while (and (outline-next-heading) (< level (org-current-level)) (null (org-id-get))))
      (point))))

(defun liana-draft-p ()
  "Class that the note at point had before Claude edited it, or nil when there is nothing to confirm."
  (save-excursion (liana-draft--goto) (org-entry-get (point) "LIANA_WAS")))

(defun liana-drafts ()
  "Notes with an edit by Claude for me to confirm."
  (vulpea-db-query-by-property-key "LIANA_WAS"))

;;; What it said before

(defconst liana-draft--drawer "^:BEFORE:\n\\([0-9a-f]+\\)\n\\([A-Za-z0-9+/=\n]+\\)\n:END:\n?")

(defun liana-draft--stored ()
  "What the note starting at point said before, after the sum of what Claude made of it."
  (save-excursion
    (when (re-search-forward liana-draft--drawer (liana-draft--end) t)
      (cons (match-string-no-properties 1)
            (decode-coding-string (base64-decode-string (match-string-no-properties 2)) 'utf-8)))))

(defun liana-draft--take ()
  "Remove and return what `liana-draft--stored' finds."
  (when-let* ((stored (liana-draft--stored)))
    (save-excursion
      (re-search-forward liana-draft--drawer)
      (replace-match ""))
    stored))

(defun liana-draft--text ()
  (string-trim-right (buffer-substring-no-properties (point) (liana-draft--end))))

(defun liana-draft--store (text)
  "Keep TEXT, what the note starting at point said before, at its end."
  (let ((sum (md5 (liana-draft--text) nil nil 'utf-8)))
    (save-excursion
      (goto-char (liana-draft--end))
      (skip-chars-backward " \t\n")
      (insert "\n:BEFORE:\n" sum "\n" (base64-encode-string (encode-coding-string text 'utf-8)) "\n:END:")
      (unless (looking-at-p "\n") (insert "\n")))))

;;; Claude's side

(defun liana-draft--replace (old new)
  "Put NEW in place of OLD, found once in the note at point, or at its end when OLD is empty."
  (save-restriction
    (narrow-to-region (point) (liana-draft--end))
    (if (string-empty-p old)
        (progn (goto-char (point-max)) (skip-chars-backward " \t\n") (insert "\n" new))
      (let ((case-fold-search nil) (found (how-many (regexp-quote old))))
        (unless (= 1 found) (user-error "That text is in the note %d times, not once" found))
        (search-forward old)
        (replace-match new t t)))))

(defun liana-draft-edit (id old new)
  "Replace OLD by NEW in the note with ID, for me to confirm or undo later."
  (unless (vulpea-db-get-by-id id) (user-error "No note with ID %s" id))
  (liana-agenda--edit (list id "" "")
    (atomic-change-group
      (let* ((start (copy-marker (point)))
             (was (or (org-entry-get (point) "LIANA_WAS") (liana-note-class) "none"))
             (before (or (cdr (liana-draft--take)) (liana-draft--text))))
        (liana-draft--replace old (string-trim-right new))
        (goto-char start)
        (unless (equal id (org-entry-get (point) "ID")) (user-error "That would change the note's ID"))
        (when (member was liana-draft-lasting) (org-entry-put (point) "CLASS" "fleeting"))
        (org-entry-put (point) "LIANA_WAS" was)
        (goto-char start)
        (liana-draft--store before))))
  (let ((file (vulpea-note-path (vulpea-db-get-by-id id))))
    (vulpea-db-update-file file)
    (with-current-buffer (liana-buffer file) (liana-draft-show))))

;;; My side

(defun liana-draft--settle (settle)
  "Call SETTLE at the start of the note at point with what was stored, then save."
  (unless (liana-draft-p) (user-error "Claude has not edited this note"))
  (save-excursion
    (org-with-wide-buffer
     (liana-draft--goto)
     (funcall settle)))
  (liana-draft-show)
  (save-buffer)
  (vulpea-db-update-file buffer-file-name)
  t)

(defun liana-draft-keep ()
  "Confirm Claude's edit: the note is what it was again, with the new text."
  (interactive)
  (unless (called-interactively-p 'any) (user-error "Only I can confirm an edit"))
  (liana-draft--confirm))

(defun liana-draft--confirm ()
  (liana-draft--settle
   (lambda ()
     (let ((was (org-entry-get (point) "LIANA_WAS")))
       (liana-draft--take)
       (org-entry-delete (point) "LIANA_WAS")
       (when (member was liana-draft-lasting) (org-entry-put (point) "CLASS" was)))))
  (message "Liana: edit kept"))

(defun liana-draft-undo ()
  "Take back Claude's edit, leaving the note as it was before."
  (interactive)
  (liana-draft--settle
   (lambda ()
     (atomic-change-group
       (pcase-let ((`(,sum . ,before) (liana-draft--take)))
         (unless before (user-error "What the note said before is gone; see its history in git"))
         (unless (or (equal sum (md5 (liana-draft--text) nil nil 'utf-8))
                     (yes-or-no-p "You changed this note since.  Undo that too? "))
           (user-error "Nothing undone"))
         (let ((end (+ (point) (length (liana-draft--text)))))
           (delete-region (point) end)
           (save-excursion (insert before)))))))
  (message "Liana: edit undone"))

;;; Showing it

(defvar liana-draft-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-a") #'liana-draft-keep)
    (define-key map (kbd "C-c C-k") #'liana-draft-undo)
    map)
  "Keys active in a note that Claude edited.")

(defun liana-draft--lines (start end)
  "Lines from START to END outside drawers, as (POSITION . TEXT)."
  (let (lines)
    (save-excursion
      (goto-char start)
      (while (< (point) end)
        (if (looking-at-p "[ \t]*:[[:alpha:]_]+:[ \t]*$") (re-search-forward "^[ \t]*:END:[ \t]*$" end 'move)
          (push (cons (point) (replace-regexp-in-string
                               "[ \t]+\\(:[[:alnum:]_@:]+:\\)?\\'" "" (buffer-substring-no-properties (pos-bol) (pos-eol))))
                lines))
        (forward-line 1)))
    (nreverse lines)))

(defun liana-draft--changed (old new)
  "The lines of OLD and of NEW that differ, as (OLD . NEW), between those that start and end alike."
  (let ((same (lambda (a b) (equal (cdr a) (cdr b)))))
    (while (and old new (funcall same (car old) (car new))) (setq old (cdr old) new (cdr new)))
    (setq old (reverse old) new (reverse new))
    (while (and old new (funcall same (car old) (car new))) (setq old (cdr old) new (cdr new)))
    (cons (reverse old) (reverse new))))

(defun liana-draft--overlay (start end &rest properties)
  (let ((overlay (make-overlay start end)))
    (overlay-put overlay 'liana-draft t)
    (while properties (overlay-put overlay (pop properties) (pop properties)))))

(defun liana-draft--show-note ()
  "Show what Claude changed in the note starting at point."
  (let* ((end (liana-draft--end))
         (before (cdr (liana-draft--stored)))
         (old (with-temp-buffer (insert (or before "")) (liana-draft--lines (point-min) (point-max))))
         (changed (liana-draft--changed old (liana-draft--lines (point) end)))
         (new (cdr changed)))
    (liana-draft--overlay (point) end 'keymap liana-draft-map 'before-string
                          (propertize "Claude edited this: C-c C-a keep, C-c C-k undo\n" 'face 'shadow))
    (when (or new (car changed))
      (let ((from (if new (caar new) end)))
        (liana-draft--overlay from (if new (save-excursion (goto-char (car (car (last new)))) (min end (1+ (pos-eol)))) from)
                              'face 'liana-draft 'before-string
                              (mapconcat (lambda (line) (concat (propertize (cdr line) 'face 'liana-draft-before) "\n"))
                                         (seq-remove (lambda (line) (string-empty-p (cdr line))) (car changed)) ""))))))

(defun liana-draft-show ()
  "Show every edit by Claude in this buffer that I have not confirmed."
  (org-with-wide-buffer
   (remove-overlays nil nil 'liana-draft t)
   (goto-char (point-min))
   (while (re-search-forward "^[ \t]*:LIANA_WAS:" nil t)
     (save-excursion (liana-draft--goto) (liana-draft--show-note)))))

(defun liana-draft-setup-buffer ()
  (when (liana-note-file-p)
    (liana-draft-show)
    (add-hook 'after-save-hook #'liana-draft-show nil t)
    (add-hook 'after-revert-hook #'liana-draft-show nil t)))

(defun liana-draft-setup ()
  (add-hook 'org-mode-hook #'liana-draft-setup-buffer))

(provide 'liana-draft)
;;; liana-draft.el ends here
