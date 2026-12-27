(load (merge-pathnames "load.lisp" *load-truename*))
(ensure-directories-exist (merge-pathnames "build/" *hearth-root*))
;; Bake the local interface into the image; no source checkout, CDN, or asset
;; server is required on the managed machine. Refresh even when only UI changed.
(setf hearth::*dashboard-assets* (hearth::load-dashboard-assets))
;; Remember this image's native build environment. The running controller uses
;; it to notice Debian changes which require a rebuild. This currently hashes
;; the whole installed package inventory rather than an exact dependency graph.
(setf hearth::*controller-package-fingerprint*
      (when (equal "debian" (hearth::os-release-value "ID"))
        (hearth::digest-data (getf (hearth:observe-debian) :packages))))
;; Carry the rebuild recipe and pinned source in the saved executable. After
;; an OS upgrade, Hearth can reconstruct a checkout and rebuild itself even on
;; a VM where only the binary was originally installed.
(setf hearth::*embedded-controller-files*
      (loop for relative in '("hearth.asd" "qlfile" "qlfile.lock" "scripts/toolchain.lisp" "scripts/deps.lisp"
                               "scripts/load.lisp" "scripts/build.lisp"
                               "src/package.lisp" "src/model.lisp" "src/repositories.lisp" "src/maintenance.lisp"
                               "src/plan.lisp" "src/debian.lisp" "src/git.lisp" "src/apply.lisp" "src/infrastructure.lisp"
                               "src/volume.py" "src/backup.py" "src/local.py" "src/offline.py" "src/static.lisp"
                               "src/firewall.lisp" "src/protection.lisp" "src/git-access.lisp" "src/administrators.lisp" "src/receive.lisp" "src/routing.lisp"
                               "src/statistics.lisp" "src/server.lisp" "src/metrics.lisp" "src/updates.lisp" "src/dashboard.lisp"
                               "ui/index.html" "ui/dashboard.css" "ui/dashboard.js" "ui/hearth.svg"
                               "src/bootstrap-config.lisp" "src/manage.lisp" "src/main.lisp")
            collect (cons relative (uiop:read-file-string (merge-pathnames relative *hearth-root*)))))
;; Load extensions before saving so basic SLIME inspection/redefinition does not
;; require the build machine's Swank source tree on the target VM.
(let ((switch (find-symbol "*USE-DEDICATED-OUTPUT-STREAM*" :swank)))
  (when switch (set switch nil)))
(sb-ext:save-lisp-and-die
 (merge-pathnames "build/hearth" *hearth-root*)
 :executable t :compression t :save-runtime-options t
 :toplevel (lambda () (sb-ext:exit :code (hearth:main))))
