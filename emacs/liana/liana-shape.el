;;; liana-shape.el --- Break a note down, or gather notes into a cluster, by length and meaning -*- lexical-binding: t; -*-

(require 'liana-note)
(require 'liana-part)
(require 'liana-capture)
(require 'liana-explore)
(require 'liana-metadata)
(require 'liana-agenda)
(require 'liana-panel)

(defvar org-semantic-executable)
(declare-function org-get-at-bol "org")

(defconst liana-shape-close 0.21
  "How alike notes are on average, at most 1, to belong together.")

(defconst liana-shape-linked 0.2
  "How much closer a link brings two notes.")

(defconst liana-shape-same 0.6
  "How alike two short notes are to be one note.")

(defconst liana-shape-usual 0.65
  "How alike two passages about one thing usually are.")

(defconst liana-shape-apart 0.57
  "How alike two texts about different things are at most, less if one is short.")

(defconst liana-shape-least 7
  "Fewest words worth a note of their own.")

;;; Meaning as numbers

(defun liana-shape--float (at)
  "The little-endian 32-bit float at AT in a unibyte buffer."
  (let* ((high (char-after (+ at 3))) (middle (char-after (+ at 2)))
         (exponent (logior (ash (logand high 127) 1) (ash middle -7))))
    (if (zerop exponent) 0.0
      (* (if (zerop (logand high 128)) 1 -1)
         (ldexp (1+ (/ (logior (char-after at) (ash (char-after (1+ at)) 8) (ash (logand middle 127) 16)) 8388608.0))
                (- exponent 127))))))

(defun liana-shape--dot (a b)
  (let ((sum 0.0))
    (dotimes (i (length a) sum) (setq sum (+ sum (* (aref a i) (aref b i)))))))

(defun liana-shape--unit (vector)
  (let ((length (sqrt (liana-shape--dot vector vector))))
    (if (zerop length) vector (cl-map 'vector (lambda (x) (/ x length)) vector))))

(defun liana-shape--mean (vectors)
  (let ((sum (make-vector (length (car vectors)) 0.0)) (count (float (length vectors))))
    (dolist (vector vectors) (dotimes (i (length sum)) (aset sum i (+ (aref sum i) (aref vector i)))))
    (cl-map 'vector (lambda (x) (/ x count)) sum)))

(defun liana-shape--vectors-file (directory)
  (car (sort (file-expand-wildcards (expand-file-name ".org-semantic/semantic/*/vectors.f32" directory))
             #'file-newer-than-file-p)))

(defun liana-shape--passages (directory)
  "The indexed passages in DIRECTORY as (PASSAGE . VECTOR)."
  (when-let* ((file (liana-shape--vectors-file directory))
              (passages (with-temp-buffer
                          (insert-file-contents (expand-file-name "chunks.json" (file-name-directory file)))
                          (json-parse-buffer :object-type 'plist :array-type 'list :null-object nil))))
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (insert-file-contents-literally file)
      (let ((size (/ (buffer-size) 4 (length passages))) (at 1))
        (when (= (buffer-size) (* 4 size (length passages)))
          (mapcar (lambda (passage)
                    (let ((vector (make-vector size 0.0)))
                      (dotimes (i size) (aset vector i (liana-shape--float at)) (setq at (+ at 4)))
                      (cons passage vector)))
                  passages))))))

(defvar liana-shape--meanings nil
  "The last answer of `liana-shape-meanings', as (FILE TIME . TABLE).")

(defun liana-shape-meanings ()
  "Table from note ID to what sets its meaning apart from my other notes, a vector."
  (let* ((file (liana-shape--vectors-file liana-directory))
         (time (and file (file-attribute-modification-time (file-attributes file)))))
    (if (and file (equal file (car liana-shape--meanings)) (equal time (cadr liana-shape--meanings)))
        (cddr liana-shape--meanings)
      (let* ((table (make-hash-table :test #'equal))
             (notes (mapcar (lambda (group) (cons (car group) (liana-shape--unit (liana-shape--mean (mapcar #'cdr (cdr group))))))
                            (seq-group-by (lambda (entry) (plist-get (car entry) :id))
                                          (seq-filter (lambda (entry) (plist-get (car entry) :id))
                                                      (and file (liana-shape--passages liana-directory))))))
             (mean (and notes (liana-shape--mean (mapcar #'cdr notes)))))
        (pcase-dolist (`(,id . ,vector) notes)
          (puthash id (liana-shape--unit (cl-map 'vector #'- vector mean)) table))
        (setq liana-shape--meanings (cons file (cons time table)))
        table))))

(defun liana-shape--embed (texts)
  "The meaning of each of TEXTS as a vector, or nil where it is not known."
  (let ((directory (make-temp-file "liana-shape" t)))
    (unwind-protect
        (when (ignore-errors
                (unless (liana-explore--indexed-p) (error "No model on this computer yet"))
                (with-temp-file (expand-file-name "p.org" directory)
                  (seq-do-indexed (lambda (text index) (insert (format "* %d\n%s\n" index text))) texts))
                (zerop (call-process "timeout" nil nil nil "4" (or (bound-and-true-p org-semantic-executable) "org-semantic")
                                     "index" directory)))
          (let ((found (seq-group-by (lambda (entry)
                                       (string-to-number (car (last (split-string (plist-get (car entry) :heading) " > ")))))
                                     (liana-shape--passages directory))))
            (seq-map-indexed (lambda (_ index)
                               (when-let* ((group (cdr (assq index found)))) (liana-shape--unit (liana-shape--mean (mapcar #'cdr group)))))
                             texts)))
      (delete-directory directory t))))

;;; The note or task I am on

(defun liana-shape--subject-here ()
  "The note or task at point as (ID FILE TITLE POS) and whether it is a task, or nil."
  (when (and (derived-mode-p 'org-mode) (buffer-file-name) (liana-note-file-p))
    (org-with-wide-buffer
     (unless (org-before-first-heading-p)
       (org-back-to-heading t)
       (while (and (not (org-id-get)) (not (org-get-todo-state)) (org-up-heading-safe))))
     (if (and (org-at-heading-p) (or (org-id-get) (org-get-todo-state)))
         (list (or (org-id-get) "") buffer-file-name (org-get-heading t t t t) (point) (and (org-get-todo-state) t))
       (goto-char (point-min))
       (when-let* ((id (org-entry-get (point) "ID"))
                   (_ (not (seq-intersection '("daily" "tasks" "plan") org-file-tags))))
         (list id buffer-file-name (or (cadar (org-collect-keywords '("TITLE"))) "") (point) nil))))))

(defun liana-shape--subject ()
  "The note or task I was last on, in a note or in the agenda."
  (seq-some (lambda (buffer)
              (with-current-buffer buffer
                (if (derived-mode-p 'org-agenda-mode)
                    (when-let* ((marker (or (org-get-at-bol 'org-hd-marker) (org-get-at-bol 'org-marker)))
                                (_ (marker-buffer marker)))
                      (org-with-point-at marker (liana-shape--subject-here)))
                  (liana-shape--subject-here))))
            (buffer-list)))

(defun liana-shape--subject-of (note)
  (list (vulpea-note-id note) (vulpea-note-path note) (vulpea-note-title note) (vulpea-note-pos note) nil))

(defun liana-shape--name (subject)
  (org-link-display-format (nth 2 subject)))

;;; Words

(defun liana-shape--count (text)
  (length (split-string (org-link-display-format text) "[^[:alnum:]'’]+" t)))

(defun liana-shape--limit (class)
  (or (cdr (assoc class liana-word-limits)) (cdr (assoc "final" liana-word-limits))))

(defun liana-shape--lengths (notes)
  "Words in the text of each of NOTES, as (NOTE . WORDS)."
  (mapcan (lambda (group)
            (with-temp-buffer
              (insert-file-contents (car group))
              (delay-mode-hooks (org-mode))
              (mapcar (lambda (note)
                        (goto-char (min (max 1 (vulpea-note-pos note)) (point-max)))
                        (pcase-let ((`(,start . ,end) (liana-metadata--text)))
                          (cons note (liana-shape--count (buffer-substring-no-properties start end)))))
                      (cdr group))))
          (seq-group-by #'vulpea-note-path (seq-filter (lambda (note) (file-exists-p (vulpea-note-path note))) notes))))

(defun liana-shape--idea-p (note)
  "Whether NOTE is an idea of mine, not a day, a task, a plan or a list."
  (and (vulpea-note-id note) (liana-visible-p note) (not (vulpea-note-todo note))
       (member (liana-class-of note) '("fleeting" "final" "literature" "relation"))))

(defun liana-shape--ideas () (vulpea-db-query #'liana-shape--idea-p))

(defun liana-shape--long-notes ()
  "Notes over their word limit as (NOTE . WORDS), longest first."
  (sort (seq-filter (lambda (entry) (> (cdr entry) (liana-shape--limit (liana-class-of (car entry)))))
                    (liana-shape--lengths
                     (seq-remove (lambda (note)
                                   (or (assoc "IGNORE_LENGTH_LIMIT" (vulpea-note-properties note))
                                       (< (or (file-attribute-size (file-attributes (vulpea-note-path note))) 0) 500)))
                                 (liana-shape--ideas))))
        :key #'cdr :reverse t))

;;; Where a text comes apart

(defconst liana-shape--item "^\\(?:[-+]\\|[0-9]+[.)]\\) +\\(?:\\[\\([ X-]\\)\\] +\\)?")

(defun liana-shape--units (text)
  "The paragraphs and list items of TEXT."
  (let (units lines block)
    (cl-flet ((close () (when lines (push (string-join (nreverse lines) "\n") units) (setq lines nil))))
      (dolist (line (split-string text "\n"))
        (cond (block (push line lines))
              ((string-blank-p line) (close))
              ((string-match-p liana-shape--item line) (close) (push line lines))
              (t (push line lines)))
        (when (string-match-p "\\`[ \t]*#\\+begin" (downcase line)) (setq block t))
        (when (string-match-p "\\`[ \t]*#\\+end" (downcase line)) (setq block nil)))
      (close))
    (nreverse units)))

(defun liana-shape--alike (vectors from to other end)
  "How alike VECTORS from FROM before TO are to those from OTHER before END: the sum and the number of pairs."
  (let ((sum 0.0) (pairs 0))
    (cl-loop for i from from below to do
             (cl-loop for j from (max other (if (= from other) (1+ i) 0)) below end do
                      (setq sum (+ sum (if (and (aref vectors i) (aref vectors j)) (liana-shape--dot (aref vectors i) (aref vectors j))
                                         liana-shape-usual))
                            pairs (1+ pairs))))
    (cons sum pairs)))

(defun liana-shape--turn (vectors from at to)
  "How much the subject changes at AT between FROM and TO."
  (let ((before (liana-shape--alike vectors from at from at)) (after (liana-shape--alike vectors at to at to))
        (across (liana-shape--alike vectors from at at to)))
    (- (/ (+ (car before) (car after) liana-shape-usual) (+ (cdr before) (cdr after) 1))
       (/ (car across) (cdr across)))))

(defun liana-shape--tree (vectors words limit from to)
  "The best place to cut the units between FROM and TO, and each side of it in turn, as (AT FROM TO LEAST LONG LEFT RIGHT)."
  (let* ((total (lambda (a b) (cl-loop for i from a below b sum (aref words i))))
         (all (funcall total from to)) (long (> all limit)) best)
    (cl-loop for at from (1+ from) below to
             for before = (funcall total from at) for least = (min before (- all before))
             when (>= least liana-shape-least)
             do (let ((score (- (liana-shape--turn vectors from at to) (if long (/ (abs (- all (* 2.0 before))) all 5) 0))))
                  (when (or (null best) (> score (car best))) (setq best (list score at least)))))
    (when best
      (pcase-let ((`(,_ ,at ,least) best))
        (list at from to least long
              (liana-shape--tree vectors words limit from at) (liana-shape--tree vectors words limit at to))))))

(defun liana-shape--apart-p (least before after)
  "Whether texts meaning BEFORE and AFTER, the shorter of LEAST words, are about different things."
  (and before after (< (liana-shape--dot before after) (- liana-shape-apart (* 0.015 (max 0 (- 14 least)))))))

(defun liana-shape--cuts (units words limit)
  "Where to cut UNITS of so many WORDS: where the subject turns, or where a piece is over LIMIT."
  (let* ((vectors (vconcat (or (liana-shape--embed units) (make-list (length units) nil))))
         (tree (liana-shape--tree vectors words limit 0 (length units))) nodes)
    (named-let walk ((node tree)) (when node (push node nodes) (walk (nth 5 node)) (walk (nth 6 node))))
    (let* ((side (lambda (from to) (string-join (seq-subseq units from to) "\n\n")))
           (sides (and nodes (seq-find #'identity vectors)
                       (liana-shape--embed (mapcan (pcase-lambda (`(,at ,from ,to . ,_)) (list (funcall side from at) (funcall side at to))) nodes))))
           (apart (cl-loop for node in nodes for index from 0 by 2
                           when (or (nth 4 node) (liana-shape--apart-p (nth 3 node) (nth index sides) (nth (1+ index) sides)))
                           collect node)))
      (named-let cut ((node tree))
        (when (memq node apart) (append (cut (nth 5 node)) (list (car node)) (cut (nth 6 node))))))))

(defun liana-shape--pieces (text limit task)
  "The pieces TEXT falls into, or nil if it is whole.
The parts of a TASK are the items of its list still to do."
  (let* ((units (liana-shape--units text))
         (items (seq-filter (lambda (unit) (string-match-p (concat "\\`" (substring liana-shape--item 1)) unit)) units)))
    (if (and task items)
        (seq-remove (lambda (unit) (and (string-match liana-shape--item unit) (equal "X" (match-string 1 unit)))) items)
      (when-let* ((_ (cdr units)) (cuts (liana-shape--cuts units (vconcat (mapcar #'liana-shape--count units)) limit)))
        (cl-loop for (from to) on (append (list 0) cuts (list (length units))) while to
                 collect (string-join (seq-subseq units from to) "\n\n"))))))

(defun liana-shape--entry (piece)
  "PIECE as (TITLE . BODY): its first line in a list, else its first sentence, or its start above the whole."
  (let* ((text (string-trim (liana-shape--whole piece)))
         (first (cond ((not (equal text (string-trim piece))) (or (string-search "\n" text) (length text)))
                      ((string-match "[.!?]\\(?:[ \n]\\|\\'\\)" text) (match-end 0))
                      (t (or (string-search "\n\n" text) (length text)))))
         (title (string-trim (replace-regexp-in-string "[ \n]+" " " (substring text 0 first)) nil "[. ]+")))
    (if (<= (length title) 70) (cons title (replace-regexp-in-string "^  " "" (string-trim (substring text first))))
      (cons (concat (replace-regexp-in-string " [^ ]*\\'" "" (substring title 0 60)) "…") text))))

(defun liana-shape--whole (piece)
  "PIECE without the mark of a list item."
  (replace-regexp-in-string (concat "\\`" (substring liana-shape--item 1)) "" piece))

;;; Break down

(defun liana-shape--drop (offer message)
  (liana-panel--drop offer)
  message)

(defun liana-shape--split (subject piece offer)
  "Move PIECE of the note SUBJECT into a note of its own inside it, titled as OFFER says."
  (liana-agenda--edit (seq-take subject 4)
    (when (and (org-at-heading-p) (not (org-id-get))) (liana-note-here))
    (let ((start (point-marker)) (lines (split-string piece "\n\n")) (entry (liana-shape--entry piece)))
      (goto-char (car (liana-metadata--text)))
      (dolist (unit lines)
        (unless (save-excursion (search-forward unit (cdr (liana-shape--bounds start)) t))
          (user-error "That text has changed")))
      (dolist (unit lines)
        (search-forward unit)
        (replace-match "" t t)
        (when (and (bolp) (looking-at "\n+")) (replace-match "")))
      (skip-chars-backward " \t\n")
      (when (looking-at "[ \t\n]*\n\\'") (replace-match "\n"))
      (goto-char start)
      (liana--insert-embedded (if (liana-offer-claude offer) (liana-offer-text offer) (car entry))
                              (if (liana-offer-claude offer) (liana-shape--whole piece) (cdr entry))
                              t)
      (liana-part-link-embedded)
      (set-marker start nil)))
  (liana-shape--drop offer ""))

(defun liana-shape--bounds (marker)
  (save-excursion (goto-char marker) (liana-metadata--text)))

(defun liana-shape--add-part (subject offer)
  "Add the task that Claude suggests in OFFER to SUBJECT."
  (liana-agenda--edit (seq-take subject 4)
    (if (org-at-heading-p) (liana-add-part (liana-offer-text offer))
      (liana--insert-embedded (liana-offer-text offer) "" t))
    (when-let* ((effort (liana-offer-effort offer)))
      (goto-char (save-excursion (if (org-at-heading-p) (org-end-of-subtree t) (goto-char (point-max))) (point)))
      (org-back-to-heading t)
      (org-entry-put (point) "Effort" effort)))
  (liana-shape--drop offer ""))

(defun liana-shape--adopt (subject offer)
  "Make the task of OFFER a part of SUBJECT."
  (let ((task (liana-offer-task offer)))
    (liana-agenda--edit (list (plist-get task :id) (plist-get task :file) (plist-get task :title) (plist-get task :pos))
      (liana-part-link (car subject) (nth 2 subject))))
  (liana-shape--drop offer ""))

(defun liana-shape--like-tasks (subject)
  "Open tasks on their own that are close in meaning to the task SUBJECT."
  (let* ((meanings (liana-shape-meanings)) (mine (gethash (car subject) meanings)))
    (when mine
      (seq-take
       (mapcar #'cdr
               (sort (delq nil (mapcar (lambda (item)
                                         (when-let* ((id (plist-get item :id)) (_ (not (equal id (car subject))))
                                                     (vector (gethash id meanings)) (alike (liana-shape--dot mine vector))
                                                     (_ (and (>= alike (* 1.5 liana-shape-close)) (liana-plan--open-p item)))
                                                     (_ (org-with-point-at (liana-agenda--find id (plist-get item :file) (plist-get item :title))
                                                          (not (liana-part-of)))))
                                           (cons alike item)))
                                       (liana-agenda-items)))
                     :key #'car :reverse t))
       3))))

(defun liana-shape--piece-offers (subject pieces)
  (mapcar (lambda (piece)
            (let ((paragraphs (length (liana-shape--units piece))))
              (make-liana-offer
               :text (car (liana-shape--entry piece)) :piece piece
               :reason (concat (if (< 1 paragraphs) (format "%d paragraphs, " paragraphs) "") (format "%d words" (liana-shape--count piece)))
               :acts `(("part" ,(if (nth 4 subject) "make it a task" "make it a note")
                        ,(lambda (offer) (liana-shape--split subject piece offer)))))))
          pieces))

(defun liana-shape--long-offers ()
  (mapcar (lambda (entry)
            (let ((note (car entry)))
              (make-liana-offer
               :text (vulpea-note-title note) :note note
               :reason (format "%d words, %d is the most" (cdr entry) (liana-shape--limit (liana-class-of note)))
               :acts `(("open" "open")
                       ("split" "break down" ,(lambda (_) (liana-shape--break (liana-shape--subject-of note))))))))
          (seq-take (liana-shape--long-notes) 5)))

(defun liana-shape--text (subject)
  (save-current-buffer
    (save-excursion
      (let ((marker (apply #'liana-agenda--find (seq-take subject 4))))
        (set-buffer (marker-buffer marker))
        (org-with-wide-buffer
         (goto-char marker)
         (pcase-let ((`(,start . ,end) (liana-metadata--text)))
           (cons (string-trim (buffer-substring-no-properties start end))
                 (or (liana-note-class) "fleeting"))))))))

(defun liana-shape--break (subject)
  "Show how SUBJECT could be broken down, or else which notes are too long."
  (pcase-let* ((`(,text . ,class) (and subject (liana-shape--text subject)))
               (task (nth 4 subject))
               (pieces (and subject (liana-shape--pieces text (liana-shape--limit class) task)))
               (alike (and task (liana-shape--like-tasks subject)))
               (long (unless (or pieces task) (liana-shape--long-offers))))
    (liana-panel-open
     (make-liana-panel
      :id "breakdown"
      :title (cond ((or pieces task) (format "Break down \"%s\"" (liana-shape--name subject)))
                   (subject (format "\"%s\" is about one thing. Longer notes:" (liana-shape--name subject)))
                   (t "Notes that are too long"))
      :empty (cond (task "It has no list or separate paragraphs to split.") (t "None."))
      :acts (append (and (or pieces task) '(("ask" "✦"))) '(("close" "close")))
      :items (append (liana-shape--piece-offers subject pieces)
                     (mapcar (lambda (item)
                               (make-liana-offer :text (liana-panel--about item) :task item :reason "a similar task"
                                                 :acts `(("adopt" "make it a part" ,(lambda (offer) (liana-shape--adopt subject offer))))))
                             alike)
                     long)
      :idea-acts (and subject `(("part" "add" ,(lambda (offer) (liana-shape--add-part subject offer))) ("reject" "no")))
      :skill (and (or pieces task) "task-infer")
      :input (lambda (panel done)
               (funcall done (format "## The %s: %s\n%s\n\n## Parts it has already\n%s\n\n## Pieces\n%s\n" (if task "task" "note") (liana-shape--name subject) text
                                     (mapconcat (lambda (id) (concat "- " (vulpea-note-title (liana-part-note id)) "\n")) (liana-part-ids (car subject)) "")
                                     (mapconcat (lambda (offer)
                                                  (setf (liana-offer-ref offer) (concat "P" (substring (liana-offer-ref offer) 1)))
                                                  (format "%s | %s" (liana-offer-ref offer) (liana-offer-text offer)))
                                                (seq-filter #'liana-offer-piece (liana-panel-items panel)) "\n"))))))))

(defun liana-shape-break-down ()
  "Show how to break down the note or task I am on, by its lists, meaning and length."
  (interactive)
  (liana-shape--break (liana-shape--subject)))

;;; Clusters

(defun liana-shape--linked-p (a b)
  "Whether one of the notes A and B links to the other."
  (cl-flet ((to (from id) (seq-some (lambda (link) (equal id (plist-get link :dest))) (vulpea-note-links from))))
    (or (to a (vulpea-note-id b)) (to b (vulpea-note-id a)))))

(defun liana-shape--closeness (a b meanings)
  (+ (if-let* ((one (gethash (vulpea-note-id a) meanings)) (other (gethash (vulpea-note-id b) meanings))) (liana-shape--dot one other) 0)
     (if (liana-shape--linked-p a b) liana-shape-linked 0)))

(defun liana-shape--grow (seeds notes &optional most)
  "Add those of NOTES to SEEDS that are close to all of the cluster on average, up to MOST (7).
Return the added ones as (NOTE . CLOSENESS), in the order they joined."
  (let* ((meanings (liana-shape-meanings))
         (sums (mapcar (lambda (note) (cons note (seq-reduce (lambda (sum seed) (+ sum (liana-shape--closeness note seed meanings))) seeds 0.0)))
                       (seq-remove (lambda (note) (seq-some (lambda (seed) (equal (vulpea-note-id seed) (vulpea-note-id note))) seeds)) notes)))
         (size (length seeds)) added)
    (while-let ((_ (< (length added) (or most 7)))
                (best (car (sort sums :key #'cdr :reverse t)))
                (_ (>= (/ (cdr best) size) liana-shape-close)))
      (push (cons (car best) (/ (cdr best) size)) added)
      (setq sums (delq best sums) size (1+ size))
      (dolist (entry sums) (setcdr entry (+ (cdr entry) (liana-shape--closeness (car entry) (car best) meanings)))))
    (nreverse added)))

(defun liana-shape--topic-p (notes)
  "Whether one index holds all of NOTES already."
  (seq-some (lambda (index) (seq-every-p (lambda (note) (liana-shape--linked-p index note)) notes))
            (vulpea-db-query-by-property "CLASS" "index")))

(defun liana-shape--clusters ()
  "Clusters of at least three among my latest ideas that have no index yet, largest first."
  (let ((left (seq-take (sort (liana-shape--ideas) :key (lambda (note) (or (cdr (assoc "CREATED" (vulpea-note-properties note))) "")) :reverse t) 200))
        found)
    (while left
      (let* ((seed (pop left)) (cluster (cons seed (mapcar #'car (liana-shape--grow (list seed) left)))))
        (when (cddr cluster)
          (setq left (seq-difference left cluster #'eq))
          (unless (liana-shape--topic-p cluster) (push cluster found)))))
    (sort (nreverse found) :key #'length :reverse t)))

(defun liana-shape--gather (centre offer)
  "Start an index of CENTRE and the notes shown, or add them to CENTRE if it is one, titled as OFFER says."
  (let ((notes (delq nil (mapcar #'liana-offer-note (liana-panel-items liana-panel-shown)))))
    (cl-flet ((lines (notes) (mapconcat (lambda (note) (concat "- " (liana-link-string "id" note) "\n")) notes "")))
      (let ((id (if (equal "index" (liana-class-of centre)) (vulpea-note-id centre)
                  (liana-create (if offer (liana-offer-text offer) (concat (vulpea-note-title centre) " (index)")) "index"
                                :body (concat "Start here to explore:\n" (lines (cons centre notes)))))))
        (when (equal id (vulpea-note-id centre))
          (liana-agenda--edit (list id (vulpea-note-path centre) (vulpea-note-title centre))
            (goto-char (cdr (liana-metadata--text)))
            (skip-chars-backward " \t\n")
            (end-of-line)
            (insert "\n" (string-trim-right (lines (seq-remove (lambda (note) (liana-shape--linked-p centre note)) notes))))
            (unless (eobp) (forward-char))))
        (liana-panel-close)
        (select-frame-set-input-focus (liana-agenda--frame))
        (concat "focus:" (buffer-name (liana-visit id)))))))

(defun liana-shape--member-offers (centre members)
  (let* ((meanings (liana-shape-meanings))
         (lengths (liana-shape--lengths (cons centre members)))
         (words (lambda (note) (or (cdr (assq note lengths)) 0))))
    (mapcar (lambda (note)
              (let ((linked (liana-shape--linked-p centre note)))
                (make-liana-offer
                 :text (vulpea-note-title note) :note note
                 :reason (string-join
                          (delq nil (list (if linked "linked" "not linked") (format "%d words" (funcall words note))
                                          (and (<= liana-shape-same (- (liana-shape--closeness centre note meanings) (if linked liana-shape-linked 0)))
                                               (<= (+ (funcall words centre) (funcall words note)) (liana-shape--limit "final"))
                                               "short and alike enough to be one note")))
                          ", ")
                 :acts liana-shape--member-acts)))
            members)))

(defconst liana-shape--member-acts
  `(("open" "open") ("out" "not this" ,(lambda (offer) (liana-shape--drop offer "")))))

(defun liana-shape--elsewhere (centre)
  "Show the clusters away from CENTRE, a note or nil."
  (liana-panel-open
   (make-liana-panel
    :id "cluster" :title (if centre (format "Nothing is close to \"%s\". Clusters without an index:" (vulpea-note-title centre))
                           "Clusters without an index")
    :empty "None yet: three notes close in meaning make one." :acts '(("close" "close"))
    :items (mapcar (lambda (cluster)
                     (make-liana-offer
                      :text (format "%s, and %d more" (vulpea-note-title (car cluster)) (length (cdr cluster)))
                      :reason (mapconcat #'vulpea-note-title (cdr cluster) ", ")
                      :acts `(("show" "show" ,(lambda (_) (liana-shape--cluster (car cluster) (cdr cluster)))))))
                   (seq-take (liana-shape--clusters) 6)))))

(defun liana-shape--cluster (centre members)
  "Show the cluster of MEMBERS around CENTRE."
  (let ((index (equal "index" (liana-class-of centre))))
    (liana-panel-open
     (make-liana-panel
      :id "cluster" :title (format "%s \"%s\"" (if index "Belongs in" "Cluster around") (vulpea-note-title centre))
      :empty "" :items (liana-shape--member-offers centre members)
      :acts `(("ask" "✦") ("gather" ,(if index "add them all" "start an index") ,(lambda (_) (liana-shape--gather centre nil))) ("close" "close"))
      :skill "cluster"
      :idea-acts (unless index `(("gather" "start an index" ,(lambda (offer) (liana-shape--gather centre offer)))))
      :note-acts liana-shape--member-acts
      :input (lambda (panel done)
               (let ((entries (append (mapcar (lambda (note) (cons note "in the cluster")) members)
                                      (mapcar (lambda (entry) (cons (car entry) "not in it"))
                                              (seq-take (liana-explore-wider centre (mapcar #'list members)) 12)))))
                 (setf (liana-panel-named panel)
                       (seq-map-indexed (lambda (entry index) (cons (format "N%d" (1+ index)) (car entry))) entries))
                 (funcall done (format "## The note at its centre: %s\n%s\n\n%s" (vulpea-note-title centre)
                                       (liana-explore-excerpt centre 1000) (liana-panel--list-notes entries)))))))))

(defun liana-shape-cluster ()
  "Show the cluster around the note I am on, or those elsewhere."
  (interactive)
  (unless (liana-shape--vectors-file liana-directory)
    (user-error "Liana: search by meaning is not set up on this computer yet"))
  (let* ((subject (liana-shape--subject))
         (centre (and subject (not (string-empty-p (car subject))) (vulpea-db-get-by-id (car subject))))
         (ideas (liana-shape--ideas))
         (index (and centre (equal "index" (liana-class-of centre))))
         (members (when centre
                    (mapcar #'car (liana-shape--grow (cons centre (and index (seq-filter (lambda (note) (liana-shape--linked-p centre note)) ideas)))
                                                     ideas)))))
    (if members (liana-shape--cluster centre members) (liana-shape--elsewhere centre))))

;;; From Emacs

(defun liana-break-down (&optional chat)
  "Break down the note or task I am on; with CHAT, or when there is nothing to split, with Claude."
  (interactive "P")
  (if chat (liana-skill-open "task-infer")
    (liana-shape-break-down)
    (cond ((liana-panel-items liana-panel-shown) (liana-panel-choose))
          ((y-or-n-p (concat (liana-panel-empty liana-panel-shown) "  Ask Claude? ")) (liana-skill-open "task-infer")))))

(defun liana-cluster ()
  "Gather the notes that belong with the one I am on."
  (interactive)
  (liana-panel-from-emacs #'liana-shape-cluster))

(provide 'liana-shape)
;;; liana-shape.el ends here
