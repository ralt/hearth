(load (merge-pathnames "tools-load.lisp" *load-truename*))
(unless (fiveam:run! 'hearth-tools::observed-vm) (error "Observability VM regression failed"))
