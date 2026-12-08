(load (merge-pathnames "tools-load.lisp" *load-truename*))
(uiop:symbol-call :ql :quickload "hearth-packaging" :silent t)
(hearth-packaging:generate-repository)
