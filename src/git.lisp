(in-package :hearth)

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
               (uiop:run-program (list "git" "--git-dir" (namestring (pathname path))
                                       "rev-parse" "--verify" (concatenate 'string ref "^{commit}"))
                                 :output :string)))

(defun git-dispatch-command (original repository)
  "Map a narrowly accepted SSH command to an argv. Never invoke a shell.
Only the logical repository vm.git is exposed, regardless of filesystem path."
  (cond
    ((member original '("git-receive-pack 'vm.git'" "git-receive-pack vm.git") :test #'equal)
     (list "git-receive-pack" (namestring (pathname repository))))
    ((member original '("git-upload-pack 'vm.git'" "git-upload-pack vm.git") :test #'equal)
     (list "git-upload-pack" (namestring (pathname repository))))
    (t (error "Unsupported Git SSH command: ~S" original))))

(defun dispatch-git (repository)
  (let ((command (uiop:getenv "SSH_ORIGINAL_COMMAND")))
    (unless command (error "git-shell requires SSH_ORIGINAL_COMMAND."))
    ;; Inherit the actual descriptors; Lisp character streams must not transcode
    ;; Git's binary protocol or buffer away its interactive packet exchange.
    (let ((process (sb-ext:run-program (first (git-dispatch-command command repository))
                                       (rest (git-dispatch-command command repository))
                                       :search t :input t :output t :error t :wait t)))
      (or (sb-ext:process-exit-code process) 1))))
