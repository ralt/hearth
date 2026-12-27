(in-package :hearth-user)

;; The disposable regression VM intentionally has an all-day test window.
;; Real configurations default to 04:00–05:00 in Europe/Paris.
(machine :release "bookworm"
         :firewall (firewall :incoming '((:tcp 22))
                             :outgoing '((:tcp 80 "deb.debian.org") (:tcp 443 "deb.debian.org") (:tcp 443 "security.debian.org") (:udp 123 "debian.pool.ntp.org")))
         :maintenance (maintenance :start "00:00" :end "23:59" :timezone "UTC")
         :packages '("curl" "git")
         :applications (list (application "example" :packages '("build-essential" "pkg-config" "libssl-dev")
                                          :build '(("make")) :run '("./bin/website") :port 8080)))
