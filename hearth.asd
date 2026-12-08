(asdf:defsystem "hearth"
  :description "A live Common Lisp caretaker for a Debian machine."
  :version "0.1.0"
  :depends-on ("uiop" "hunchentoot" "local-time" "swank" "sb-posix")
  :serial t
  :components ((:file "src/package")
               (:file "src/model")
               (:file "src/maintenance")
               (:file "src/plan")
               (:file "src/debian")
               (:file "src/git")
               (:file "src/apply")
               (:file "src/server")
               (:file "src/main"))
  :in-order-to ((test-op (test-op "hearth/tests"))))

(asdf:defsystem "hearth/tests"
  :depends-on ("hearth")
  :serial t
  :components ((:file "tests/core"))
  :perform (test-op (o c) (uiop:symbol-call :hearth-tests :run)))
