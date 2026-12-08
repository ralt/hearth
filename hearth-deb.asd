(asdf:defsystem "hearth-deb"
  :defsystem-depends-on ("hearth-packaging")
  :class "hearth-packaging:prebuilt-deb"
  :build-operation "linux-packaging:build-op"
  :package-name "hearth"
  :version "0.4.1"
  :author "Florian Margaine <florian@margaine.com>"
  :description "A self-hosted PaaS with Debian at heart. Pet, not cattle."
  :license "GPL-3.0-only"
  :homepage "https://margaine.com/hearth/"
  :additional-dependencies ("git" "curl" "ca-certificates" "systemd" "passwd" "util-linux" "coreutils" "tar" "tzdata")
  :build-pathname "build/hearth")
