(require :asdf)

(defparameter *hearth-root*
  (uiop:pathname-parent-directory-pathname (uiop:pathname-directory-pathname *load-truename*)))

;; Do not inherit another project's registry or Quicklisp environment. Native
;; libraries remain system-managed; these are build-time Lisp source locations.
(let* ((quicklisp (or (uiop:getenv "QUICKLISP_HOME")
                     (namestring (merge-pathnames "quicklisp/" (user-homedir-pathname)))))
       (swank (or (uiop:getenv "SWANK_SOURCE")
                  (first (directory (merge-pathnames ".emacs.d/elpa/slime-*/swank.asd"
                                                       (user-homedir-pathname))))))
       (entries (list (list :directory *hearth-root*)
                      (list :tree #P"/usr/share/common-lisp/source/")
                      (list :tree (merge-pathnames "local-projects/"
                                                   (uiop:ensure-directory-pathname quicklisp)))
                      (list :tree (merge-pathnames "dists/quicklisp/software/"
                                                   (uiop:ensure-directory-pathname quicklisp))))))
  (when swank
    (push (list :directory (if (uiop:directory-pathname-p (pathname swank))
                               (pathname swank) (uiop:pathname-directory-pathname swank))) entries))
  (asdf:initialize-source-registry (append (list :source-registry) entries (list :ignore-inherited-configuration))))

(asdf:load-system "hearth")

;; Debian 12 ships Swank 2.27, whose extensions predate the swank/exts ASDF
;; system. Preload them through its loader so the executable stays self-contained.
(if (asdf:find-system "swank/exts" nil)
    (asdf:load-system "swank/exts")
    (uiop:symbol-call :swank-loader :init :load-contribs t :setup nil))
