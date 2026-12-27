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

(defun liana-explore-meaning (query &optional all)
  "Notes whose text means something close to QUERY."
  (require 'org-semantic)
  (unless (liana-explore--indexed-p)
    (liana-explore-index)
    (user-error "Liana: setting up search by meaning, try again in a minute"))
  (liana--keep
   (liana--notes-at
    (mapcar (lambda (hit)
              (cons (expand-file-name (org-semantic-hit-file hit) liana-directory)
                    (max 1 (or (org-semantic-hit-line hit) 1))))
            (org-semantic-hits
             (org-semantic-search query :vault liana-directory
                                  :k (* 2 liana-explore-limit)))))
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
  "Open a note beside its neighbourhood."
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
