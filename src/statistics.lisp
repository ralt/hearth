(in-package :hearth)

(defvar *statistics* (let ((table (make-hash-table)))
                      (dolist (key '(:observations :observation-errors :http-requests :http-errors
                                     :log-exports :reconciliations :reconciliation-errors :event-streams
                                     :package-cache-observations :package-cache-errors) table)
                        (setf (gethash key table) 0)))
  "Controller-lifetime counters keyed by keywords. Inspect through Swank; use STATISTICS-SNAPSHOT for a locked copy.
Includes observations/errors, HTTP requests/errors, log exports, reconciliation attempts/errors, and the last apply-cycle duration.
These are process-lifetime facts, not persisted deployment history. Live redefinitions retain them; restarting resets them.")
(defvar *request-statistics* (make-hash-table :test 'equal)
  "Per-route request counts, in-flight requests, errors, last status, and last duration in seconds. Unknown paths share one bucket.")
(defvar *statistics-lock* (sb-thread:make-mutex :name "hearth statistics"))

(defun count-statistic (key &optional (amount 1))
  (sb-thread:with-mutex (*statistics-lock*) (incf (gethash key *statistics* 0) amount)))
(defun set-statistic (key value)
  (sb-thread:with-mutex (*statistics-lock*) (setf (gethash key *statistics*) value)))
(defun statistics-snapshot ()
  (sb-thread:with-mutex (*statistics-lock*)
    (let ((copy (make-hash-table))) (maphash (lambda (key value) (setf (gethash key copy) value)) *statistics*) copy)))
(defun statistics-json ()
  (let ((result (make-hash-table :test 'equal)))
    (maphash (lambda (key value) (setf (gethash (string-downcase (symbol-name key)) result) value)) (statistics-snapshot))
    result))

(defun request-started (path)
  (let ((route (if (member path '("/" "/api/overview" "/events" "/logs" "/health" "/plan" "/status"
                                  "/assets/dashboard.css" "/assets/dashboard.js") :test #'equal) path "other")))
    (sb-thread:with-mutex (*statistics-lock*)
      (incf (gethash :http-requests *statistics* 0))
      (let ((record (gethash route *request-statistics*)))
        (incf (getf record :requests 0)) (incf (getf record :in-flight 0))
        (setf (gethash route *request-statistics*) record)))
    route))

(defun request-finished (route status seconds)
  (sb-thread:with-mutex (*statistics-lock*)
    (let ((record (gethash route *request-statistics*)))
      (decf (getf record :in-flight 1))
      (setf (getf record :last-status) status (getf record :last-seconds) seconds)
      (when (>= status 400) (incf (getf record :errors 0)) (incf (gethash :http-errors *statistics* 0)))
      (setf (gethash route *request-statistics*) record))))
