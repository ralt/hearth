(load (merge-pathnames "toolchain.lisp" *load-truename*))
(let ((arguments (uiop:command-line-arguments)))
  (cond ((or (null arguments) (equal (first arguments) "install"))
         (hearth-toolchain:ensure-dependencies :force t))
        ((equal (first arguments) "update") (hearth-toolchain:ensure-dependencies :update t))
        ((equal (first arguments) "exec")
         (uiop:quit (nth-value 2 (uiop:run-program
                                  (cons (namestring (hearth-toolchain:qlot)) arguments)
                                  :directory (hearth-toolchain:root) :input :interactive :output :interactive
                                  :error-output :interactive :ignore-error-status t))))
        (t (error "Use deps.lisp install, update, or exec COMMAND."))))
