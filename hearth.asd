(asdf:defsystem "hearth"
  :description "A live Common Lisp caretaker for a Debian machine."
  :version "0.4.2"
  :license "GPL-3.0-only"
  :depends-on ("uiop" "cl-ppcre" "hunchentoot" "local-time" "swank" "sb-posix" "sb-bsd-sockets")
  :serial t
  :components ((:file "src/package")
               (:file "src/model")
               (:file "src/repositories")
               (:file "src/maintenance")
               (:file "src/plan")
               (:file "src/debian")
               (:file "src/git")
               (:file "src/apply")
               (:file "src/infrastructure")
               (:file "src/static")
               (:file "src/firewall")
               (:file "src/protection")
               (:file "src/git-access")
               (:file "src/administrators")
               (:file "src/receive")
               (:file "src/routing")
               (:file "src/statistics")
               (:file "src/server")
               (:file "src/metrics")
               (:file "src/updates")
               (:file "src/dashboard")
               (:file "src/bootstrap-config")
               (:file "src/manage")
               (:file "src/main"))
  :in-order-to ((test-op (test-op "hearth/tests"))))

(asdf:defsystem "hearth/tests"
  :depends-on ("hearth" "fiveam" "cl-ppcre")
  :serial t
  :components ((:file "tests/core") (:file "tests/observability"))
  :perform (test-op (o c) (uiop:symbol-call :hearth-tests :run)))

(asdf:defsystem "hearth/tools"
  :depends-on ("hearth/tests" "cl-ppcre")
  :serial t
  :components ((:file "tools/core") (:file "tools/site") (:file "tools/smoke") (:file "tools/vm")
               (:file "tools/apt") (:file "tools/routing-vm") (:file "tools/security-vm") (:file "tools/git-vm") (:file "tools/apps-vm")
               (:file "tools/observability-vm")))
