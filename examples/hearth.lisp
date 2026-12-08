(in-package :hearth-user)

;; This is trusted administrator code. Its result describes the desired machine;
;; constructing it performs no package installation or service activation.
(machine
 :release "trixie"
 :packages '("ca-certificates" "git")
 :maintenance (maintenance :start "04:00" :end "05:00" :timezone "Europe/Paris")
 :services
 (list (service "website"
                :packages '("build-essential" "pkg-config" "libssl-dev")
                :build '(("make"))
                :run '("./bin/website" "--port" "8080")
                :port 8080
                :hostname "example.com"
                :state-directory "/var/lib/website")))
