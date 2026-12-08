(in-package :hearth)

(defstruct (maintenance (:constructor %maintenance))
  (start "04:00") (end "05:00") (timezone "Europe/Paris"))

(defun maintenance (&key (start "04:00") (end "05:00") (timezone "Europe/Paris"))
  (parse-clock start)
  (parse-clock end)
  (when (equal start end) (error "Maintenance window must have a nonzero duration."))
  (resolve-timezone timezone)
  (%maintenance :start start :end end :timezone timezone))

(defstruct (service (:constructor %service))
  name user packages build run port hostname state-directory)

(defun simple-name-p (value)
  (and (stringp value) (plusp (length value))
       (alpha-char-p (char value 0))
       (every (lambda (c) (or (find c "abcdefghijklmnopqrstuvwxyz0123456789-"))) value)))

(defun command-p (command)
  (and (consp command) (every (lambda (x) (and (stringp x) (plusp (length x))
                                             (not (find #\Null x)))) command)))

(defun package-name-p (name)
  (and (stringp name) (>= (length name) 2)
       (every (lambda (c) (find c "abcdefghijklmnopqrstuvwxyz0123456789+.-:")) name)
       (alphanumericp (char name 0))))

(defun single-line-p (value)
  (and (stringp value) (notany (lambda (c) (find c '(#\Newline #\Return #\Null))) value)))

(defun service (name &key user packages build run port hostname state-directory)
  (unless (simple-name-p name) (error "Invalid service name: ~S" name))
  (unless (simple-name-p (or user name)) (error "Invalid service user: ~S" user))
  (unless (every #'package-name-p packages) (error "Invalid package list for ~A." name))
  (unless (every #'command-p build) (error "Build must be a list of argument arrays."))
  (unless (command-p run) (error "Service ~A requires a run argument array." name))
  (when (and port (not (typep port '(integer 1 65535)))) (error "Invalid port: ~S" port))
  (when (and hostname (not (single-line-p hostname))) (error "Invalid hostname."))
  (when state-directory
    (unless (and (single-line-p state-directory)
                 (uiop:absolute-pathname-p state-directory)
                 (not (member :up (pathname-directory state-directory))))
      (error "State directory must be an absolute path without parent traversal.")))
  (%service :name name :user (or user name) :packages packages :build build
            :run run :port port :hostname hostname :state-directory state-directory))

(defstruct (machine (:constructor %machine))
  name release packages services maintenance administrators)

(defun machine (&key name (release "trixie") packages services
                     (maintenance (maintenance)) administrators)
  (validate-machine
   (%machine :name name :release release :packages packages :services services
             :maintenance maintenance :administrators administrators)))

(defun validate-machine (machine)
  (unless (typep machine 'machine) (error "Configuration must return a MACHINE."))
  (when (machine-name machine) (validate-machine-name (machine-name machine)))
  (unless (member (machine-release machine) '("bookworm" "trixie") :test #'equal)
    (error "This prototype recognizes Debian bookworm and trixie."))
  (unless (typep (machine-maintenance machine) 'maintenance) (error "Invalid maintenance policy."))
  (unless (every #'package-name-p (machine-packages machine)) (error "Invalid system packages."))
  (let ((names (make-hash-table :test 'equal)) (ports (make-hash-table)))
    (dolist (service (machine-services machine))
      (unless (typep service 'service) (error "Invalid service: ~S" service))
      (when (gethash (service-name service) names)
        (error "Duplicate service: ~A" (service-name service)))
      (setf (gethash (service-name service) names) t)
      (when (service-port service)
        (when (gethash (service-port service) ports)
          (error "Services claim the same port: ~A" (service-port service)))
        (setf (gethash (service-port service) ports) t))))
  (dolist (key (machine-administrators machine))
    (unless (and (single-line-p key)
                 (or (uiop:string-prefix-p "ssh-ed25519 " key)
                     (uiop:string-prefix-p "ssh-rsa " key)
                     (uiop:string-prefix-p "ecdsa-sha2-" key)))
      (error "Administrators must be SSH public keys without authorized_keys options.")))
  machine)

(defun load-configuration (path)
  "Evaluate a trusted administrator's Lisp configuration; return its final form."
  (let ((*package* (find-package :hearth-user)) (*read-eval* nil)
        (result nil) (eof (gensym)))
    (with-open-file (stream path)
      (loop for form = (read stream nil eof) until (eq form eof)
            do (setf result (eval form))))
    (validate-machine result)))

(defun service-data (service)
  (list :name (service-name service) :user (service-user service)
        :packages (sort (copy-list (service-packages service)) #'string<)
        :build (service-build service) :run (service-run service)
        :port (service-port service) :hostname (service-hostname service)
        :state-directory (service-state-directory service)))

(defun machine-data (machine)
  (let ((window (machine-maintenance machine)))
    (list :name (machine-name machine) :release (machine-release machine)
          :packages (sort (copy-list (machine-packages machine)) #'string<)
          :services (mapcar #'service-data
                            (sort (copy-list (machine-services machine)) #'string< :key #'service-name))
          :maintenance (list :start (maintenance-start window) :end (maintenance-end window)
                             :timezone (maintenance-timezone window))
          :administrators (sort (copy-list (machine-administrators machine)) #'string<))))

(defun validate-machine-name (name)
  (unless (and (stringp name) (<= 1 (length name) 63)
               (simple-name-p (string-downcase name))
               (alphanumericp (char name (1- (length name)))))
    (error "Give your pet a hostname-friendly name: letters, numbers, and hyphens, beginning with a letter."))
  name)

(defun digest-data (data)
  (let ((*print-pretty* nil) (*print-readably* t) (*package* (find-package :cl-user)))
    ;; coreutils is already part of the Debian base. Reuse its SHA-256 tool
    ;; instead of bundling an entire cryptography implementation for fingerprints.
    (subseq (uiop:run-program '("sha256sum") :input (make-string-input-stream (write-to-string data))
                                             :output :string :external-format :utf-8) 0 64)))

(defun read-observation (path)
  "Read a single data form. Observations never evaluate Lisp."
  (let ((*read-eval* nil) (*package* (find-package :cl-user)) (eof (gensym)))
    (with-open-file (stream path)
      (let ((data (read stream nil eof)))
        (unless (and (listp data) (not (eq data eof)) (eq (read stream nil eof) eof))
          (error "Observation must contain one property list."))
        data))))

(defun write-observation (path data)
  "Atomically replace a local observation file."
  (ensure-directories-exist path)
  (uiop:with-temporary-file (:stream stream :pathname temporary
                            :directory (uiop:pathname-directory-pathname path)
                            :keep t)
    (unwind-protect
         (progn (let ((*print-readably* t) (*package* (find-package :cl-user)))
                  (write data :stream stream))
                (terpri stream) (finish-output stream) (close stream)
                (uiop:rename-file-overwriting-target temporary (exact-target-pathname path)))
      (when (probe-file temporary) (delete-file temporary))))
  data)

(defun exact-target-pathname (path)
  ;; CL:RENAME-FILE inherits a missing target type from the source. Prevent an
  ;; extensionless name such as /usr/bin/hearth from becoming hearth.new.
  (let ((pathname (pathname path)))
    (if (pathname-type pathname) pathname (make-pathname :type :unspecific :defaults pathname))))
