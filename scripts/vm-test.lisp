(load (merge-pathnames "tools-load.lisp" *load-truename*))
(let ((arguments (uiop:command-line-arguments)))
  (hearth-tools:run-vm-upgrade :background-p (member "--background" arguments :test #'equal)
                            :resume (member "--resume" arguments :test #'equal)))
