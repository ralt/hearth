(in-package :hearth)

;; Collection belongs to the controller, not to an open browser tab. Keep one
;; bounded hour of observations in memory; restarting never invents history.
(defparameter *metrics-interval* 5 "Seconds between observations. Inspect or tune through Swank; the next wait uses this value.")
(defparameter *metrics-capacity* 720 "Maximum retained samples. Stop/start the collector to resize its ring after changing this value.")
(defvar *metrics-lock* (sb-thread:make-mutex :name "hearth telemetry"))
(defvar *metrics-changed* (sb-thread:make-waitqueue :name "hearth telemetry changed"))
(defvar *metrics-stop* (sb-thread:make-waitqueue :name "hearth telemetry stop"))
(defvar *metrics-running* nil)
(defvar *metrics-thread* nil)
(defvar *package-observation-thread* nil "Background cached-package observer, separate from the resource sampler.")
(defvar *metrics-history* (make-array 720 :initial-element nil)
  "Bounded ring of JSON-ready metric samples. Inspect via Swank; METRIC-HISTORY-SNAPSHOT returns a locked, oldest-first vector.")
(defvar *metrics-position* 0)
(defvar *metrics-count* 0)
(defvar *metrics-sequence* 0)
(defvar *metrics-epoch* 0 "Collector generation, incremented on start so connected clients can discard an older ring after a live restart.")
(defvar *metrics-snapshot* nil
  "Latest dashboard observation: sample, CPU cores, uptime, disks, process counters, and observed service runtime state.")
