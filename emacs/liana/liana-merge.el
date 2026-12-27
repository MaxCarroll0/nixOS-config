;;; liana-merge.el --- Three-way merge of Org files by top-level entry -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'subr-x)

(defun liana-merge--read (file)
  (with-temp-buffer
    (let ((coding-system-for-read 'utf-8-unix))
      (insert-file-contents file))
    (buffer-string)))

(defun liana-merge--key (entry)
  (if (string-match "^[ \t]*:ID:[ \t]+\\(\\S-+\\)" entry)
      (match-string 1 entry)
    (car (split-string entry "\n"))))

(defun liana-merge--tidy (text)
  "TEXT ending in one newline, so blank lines between entries never differ."
  (let ((text (string-trim-right text)))
    (if (string-empty-p text) "" (concat text "\n"))))

(defun liana-merge--split (text)
  "Split TEXT into (PREAMBLE . ENTRIES), entries being (KEY . TEXT)."
  (with-temp-buffer
    (insert text)
    (unless (or (bobp) (bolp)) (insert "\n"))
    (goto-char (point-min))
    (let* ((starts (cl-loop while (re-search-forward "^\\* " nil t)
                            collect (match-beginning 0)))
           (ends (append (cdr starts) (list (point-max))))
           (entries (cl-mapcar (lambda (beg end)
                                 (let ((entry (liana-merge--tidy (buffer-substring beg end))))
                                   (cons (liana-merge--key entry) entry)))
                               starts ends)))
      (unless (= (length entries)
                 (length (delete-dups (mapcar #'car entries))))
        (throw 'liana-conflict nil))
      (cons (liana-merge--tidy (buffer-substring (point-min) (or (car starts) (point-max))))
            entries))))

(defun liana-merge--three-way (base ours theirs)
  (cond ((equal ours theirs) ours)
        ((equal base ours) theirs)
        ((equal base theirs) ours)
        (t (throw 'liana-conflict nil))))

(defun liana-merge-texts (base ours theirs)
  "Merge OURS and THEIRS, both derived from BASE.
Return nil when the same entry changed on both sides."
  (catch 'liana-conflict
    (pcase-let* ((`(,base-head . ,base-entries) (liana-merge--split base))
                 (`(,our-head . ,our-entries) (liana-merge--split ours))
                 (`(,their-head . ,their-entries) (liana-merge--split theirs))
                 (keys (delete-dups (mapcar #'car (append our-entries their-entries)))))
      (concat (liana-merge--three-way base-head our-head their-head)
              (mapconcat (lambda (key)
                           (or (liana-merge--three-way
                                (cdr (assoc key base-entries))
                                (cdr (assoc key our-entries))
                                (cdr (assoc key their-entries)))
                               ""))
                         keys)))))

(defun liana-merge-main ()
  "Git merge driver: OURS BASE THEIRS from the command line, result in OURS."
  (pcase-let* ((`(,ours ,base ,theirs) command-line-args-left)
               (merged (liana-merge-texts (liana-merge--read base)
                                          (liana-merge--read ours)
                                          (liana-merge--read theirs))))
    (setq command-line-args-left nil)
    (if merged
        (let ((coding-system-for-write 'utf-8-unix))
          (write-region merged nil ours nil 'silent)
          (kill-emacs 0))
      (kill-emacs (min 127 (call-process "git" nil nil nil "merge-file"
                                         "-L" "other computer" "-L" "before"
                                         "-L" "this computer" ours base theirs))))))

(provide 'liana-merge)
;;; liana-merge.el ends here
