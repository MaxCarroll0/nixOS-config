;;; liana-capture.el --- Fleeting notes, scratch and tasks with their context -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-part)
(require 'org-capture)

(declare-function liana-sync "liana-sync")
(declare-function liana-blacklisted-p "liana-stubs")
(declare-function meow-insert "meow-command")

;;; Context

(defun liana--git (file)
  (when-let* ((root (locate-dominating-file file ".git")))
    (let* ((head (expand-file-name ".git/HEAD" root))
           (text (and (file-readable-p head)
                      (with-temp-buffer (insert-file-contents head)
                                        (string-trim (buffer-string))))))
      (list :root (file-name-nondirectory (directory-file-name root))
            :branch (and text (string-match "ref: refs/heads/\\(.*\\)" text)
                         (match-string 1 text))))))

(defun liana--emacs-context (buffer)
  (with-current-buffer buffer
    (let ((git (and buffer-file-name (liana--git buffer-file-name))))
      `(("BUFFER" . ,(buffer-name))
        ("FILE" . ,(and buffer-file-name
                        (format "[[file:%s]]" (abbreviate-file-name buffer-file-name))))
        ("MAJOR_MODE" . ,(symbol-name major-mode))
        ("PROJECT" . ,(plist-get git :root))
        ("GIT_BRANCH" . ,(plist-get git :branch))))))

(defun liana--incognito-p (window)
  (string-match-p "incognito" (downcase (concat (plist-get window :title) " "
                                                (plist-get window :class)))))

(defun liana--window-context (window)
  "Context fields of WINDOW, a plist with :class, :title and :workspace."
  (let ((hidden (or (liana--incognito-p window)
                    (liana-blacklisted-p 'window window))))
    `(("APP" . ,(plist-get window :class))
      ("TITLE" . ,(and (not hidden) (plist-get window :title)))
      ("WORKSPACE" . ,(plist-get window :workspace)))))

(defun liana-context (&optional window buffer)
  "What I was doing, as an alist: WINDOW from Hyprland, BUFFER from Emacs."
  (seq-filter
   (lambda (field) (and (stringp (cdr field)) (not (string-blank-p (cdr field)))))
   (append
    (and window (liana--window-context window))
    (and (buffer-live-p buffer)
         (or (null window)
             (string-prefix-p "emacs" (downcase (or (plist-get window :class) ""))))
         (liana--emacs-context buffer))
    `(("SYSTEM" . ,(system-name))))))

(defun liana-context-drawer (context)
  (concat ":CONTEXT:\n"
          (mapconcat (lambda (field)
                       (format "# %s: %s\n" (car field)
                               (replace-regexp-in-string "[\n\r]+" " " (cdr field))))
                     context)
          ":END:\n"))

;;; The daily note

(defun liana-daily-file (&optional time)
  "The daily note for TIME, created when missing."
  (let* ((day (liana-day time))
         (file (expand-file-name (concat day ".org") (liana-daily-directory))))
    (unless (file-exists-p file)
      (liana-write-new-file
       file (format ":PROPERTIES:\n:ID:       daily-%s\n:END:\n#+title: %s\n#+filetags: :daily:private:\n\n"
                    day day)))
    file))

(defun liana-daily ()
  "Open today's daily note."
  (interactive)
  (find-file (liana-daily-file)))

(defun liana--goto-daily ()
  (set-buffer (find-file-noselect (liana-daily-file)))
  (widen)
  (goto-char (point-max)))

(defun liana--goto-tasks ()
  (set-buffer (find-file-noselect (liana-tasks-file)))
  (widen)
  (goto-char (point-max)))

;;; Capture

(defvar liana--pending-context nil
  "Context for the capture being started.")

(defun liana-stamp (class context)
  "Turn the heading at point into a note of CLASS with CONTEXT."
  (org-back-to-heading t)
  (org-id-get-create)
  (liana-set-class class)
  (unless (org-entry-get (point) "CREATED")
    (org-entry-put (point) "CREATED" (liana-timestamp)))
  (when context
    (save-excursion
      (org-end-of-meta-data)
      (unless (bolp) (insert "\n"))
      (insert (liana-context-drawer context)))))

(defun liana--capture-empty-p ()
  (string-blank-p
   (replace-regexp-in-string "\\`\\*+ *\\(?:TODO\\)?" ""
                             (buffer-substring-no-properties (point-min) (point-max)))))

(defun liana--repair-capture-heading (class)
  "Make the first line a heading again after a save stripped its last space."
  (goto-char (point-min))
  (cond ((looking-at (if (equal class "task") "\\*+\\(?: TODO\\)?\\([^* \n]\\)" "\\*+\\([^* \n]\\)"))
         (goto-char (match-beginning 1))
         (insert " "))
        ((looking-at "\\*+$") (goto-char (match-end 0)) (insert " "))
        ((not (org-at-heading-p)) (insert "* ")))
  (goto-char (point-min)))

;;; Embedded notes

(defvar-local liana--embedded nil
  "Where the embedded notes of the note being written start.")

(defun liana--entry-top-p ()
  "Whether the heading at point is a whole entry rather than something inside one."
  (or (and (liana-note-class) (= 1 (org-current-level)) (not (org-entry-get (point-min) "CLASS")))
      (and (bound-and-true-p org-capture-mode) (= (point) (point-min)))))

(defun liana--embedded-p ()
  "Whether the heading at point is an embedded note."
  (and (not (liana--entry-top-p))
       (or (org-id-get)
           (seq-some (lambda (marker) (= (point) (save-excursion (goto-char marker) (pos-bol)))) liana--embedded))
       t))

(defun liana--show-embedded ()
  "Mark the embedded notes in this buffer with a diamond."
  (remove-overlays nil nil 'liana-embedded t)
  (save-excursion
    (goto-char (point-min))
    (while (re-search-forward org-outline-regexp-bol nil t)
      (let ((end (match-end 0)))
        (goto-char (match-beginning 0))
        (when (liana--embedded-p)
          (let ((overlay (make-overlay (point) end)))
            (overlay-put overlay 'liana-embedded t)
            (overlay-put overlay 'evaporate t)
            (overlay-put overlay 'after-string (propertize "◇ " 'face 'shadow))))
        (goto-char end)))))

(defun liana--mark-embedded ()
  "Make the heading at point an embedded note, which gets its ID once it is saved."
  (if (bound-and-true-p org-capture-mode) (push (copy-marker (pos-bol) t) liana--embedded)
    (org-id-get-create)))

(defun liana--embedded-place (nested)
  "Go where an embedded note belongs and return its stars and whether it is a task."
  (if (org-before-first-heading-p)
      (progn (goto-char (point-max)) (list "*" nil))
    (org-back-to-heading t)
    (prog1 (list (make-string (+ (org-current-level) (if (or nested (liana--entry-top-p)) 1 0)) ?*)
                 (org-get-todo-state))
      (goto-char (save-excursion (org-end-of-subtree t) (point))))))

(defun liana--insert-embedded (title body nested)
  "Add an embedded note with TITLE and BODY, leaving point after its title."
  (pcase-let ((`(,stars ,task) (liana--embedded-place nested)))
    (unless (bolp) (insert "\n"))
    (insert stars " " (if task "TODO " "") title)
    (save-excursion
      (unless (string-empty-p body) (insert "\n" body))
      (unless (or (eobp) (looking-at-p "\n")) (insert "\n")))
    (save-excursion (org-back-to-heading t) (liana--mark-embedded))))

(defun liana--list-entries (text)
  "The items of the list TEXT as (TITLE . BODY), or nil when it is no list."
  (let ((item "^\\(?:[-+]\\|[0-9]+[.)]\\) +\\(?:\\[[ X-]\\] +\\)?") (text (string-trim text "\n+")))
    (when (string-match-p (concat "\\`" (substring item 1)) text)
      (mapcar (lambda (entry)
                (let ((lines (split-string entry "\n")))
                  (cons (string-trim (car lines))
                        (string-trim-right (replace-regexp-in-string "^  " "" (string-join (cdr lines) "\n"))))))
              (split-string text item t)))))

(defun liana--embed-region (beg end)
  "Turn the headings, list items or text between BEG and END into embedded notes."
  (goto-char beg)
  (goto-char (pos-bol))
  (let ((last (copy-marker end)) headings)
    (save-excursion
      (while (re-search-forward org-outline-regexp-bol last t)
        (save-excursion
          (goto-char (pos-bol))
          (unless (liana--entry-top-p) (push (point-marker) headings)))))
    (if headings
        (dolist (heading headings) (save-excursion (goto-char heading) (unless (liana--embedded-p) (liana--mark-embedded))))
      (when (org-at-heading-p) (user-error "This is the note itself"))
      (let* ((text (buffer-substring-no-properties (point) last))
             (lines (split-string (string-trim text) "\n")))
        (when (string-blank-p text) (user-error "Nothing selected"))
        (delete-region (point) last)
        (when (and (bolp) (looking-at-p "\n")) (delete-char 1))
        (unless (bobp) (backward-char))
        (dolist (entry (or (liana--list-entries text) (list (cons (car lines) (string-join (cdr lines) "\n")))))
          (liana--insert-embedded (car entry) (cdr entry) nil))))))

(defun liana-new-embedded (&optional nested)
  "Write a note inside this one, or turn the selection into notes inside this one.
Each selected heading or list item becomes a note; other text becomes one, titled by its first line.
Inside an embedded note, start the next one; with NESTED, one inside it.
Next to a task, or in one, it is a task too.  Any other heading stays a mere section."
  (interactive "P")
  (if (not (use-region-p))
      (progn (liana--insert-embedded "" "" nested)
             (when (bound-and-true-p meow-mode) (meow-insert)))
    (let ((beg (region-beginning)) (end (region-end)))
      (deactivate-mark)
      (liana--embed-region beg end)))
  (liana--show-embedded))

(defun liana-note-here ()
  "Make the loose task or plain heading at point a note where it stands."
  (interactive)
  (org-back-to-heading t)
  (when (org-id-get) (user-error "This is a note already"))
  (liana-stamp (if (and (= 1 (org-current-level)) (file-in-directory-p buffer-file-name (liana-daily-directory)))
                   "fleeting"
                 (if (org-get-todo-state) "task" "fleeting"))
               nil)
  (liana-part-link-embedded)
  (liana--show-embedded))

(defun liana--insert-task (title stars whole)
  "Write the task TITLE with STARS at the end of the entry at point, as a part of WHOLE if any."
  (save-excursion
    (org-end-of-subtree t)
    (insert "\n" stars " TODO " title)
    (liana-stamp "task" nil)
    (when whole (liana-part-link (car whole) (cdr whole)))))

(defun liana-add-part (title)
  "Add the task TITLE as a part of the one at point."
  (org-back-to-heading t)
  (unless (org-id-get) (liana-note-here))
  (liana--insert-task title (make-string (1+ (org-current-level)) ?*)
                      (cons (org-id-get) (org-get-heading t t t t))))

(defun liana-add-next (title)
  "Add the task TITLE after the one at point, as a part of the same note."
  (org-back-to-heading t)
  (liana--insert-task title (make-string (org-current-level) ?*)
                      (when-let* ((whole (liana-part-of)))
                        (cons whole (save-current-buffer
                                      (save-excursion
                                        (org-with-wide-buffer
                                         (if (and (liana-part-go whole) (not (org-before-first-heading-p)))
                                             (org-get-heading t t t t)
                                           (vulpea-note-title (liana-part-note whole))))))))))

(defun liana-embedded-or-heading ()
  "Write an embedded note in a note of mine, or insert a heading in another Org file."
  (interactive)
  (call-interactively
   (if (or (bound-and-true-p org-capture-mode) (bound-and-true-p liana-scratch-mode)
           (liana-note-file-p (buffer-file-name (buffer-base-buffer))))
       #'liana-new-embedded
     #'org-insert-heading-respect-content)))

(defconst liana--context-regexp "^:CONTEXT:\n\\(?:.*\n\\)*?:END:\n")

(defun liana--own-context ()
  "The context drawer of the note at point, or nil."
  (save-excursion
    (when (re-search-forward liana--context-regexp
                             (save-excursion (or (outline-next-heading) (point-max)) (point)) t)
      (match-string-no-properties 0))))

(defun liana--metadata ()
  "What the note at point records about itself."
  (list :created (org-entry-get (point) "CREATED") :context (liana--own-context)
        :tags (seq-difference (mapcar #'substring-no-properties
                                      (if (org-before-first-heading-p) org-file-tags (org-get-tags nil t)))
                              liana-tagged-classes)))

(defun liana--carry-metadata (metadata class)
  "Give the embedded note at point the METADATA of the note around it, and CLASS."
  (org-id-get-create)
  (org-entry-put (point) "CLASS" class)
  (when-let* ((created (and (not (org-entry-get (point) "CREATED")) (plist-get metadata :created))))
    (org-entry-put (point) "CREATED" created))
  (when-let* ((context (and (not (liana--own-context)) (plist-get metadata :context))))
    (save-excursion
      (org-end-of-meta-data)
      (unless (bolp) (insert "\n"))
      (insert context))))

(defun liana--take-metadata (class)
  "Give the embedded note at point, about to leave, what the note it is part of records."
  (when-let* ((_ (liana--embedded-p))
              (whole (liana-part-of))
              (metadata (save-current-buffer
                          (save-excursion (org-with-wide-buffer (and (liana-part-go whole) (liana--metadata)))))))
    (liana--carry-metadata metadata class)
    (org-set-tags (seq-union (org-get-tags nil t) (plist-get metadata :tags)))))

(defun liana--settle-embedded (&optional class plain)
  "Give each embedded note of the entry at point an ID and its link to the entry.
With CLASS, that of the entry, it also gets the metadata of the entry and becomes a
task, unless PLAIN."
  (org-back-to-heading t)
  (let ((metadata (liana--metadata)) (top (point-marker)))
    (org-map-entries (lambda ()
                       (when (and (/= (point) top) (liana--embedded-p))
                         (unless (or (null class) plain (org-get-todo-state)) (org-todo "TODO"))
                         (if class (liana--carry-metadata metadata class) (org-id-get-create))))
                     nil 'tree)
    (set-marker top nil)))

(defun liana--show-embedded-later ()
  (when (and (not noninteractive) (liana-note-file-p)) (liana--show-embedded)))

(defun liana--finish-capture ()
  "Add class, ID and context once the text is written, or drop an empty note."
  (when-let* ((class (org-capture-get :liana-class)))
    (cond (org-note-abort)
          ((liana--capture-empty-p) (setq org-note-abort t))
          (t (save-excursion
               (liana--repair-capture-heading class)
               (liana-stamp class (org-capture-get :liana-context))
               (liana--settle-embedded))))))

(defun liana--capture-done ()
  (setq org-note-abort nil)
  (when-let* ((buffer (org-capture-get :buffer))
              (_ (and (org-capture-get :liana-class) (buffer-live-p buffer) (buffer-file-name buffer))))
    (with-current-buffer buffer (vulpea-db-update-file buffer-file-name)))
  (liana--close-frame))

(defun liana--keep-out-later-entries ()
  "End the capture before the last newline, so text added to the file stays outside."
  (when-let* ((end (org-capture-get :end-marker)))
    (set-marker-insertion-type end nil))
  (when (and (= (point-max) (1+ (buffer-size)))
             (eq (char-before (point-max)) ?\n))
    (narrow-to-region (point-min) (1- (point-max)))))

(defun liana--start-capture ()
  (when (org-capture-get :liana-class)
    (liana--keep-out-later-entries)
    (org-capture-put
     :liana-context (or liana--pending-context
                        (liana-context nil (org-capture-get :original-buffer))))
    (when (bound-and-true-p meow-mode) (meow-insert))))

(defun liana-capture (&optional class)
  "Write down a fleeting note, a task, a scratch line or a literature note."
  (interactive)
  (pcase (or class (completing-read "class: " '("fleeting" "task" "scratch" "literature") nil t))
    ("fleeting" (org-capture nil "f"))
    ("task" (org-capture nil "t"))
    ("scratch" (liana-scratch))
    ("literature" (call-interactively #'liana-new-literature-note)))
  (liana-sync))

;;; Scratch

(defun liana-scratch-heading ()
  "Move to today's scratch entry, creating it when missing."
  (liana--goto-daily)
  (goto-char (point-min))
  (let ((found nil))
    (while (and (not found) (outline-next-heading))
      (setq found (and (equal "scratch" (liana-note-class))
                       (not (member org-archive-tag (org-get-tags nil t))))))
    (unless found
      (liana-next-entry)
      (insert "* Scratch\n")
      (forward-line -1)
      (liana-stamp "scratch" nil)
      (save-buffer))))

(defvar liana-scratch-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'liana-scratch-close)
    (define-key map (kbd "C-c C-k") #'liana-scratch-close)
    map))

(define-minor-mode liana-scratch-mode
  "Today's scratchpad: \\[liana-scratch-close] saves and closes."
  :lighter " Scratch"
  (when liana-scratch-mode
    (setq header-line-format
          (substitute-command-keys
           "Scratchpad. \\<liana-scratch-mode-map>\\[liana-scratch-close] saves and closes."))))

(defun liana-scratch ()
  "Write in today's scratchpad."
  (interactive)
  (let (base beg end)
    (save-current-buffer
      (liana-scratch-heading)
      (setq base (current-buffer)
            end (save-excursion (org-end-of-subtree t t) (point))
            beg (save-excursion (org-end-of-meta-data t) (min (point) end))))
    (let ((name "*Liana Scratch*"))
      (when-let* ((old (get-buffer name))) (kill-buffer old))
      (switch-to-buffer (make-indirect-buffer base name t))
      (narrow-to-region beg end)
      (org-fold-show-all)
      (goto-char (point-max))
      (unless (bolp) (insert "\n"))
      (liana-scratch-mode 1)
      (when (bound-and-true-p meow-mode) (meow-insert)))))

(defun liana-scratch-close ()
  "Save the scratchpad and close it."
  (interactive)
  (let ((base (buffer-base-buffer)))
    (goto-char (point-max))
    (unless (bolp) (insert "\n"))
    (kill-buffer)
    (when base (with-current-buffer base (save-buffer)))
    (liana--close-frame)))

(defun liana-scratch-line-p ()
  "Whether point is on text written in a scratch entry."
  (unless (org-before-first-heading-p)
    (let ((line (pos-bol)))
      (save-excursion
        (org-back-to-heading t)
        (and (equal "scratch" (liana-note-class))
             (progn (org-end-of-meta-data t) (<= (point) line))
             (not (save-excursion (goto-char line) (looking-at-p "\\s-*$"))))))))

(defun liana-new-from-scratch (class)
  "Make a new note of CLASS from the region or line of a scratch entry."
  (interactive (list (completing-read "class: " '("fleeting" "task" "final") nil t nil nil "fleeting")))
  (unless (liana-scratch-line-p)
    (user-error "Move to a line of the scratchpad first"))
  (let* ((text (string-trim
                (if (use-region-p)
                    (buffer-substring-no-properties (region-beginning) (region-end))
                  (buffer-substring-no-properties (pos-bol) (pos-eol)))))
         (text (replace-regexp-in-string "\\`[-+] +" "" text))
         (lines (split-string text "\n"))
         (title (string-trim (car lines)))
         (body (string-trim (string-join (cdr lines) "\n")))
         (source (save-excursion (org-back-to-heading t) (org-id-get-create)))
         (origin (format "From [[id:%s][scratch %s]]." source
                         (file-name-base (or buffer-file-name
                                             (buffer-file-name (buffer-base-buffer)))))))
    (when (string-empty-p title) (user-error "Nothing here to make a note from"))
    (deactivate-mark)
    (setq body (concat (if (string-empty-p body) "" (concat body "\n\n")) origin))
    (prog1 (if (equal class "final")
               (liana-create title class :body body)
             (liana-add-heading title class :body body))
      (message "Liana: made %s note \"%s\"" class title))))

(defun liana-next-entry ()
  "Move to the end of the note, one blank line after its last entry."
  (goto-char (point-max))
  (unless (bolp) (insert "\n"))
  (unless (or (bobp) (save-excursion (forward-line -1) (looking-at-p "[ \t]*$"))) (insert "\n")))

(cl-defun liana-add-heading (title class &key body context)
  "Add TITLE as a heading note of CLASS where that class lives; return its ID."
  (save-current-buffer
    (if (equal class "task") (liana--goto-tasks) (liana--goto-daily))
    (liana-next-entry)
    (insert "* " (if (equal class "task") "TODO " "")
            (replace-regexp-in-string "[\n\r]+" " " title) "\n")
    (unless (or (null body) (string-empty-p body))
      (insert (string-trim-right (replace-regexp-in-string "^\\*" ",*" body)) "\n"))
    (org-back-to-heading t)
    (liana-stamp class context)
    (let ((id (org-id-get)))
      (save-buffer)
      (vulpea-db-update-file buffer-file-name)
      id)))

;;; Floating frames

(defconst liana-frame-title "liana-note")

(defun liana--desktop-colours ()
  "Frame parameters matching the desktop's colour scheme, or nil."
  (ignore-errors
    (let* ((scheme (with-temp-buffer
                     (insert-file-contents
                      (expand-file-name "caelestia/scheme.json"
                                        (or (getenv "XDG_STATE_HOME") "~/.local/state")))
                     (json-parse-buffer :object-type 'plist)))
           (colours (plist-get scheme :colours))
           (hex (lambda (key) (concat "#" (plist-get colours key)))))
      `((background-color . ,(funcall hex :surface))
        (foreground-color . ,(funcall hex :onSurface))
        (cursor-color . ,(funcall hex :primary))
        (background-mode . ,(intern (plist-get scheme :mode)))))))

(defconst liana-frame-padding 14
  "Pixels between the text of a note window and its edges.")

(define-minor-mode liana-window-mode
  "Show the note under one line of help."
  :lighter nil
  (when liana-window-mode
    (display-line-numbers-mode -1)
    (visual-line-mode 1)
    (setq header-line-format
          (concat (propertize " " 'display '(space :align-to 0))
                  (propertize (if liana-scratch-mode
                                  "Scratchpad for today.  C-c C-c saves and closes"
                                "C-c C-c saves, C-c C-k discards.  C-RET: write new embedded note")
                              'face '(:inherit shadow :height 0.9))))))

(defun liana--dress-window ()
  (when (frame-parameter nil 'liana)
    (message nil)
    (liana-window-mode 1)
    (set-face-attribute 'header-line (selected-frame)
                        :background (face-background 'default nil t)
                        :foreground (face-foreground 'default nil t)
                        :box `(:line-width (1 . ,(/ liana-frame-padding 2))
                               :color ,(face-background 'default nil t)))))

(defun liana--close-frame (&rest _)
  "Close the selected frame when it was opened for one note."
  (when (and (frame-parameter nil 'liana) (cdr (frame-list)))
    (set-frame-parameter nil 'liana nil)
    (delete-frame)))

(defun liana--save-closing-frame (frame)
  "Keep what was written in FRAME when the window manager closes it."
  (when (frame-parameter frame 'liana)
    (set-frame-parameter frame 'liana nil)
    (with-current-buffer (window-buffer (frame-selected-window frame))
      (cond ((bound-and-true-p org-capture-mode) (org-capture-finalize))
            (liana-scratch-mode (liana-scratch-close))))))

(defun liana--display ()
  (or (seq-some (lambda (frame)
                  (and (display-graphic-p frame) (frame-parameter frame 'display)))
                (frame-list))
      (getenv "WAYLAND_DISPLAY")
      (user-error "No graphical display for a note window")))

(defun liana--open-note-frame (kind)
  "The frame still writing a note of KIND, or nil."
  (seq-find (lambda (frame)
              (and (equal kind (frame-parameter frame 'liana))
                   (with-current-buffer (window-buffer (frame-selected-window frame))
                     (or (bound-and-true-p org-capture-mode) liana-scratch-mode))))
            (frame-list)))

(defun liana-open-frame (kind &optional window)
  "Open a floating frame for KIND, \"fleeting\" or \"scratch\", or focus the open one."
  (if-let* ((frame (liana--open-note-frame kind)))
      (progn (select-frame-set-input-focus frame) t)
    (liana--make-note-frame kind window)))

(defun liana--make-note-frame (kind window)
  (let* ((buffer (window-buffer (frame-selected-window)))
         (liana--pending-context (liana-context window buffer))
         (frame (make-frame-on-display
                 (liana--display)
                 `((title . ,liana-frame-title) (liana . ,kind)
                   (width . 90) (height . 18) (minibuffer . t)
                   (menu-bar-lines . 0) (tool-bar-lines . 0)
                   (vertical-scroll-bars) (internal-border-width . 0)
                   (left-fringe . ,liana-frame-padding) (right-fringe . ,liana-frame-padding)
                   ,@(liana--desktop-colours)))))
    (select-frame-set-input-focus frame)
    (condition-case err
        (progn
          (pcase kind
            ("fleeting"
             (let ((display-buffer-overriding-action '((display-buffer-same-window))))
               (org-capture nil "f")))
            ("scratch" (liana-scratch))
            (_ (error "Unknown note window: %s" kind)))
          (liana--dress-window)
          (liana-sync)
          t)
      (error (delete-frame frame)
             (signal (car err) (cdr err))))))

(defun liana-decode-window (encoded)
  "The window described by ENCODED, base64 JSON, or nil."
  (ignore-errors
    (json-parse-string (decode-coding-string (base64-decode-string encoded) 'utf-8)
                       :object-type 'plist)))

(defun liana-open-window (kind encoded)
  "Open a note window of KIND over the window ENCODED describes."
  (liana-open-frame kind (liana-decode-window encoded)))

(defun liana-chat-prompt (encoded)
  "Base64 instructions for a brainstorm started over the window ENCODED describes."
  (base64-encode-string
   (encode-coding-string
    (concat
     "This is a brainstorm: open-ended thinking that belongs to no project.\n"
     "The liana skill reaches my notes, and the current directory holds them. Answer in a few "
     "sentences: this is a conversation.\n"
     "I was in:\n"
     (mapconcat (lambda (field) (format "%s: %s\n" (car field) (cdr field)))
                (liana-context (liana-decode-window encoded)
                               (window-buffer (frame-selected-window)))))
    'utf-8)
   t))

(defun liana-capture-setup ()
  (setq org-capture-templates
        (append
         '(("f" "fleeting" entry (function liana--goto-daily) "* %?"
            :liana-class "fleeting" :empty-lines-before 1)
           ("t" "task" entry (function liana--goto-tasks) "* TODO %?"
            :liana-class "task" :empty-lines-before 1)
           ("p" "protocol (browser)" entry (function liana--goto-daily)
            "* %:description\n%:link\n%?" :liana-class "fleeting" :empty-lines-before 1))
         (seq-remove (lambda (template) (member (car template) '("f" "t" "p")))
                     org-capture-templates)))
  (add-hook 'org-mode-hook #'liana--show-embedded-later)
  (add-hook 'org-capture-mode-hook #'liana--start-capture)
  (add-hook 'org-capture-prepare-finalize-hook #'liana--finish-capture)
  (add-hook 'org-capture-after-finalize-hook #'liana--capture-done)
  (add-hook 'delete-frame-functions #'liana--save-closing-frame))

(provide 'liana-capture)
;;; liana-capture.el ends here
