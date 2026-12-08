(load (merge-pathnames "tools-load.lisp" *load-truename*))
(unless (fiveam:run! 'hearth-tools::declarative-vm) (error "Declarative VM regression failed"))
