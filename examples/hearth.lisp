(in-package :hearth-user)

;; Maple serves the website on loopback. Keep the administrator keys and
;; SSH port from your own machine's generated configuration when deploying.
(machine
 :name "Maple"
 :release "trixie"
 :data-volume (data-volume :size-gib 8)
 :firewall (firewall
            :incoming '((:tcp 22))
            :outgoing '(("deb.debian.org" :tcp 80 443)
                        ("security.debian.org" :tcp 443)
                        ("debian.pool.ntp.org" :udp 123)))
 :maintenance (maintenance :start "04:00" :end "05:00" :timezone "Europe/Paris")
 :applications
 (list (application "website"
                    :directory "native-app"
                    :packages '("build-essential" "pkg-config" "libssl-dev")
                    :build '(("make"))
                    :run '("./bin/website")
                    :port 8080)))
