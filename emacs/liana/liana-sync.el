;;; liana-sync.el --- Keep the notes in step with their git remote -*- lexical-binding: t; -*-

(require 'liana-note)

(declare-function dbus-register-signal "dbus")
(declare-function notifications-notify "notifications")
(declare-function smerge-next "smerge-mode")

(defcustom liana-sync-settle-seconds 20
  "Seconds without a change before changes are committed and pushed."
  :type 'number :group 'liana)

(defcustom liana-sync-retry-seconds 300
  "Seconds before trying again when the remote was unreachable."
  :type 'number :group 'liana)

(defvar liana-sync-status nil
  "Result of the last sync: `ok', `offline', `conflict' or `failed'.")

(defvar liana-sync-finished-functions nil
  "Functions called with the status after each sync.")

(defvar liana-sync--process nil)
(defvar liana-sync--timer nil)
(defvar liana-sync--again nil)

(defconst liana-sync--script "
in_rebase() { [ -d \"$(git rev-parse --git-path rebase-merge)\" ] || [ -d \"$(git rev-parse --git-path rebase-apply)\" ]; }
undecided() { git diff --name-only --diff-filter=U | grep . >/dev/null && git diff -z --name-only --diff-filter=U | xargs -0 grep -lsE '^(<<<<<<<|>>>>>>>) ' >/dev/null; }
if in_rebase; then
  undecided && exit 4
  git add -A || exit 1
  git rebase --continue || exit 4
fi
git add -A || exit 1
git diff --cached --quiet || git commit -q -m \"notes: $LIANA_HOST\" || exit 1
git rev-parse -q --verify '@{upstream}' >/dev/null || exit 0
git fetch -q || exit 3
if ! git merge-base --is-ancestor '@{upstream}' HEAD; then
  if ! git rebase -q '@{upstream}'; then
    in_rebase || exit 5
    [ -n \"$LIANA_KEEP_CONFLICT\" ] || git rebase --abort
    exit 4
  fi
fi
[ \"$(git rev-list --count '@{upstream}..HEAD')\" = 0 ] || git push -q || exit 5
")

(defun liana-sync--environment (keep-conflict)
  (let ((attributes (liana-state-file "gitattributes"))
        (driver (format "%s -Q --batch -l %s -f liana-merge-main %%A %%O %%B"
                        (shell-quote-argument
                         (expand-file-name invocation-name invocation-directory))
                        (shell-quote-argument (locate-library "liana-merge")))))
    (write-region "*.org merge=liana\n" nil attributes nil 'silent)
    (append
     (list "GIT_TERMINAL_PROMPT=0"
           "GIT_EDITOR=true"
           "GIT_SSH_COMMAND=ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=3"
           "GIT_CONFIG_COUNT=3"
           "GIT_CONFIG_KEY_0=merge.liana.driver" (concat "GIT_CONFIG_VALUE_0=" driver)
           "GIT_CONFIG_KEY_1=core.attributesFile" (concat "GIT_CONFIG_VALUE_1=" attributes)
           "GIT_CONFIG_KEY_2=commit.gpgSign" "GIT_CONFIG_VALUE_2=false"
           (concat "LIANA_HOST=" (system-name))
           (concat "LIANA_KEEP_CONFLICT=" (if keep-conflict "1" "")))
     process-environment)))

(defun liana-sync--indirect-p (buffer)
  (seq-some (lambda (other) (eq (buffer-base-buffer other) buffer)) (buffer-list)))

(defun liana-sync-refresh-buffers ()
  "Reread notes that changed on disk and have no unsaved edits."
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer
      (when (and (liana-note-file-p)
                 (not (buffer-modified-p))
                 (not (verify-visited-file-modtime buffer))
                 (file-exists-p buffer-file-name)
                 (not (liana-sync--indirect-p buffer)))
        (revert-buffer t t t)))))

(defun liana-sync-notify (title body)
  (message "Liana: %s" title)
  (unless noninteractive
    (require 'notifications)
    (ignore-errors
      (notifications-notify :app-name "Liana" :title title :body body))))

(defun liana-sync--finish (process _event)
  (unless (process-live-p process)
    (let* ((previous liana-sync-status)
           (output (with-current-buffer (process-buffer process)
                     (string-trim (buffer-string)))))
      (setq liana-sync--process nil
            liana-sync-status (pcase (process-exit-status process)
                                (0 'ok) (3 'offline) (4 'conflict) (5 'behind)
                                (_ 'failed)))
      (kill-buffer (process-buffer process))
      (liana-sync-refresh-buffers)
      (pcase liana-sync-status
        ('offline (liana-sync-soon liana-sync-retry-seconds))
        ('behind (liana-sync-soon))
        ('ok (when (eq previous 'conflict) (message "Liana: both versions combined and synced")))
        ('conflict
         (unless (eq previous 'conflict)
           (liana-sync-notify
            "Two versions of a note"
            "C-c n Y in Emacs combines them.")))
        ('failed
         (unless (eq previous 'failed) (liana-sync-notify "Notes did not sync" output))))
      (run-hook-with-args 'liana-sync-finished-functions liana-sync-status)
      (when liana-sync--again
        (setq liana-sync--again nil)
        (liana-sync-soon)))))

(defun liana-sync-available-p ()
  (file-exists-p (expand-file-name ".git" liana-directory)))

(defun liana-sync (&optional keep-conflict)
  "Commit, pull and push the notes in the background."
  (interactive)
  (when (timerp liana-sync--timer) (cancel-timer liana-sync--timer))
  (setq liana-sync--timer nil)
  (cond
   ((not (liana-sync-available-p)) nil)
   ((process-live-p liana-sync--process) (setq liana-sync--again t) nil)
   (t
    (let ((default-directory liana-directory)
          (process-environment (liana-sync--environment keep-conflict)))
      (setq liana-sync--process
            (make-process :name "liana-sync"
                          :buffer (generate-new-buffer " *liana-sync*")
                          :command (list "sh" "-c" liana-sync--script)
                          :connection-type 'pipe
                          :noquery t
                          :sentinel #'liana-sync--finish))))))

(defun liana-sync-soon (&optional seconds)
  "Sync once nothing has changed for SECONDS."
  (when (liana-sync-available-p)
    (when (timerp liana-sync--timer) (cancel-timer liana-sync--timer))
    (setq liana-sync--timer
          (run-with-timer (or seconds liana-sync-settle-seconds) nil #'liana-sync))))

(defun liana-sync--undecided ()
  "Notes holding two versions of a passage."
  (let ((default-directory liana-directory))
    (mapcar #'expand-file-name
            (seq-filter
             (lambda (file)
               (and (file-exists-p file)
                    (with-temp-buffer
                      (insert-file-contents file)
                      (re-search-forward "^<<<<<<< " nil t))))
             (process-lines-ignore-status "git" "-c" "core.quotePath=false"
                                          "diff" "--name-only" "--diff-filter=U")))))

(defun liana-sync-resolve ()
  "Show the two versions of a note, to be combined and saved."
  (interactive)
  (unless (liana-sync--undecided)
    (while (process-live-p liana-sync--process)
      (accept-process-output liana-sync--process 0.1))
    (let ((process (liana-sync 'keep-conflict)))
      (while (process-live-p process) (accept-process-output process 0.1))))
  (if-let* ((file (car (liana-sync--undecided))))
      (progn
        (liana-sync-refresh-buffers)
        (find-file file)
        (goto-char (point-min))
        (smerge-mode 1)
        (smerge-next)
        (setq header-line-format
              (substitute-command-keys
               "Two versions. \\<smerge-mode-map>\\[smerge-keep-upper] keeps the other computer's, \\[smerge-keep-lower] this one's, \\[smerge-keep-all] both. Save when done.")))
    (message "Liana: nothing to combine")))

(defun liana-sync--after-save ()
  (cond ((not (liana-note-file-p)))
        ((not (eq 'conflict liana-sync-status)) (liana-sync-soon))
        ((save-excursion (goto-char (point-min)) (re-search-forward "^<<<<<<< " nil t)))
        (t (kill-local-variable 'header-line-format)
           (liana-sync-soon 1))))

(defun liana-sync--after-index (_path _count)
  (unless (or (timerp liana-sync--timer) (process-live-p liana-sync--process))
    (liana-sync-soon)))

(defun liana-sync--after-sleep (starting)
  (unless starting (liana-sync-soon 10)))

(defun liana-sync-setup ()
  (add-hook 'after-save-hook #'liana-sync--after-save)
  (add-hook 'vulpea-db-updated-functions #'liana-sync--after-index)
  (require 'dbus)
  (ignore-errors
    (dbus-register-signal :system "org.freedesktop.login1" "/org/freedesktop/login1"
                          "org.freedesktop.login1.Manager" "PrepareForSleep"
                          #'liana-sync--after-sleep))
  (liana-sync-soon 5))

(provide 'liana-sync)
;;; liana-sync.el ends here
