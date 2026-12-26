(in-package :hearth)

(defun trusted-git-options (path)
  ;; Trust only the specific administrator-controlled repository or checkout.
  ;; Controller-side Git operations never execute repository-owned hooks.
  (list "-c" (format nil "safe.directory=~A" (string-right-trim "/" (namestring (or (probe-file path) (pathname path)))))
        "-c" "core.hooksPath=/dev/null" "-c" "core.fsmonitor=false"))

(defun repository-hooks (repository)
  (merge-pathnames "git-hooks/"
                   (uiop:pathname-parent-directory-pathname (uiop:ensure-directory-pathname repository))))

(defun initialize-repository (path)
  (let ((directory (uiop:ensure-directory-pathname path)))
    (ensure-directories-exist directory)
    (uiop:run-program (list "git" "init" "--bare" "--initial-branch=main" (namestring directory))
                      :output *standard-output* :error-output *error-output*)
    directory))

(defun repository-head (path &optional (ref "refs/heads/main"))
  (unless (and (uiop:string-prefix-p "refs/heads/" ref) (single-line-p ref))
    (error "Only explicit branch references are supported."))
  (string-trim '(#\Space #\Newline #\Return)
               (uiop:run-program (append (list "git") (trusted-git-options path)
                                         (list "--git-dir" (namestring (pathname path))
                                               "rev-parse" "--verify" (concatenate 'string ref "^{commit}")))
                                 :output :string)))

(defun machine-repository-name (name)
  (format nil "~A.git" (machine-slug name)))

(defun git-dispatch-command (original repository
                             &optional (name (car (last (pathname-directory
                                                        (uiop:ensure-directory-pathname repository))))))
  "Map an SSH command for the exact repository name to an argv without a shell."
  (let ((operation
          (or (loop for pack in '("receive-pack" "upload-pack")
                    when (or (equal original (format nil "git-~A '~A'" pack name))
                             (equal original (format nil "git-~A ~A" pack name)))
                      return pack)
              (error "Unsupported Git SSH command: ~S" original))))
    (list "git" "-c" (format nil "core.hooksPath=~A" (repository-hooks repository))
          operation (namestring (pathname repository)))))

(defun dispatch-git (repository)
  (let* ((command (uiop:getenv "SSH_ORIGINAL_COMMAND"))
         (root (uiop:pathname-parent-directory-pathname (uiop:ensure-directory-pathname repository)))
         (identity (merge-pathnames "identity.sexp" root)))
    (unless command (error "git-shell requires SSH_ORIGINAL_COMMAND."))
    ;; Inherit the actual descriptors; Lisp character streams must not transcode
    ;; Git's binary protocol or buffer away its interactive packet exchange.
    (destructuring-bind (program &rest args)
        (if (probe-file identity)
            (git-dispatch-command command repository (machine-repository-name (getf (read-observation identity) :name)))
            (git-dispatch-command command repository))
      ;; The git account owns the mounted directory, not the root-owned link.
      (setf (car (last args)) (namestring (truename repository)))
      (let ((process (sb-ext:run-program "flock"
                                        (append (list "--shared" (namestring identity) program) args) :search t :input t :output t :error t :wait t)))
        (or (sb-ext:process-exit-code process) 1)))))
