(load (merge-pathnames "tools-load.lisp" *load-truename*))
(unless (fiveam:run! 'hearth-tools::signed-apt-upgrade) (error "Hosted APT upgrade regression failed"))
