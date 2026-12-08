(load (merge-pathnames "tools-load.lisp" *load-truename*))
(unless (fiveam:run! 'hearth-tools::bootstrap-network-policy) (error "Bootstrap policy regression failed"))
