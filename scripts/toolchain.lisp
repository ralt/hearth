(require :asdf)
(asdf:initialize-source-registry
 (list :source-registry
       (list :directory (uiop:pathname-parent-directory-pathname (uiop:pathname-directory-pathname *load-truename*)))
       :ignore-inherited-configuration))
(require :sb-posix)
(defpackage :hearth-toolchain (:use :cl) (:export :ensure-dependencies :qlot :root))
(in-package :hearth-toolchain)

(defparameter *root*
  (uiop:pathname-parent-directory-pathname (uiop:pathname-directory-pathname *load-truename*)))
(defparameter *qlot-version* "1.8.4")
(defparameter *qlot-sha256* "1b97df7d7ac3b32f6350d0519a048792f2c4da497d43e6346bbe47e488b50ff4")
(defun root () *root*)

(defun qlot ()
  "Use a checksum-pinned, project-local Qlot release, never another project's environment."
  (let* ((parent (merge-pathnames ".tools/" *root*))
         (directory (merge-pathnames (format nil "qlot-~A/" *qlot-version*) parent))
         (binary (merge-pathnames "bin/qlot" directory))
         (archive (merge-pathnames (format nil "qlot-~A.tar.gz" *qlot-version*) parent)))
    (unless (probe-file binary)
      (ensure-directories-exist parent)
      (unless (probe-file archive)
        (uiop:run-program (list "curl" "--fail" "--location" "--proto" "=https" "--retry" "2"
                                (format nil "https://github.com/fukamachi/qlot/releases/download/~A/qlot-~A.tar.gz"
                                        *qlot-version* *qlot-version*) "--output" (namestring archive))
                          :output *standard-output* :error-output *error-output*))
      (unless (equal *qlot-sha256* (subseq (uiop:run-program (list "sha256sum" (namestring archive)) :output :string) 0 64))
        (error "Qlot archive checksum does not match the pinned release."))
      (let ((extraction (merge-pathnames (format nil "extract-~A/" (gensym "QLOT")) parent)))
        (ensure-directories-exist extraction)
        (uiop:run-program (list "tar" "-xzf" (namestring archive) "--no-same-owner" "-C" (namestring extraction)))
        (rename-file (merge-pathnames "qlot/" extraction) directory)
        (uiop:delete-directory-tree extraction :validate t)))
    binary))

(defun lock-fingerprint ()
  (let ((files (remove-if-not #'probe-file (list (merge-pathnames "qlfile" *root*)
                                                 (merge-pathnames "qlfile.lock" *root*)))))
    (uiop:run-program (append (list "sha256sum") (mapcar #'namestring files)) :output :string)))

(defun ensure-dependencies (&key force update)
  (sb-posix:setenv "XDG_CACHE_HOME" (namestring (merge-pathnames ".cache/" *root*)) 1)
  ;; ASDF may have initialized its cache while loading SB-POSIX above. Refresh
  ;; it after selecting the project-local cache, including direct script calls.
  (asdf:initialize-output-translations
   (list :output-translations (list t (list (merge-pathnames ".cache/common-lisp/" *root*) :implementation))
         :ignore-inherited-configuration))
  (let* ((stamp (merge-pathnames ".qlot/hearth-lock.txt" *root*))
         (setup (merge-pathnames ".qlot/setup.lisp" *root*))
         (before (lock-fingerprint)))
    (when (or force update (not (probe-file setup)) (not (probe-file stamp))
              (not (equal before (uiop:read-file-string stamp))))
      (uiop:run-program (list (namestring (qlot)) (if update "update" "install") "--no-cache")
                        :directory *root* :output *standard-output* :error-output *error-output*)
      (with-open-file (stream stamp :direction :output :if-exists :supersede :if-does-not-exist :create)
        (write-string (lock-fingerprint) stream)))
    setup))
