(load (merge-pathnames "tools-load.lisp" *load-truename*))
(hearth-tools::run-vm-security (member "--background" (uiop:command-line-arguments) :test #'equal))
