(load (merge-pathnames "load.lisp" *load-truename*))
(uiop:symbol-call :ql :quickload "hearth/tools" :silent t)