(defvar *metrics-error* nil "Latest collection error, or NIL after a successful observation.")
(defvar *metric-counters* nil "Latest raw /proc counters, before deltas; useful for tracing or redefining the collector through Swank.")
(defvar *process-counters* (make-hash-table :test 'equal) "Latest cumulative process CPU ticks keyed by PID/start-time, protecting against PID reuse.")
(defvar *deployment-journal* nil
  "Latest observed persistent apply journal, including the last active commit, service releases, current step, and last error.")
(defvar *clock-ticks-per-second* 100)

(defun json-object (&rest fields)
  (let ((object (make-hash-table :test 'equal)))
    (loop for (key value) on fields by #'cddr do (setf (gethash key object) value))
    object))
(defun json-array (values) (coerce values 'vector))

(defun json-text (value)
  "Encode the dashboard's explicit JSON types, without evaluating Lisp data."
  (with-output-to-string (stream)
    (labels ((emit (value)
               (typecase value
                 (null (write-string "null" stream))
                 (string
                  (write-char #\" stream)
                  (loop for char across value do
                    (case char
                      (#\" (write-string "\\\"" stream)) (#\\ (write-string "\\\\" stream))
                      (otherwise (if (< (char-code char) 32)
                                     (format stream "\\u~4,'0X" (char-code char)) (write-char char stream)))))
                  (write-char #\" stream))
                 (integer (princ value stream))
                 (float (write-string (substitute #\e #\d (string-downcase (write-to-string value :readably nil))) stream))
                 (hash-table
                  (write-char #\{ stream)
                  (let ((first t)) (maphash (lambda (key data) (unless first (write-char #\, stream))
                                            (setf first nil) (emit key) (write-char #\: stream) (emit data)) value))
                  (write-char #\} stream))
                 (vector (write-char #\[ stream)
                         (loop for item across value for index from 0 do
                           (when (plusp index) (write-char #\, stream)) (emit item))
                         (write-char #\] stream))
                 (symbol (write-string (ecase value ((t :true) "true") (:false "false")) stream))
                 (t (error "Unsupported dashboard JSON value: ~S" (type-of value))))))
      (emit value))))

(defun words (line)
  (remove "" (uiop:split-string line :separator '(#\Space #\Tab #\Newline #\Return)) :test #'equal))
(defun proc-number (value) (let ((*read-eval* nil)) (read-from-string value)))
(defun proc-text (path) (handler-case (uiop:read-file-string path) (file-error () "")))
(defun metric-time () (- (get-universal-time) 2208988800))

(defun memory-counters (text)
  (let ((values (make-hash-table :test 'equal)))
    (dolist (line (uiop:split-string text :separator '(#\Newline)))
      (let ((fields (words line)))
        (when (second fields) (setf (gethash (first fields) values) (* 1024 (parse-integer (second fields)))))))
    (let ((total (gethash "MemTotal:" values)) (available (gethash "MemAvailable:" values)))
      (list :total total :available available :used (when (and total available) (- total available))
            :swap-total (gethash "SwapTotal:" values) :swap-free (gethash "SwapFree:" values)))))

(defun network-counters (text)
  (let ((received 0) (sent 0) (interfaces nil))
    (dolist (line (uiop:split-string text :separator '(#\Newline)))
      (let ((colon (position #\: line)))
        (when colon
          (let ((name (string-trim '(#\Space #\Tab) (subseq line 0 colon))) (fields (words (subseq line (1+ colon)))))
            (unless (or (equal name "lo") (< (length fields) 9))
              (incf received (parse-integer (first fields))) (incf sent (parse-integer (nth 8 fields))) (push name interfaces))))))
    (list :received received :sent sent :interfaces (sort interfaces #'string<))))

(defun disk-counters (text &optional devices)
  (let ((read 0) (written 0) (names nil))
    (dolist (line (uiop:split-string text :separator '(#\Newline)))
      (let* ((fields (words line)) (name (third fields)))
        (when (and (> (length fields) 10) (member name devices :test #'equal))
          (incf read (* 512 (parse-integer (nth 5 fields))))
          (incf written (* 512 (parse-integer (nth 9 fields)))) (push name names))))
    (list :read read :written written :devices (sort names #'string<))))

(defun whole-disk-names ()
  (loop for path in (directory #P"/sys/block/*/")
        for name = (car (last (pathname-directory path)))
        unless (some (lambda (prefix) (uiop:string-prefix-p prefix name)) '("loop" "ram" "zram" "dm-" "md" "sr")) collect name))

(defun counter-rate (current previous seconds)
  ;; A reset or a newly appearing device is a gap, never a negative rate.
  (when (and current previous (plusp seconds) (>= current previous)) (/ (- current previous) seconds)))

(defun device-counter-rate (current previous family field identities seconds)
  (let ((now (getf current family)) (before (getf previous family)))
    (when (and (getf now identities) (equal (getf now identities) (getf before identities)))
      (counter-rate (getf now field) (getf before field) seconds))))

(defun metric-sample (current previous)
  (let* ((seconds (if previous (/ (- (getf current :clock) (getf previous :clock)) (float internal-time-units-per-second)) 0))
         (cpu (getf current :cpu)) (old (getf previous :cpu))
         (total (when old (- (reduce #'+ cpu) (reduce #'+ old))))
         (idle (when old (- (+ (nth 3 cpu) (nth 4 cpu)) (+ (nth 3 old) (nth 4 old)))))
         (memory (getf current :memory)))
    (json-object "time" (getf current :time)
                 "cpu" (when (and total (plusp total)) (float (max 0 (min 100 (* 100 (- 1 (/ idle total)))))))
                 "memory" (getf memory :used) "memoryTotal" (getf memory :total)
                 "swap" (when (getf memory :swap-total) (- (getf memory :swap-total) (getf memory :swap-free)))
                 "swapTotal" (getf memory :swap-total) "load" (json-array (getf current :load))
                 "received" (device-counter-rate current previous :network :received :interfaces seconds)
                 "sent" (device-counter-rate current previous :network :sent :interfaces seconds)
                 "diskRead" (device-counter-rate current previous :disk :read :devices seconds)
                 "diskWrite" (device-counter-rate current previous :disk :written :devices seconds))))

(defun read-metric-counters ()
  (let* ((cpu (words (first (uiop:split-string (proc-text #P"/proc/stat") :separator '(#\Newline)))))
         (load (words (proc-text #P"/proc/loadavg"))))
    (list :time (metric-time) :clock (get-internal-real-time)
          ;; guest/guest_nice are already included in user/nice; count only the
          ;; first eight fields or virtualized machines report the wrong load.
          :cpu (mapcar #'parse-integer (subseq (rest cpu) 0 8))
          :cores (count-if (lambda (line) (and (uiop:string-prefix-p "cpu" line)
                                              (> (length line) 3) (digit-char-p (char line 3))))
                           (uiop:split-string (proc-text #P"/proc/stat") :separator '(#\Newline)))
          :memory (memory-counters (proc-text #P"/proc/meminfo"))
          :network (network-counters (proc-text #P"/proc/net/dev"))
          :disk (disk-counters (proc-text #P"/proc/diskstats") (whole-disk-names))
          :load (mapcar #'proc-number (subseq load 0 3))
          :uptime (floor (proc-number (first (words (proc-text #P"/proc/uptime"))))))))

(defun disk-space-observation ()
  (handler-case
      (json-array
       (loop with seen = nil for line in (rest (uiop:split-string
                (uiop:run-program (list "df" "-P" "-B1" "/" (namestring (or *management-root* #P"/")))
                                  :output :string :error-output nil) :separator '(#\Newline)))
             for fields = (words line) when (and (>= (length fields) 6) (not (member (first fields) seen :test #'equal)))
               collect (progn (push (first fields) seen)
                              (json-object "mount" (format nil "~{~A~^ ~}" (nthcdr 5 fields)) "device" (first fields)
                                           "total" (parse-integer (second fields)) "used" (parse-integer (third fields))
                                           "available" (parse-integer (fourth fields))))))
    (error () #())))

(defun process-observation (previous seconds)
  "Read names and counters only: never collect command-line secrets or environments."
  (let ((current (make-hash-table :test 'equal)) (processes nil))
    ;; Do not resolve self/thread-self aliases into numeric paths and count
    ;; the collector (or its threads) again as separate processes.
    (dolist (path (directory #P"/proc/*/stat" :resolve-symlinks nil))
      (let ((pid (car (last (pathname-directory path)))))
        (when (and (stringp pid) (every #'digit-char-p pid))
          (handler-case
              (let* ((text (proc-text path)) (open (position #\( text)) (close (position #\) text :from-end t))
                     (fields (words (subseq text (1+ close))))
                     (ticks (+ (parse-integer (nth 11 fields)) (parse-integer (nth 12 fields))))
                     (identity (format nil "~A/~A" pid (nth 19 fields))) (old (gethash identity previous)))
                (setf (gethash identity current) ticks)
                (push (json-object "pid" (parse-integer pid) "name" (subseq text (1+ open) close)
                                   "memory" (* (parse-integer (nth 21 fields)) (sb-posix:getpagesize))
                                   "cpu" (when old (let ((rate (counter-rate ticks old seconds)))
                                                     (when rate (* 100 rate (/ 1 *clock-ticks-per-second*)))))) processes))
            (error () nil)))))
    ;; SORT is destructive: retain its returned head before measuring or
    ;; slicing the list, otherwise the old head can describe only a suffix.
    (setf processes (sort processes (lambda (a b)
                                     (let ((ac (gethash "cpu" a 0)) (bc (gethash "cpu" b 0)))
                                       (if (= (or ac 0) (or bc 0)) (> (gethash "memory" a) (gethash "memory" b))
                                           (> (or ac 0) (or bc 0)))))))
    (values (json-array (subseq processes 0 (min 12 (length processes))))
            current (length processes))))

(defun metrics-history ()
  ;; Caller holds *metrics-lock*. The returned vector owns its ordering while
  ;; the collector can immediately reuse ring slots for later samples.
  (map 'vector #'identity (loop for offset from *metrics-count* downto 1
                               collect (aref *metrics-history* (mod (- *metrics-position* offset) *metrics-capacity*)))))

(defun metric-history-snapshot ()
  (sb-thread:with-mutex (*metrics-lock*) (metrics-history)))

(defun metrics-loop ()
  (let ((previous nil) (processes (make-hash-table :test 'equal)) (disks #()) (disk-checked 0))
    (loop while *metrics-running* do
      (handler-case
          (let* ((current (read-metric-counters)) (sample (metric-sample current previous))
                 (seconds (if previous (/ (- (getf current :clock) (getf previous :clock)) (float internal-time-units-per-second)) 0)))
            (when (>= (- (metric-time) disk-checked) 30)
              (setf disks (disk-space-observation) disk-checked (metric-time)))
            (multiple-value-bind (top counters count) (process-observation processes seconds)
              (setf processes counters)
              (let ((runtime (dashboard-runtime)) (journal (dashboard-journal)))
                (count-statistic :observations)
                (sb-thread:with-mutex (*metrics-lock*)
                  (setf (aref *metrics-history* *metrics-position*) sample
                        *metric-counters* current *process-counters* counters *deployment-journal* journal
                        *metrics-position* (mod (1+ *metrics-position*) *metrics-capacity*)
                        *metrics-count* (min *metrics-capacity* (1+ *metrics-count*))
                        *metrics-error* nil
                        *metrics-snapshot* (json-object "sample" sample "cores" (getf current :cores) "uptime" (getf current :uptime)
                                                      "interfaces" (json-array (getf (getf current :network) :interfaces))
                                                      "devices" (json-array (getf (getf current :disk) :devices))
                                                      "disks" disks "processes" top "processCount" count "runtime" runtime))
                  (incf *metrics-sequence*) (sb-thread:condition-broadcast *metrics-changed*))))
            (setf previous current))
        (error (condition)
          (count-statistic :observation-errors)
          (format *error-output* "~&Metrics collection failed: ~A~%" condition)
          (sb-thread:with-mutex (*metrics-lock*)
            (setf *metrics-error* (princ-to-string condition))
            (incf *metrics-sequence*) (sb-thread:condition-broadcast *metrics-changed*))))
      (sb-thread:with-mutex (*metrics-lock*)
        (when *metrics-running* (sb-thread:condition-wait *metrics-stop* *metrics-lock* :timeout *metrics-interval*))))))

(defun start-metrics ()
  (when (and *metrics-thread* (sb-thread:thread-alive-p *metrics-thread*))
    (error "The metrics collector is already running; stop it before starting another."))
  (setf *clock-ticks-per-second* (parse-integer (string-trim '(#\Space #\Newline)
                                                     (uiop:run-program '("getconf" "CLK_TCK") :output :string))))
  (setf *metrics-running* t *metrics-history* (make-array *metrics-capacity* :initial-element nil)
        *metrics-position* 0 *metrics-count* 0 *metrics-snapshot* nil *metrics-error* nil)
  (incf *metrics-epoch*)
  (setf *metrics-thread* (sb-thread:make-thread #'metrics-loop :name "hearth machine observations")
        *package-observation-thread* (sb-thread:make-thread #'package-observation-loop :name "hearth cached package observations")))

(defun stop-metrics ()
  (sb-thread:with-mutex (*metrics-lock*)
    (setf *metrics-running* nil)
    (sb-thread:condition-broadcast *metrics-stop*) (sb-thread:condition-broadcast *metrics-changed*))
  (dolist (thread (list *metrics-thread* *package-observation-thread*))
    (when thread
      (sb-thread:join-thread thread :timeout 10 :default nil)
      (when (sb-thread:thread-alive-p thread) (sb-thread:terminate-thread thread))))
  (setf *metrics-thread* nil *package-observation-thread* nil))
