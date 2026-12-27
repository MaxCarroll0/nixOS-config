;;; liana-insert.el --- Stream suggested text into the open note -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-skill)

(defvar liana-suggestion-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-a") #'liana-suggestion-keep)
    (define-key map (kbd "C-c C-k") #'liana-suggestion-undo)
    (define-key map (kbd "C-c C-o") #'liana-suggestion-chat)
    map)
  "Keys active on suggested text.")

(defface liana-suggestion '((t :inherit secondary-selection))
  "Text suggested by Claude and not yet accepted.")

(defun liana-suggestion--header (name state)
  (propertize (format "%s (%s): C-c C-a keep, C-c C-k undo, C-c C-o open as chat\n"
                      name state)
              'face 'shadow))

(defun liana-suggest-start (name)
  "Open a suggestion called NAME at point and return its overlay."
  (unless (bolp) (insert "\n"))
  (let ((overlay (make-overlay (point) (point) nil nil t)))
    (overlay-put overlay 'liana-suggestion name)
    (overlay-put overlay 'face 'liana-suggestion)
    (overlay-put overlay 'keymap liana-suggestion-map)
    (overlay-put overlay 'before-string (liana-suggestion--header name "writing"))
    overlay))

(defun liana-suggest-append (overlay text)
  "Add TEXT to the end of the suggestion in OVERLAY."
  (when-let* ((buffer (overlay-buffer overlay)))
    (with-current-buffer buffer
      (save-excursion
        (save-restriction
          (widen)
          (goto-char (overlay-end overlay))
          (insert text)
          (move-overlay overlay (overlay-start overlay) (point)))))))

(defun liana-suggest-finish (overlay state)
  (when (overlay-buffer overlay)
    (overlay-put overlay 'before-string
                 (liana-suggestion--header (overlay-get overlay 'liana-suggestion) state))))

(defun liana-suggestion--at-point ()
  (or (seq-find (lambda (overlay) (overlay-get overlay 'liana-suggestion))
                (overlays-in (max (point-min) (1- (point)))
                             (min (point-max) (1+ (point)))))
      (user-error "No suggestion here")))

(defun liana-suggestion--stop (overlay)
  (when-let* ((run (overlay-get overlay 'liana-run))) (liana-skill-stop run)))

(defun liana-suggestion-keep ()
  "Accept the suggested text as part of the note."
  (interactive)
  (let ((overlay (liana-suggestion--at-point)))
    (liana-suggestion--stop overlay)
    (delete-overlay overlay)))

(defun liana-suggestion-undo ()
  "Remove the suggested text."
  (interactive)
  (let ((overlay (liana-suggestion--at-point)))
    (liana-suggestion--stop overlay)
    (delete-region (overlay-start overlay) (overlay-end overlay))
    (delete-overlay overlay)))

(defun liana-suggestion-chat ()
  "Discuss the suggested text with Claude."
  (interactive)
  (liana-skill-chat (overlay-get (liana-suggestion--at-point) 'liana-run)))

(defun liana-insert-skill (skill &optional input)
  "Stream the text SKILL writes about INPUT into the note at point."
  (interactive "sskill: ")
  (let* ((overlay (liana-suggest-start skill))
         (run (liana-skill-run
               skill :input input
               :on-text (lambda (text) (liana-suggest-append overlay text))
               :on-done (lambda (run)
                          (liana-suggest-finish
                           overlay (or (liana-run-error run) "finished"))))))
    (overlay-put overlay 'liana-run run)
    run))

(provide 'liana-insert)
;;; liana-insert.el ends here
