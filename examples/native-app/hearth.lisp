(in-package :hearth-user)

;; The disposable regression VM intentionally has an all-day test window.
;; Real configurations default to 04:00–05:00 in Europe/Paris.
(machine :release "bookworm"
         :maintenance (maintenance :start "00:00" :end "23:59" :timezone "UTC")
         :packages '("curl" "git")
         :services (list (service "example" :packages '("build-essential" "pkg-config" "libssl-dev")
                                          :build '(("make")) :run '("./bin/website") :port 8080)))
