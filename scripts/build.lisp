(load (merge-pathnames "load.lisp" *load-truename*))
(ensure-directories-exist (merge-pathnames "build/" *hearth-root*))
(setf hearth::*embedded-controller-files*
      (loop for relative in '("hearth.asd" "qlfile" "qlfile.lock" "scripts/toolchain.lisp" "scripts/deps.lisp"
                               "scripts/load.lisp" "scripts/build.lisp"
                               "src/package.lisp" "src/model.lisp" "src/maintenance.lisp"
                               "src/plan.lisp" "src/debian.lisp" "src/git.lisp" "src/apply.lisp"
                               "src/server.lisp" "src/manage.lisp" "src/main.lisp")
            collect (cons relative (uiop:read-file-string (merge-pathnames relative *hearth-root*)))))
;; Load extensions before saving so basic SLIME inspection/redefinition does not
;; require the build machine's Swank source tree on the target VM.
(let ((switch (find-symbol "*USE-DEDICATED-OUTPUT-STREAM*" :swank)))
  (when switch (set switch nil)))
(sb-ext:save-lisp-and-die
 (merge-pathnames "build/hearth" *hearth-root*)
 :executable t :compression t :save-runtime-options t
 :toplevel (lambda () (sb-ext:exit :code (hearth:main))))
