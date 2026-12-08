(asdf:defsystem "hearth-packaging"
  :description "Native Debian packaging and signed APT publication for Hearth."
  :license "GPL-3.0-only"
  :depends-on ("hearth/tools" "linux-packaging")
  :components ((:file "tools/packaging")))
