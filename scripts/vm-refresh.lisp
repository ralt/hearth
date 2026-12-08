(load (merge-pathnames "tools-load.lisp" *load-truename*))
(if (member "--background" (uiop:command-line-arguments) :test #'equal)
    (hearth-tools::background "scripts/vm-refresh.lisp" nil (hearth-tools::vm-path "refresh.log"))
    (progn
      (hearth-tools::stage-controller)
      (hearth-tools::guest "cd /opt/hearth" "make build > build/refresh-build.log 2>&1"
                           "install -m 0755 build/hearth /usr/local/bin/hearth"
                           "systemctl restart hearth.service")
      (format t "~&Refreshed the test VM's controller; application services remain independent.~%")))
