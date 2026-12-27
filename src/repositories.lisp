(in-package :hearth)

;; These are data declarations. Keep the order of preferences because APT
;; uses the first matching specific record.
(defun apt-field-p (pattern value)
  (and (single-line-p value) (cl-ppcre:scan pattern value)))

(defun apt-repository (&key uri suite (components '("main")) signed-by)
  "A binary deb822 source, scoped to a keyring or an inline public key."
  (unless (and (apt-field-p "^https?://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9+._~/-]*)?$" uri)
               (apt-field-p "^[A-Za-z0-9][A-Za-z0-9.+_/-]*$" suite)
               (if (uiop:string-suffix-p suite "/") (null components)
                   (and (consp components)
                        (every (lambda (item) (apt-field-p "^[A-Za-z0-9][A-Za-z0-9.+_/-]*$" item)) components)))
               (or (apt-field-p "^/(usr/share|etc/apt)/keyrings/[A-Za-z0-9_.+-]+[.](gpg|asc)$" signed-by)
                   (and (stringp signed-by)
                        (not (find #\Null signed-by)) (not (find #\Return signed-by))
                        (uiop:string-prefix-p (format nil "-----BEGIN PGP PUBLIC KEY BLOCK-----~%") signed-by)
                        (uiop:string-suffix-p (string-right-trim '(#\Newline) signed-by)
                                              "-----END PGP PUBLIC KEY BLOCK-----"))))
    (error "Invalid APT repository. Supply a URI, suite, components and scoped :signed-by key."))
  (list :uri uri :suite suite :components components :signed-by signed-by))

(defun apt-pin (packages &key release origin version priority)
  "One APT preferences stanza. PACKAGE patterns and selector order follow APT."
  (unless (and (consp packages)
               (every (lambda (name) (apt-field-p "^[a-z0-9*?][a-z0-9.+:*?-]*$" name)) packages)
               (= 1 (count-if #'identity (list release origin version)))
               (or (apt-field-p "^[anovlcb]=[A-Za-z0-9.+_*/?-]+(, *[anovlcb]=[A-Za-z0-9.+_*/?-]+)*$" release)
                   (apt-field-p "^[A-Za-z0-9*?.-]+$" origin)
                   (apt-field-p "^[A-Za-z0-9~.+:*?-]+$" version))
               (typep priority '(signed-byte 32)) (not (zerop priority)))
    (error "An APT pin needs package names, one release, origin or version selector, and a nonzero integer priority."))
  (list packages :release release :origin origin :version version :priority priority))

(defun validate-apt-policy (machine)
  (dolist (repo (machine-repositories machine))
    (unless (equal repo (apply #'apt-repository repo)) (error "Use apt-repository in :repositories.")))
  (dolist (pin (machine-pins machine))
    (unless (equal pin (apply #'apt-pin pin)) (error "Use apt-pin in :pins."))))

(defun render-apt-sources (repositories)
  (when repositories
    (with-output-to-string (out)
      (loop for repo in repositories
            for uri = (getf repo :uri) for suite = (getf repo :suite)
            for parts = (getf repo :components) for key = (getf repo :signed-by) do
        (format out "Types: deb~%URIs: ~A~%Suites: ~A~%" uri suite)
        (when parts (format out "Components: ~{~A~^ ~}~%" parts))
        (if (char= (char key 0) #\/)
            (format out "Signed-By: ~A~%" key)
            (progn
              (format out "Signed-By:~%")
              (with-input-from-string (stream key)
                (loop for line = (read-line stream nil) while line do
                  (format out "  ~A~%" (if (equal line "") "." line))))))
        (terpri out)))))

(defun render-apt-pins (pins)
  (when pins
    (with-output-to-string (out)
      (loop for (packages . fields) in pins
            for release = (getf fields :release) for origin = (getf fields :origin)
            for version = (getf fields :version) for priority = (getf fields :priority) do
        (format out "Package: ~{~A~^ ~}~%Pin: ~A ~A~%Pin-Priority: ~D~%~%"
                packages (cond (release "release") (origin "origin") (t "version"))
                (or release origin version) priority)))))

(defparameter *apt-policy-files*
  '(#P"/etc/apt/sources.list.d/hearth-extra.sources" #P"/etc/apt/preferences.d/hearth.pref"))

(defun apt-policy (sources pins)
  (when (or sources pins) (list sources pins)))

(defun desired-apt-policy (machine)
  (apt-policy (render-apt-sources (machine-repositories machine)) (render-apt-pins (machine-pins machine))))

(defun observed-apt-policy ()
  (apply #'apt-policy (loop for file in *apt-policy-files* collect
                        (when (probe-file file) (uiop:read-file-string file)))))

(defun write-apt-policy (policy)
  (loop for file in *apt-policy-files* for text in (or policy '(nil nil)) do
    (cond (text (write-text-file file text))
          ((probe-file file) (delete-file file)))))

(defun reconcile-apt-policy (machine)
  (let ((before (observed-apt-policy)) (desired (desired-apt-policy machine)))
    (unless (equal before desired)
      (handler-case
          (progn
            (write-apt-policy desired)
            (apt-command "update")
            t)
        (error (condition)
          (write-apt-policy before)
          (error condition))))))
