(in-package :hearth)

(defvar *package-observation* nil
  "Latest read-only APT-cache observation: simulated upgrades, holds, installed count and last completed APT transaction. Inspect through Swank.")
(defparameter *package-observation-interval* 60 "Seconds between local package-cache observations; never a repository refresh.")

(defun unix-time-or-nil (value) (when (and (integerp value) (plusp value)) (- value 2208988800)))

(defun parse-upgrade-simulation (text)
  "Read APT's C-locale simulation, without treating kept-back packages as upgraded."
  (let ((packages nil) (kept nil) (in-kept nil) (deferred nil))
    (dolist (line (uiop:split-string text :separator '(#\Newline)))
      (cond
        ((search "packages have been kept back:" line) (setf in-kept t))
        ((and in-kept (uiop:string-prefix-p "  " line)) (setf kept (append kept (words line))))
        (t (setf in-kept nil)))
      (let* ((fields (words line)) (not-position (position "not" fields :test #'equal)))
        (when (and not-position (plusp not-position) (search "upgraded" line))
          (setf deferred (parse-integer (nth (1- not-position) fields) :junk-allowed t)))
        (when (and (uiop:string-prefix-p "Inst " line) (second fields))
          (let* ((opening (position #\( line)) (ending (position #\) line :from-end t))
                 (bracket (position #\[ line)) (end-bracket (position #\] line))
                 (candidate (when opening (first (words (subseq line (1+ opening) ending)))))
                 (origin (when (and opening candidate) (string-trim '(#\Space) (subseq line (+ opening 1 (length candidate)) ending)))))
            (unless (and opening ending candidate) (error "Unrecognized APT candidate output."))
            (push (json-object "name" (second fields)
                               "installed" (when (and bracket end-bracket (< bracket opening)) (subseq line (1+ bracket) end-bracket))
                               "candidate" candidate "origin" origin
                               "security" (if (or (search "-security" origin :test #'char-equal)
                                                   (search "Debian-Security" origin :test #'char-equal)) :true :false)) packages)))))
    (values (json-array (nreverse packages)) (json-array kept) deferred)))

(defun parse-apt-history (text)
  "Return the latest completed transaction. Deliberately omit command lines, which can contain credentials."
  (let ((current nil) (last nil))
    (dolist (line (uiop:split-string text :separator '(#\Newline)))
      (let ((colon (position #\: line)))
        (when colon
          (let ((key (subseq line 0 colon)) (value (string-trim '(#\Space) (subseq line (1+ colon)))))
            (cond ((equal key "Start-Date") (setf current (json-object "started" value)))
                  ((and current (equal key "End-Date")) (setf (gethash "finished" current) value last current current nil))
                  ((and current (member key '("Upgrade" "Install" "Remove" "Purge") :test #'equal))
                   (setf (gethash (string-downcase key) current) value)))))))
    last))

(defun observe-package-cache ()
  "A simulation reads existing APT indexes. No update, download, install, lock or package-cache write."
  (multiple-value-bind (output error code)
      (uiop:run-program '("timeout" "8" "env" "LC_ALL=C" "apt-get" "-s" "-o" "Debug::NoLocking=1"
                           "-o" "Dir::Cache::pkgcache=" "-o" "Dir::Cache::srcpkgcache=" "upgrade")
                        :output :string :error-output :string :ignore-error-status t)
    (unless (zerop code) (error "Cached package check failed (~D): ~A" code (subseq error 0 (min 2000 (length error)))))
    (multiple-value-bind (upgrades kept deferred) (parse-upgrade-simulation output)
      (let* ((installed (observe-debian))
             (held (words (uiop:run-program '("timeout" "3" "apt-mark" "showhold") :output :string :error-output nil)))
             (history (when (probe-file #P"/var/log/apt/history.log")
                        (uiop:run-program '("tail" "-c" "65536" "/var/log/apt/history.log") :output :string :error-output nil))))
        (json-object "observedAt" (metric-time) "attemptedAt" (metric-time) "error" nil
                     "installedCount" (length (getf installed :packages)) "release" (getf installed :release)
                     "upgrades" upgrades "keptBack" kept "deferredCount" deferred "held" (json-array held)
                     "lastTransaction" (when history (parse-apt-history history)))))))

(defun package-observation-loop ()
  (loop while *metrics-running* do
    (let ((observation (handler-case (observe-package-cache)
                         (error (condition)
                           (count-statistic :package-cache-errors)
                           (let ((copy (make-hash-table :test 'equal)))
                             (when *package-observation*
                               (maphash (lambda (key value) (setf (gethash key copy) value)) *package-observation*))
                             (setf (gethash "attemptedAt" copy) (metric-time)
                                   (gethash "error" copy) (princ-to-string condition))
                             copy)))))
      (count-statistic :package-cache-observations)
      (sb-thread:with-mutex (*metrics-lock*)
        (setf *package-observation* observation)
        (incf *metrics-sequence*) (sb-thread:condition-broadcast *metrics-changed*)))
    (sb-thread:with-mutex (*metrics-lock*)
      (when *metrics-running*
        (sb-thread:condition-wait *metrics-stop* *metrics-lock* :timeout *package-observation-interval*)))))

(defun next-package-check (window last-check now)
  "Earliest eligible instant, not a promise that an upgrade will succeed then."
  (let ((last (unix-time-or-nil last-check)))
    (next-maintenance window (local-time:unix-to-timestamp (max now (if last (+ last 86400) now))))))

(defun updates-data (machine journal observation &optional (now (metric-time)))
  (let* ((last-check (getf journal :last-package-check))
         (operation (getf journal :package-operation))
         (status (getf operation :status))
         (window (when machine (machine-maintenance machine)))
         (reboot (or (probe-file #P"/run/reboot-required")
                     (and (getf journal :reboot-after-upgrade)
                          (equal (getf journal :upgrade-boot) (string-trim '(#\Newline) (proc-text #P"/proc/sys/kernel/random/boot_id")))))))
    (json-object "cache" observation "lastCheck" (unix-time-or-nil last-check)
                 "lastIndexRefresh" (unix-time-or-nil (getf journal :last-index-refresh))
                 "lastUpgrade" (unix-time-or-nil (getf journal :last-package-upgrade))
                 "nextCheck" (when window (local-time:timestamp-to-unix (next-package-check window last-check now)))
                 "rebootPending" (if reboot :true :false)
                 "nextRebootWindow" (when (and window reboot) (local-time:timestamp-to-unix (next-maintenance window (local-time:unix-to-timestamp now))))
                 "rebootPackages" (json-array (words (proc-text #P"/run/reboot-required.pkgs")))
                 "operation" (when operation
                               (json-object "command" (getf operation :command)
                                            "started" (unix-time-or-nil (getf operation :started))
                                            "finished" (unix-time-or-nil (getf operation :finished))
                                            "status" (if (and (eq status :running) (not (eql (getf operation :owner) (sb-posix:getpid))))
                                                         "interrupted" (string-downcase (symbol-name status)))
                                            "error" (getf operation :error))))))
