;;; claude-emacs.el --- The user's live Emacs as Claude Code sees it  -*- lexical-binding: t; -*-

(require 'json)
(require 'seq)
(require 'subr-x)
(require 'pulse)

(defvar claude-emacs--loaded nil)
(setq claude-emacs--loaded load-file-name)

(defconst claude-emacs--text-limit 20000)

(defun claude-emacs--frame ()
  (or (seq-find (lambda (f) (eq (frame-focus-state f) t)) (frame-list))
      (let ((f (selected-frame))) (and (frame-visible-p f) (display-graphic-p f) f))
      (seq-find (lambda (f) (and (frame-visible-p f) (display-graphic-p f) (not (frame-parent f)))) (frame-list))
      (selected-frame)))

(defun claude-emacs--window ()
  (let* ((frame (claude-emacs--frame))
         (win (frame-selected-window frame)))
    (if (window-minibuffer-p win) (or (get-mru-window frame nil t) win) win)))

(defun claude-emacs--line (pos)
  (save-excursion (goto-char pos) (line-number-at-pos)))

(defun claude-emacs--column (pos)
  (save-excursion (goto-char pos) (1+ (current-column))))

(defun claude-emacs--truncate (s)
  (list :text (substring s 0 (min (length s) claude-emacs--text-limit))
        :truncated (> (length s) claude-emacs--text-limit)))

(defun claude-emacs--severity (d)
  (pcase (flymake--lookup-type-property (flymake-diagnostic-type d) 'flymake-category)
    ('flymake-error "error")
    ('flymake-warning "warning")
    (_ "note")))

(defun claude-emacs--diagnostic-counts ()
  (when (bound-and-true-p flymake-mode)
    (let ((counts (list :error 0 :warning 0 :note 0)))
      (dolist (d (flymake-diagnostics))
        (let ((key (intern (concat ":" (claude-emacs--severity d)))))
          (setq counts (plist-put counts key (1+ (plist-get counts key))))))
      counts)))

(defun claude-emacs--region ()
  (when (region-active-p)
    (let ((beg (region-beginning)) (end (region-end)))
      (append (list :start (vector (claude-emacs--line beg) (claude-emacs--column beg))
                    :end (vector (claude-emacs--line end) (claude-emacs--column end)))
              (claude-emacs--truncate (buffer-substring-no-properties beg end))))))

(defun claude-emacs--where (win &optional full)
  (with-current-buffer (window-buffer win)
    (save-excursion
      (goto-char (window-point win))
      (append
       (list :buffer (buffer-name)
             :file buffer-file-name
             :mode (symbol-name major-mode)
             :line (line-number-at-pos)
             :column (1+ (current-column))
             :modified (and buffer-file-name (buffer-modified-p) t)
             :visible (vector (claude-emacs--line (window-start win))
                              (claude-emacs--line (window-end win t))))
       (when full
         (list :defun (ignore-errors (add-log-current-defun))
               :state (and (bound-and-true-p meow-mode) (symbol-name (meow--current-state)))
               :region (claude-emacs--region)
               :diagnostics (claude-emacs--diagnostic-counts)
               :lsp (and (fboundp 'eglot-current-server) (eglot-current-server) t)
               :project (when-let* ((p (project-current)))
                          (expand-file-name (project-root p)))))))))

(defun claude-emacs--buffer (target)
  (cond
   ((or (null target) (equal target "")) (window-buffer (claude-emacs--window)))
   ((get-buffer target))
   ((find-buffer-visiting (expand-file-name target)))
   (t (error "%s is not open in the user's Emacs" target))))

(defun claude-emacs-op-context (_args)
  (let ((win (claude-emacs--window)))
    (list :selected (claude-emacs--where win t)
          :windows (vconcat (mapcar #'claude-emacs--where
                                    (remq win (window-list (window-frame win) 'never)))))))

(defun claude-emacs-op-buffers (_args)
  (let ((shown (mapcar #'window-buffer (window-list-1 nil 'never 'visible))))
    (vconcat
     (seq-keep (lambda (b)
                 (with-current-buffer b
                   (when buffer-file-name
                     (list :file buffer-file-name
                           :buffer (buffer-name)
                           :mode (symbol-name major-mode)
                           :modified (and (buffer-modified-p) t)
                           :visible (and (memq b shown) t)))))
               (buffer-list)))))

(defun claude-emacs-op-status (args)
  (vconcat
   (mapcar (lambda (path)
             (let ((b (find-buffer-visiting (expand-file-name path))))
               (list :path path
                     :open (and b t)
                     :modified (and b (buffer-modified-p b) t))))
           (plist-get args :paths))))

(defun claude-emacs-op-read (args)
  (with-current-buffer (claude-emacs--buffer (plist-get args :target))
    (save-excursion
      (save-restriction
        (widen)
        (let ((offset (max 1 (or (plist-get args :offset) 1)))
              (limit (max 1 (or (plist-get args :limit) 2000))))
          (goto-char (point-min))
          (forward-line (1- offset))
          (let ((beg (point)))
            (forward-line limit)
            (list :buffer (buffer-name)
                  :file buffer-file-name
                  :modified (and buffer-file-name (buffer-modified-p) t)
                  :first offset
                  :total (count-lines (point-min) (point-max))
                  :text (buffer-substring-no-properties beg (point)))))))))

(defun claude-emacs--diagnostics (buf)
  (with-current-buffer buf
    (when (bound-and-true-p flymake-mode)
      (save-restriction
        (widen)
        (mapcar (lambda (d)
                  (let ((beg (flymake-diagnostic-beg d)))
                    (list :file buffer-file-name
                          :buffer (buffer-name)
                          :line (claude-emacs--line beg)
                          :column (claude-emacs--column beg)
                          :severity (claude-emacs--severity d)
                          :message (flymake-diagnostic-text d)
                          :backend (format "%s" (flymake-diagnostic-backend d)))))
                (flymake-diagnostics))))))

(defun claude-emacs-op-diagnostics (args)
  (let ((target (plist-get args :target)))
    (vconcat
     (if (equal target "all")
         (seq-mapcat #'claude-emacs--diagnostics
                     (seq-filter #'buffer-file-name (buffer-list)))
       (claude-emacs--diagnostics (claude-emacs--buffer target))))))

(defun claude-emacs-op-show (args)
  (let* ((win (claude-emacs--window))
         (line (max 1 (or (plist-get args :line) 1)))
         (end-line (max line (or (plist-get args :end_line) line))))
    (with-selected-window win
      (find-file (expand-file-name (plist-get args :file)))
      (widen)
      (goto-char (point-min))
      (forward-line (1- line))
      (when-let* ((col (plist-get args :column))) (move-to-column (1- col)))
      (recenter)
      (pulse-momentary-highlight-region
       (line-beginning-position)
       (save-excursion (forward-line (- end-line line)) (line-end-position))))
    (when (plist-get args :focus)
      (select-frame-set-input-focus (window-frame win)))
    (list :buffer (buffer-name (window-buffer win)) :line line)))

(defun claude-emacs-op-eval (args)
  (with-selected-window (claude-emacs--window)
    (claude-emacs--truncate
     (prin1-to-string
      (eval (car (read-from-string (concat "(progn " (plist-get args :code) "\n)"))) t)))))

(defun claude-emacs--hover-text (contents)
  (cond
   ((null contents) nil)
   ((stringp contents) contents)
   ((vectorp contents) (mapconcat #'claude-emacs--hover-text contents "\n\n"))
   (t (plist-get contents :value))))

(defun claude-emacs--locations (result)
  (vconcat
   (mapcar (lambda (l)
             (let* ((uri (or (plist-get l :uri) (plist-get l :targetUri)))
                    (range (or (plist-get l :range) (plist-get l :targetSelectionRange)))
                    (start (plist-get range :start)))
               (list :file (eglot-uri-to-path uri)
                     :line (1+ (plist-get start :line))
                     :column (1+ (plist-get start :character)))))
           (cond ((null result) nil)
                 ((vectorp result) (append result nil))
                 (t (list result))))))

(defun claude-emacs-op-lsp (args)
  (with-current-buffer (claude-emacs--buffer (plist-get args :target))
    (let ((server (and (fboundp 'eglot-current-server) (eglot-current-server)))
          (kind (plist-get args :kind)))
      (unless server (error "No Eglot server manages %s" (buffer-name)))
      (save-excursion
        (save-restriction
          (widen)
          (goto-char (point-min))
          (forward-line (1- (or (plist-get args :line) 1)))
          (move-to-column (1- (or (plist-get args :column) 1)))
          (let ((params (eglot--TextDocumentPositionParams)))
            (pcase kind
              ("hover"
               (list :hover (claude-emacs--hover-text
                             (plist-get (jsonrpc-request server :textDocument/hover params :timeout 5)
                                        :contents))))
              ("definition"
               (list :locations (claude-emacs--locations
                                 (jsonrpc-request server :textDocument/definition params :timeout 5))))
              ("references"
               (list :locations (claude-emacs--locations
                                 (jsonrpc-request server :textDocument/references
                                                  (append params '(:context (:includeDeclaration t)))
                                                  :timeout 5))))
              (_ (error "Unknown LSP request %s" kind)))))))))

(defun claude-emacs-op-revert (args)
  (vconcat
   (seq-keep (lambda (path)
               (when-let* ((b (find-buffer-visiting (expand-file-name path))))
                 (with-current-buffer b
                   (when (and (not (buffer-modified-p)) (not (verify-visited-file-modtime b)))
                     (revert-buffer t t t)
                     (buffer-name)))))
             (plist-get args :paths))))

(defun claude-emacs-call (op payload)
  "Run operation OP on base64 JSON PAYLOAD and return a base64 JSON reply."
  (base64-encode-string
   (encode-coding-string
    (json-encode
     (condition-case err
         (let ((fn (intern-soft (concat "claude-emacs-op-" op))))
           (unless (fboundp fn) (error "Unknown operation %s" op))
           (list :ok (funcall fn (json-parse-string
                                  (decode-coding-string (base64-decode-string payload) 'utf-8)
                                  :object-type 'plist :null-object nil :false-object nil))))
       (error (list :error (error-message-string err)))))
    'utf-8)
   t))

(provide 'claude-emacs)
;;; claude-emacs.el ends here
