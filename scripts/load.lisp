(require :asdf)
(load (merge-pathnames "toolchain.lisp" *load-truename*))
(defparameter *hearth-root* (hearth-toolchain:root))
(load (hearth-toolchain:ensure-dependencies))

;; Qlot is the only Lisp dependency source. System shared libraries remain
;; Debian-managed; other projects and the user's global ASDF registry stay out.
(asdf:initialize-source-registry
 (list :source-registry (list :directory *hearth-root*)
       (list :tree (merge-pathnames ".qlot/" *hearth-root*)) :ignore-inherited-configuration))
(uiop:symbol-call :ql :quickload "hearth" :silent t)
(dolist (name '("hunchentoot" "local-time" "cffi" "usocket" "swank"))
  (unless (uiop:subpathp (asdf:system-source-directory name) (merge-pathnames ".qlot/" *hearth-root*))
    (error "Dependency ~A was loaded outside Hearth's Qlot environment." name)))
(if (asdf:find-system "swank/exts" nil)
    (asdf:load-system "swank/exts")
    (uiop:symbol-call :swank-loader :init :load-contribs t :setup nil))
