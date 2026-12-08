(in-package :hearth)

(defun prepare-static-roots (service release)
  (let ((working (service-working-directory service release)))
    (dolist (location (service-locations service))
      (when (eq :root (second location))
        (let ((root (truename (merge-pathnames (uiop:ensure-directory-pathname (third location)) working))))
          (unless (uiop:subpathp root (truename release)) (error "Static root escapes its release."))
          ;; Only explicitly exported trees become readable by the web worker.
          ;; chmod does not follow symlinks encountered during recursion; Nginx
          ;; additionally disables symlink serving in these locations.
          (host-command (list "chmod" "-R" "a+rX" (namestring root)))
          (loop for directory = root then (uiop:pathname-parent-directory-pathname directory)
                while (and directory (uiop:subpathp directory (truename release))) do
                  (host-command (list "chmod" "a+x" (namestring directory)))))))))
