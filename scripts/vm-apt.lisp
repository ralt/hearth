(load (merge-pathnames "tools-load.lisp" *load-truename*))
(hearth-tools:run-vm-apt (or (first (uiop:command-line-arguments)) "https://margaine.com/hearth/apt"))
