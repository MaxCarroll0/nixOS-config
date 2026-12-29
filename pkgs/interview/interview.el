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

(defun interview--session-frames ()
  (seq-filter (lambda (frame) (frame-parameter frame 'interview-session)) (frame-list)))

(defun interview--session-root (dir)
  (file-name-as-directory (file-truename dir)))

(defun interview--session-frame (dir)
  (let ((root (interview--session-root dir)))
    (seq-find (lambda (frame) (equal (frame-parameter frame 'interview-session) root))
              (interview--session-frames))))

(defun interview--graphical-frame ()
  (or (car (interview--session-frames))
      (and (window-system (selected-frame)) (selected-frame))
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
  (let* ((root (interview--session-root (file-name-directory main)))
         (frame (or (interview--session-frame root) (selected-frame))))
    (set-frame-parameter frame 'interview-session root)
    (dolist (other (remq frame (interview--session-frames)))
      (delete-frame other t))
    (select-frame-set-input-focus frame)
    (interview--layout main (lambda () (find-file-noselect prompt)))))

(defun interview--buffer-path (buffer)
  (with-current-buffer buffer
    (or buffer-file-name
        (and (derived-mode-p 'dired-mode 'compilation-mode) default-directory))))

(defun interview-close-session (dir)
  (let ((root (interview--session-root dir))
        (kill-buffer-query-functions nil))
    (when-let* ((frame (interview--session-frame root)))
      (delete-frame frame t))
    (dolist (buffer (buffer-list))
      (when-let* (((buffer-live-p buffer))
                  (path (interview--buffer-path buffer))
                  ((string-prefix-p root (file-truename path))))
        (with-current-buffer buffer (set-buffer-modified-p nil))
        (kill-buffer buffer)))))

(provide 'interview)
