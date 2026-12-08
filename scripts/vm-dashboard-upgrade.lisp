(load (merge-pathnames "tools-load.lisp" *load-truename*))
(unless (fiveam:run! 'hearth-tools::dashboard-package-upgrade) (error "Dashboard package upgrade regression failed"))
