(load (merge-pathnames "tools-load.lisp" *load-truename*))
(hearth-tools:vm-main (uiop:command-line-arguments))
