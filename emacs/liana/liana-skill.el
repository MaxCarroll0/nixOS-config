;;; liana-skill.el --- Run a Claude skill and reopen it as a chat -*- lexical-binding: t; -*-

(require 'liana-note)

(defcustom liana-skill-model "haiku"
  "Claude model that runs skills."
  :type 'string :group 'liana)

(defconst liana-skill-lines
  "You are a fast line filler. Your first output token is an opening brace. Never reason, plan, weigh or check beforehand: hidden reasoning is discarded and costs me money. Follow the skill my request names and write only its lines."
  "System prompt of skills that answer with lines to choose from.")

(defconst liana-skill-prose
  "You write into the note I am editing. Your first output token is the first word of that text. Never reason, plan or check beforehand: hidden reasoning is discarded and costs me money. Follow the skill my request names and write only the text it asks for."
  "System prompt of skills that write text into a note.")

(defconst liana-skill-settings
  (json-serialize '(:claudeMdExcludes ["**/CLAUDE.md" "**/rules/*.md"]))
  "Settings that leave my general rules out of skills that run in the background.")

(cl-defstruct liana-run
  session skill process items (text "") (pending "") status error
  on-text on-item on-done)

(defvar liana-runs nil
  "Skill runs since Emacs started, newest first.")

(defun liana-run-by-session (session)
  (seq-find (lambda (run) (equal session (liana-run-session run))) liana-runs))

(defun liana-skill--line (run line)
  (when-let* ((item (and (string-prefix-p "{" (string-trim-left line))
                         (ignore-errors
                           (json-parse-string line :object-type 'plist
                                              :array-type 'list :null-object nil
                                              :false-object nil)))))
    (setf (liana-run-items run) (append (liana-run-items run) (list item)))
    (when (liana-run-on-item run) (funcall (liana-run-on-item run) item))))

(defun liana-skill--text (run text)
  (setf (liana-run-text run) (concat (liana-run-text run) text))
  (when (liana-run-on-text run) (funcall (liana-run-on-text run) text))
  (let ((lines (split-string (concat (liana-run-pending run) text) "\n")))
    (setf (liana-run-pending run) (car (last lines)))
    (dolist (line (butlast lines)) (liana-skill--line run line))))

(defun liana-skill--event (run event)
  (pcase (plist-get event :type)
    ("stream_event"
     (let* ((inner (plist-get event :event))
            (delta (plist-get inner :delta)))
       (when (and (equal "content_block_delta" (plist-get inner :type))
                  (equal "text_delta" (plist-get delta :type)))
         (liana-skill--text run (plist-get delta :text)))))
    ("result"
     (when (eq t (plist-get event :is_error))
       (setf (liana-run-error run) (or (plist-get event :result) "Claude failed"))))))

(defun liana-skill--filter (run)
  (let ((rest ""))
    (lambda (_process output)
      (let ((lines (split-string (concat rest output) "\n")))
        (setq rest (car (last lines)))
        (dolist (line (butlast lines))
          (when-let* ((event (ignore-errors
                               (json-parse-string line :object-type 'plist
                                                  :null-object nil :false-object nil))))
            (liana-skill--event run event)))))))

(defun liana-skill--sentinel (run)
  (lambda (process _event)
    (unless (process-live-p process)
      (liana-skill--line run (liana-run-pending run))
      (unless (or (zerop (process-exit-status process)) (liana-run-error run))
        (setf (liana-run-error run)
              (format "Claude stopped (%s)" (process-exit-status process))))
      (unless (eq 'stopped (liana-run-status run))
        (setf (liana-run-status run) (if (liana-run-error run) 'failed 'done)))
      (when (liana-run-error run)
        (message "Liana: %s: %s" (liana-run-skill run) (liana-run-error run)))
      (when (liana-run-on-done run) (funcall (liana-run-on-done run) run)))))

(cl-defun liana-skill-run (skill &key input on-text on-item on-done)
  "Run SKILL on INPUT in the background.
ON-TEXT receives text as it is written, ON-ITEM each complete line that is a
JSON object, and ON-DONE the finished run."
  (let* ((session (org-id-uuid))
         (run (make-liana-run :session session :skill skill :status 'running
                              :on-text on-text :on-item on-item :on-done on-done))
         (default-directory liana-directory)
         (process-environment
          (cons (concat "OTEL_RESOURCE_ATTRIBUTES=usage.category=liana/" skill)
                process-environment)))
    (push run liana-runs)
    (setf (liana-run-process run)
          (make-process
           :name (concat "liana-" skill)
           :command (list "claude" "-p" "--session-id" session
                          "--model" liana-skill-model "--effort" "low"
                          "--system-prompt" (if on-item liana-skill-lines liana-skill-prose)
                          "--settings" liana-skill-settings
                          "--output-format" "stream-json" "--include-partial-messages"
                          "--verbose" "--tools" "" "--strict-mcp-config")
           :connection-type 'pipe
           :coding 'utf-8-unix
           :noquery t
           :filter (liana-skill--filter run)
           :sentinel (liana-skill--sentinel run)
           :stderr (get-buffer-create " *liana-skill-errors*")))
    (process-send-string (liana-run-process run)
                         (format "/%s %s\n" skill (or input "")))
    (process-send-eof (liana-run-process run))
    run))

(defun liana-skill-stop (run)
  (when (process-live-p (liana-run-process run))
    (setf (liana-run-status run) 'stopped)
    (delete-process (liana-run-process run))))

(defun liana-window (&rest arguments)
  "Run the window script with ARGUMENTS, outside Emacs's own service."
  (let ((default-directory liana-directory))
    (apply #'call-process "liana-window" nil 0 nil arguments)))

(defun liana-skill-chat (run &optional beside)
  "Continue RUN as an ordinary Claude chat, floating or next to the buffer BESIDE."
  (when (process-live-p (liana-run-process run))
    (user-error "Liana: %s is still working" (liana-run-skill run)))
  (apply #'liana-window "chat" "--resume" (liana-run-session run)
         (and beside (list "--beside" beside))))

(defun liana-skill-open (skill)
  "Start SKILL as a Claude chat in a floating terminal."
  (liana-window "chat" "--skill" skill))

(defun liana-evening-review ()
  "Go over today's tasks with Claude."
  (interactive)
  (liana-skill-open "evening-review"))

(defun liana-break-down ()
  "Split a task or plan what follows it with Claude."
  (interactive)
  (liana-skill-open "task-infer"))

(defun liana-brainstorm ()
  "Brainstorm with Claude in a floating terminal."
  (interactive)
  (liana-window "chat"))

(provide 'liana-skill)
;;; liana-skill.el ends here
