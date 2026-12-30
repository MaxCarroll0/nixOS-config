;;; liana-goal.el --- Goals, what serves them, and how active that is -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-part)
(require 'liana-agenda)
(require 'liana-explore)
(require 'liana-theme)
(require 'liana-panel)

(cl-defstruct liana-goal
  note serving open minutes last)

(defun liana-goal-notes ()
  "Goals I have not finished, oldest first."
  (sort (seq-filter (lambda (note) (and (liana-part-goal-p note) (not (liana-part-finished-p note)) (liana-visible-p note)))
                    (liana-part--projects))
        :key (lambda (note) (list (or (cdr (assoc "CREATED" (vulpea-note-properties note))) "") (vulpea-note-title note)))))

(defun liana-goal--linked (note)
  "Notes linked with the goal NOTE in either direction, other than goals."
  (seq-remove #'liana-part-goal-p (liana-explore-links (vulpea-note-id note))))

(defun liana-goal--ids (note serving)
  "IDs of the goal NOTE, the notes SERVING it and everything that is part of them."
  (let ((left (mapcar #'vulpea-note-id (cons note serving))) ids)
    (while left
      (let ((id (pop left)))
        (unless (member id ids)
          (push id ids)
          (setq left (append (liana-part-ids id) left)))))
    ids))

(defun liana-goal-read (items work &optional since)
  "Every goal with what is open among ITEMS and was done for it in WORK, counting time SINCE a day."
  (liana-part-remembering
    (mapcar
     (lambda (note)
       (let* ((serving (liana-goal--linked note))
              (ids (liana-goal--ids note serving))
              (mine-p (lambda (id project) (or (member id ids) (member project ids))))
              (done (seq-filter (lambda (entry) (funcall mine-p (plist-get entry :id) (plist-get entry :project))) work)))
         (make-liana-goal
          :note note :serving serving
          :open (seq-filter (lambda (item)
                              (and (equal "TODO" (plist-get item :todo)) (not (eq t (plist-get item :done)))
                                   (not (equal "someday" (plist-get item :kind)))
                                   (funcall mine-p (plist-get item :id) (plist-get (plist-get item :project) :id))))
                            items)
          :minutes (apply #'+ (mapcar (lambda (entry) (if (and since (string< (plist-get entry :day) since)) 0 (plist-get entry :minutes)))
                                      done))
          :last (car (sort (mapcar (lambda (entry) (plist-get entry :day)) done) :reverse t)))))
     (liana-goal-notes))))

(defun liana-goal-idle-p (goal) (null (liana-goal-open goal)))

(defun liana-goal-reason (goal)
  "How active GOAL is, in a few words."
  (let ((last (liana-goal-last goal)))
    (string-join
     (delq nil
           (list (if (liana-goal-idle-p goal) "nothing active" (format "%d open" (length (liana-goal-open goal))))
                 (if last (format "last worked on %s" (string-trim (format-time-string "%e %b" (org-time-string-to-time last)))) "no work recorded")
                 (when-let* ((serving (seq-filter #'liana-part--project-p (liana-goal-serving goal))))
                   (string-join (mapcar #'vulpea-note-title serving) ", "))))
     ", ")))

(defun liana-goals ()
  "List my goals, those with nothing active first."
  (interactive)
  (liana-panel-open
   (make-liana-panel
    :id "goals" :title "Goals" :acts '(("close" "close"))
    :empty "No goals yet. Tag a note \"a goal\" with C-c C-q."
    :items (mapcar (lambda (goal)
                     (make-liana-offer :text (vulpea-note-title (liana-goal-note goal)) :note (liana-goal-note goal)
                                       :reason (liana-goal-reason goal) :acts '(("open" "open"))))
                   (sort (liana-goal-read (liana-agenda-items t) (liana-theme-work))
                         :key (lambda (goal) (if (liana-goal-idle-p goal) 0 1)))))))

(defun liana-my-goals () "Open one of my goals." (interactive) (liana-panel-from-emacs #'liana-goals))

(provide 'liana-goal)
;;; liana-goal.el ends here
