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
  name user packages build run port hostname (tls :automatic) state-directory (directory ".") locations)

(defstruct (firewall (:constructor %firewall)) incoming outgoing)

(defun firewall-rules-p (rules)
  (and (listp rules)
       (every (lambda (rule) (and (listp rule) (= 2 (length rule))
                                 (member (first rule) '(:tcp :udp))
                                 (typep (second rule) '(integer 1 65535)))) rules)))

(defun firewall (&key incoming outgoing)
  "Default deny in both directions. Each opening is a (protocol port) pair."
  (unless (and (firewall-rules-p incoming) (firewall-rules-p outgoing))
    (error "Firewall openings must be lists of (:tcp PORT) or (:udp PORT)."))
  (%firewall :incoming (remove-duplicates (copy-tree incoming) :test #'equal)
             :outgoing (remove-duplicates (copy-tree outgoing) :test #'equal)))

(defun firewall-data (firewall)
  (flet ((ordered (rules)
           (sort (copy-tree rules) (lambda (a b) (if (eq (first a) (first b)) (< (second a) (second b))
                                                    (string< (symbol-name (first a)) (symbol-name (first b))))))))
    (list :incoming (ordered (firewall-incoming firewall)) :outgoing (ordered (firewall-outgoing firewall)))))

(defstruct (ssh-protection (:constructor %ssh-protection)) max-retries find-time ban-time)

(defun ssh-protection (&key (max-retries 5) (find-time 600) (ban-time 3600))
  (unless (and (typep max-retries '(integer 1 100))
               (typep find-time '(integer 1 31536000)) (typep ban-time '(integer 1 31536000)))
    (error "SSH protection requires positive integer retry counts and durations in seconds."))
  (%ssh-protection :max-retries max-retries :find-time find-time :ban-time ban-time))

(defun ssh-protection-data (policy)
  (list :max-retries (ssh-protection-max-retries policy) :find-time (ssh-protection-find-time policy)
        :ban-time (ssh-protection-ban-time policy)))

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

(defun domain-name-p (value)
  (and (stringp value) (<= 3 (length value) 253)
       (let ((labels (uiop:split-string value :separator '(#\.))))
         (and (> (length labels) 1)
              (some (lambda (c) (find c "abcdefghijklmnopqrstuvwxyz")) (car (last labels)))
              (every (lambda (label)
                       (and (<= 1 (length label) 63)
                            (every (lambda (c) (find c "abcdefghijklmnopqrstuvwxyz0123456789-")) label)
                            (not (char= #\- (char label 0)))
                            (not (char= #\- (char label (1- (length label))))))) labels)))))

(defun relative-directory-p (value)
  (and (single-line-p value) (plusp (length value)) (not (uiop:absolute-pathname-p value))
       (not (member ".." (uiop:split-string value :separator '(#\/)) :test #'equal)) (not (find #\\ value))))

(defun service-proxies-p (service)
  (or (null (service-locations service))
      (some (lambda (location) (getf (rest location) :proxy)) (service-locations service))))

(defun service (name &key user packages build run port hostname (tls :automatic) state-directory (directory ".") locations)
  (unless (simple-name-p name) (error "Invalid service name: ~S" name))
  (unless (simple-name-p (or user name)) (error "Invalid service user: ~S" user))
  (when (equal (or user name) "git") (error "The git account is reserved for repository transport."))
  (unless (and (single-line-p directory) (plusp (length directory))
               (not (uiop:absolute-pathname-p directory))
               (not (member ".." (uiop:split-string directory :separator '(#\/)) :test #'equal))
               (not (find #\\ directory)))
    (error "Service :directory must be a relative path inside the release, without parent traversal."))
  (unless (every #'package-name-p packages) (error "Invalid package list for ~A." name))
  (unless (every #'command-p build) (error "Build must be a list of argument arrays."))
  (let ((paths nil))
    (dolist (location locations)
      (unless (and (listp location) (= 3 (length location)) (stringp (first location))
                   (plusp (length (first location))) (char= (char (first location) 0) #\/)
                   (char= (char (first location) (1- (length (first location)))) #\/)
                   (every (lambda (c) (find c "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/_-")) (first location))
                   (or (and (eq (second location) :root) (relative-directory-p (third location)))
                       (and (eq (second location) :proxy) (eq (third location) t))))
        (error "Locations are (\"/path/\" :root \"relative-directory\") or (\"/path/\" :proxy t)."))
      (when (member (first location) paths :test #'equal) (error "Duplicate web location."))
      (push (first location) paths)))
  (unless (or (command-p run) (and (null run) hostname locations (every (lambda (location) (eq :root (second location))) locations)))
    (error "Service ~A requires :run, except for a static-only public website." name))
  (when (and port (not (typep port '(integer 1 65535)))) (error "Invalid port: ~S" port))
  (when (and hostname (not (domain-name-p hostname)))
    (error "Use a lowercase DNS hostname without wildcards, a port, or a scheme."))
  (unless (member tls '(:automatic :off)) (error "TLS must be :automatic or :off."))
  (when (and locations (not hostname)) (error "Web locations require a hostname."))
  (when (and hostname (not port) (or (null locations) (some (lambda (location) (eq :proxy (second location))) locations)))
    (error "A proxy location requires a loopback HTTP port."))
  (when state-directory
    (unless (and (single-line-p state-directory)
                 (uiop:absolute-pathname-p state-directory)
                 (not (member :up (pathname-directory state-directory))))
      (error "State directory must be an absolute path without parent traversal.")))
  (%service :name name :user (or user name) :packages packages :build build
            :run run :port port :hostname hostname :tls tls :state-directory state-directory :directory directory :locations locations))

(defstruct (machine (:constructor %machine))
  name release packages services maintenance administrators acme-email firewall ssh-protection
  (acme-directory "https://acme-v02.api.letsencrypt.org/directory"))

(defun machine (&key name (release "trixie") packages services
                     (maintenance (maintenance)) (administrators nil administrators-supplied-p) acme-email
                     (firewall (firewall))
                     (ssh-protection (ssh-protection))
                     (acme-directory "https://acme-v02.api.letsencrypt.org/directory"))
  (when (and administrators-supplied-p (null administrators))
    (error "Declare at least one administrator; an empty list would revoke all SSH access."))
  (validate-machine
   (%machine :name name :release release :packages packages :services services
             :maintenance maintenance :administrators administrators :acme-email acme-email :firewall firewall
             :ssh-protection ssh-protection
             :acme-directory acme-directory)))

(defun validate-machine (machine)
  (unless (typep machine 'machine) (error "Configuration must return a MACHINE."))
  (when (machine-name machine) (validate-machine-name (machine-name machine)))
  (unless (member (machine-release machine) '("bookworm" "trixie") :test #'equal)
    (error "This prototype recognizes Debian bookworm and trixie."))
  (unless (typep (machine-maintenance machine) 'maintenance) (error "Invalid maintenance policy."))
  (unless (typep (machine-ssh-protection machine) 'ssh-protection) (error "Invalid SSH protection policy."))
  (unless (and (typep (machine-firewall machine) 'firewall)
               (firewall-rules-p (firewall-incoming (machine-firewall machine)))
               (firewall-rules-p (firewall-outgoing (machine-firewall machine))))
    (error "Invalid firewall policy."))
  (unless (every #'package-name-p (machine-packages machine)) (error "Invalid system packages."))
  (unless (and (single-line-p (machine-acme-directory machine))
               (uiop:string-prefix-p "https://" (machine-acme-directory machine))
               (> (length (machine-acme-directory machine)) 8)
               (notany (lambda (c) (find c '(#\Space #\Tab))) (machine-acme-directory machine)))
    (error "The ACME directory must be an HTTPS URL."))
  (when (some (lambda (service) (and (service-hostname service) (eq :automatic (service-tls service))))
              (machine-services machine))
    (let ((email (machine-acme-email machine)))
      (unless (and (single-line-p email) (position #\@ email)
                   (notany (lambda (c) (find c '(#\Space #\Tab))) email))
        (error "Automatic HTTPS requires the machine's :acme-email contact address."))))
  (let ((names (make-hash-table :test 'equal)) (ports (make-hash-table))
        (hosts (make-hash-table :test 'equal))
        (public (some #'service-hostname (machine-services machine))))
    (dolist (service (machine-services machine))
      (unless (typep service 'service) (error "Invalid service: ~S" service))
      (when (gethash (service-name service) names)
        (error "Duplicate service: ~A" (service-name service)))
      (setf (gethash (service-name service) names) t)
      (when (service-hostname service)
        (dolist (port (if (eq :automatic (service-tls service)) '(80 443) '(80)))
          (unless (member (list :tcp port) (firewall-incoming (machine-firewall machine)) :test #'equal)
            (error "Public routing requires an explicit incoming (:tcp ~D) firewall opening." port)))
        (when (gethash (service-hostname service) hosts)
          (error "Services claim the same hostname: ~A" (service-hostname service)))
        (setf (gethash (service-hostname service) hosts) t))
      (when (service-port service)
        (when (and public (member (service-port service) '(80 443)))
          (error "Public routing reserves ports 80 and 443; give applications their own loopback ports."))
        (when (gethash (service-port service) ports)
          (error "Services claim the same port: ~A" (service-port service)))
        (setf (gethash (service-port service) ports) t))))
  (dolist (key (machine-administrators machine))
    (unless (and (single-line-p key) (ssh-public-key-line-p key))
      (error "Administrators must be SSH public-key entries.")))
  machine)

(defun configure-machine (machine &key (name nil name-p) (administrators nil administrators-p))
  "Apply explicit bootstrap fields to a composed machine declaration."
  (when name-p (setf (machine-name machine) name))
  (when administrators-p
    (unless administrators (error "At least one administrator is required."))
    (setf (machine-administrators machine) administrators))
  (validate-machine machine))

(defun load-configuration (path)
  "Evaluate a trusted administrator's Lisp configuration; return its final form."
  (let* ((resolved (truename path))
        (*package* (find-package :hearth-user)) (*read-eval* nil)
        (*default-pathname-defaults* (uiop:pathname-directory-pathname resolved))
        (result nil) (eof (gensym)))
    (with-open-file (stream resolved)
      (loop for form = (read stream nil eof) until (eq form eof)
            do (setf result (eval form))))
    (validate-machine result)))

(defun service-data (service)
  (list :name (service-name service) :user (service-user service)
        :packages (sort (copy-list (service-packages service)) #'string<)
        :build (service-build service) :run (service-run service)
        :port (service-port service) :hostname (service-hostname service) :tls (service-tls service)
        :state-directory (service-state-directory service) :directory (service-directory service) :locations (copy-tree (service-locations service))))

(defun process-data (configuration)
  "Routing changes do not change a native application's build or systemd unit."
  (loop for (key value) on configuration by #'cddr
        unless (member key '(:hostname :tls :locations)) append (list key value)))

(defun machine-data (machine)
  (let ((window (machine-maintenance machine)))
    (list :name (machine-name machine) :release (machine-release machine)
          :packages (sort (copy-list (machine-packages machine)) #'string<)
          :services (mapcar #'service-data
                            (sort (copy-list (machine-services machine)) #'string< :key #'service-name))
          :maintenance (list :start (maintenance-start window) :end (maintenance-end window)
                             :timezone (maintenance-timezone window))
          :administrators (sort (copy-list (machine-administrators machine)) #'string<)
          :acme-email (machine-acme-email machine) :acme-directory (machine-acme-directory machine)
          :firewall (firewall-data (machine-firewall machine))
          :ssh-protection (ssh-protection-data (machine-ssh-protection machine)))))

(defun validate-machine-name (name)
  (unless (and (stringp name)
               (some (lambda (char)
                       (and (graphic-char-p char) (not (sb-unicode:whitespace-p char))
                            (not (eq (sb-unicode:general-category char) :cf))))
                     name)
               (notany (lambda (char) (member (sb-unicode:general-category char) '(:cc :cs :zl :zp))) name))
    (error "Give your pet a visible, single-line name."))
  name)

(defun digest-data (data)
  (let ((*print-pretty* nil) (*print-readably* t) (*package* (find-package :cl-user)))
    ;; coreutils is already part of the Debian base. Reuse its SHA-256 tool
    ;; instead of bundling an entire cryptography implementation for fingerprints.
    (subseq (uiop:run-program '("sha256sum") :input (make-string-input-stream (write-to-string data))
                                             :output :string :external-format :utf-8) 0 64)))

(defun machine-slug (name)
  "Derive a DNS label from a display name."
  (let* ((folded (sb-unicode:casefold
                  (sb-unicode:normalize-string (validate-machine-name name) :nfkd)))
         (slug (with-output-to-string (stream)
                 (loop with separator = nil
                       for char across folded
                       do (cond ((find char "abcdefghijklmnopqrstuvwxyz0123456789")
                                 (when (and separator (plusp (file-position stream)))
                                   (write-char #\- stream))
                                 (write-char char stream)
                                 (setf separator nil))
                                ((not (member (sb-unicode:general-category char) '(:mn :mc :me)))
                                 (setf separator t)))))))
    (when (zerop (length slug))
      (return-from machine-slug (concatenate 'string "pet-" (subseq (digest-data folded) 0 12))))
    (when (digit-char-p (char slug 0))
      (setf slug (concatenate 'string "pet-" slug)))
    (string-right-trim "-" (subseq slug 0 (min 63 (length slug))))))

(defun read-observation (path)
  "Read a single data form. Observations never evaluate Lisp."
  (let ((*read-eval* nil) (*package* (find-package :cl-user)) (eof (gensym)))
    (with-open-file (stream path)
      (let ((data (read stream nil eof)))
        (unless (and (listp data) (not (eq data eof)) (eq (read stream nil eof) eof))
          (error "Observation must contain one property list."))
        data))))

(defun write-observation (path data &key mode)
  "Atomically replace a local observation file."
  (ensure-directories-exist path)
  (uiop:with-temporary-file (:stream stream :pathname temporary
                            :directory (uiop:pathname-directory-pathname path)
                            :keep t)
    (unwind-protect
         (progn (let ((*print-readably* t) (*package* (find-package :cl-user)))
                  (write data :stream stream))
                (terpri stream) (finish-output stream) (close stream)
                (when mode (sb-posix:chmod temporary mode))
                (uiop:rename-file-overwriting-target temporary (exact-target-pathname path)))
      (when (probe-file temporary) (delete-file temporary))))
  data)

(defun exact-target-pathname (path)
  ;; CL:RENAME-FILE inherits a missing target type from the source. Prevent an
  ;; extensionless name such as /usr/bin/hearth from becoming hearth.new.
  (let ((pathname (pathname path)))
    (if (pathname-type pathname) pathname (make-pathname :type :unspecific :defaults pathname))))
