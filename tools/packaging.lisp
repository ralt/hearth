(defpackage :hearth-packaging (:use :cl) (:export :prebuilt-deb :generate-repository))
(in-package :hearth-packaging)

(defclass prebuilt-deb (linux-packaging:deb) ())

;; Hearth saves a regular SBCL executable and uses system shared libraries.
;; Adapt linux-packaging's ASDF operation to that prebuilt image rather than
;; requiring its static-program-op and a custom linkable SBCL runtime.
(defmethod asdf:component-depends-on ((operation linux-packaging:build-op) (system prebuilt-deb))
  '((asdf:load-op "hearth")))

(defmethod asdf:operation-done-p ((operation linux-packaging:build-op) (system prebuilt-deb)) nil)

(defmethod asdf:output-files ((operation linux-packaging:build-op) (system prebuilt-deb))
  (values (list (merge-pathnames (format nil "build/packages/hearth_~A_amd64.deb" (asdf:component-version system))
                                 (asdf:system-source-directory "hearth"))) t))

(defun project (path) (merge-pathnames path (asdf:system-source-directory "hearth")))
(defun command (args &rest options) (apply #'hearth-tools::command args options))

(defun ensure-fpm ()
  (let* ((home (project ".tools/gems/")) (binary (merge-pathnames "bin/fpm" home)))
    (unless (probe-file binary)
      (command (list "env" (format nil "GEM_HOME=~A" home) (format nil "GEM_PATH=~A" home)
                      (format nil "GEM_SPEC_CACHE=~A" (project ".cache/gem/")) "gem" "install" "fpm"
                      "--version" "1.17.0" "--no-document" "--install-dir" home) :output *standard-output*))
    binary))

(defun native-dependencies (system)
  ;; Debian keeps ldconfig in sbin, which is often absent from a developer's PATH.
  (sb-posix:setenv "PATH" (concatenate 'string (uiop:getenv "PATH") ":/usr/sbin:/sbin") 1)
  (let* ((dependencies (linux-packaging/package::find-dependencies system))
         (libc (hearth::os-release-value "VERSION_ID")))
    (unless (equal libc "13") (error "The first published package targets Debian 13; build it on Debian 13."))
    ;; Declare the distribution baseline explicitly; never offer a Trixie-built
    ;; binary to a Bookworm host merely because the package name matches.
    (unless (equal (string-trim '(#\Newline) (command '("dpkg" "--print-architecture"))) "amd64")
      (error "The first published package targets amd64."))
    (sort (remove-duplicates (cons "libc6 (>= 2.41)" (remove "libc6" dependencies :test #'equal)) :test #'equal) #'string<)))

(defun third-party-notices ()
  (let ((output (project "build/THIRD-PARTY-NOTICES")))
    (with-open-file (stream output :direction :output :if-exists :supersede :if-does-not-exist :create)
      (format stream "Hearth dependency notices~%Dependencies retain their own licenses. Exact sources are recorded in qlfile.lock.~%")
      (dolist (directory (directory (project ".qlot/dists/*/software/*/")))
        (let* ((files (uiop:directory-files directory))
               (licenses (remove-if-not (lambda (path)
                                           (let ((name (string-upcase (file-namestring path))))
                                             (some (lambda (prefix) (uiop:string-prefix-p prefix name))
                                                   '("LICENSE" "LICENCE" "COPYING" "COPYRIGHT")))) files)))
          (dolist (path (or licenses (remove-if-not (lambda (path) (uiop:string-prefix-p "README" (string-upcase (file-namestring path)))) files)))
            (format stream "~%~%===== ~A =====~%~A~%" (enough-namestring path (project ".qlot/")) (uiop:read-file-string path))))))
    output))

(defun normalize-public-tree (root)
  (sb-posix:chmod root #o755)
  (dolist (file (uiop:directory-files root)) (sb-posix:chmod file #o644))
  (dolist (directory (uiop:subdirectories root)) (normalize-public-tree directory)))

(defun package-stage (binary)
  (let* ((stage (project "build/package-root/"))
         (docs (merge-pathnames "usr/share/doc/hearth/" stage)))
    (when (probe-file stage) (uiop:delete-directory-tree stage :validate t))
    (ensure-directories-exist docs)
    (ensure-directories-exist (merge-pathnames "usr/bin/" stage))
    (uiop:copy-file binary (merge-pathnames "usr/bin/hearth" stage))
    (dolist (pair (list (cons (project "LICENSE") "copyright") (cons (project "README.md") "README.md")
                        (cons (third-party-notices) "THIRD-PARTY-NOTICES")
                        (cons (project "qlfile") "qlfile") (cons (project "qlfile.lock") "qlfile.lock")))
      (uiop:copy-file (car pair) (merge-pathnames (cdr pair) docs)))
    (command (list "cp" "-a" (project "docs/") (merge-pathnames "docs/" docs)))
    (normalize-public-tree stage)
    (sb-posix:chmod (merge-pathnames "usr/bin/hearth" stage) #o755)
    stage))

(defun upgrade-hook ()
  (let ((path (project "build/package-before-upgrade")))
    (hearth::write-text-file
     path
     (format nil "#!/bin/sh~%set -eu~%[ -d /run/systemd/system ] || exit 0~%if systemctl is-active --quiet hearth.service; then~%  if grep -Fq '/hearth.service' /proc/self/cgroup; then~%    echo 'Upgrade Hearth from an administrator SSH session, then run hearth bootstrap.' >&2~%    exit 1~%  fi~%  systemctl stop hearth.service~%fi~%# Applications keep running. Bootstrap resumes the upgraded controller.~%")
     :mode #o755)
    path))

(defmethod asdf:perform ((operation linux-packaging:build-op) (system prebuilt-deb))
  (declare (ignore operation))
  (let* ((binary (project "build/hearth")) (output (project "build/packages/"))
         (version (asdf:component-version system))
         (package (merge-pathnames (format nil "hearth_~A_amd64.deb" version) output))
         (fpm (ensure-fpm)) (gem-home (project ".tools/gems/"))
         (stage (package-stage binary)))
    (unless (probe-file binary) (error "Build the executable with make build first."))
    (ensure-directories-exist output)
    (when (probe-file package) (delete-file package))
    (let ((old-mask (sb-posix:umask #o022)))
      (unwind-protect
       (command (append (list "env" (format nil "GEM_HOME=~A" gem-home) (format nil "GEM_PATH=~A" gem-home)
                            fpm "-s" "dir" "-t" "deb" "--name" "hearth" "--version" version
                            "--architecture" "amd64" "--maintainer" "Florian Margaine <florian@margaine.com>"
                            "--license" "GPL-3.0-only" "--url" "https://margaine.com/hearth/"
                            "--description" "A self-hosted PaaS with Debian at heart. Pet, not cattle."
                            "--package" package "--before-upgrade" (upgrade-hook) "-C" stage)
                      (loop for dependency in (native-dependencies system) append (list "--depends" dependency))
                      '(".")) :output *standard-output*)
       (sb-posix:umask old-mask)))
    (format t "~&Built ~A with shared-library dependencies.~%" package)))

(defun ensure-repogen ()
  (let ((binary (project ".tools/repogen-1.0.4")))
    (unless (probe-file binary)
      (ensure-directories-exist binary)
      (command (list "curl" "--fail" "--location" "--proto" "=https" "--output" binary
                      "https://github.com/ralt/repogen/releases/download/v1.0.4/repogen-linux-amd64"))
      (unless (equal "8c7f4c979eb79cd677d3ca5ba1d30328ed7817c69a0156a8d7680e8fde61bdd8"
                     (subseq (command (list "sha256sum" binary)) 0 64))
        (delete-file binary) (error "Repogen checksum mismatch"))
      (sb-posix:chmod binary #o755))
    binary))

(defun ensure-signing-key ()
  (let* ((home (project ".state/gnupg/")) (secret (project ".state/apt-signing-key.asc"))
         (public (project "website/apt/hearth.asc")))
    (ensure-directories-exist home) (sb-posix:chmod home #o700)
    (unless (probe-file secret)
      (command (list "gpg" "--homedir" home "--batch" "--pinentry-mode" "loopback" "--passphrase" ""
                      "--quick-generate-key" "Hearth APT Repository <hearth-releases@margaine.com>" "rsa3072" "sign" "2y"))
      (hearth::write-text-file secret (command (list "gpg" "--homedir" home "--batch" "--armor" "--export-secret-keys")) :mode #o600))
    (ensure-directories-exist public)
    (hearth::write-text-file public (command (list "gpg" "--homedir" home "--batch" "--armor" "--export")))
    (values secret public home)))

(defun generate-repository ()
  (multiple-value-bind (secret public home) (ensure-signing-key)
    (declare (ignore public))
    (let ((binary (ensure-repogen)) (output (project "website/apt/")))
      (command (list binary "generate" "--input-dir" (project "build/packages/") "--output-dir" output
                      "--gpg-key" secret "--codename" "trixie" "--suite" "trixie"
                      "--origin" "Hearth" "--label" "Hearth development preview" "--arch" "amd64")
               :output *standard-output*)
      (normalize-public-tree output)
      (command (list "gpg" "--homedir" home "--verify" (merge-pathnames "dists/trixie/InRelease" output)))
      (format t "~&Signed APT repository generated at ~A~%Private signing material stays in ignored .state/. Back it up securely.~%" output))))
