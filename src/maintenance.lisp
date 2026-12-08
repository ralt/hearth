(in-package :hearth)

(defun parse-clock (value)
  (unless (and (stringp value) (= (length value) 5) (char= (char value 2) #\:)
               (every #'digit-char-p (concatenate 'string (subseq value 0 2) (subseq value 3 5))))
    (error "Expected a clock time such as 04:00, got ~S." value))
  (let ((hour (parse-integer value :end 2)) (minute (parse-integer value :start 3)))
    (unless (and (< hour 24) (< minute 60)) (error "Invalid clock time ~S." value))
    (+ (* hour 60) minute)))

(defvar *timezones-ready* nil)

(defun resolve-timezone (name)
  ;; Use Debian tzdata, rather than a build machine's bundled timezone database.
  (unless (and (stringp name) (plusp (length name))
               (not (find #\Null name)) (not (find #\. name))
               (not (char= (char name 0) #\/)))
    (error "Invalid timezone name: ~S" name))
  (unless *timezones-ready*
    (local-time:reread-timezone-repository :timezone-repository #P"/usr/share/zoneinfo/")
    (setf *timezones-ready* t))
  (or (local-time:find-timezone-by-location-name name)
      (error "Unknown timezone: ~A" name)))

(defun maintenance-open-p (window &optional (now (local-time:now)))
  "Check local wall time, including DST. A missed window never authorizes catch-up."
  (let* ((timezone (resolve-timezone (maintenance-timezone window)))
         (minute (+ (* 60 (local-time:timestamp-hour now :timezone timezone))
                    (local-time:timestamp-minute now :timezone timezone)))
         (start (parse-clock (maintenance-start window)))
         (end (parse-clock (maintenance-end window))))
    (if (< start end) (<= start minute (1- end))
        (or (>= minute start) (< minute end)))))

(defun next-maintenance (window &optional (now (local-time:now)))
  "Return NOW if open, otherwise the first future opening, to minute resolution."
  (if (maintenance-open-p window now) now
      ;; Scan actual instants so skipped/repeated DST wall times remain well-defined.
      (let ((base (* 60 (1+ (floor (local-time:timestamp-to-unix now) 60)))))
        (loop for offset from 0 below (* 8 24 60)
              for candidate = (local-time:unix-to-timestamp (+ base (* offset 60)))
              when (maintenance-open-p window candidate) return candidate
              finally (error "No maintenance opening within eight days.")))))
