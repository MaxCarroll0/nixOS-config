;;; interview.el --- interview session layout  -*- lexical-binding: t; -*-

(defun interview--showing-p (file)
  (seq-some (lambda (window)
              (when-let* ((name (buffer-file-name (window-buffer window))))
                (file-equal-p name file)))
            (window-list (selected-frame) 'no-minibuf)))

(defun interview--layout (file side)
  (unless (interview--showing-p file)
    (delete-other-windows)
    (find-file file)
    (let ((main (selected-window))
          (buffer (funcall side)))
      (when buffer
        (set-window-buffer (split-window-right) buffer))
      (select-window main))))

(defun interview--graphical-frame ()
  (if (window-system (selected-frame))
      (selected-frame)
    (seq-find (lambda (frame) (and (window-system frame) (frame-visible-p frame)))
              (frame-list))))

(defun interview-compile (dir command)
  (when-let* ((frame (interview--graphical-frame)))
    (select-frame-set-input-focus frame))
  (let* ((root (file-name-as-directory (expand-file-name dir)))
         (default-directory root)
         (compilation-buffer-name-function (lambda (_) "*interview tests*"))
         (compilation-ask-about-save nil)
         (compilation-always-kill t)
         (compilation-save-buffers-predicate
          (lambda ()
            (and buffer-file-name
                 (string-prefix-p root (expand-file-name buffer-file-name))
                 (file-writable-p buffer-file-name)))))
    (compile command)))

(defun interview-open-session (prompt main)
  (when-let* ((frame (interview--graphical-frame)))
    (select-frame-set-input-focus frame))
  (interview--layout main (lambda () (find-file-noselect prompt))))

(provide 'interview)
