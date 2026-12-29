;;; liana-tidy.el --- Drawers of a note as a mark in the right margin -*- lexical-binding: t; -*-

(require 'org-tidy)
(require 'liana-note)

(defun liana-tidy--mark (overlay drawers)
  "Put a mark for DRAWERS beside the heading that ends where OVERLAY starts."
  (let ((mark (save-excursion (goto-char (overlay-start overlay)) (make-overlay (pos-bol) (1+ (pos-bol))))))
    (overlay-put mark 'evaporate t)
    (overlay-put mark 'before-string
                 (propertize " " 'display
                             `((margin right-margin)
                               ,(propertize "⋮" 'face 'shadow 'help-echo drawers))))
    (push (list :type 'protect :ov mark) org-tidy-overlays)))

(defun liana-tidy--to-margin (&rest _)
  "Show each drawer hidden by `org-tidy' as a mark in the right margin."
  (dolist (item org-tidy-overlays)
    (when-let* ((overlay (and (eq 'property (plist-get item :type)) (plist-get item :ov)))
                (start (overlay-start overlay))
                (_ (not (equal "" (overlay-get overlay 'display)))))
      (overlay-put overlay 'display "")
      (liana-tidy--mark overlay (string-trim (buffer-substring-no-properties start (overlay-end overlay)))))))

(defun liana-tidy--margin ()
  (setq right-margin-width 2)
  (dolist (window (get-buffer-window-list nil nil t)) (set-window-buffer window (current-buffer))))

(defun liana-tidy ()
  "Move the drawers of a note of mine out of its text."
  (when (and (not noninteractive) (liana-note-file-p))
    (liana-tidy--margin)
    (org-tidy-mode)))

(defun liana-tidy--list-p ()
  "Whether this is a daily note or the task list, whose headings are separate entries."
  (and buffer-file-name
       (or (file-equal-p buffer-file-name (liana-tasks-file))
           (file-in-directory-p buffer-file-name (liana-daily-directory)))))

(defun liana-tidy-fold ()
  "Show only the entries of a daily note or the task list."
  (when (liana-tidy--list-p)
    (org-cycle-overview)
    (org-cycle-show-empty-lines 'overview)))

(defun liana-tidy-setup ()
  (advice-add 'org-tidy-buffer :after #'liana-tidy--to-margin)
  (add-hook 'org-mode-hook #'liana-tidy)
  (add-hook 'org-mode-hook #'liana-tidy-fold))

(provide 'liana-tidy)
;;; liana-tidy.el ends here
