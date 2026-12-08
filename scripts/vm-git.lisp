(load (merge-pathnames "tools-load.lisp" *load-truename*))
(unless (fiveam:run! 'hearth-tools::git-account-migration) (error "Git-account migration regression failed"))
