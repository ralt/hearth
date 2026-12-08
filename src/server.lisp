(in-package :hearth)

(defvar *http-server* nil)
(defvar *swank-port* nil)
(defvar *configuration-path* nil)
(defvar *observation-path* nil)
(defvar *plan-lock* (sb-thread:make-mutex :name "hearth plan"))
(defvar *management-root* nil)
(defvar *management-status* nil)
(defvar *machine-name* nil)
(defvar *stop-management-hook* nil)

(defun action-data (action)
  (list :kind (action-kind action) :target (action-target action) :details (action-details action)))

(defun plan-data (plan)
  (list :generation (plan-generation plan) :blockers (plan-blockers plan)
        :actions (mapcar #'action-data (plan-actions plan))))

(defun refresh-plan ()
  (sb-thread:with-mutex (*plan-lock*)
    (let* ((configuration (load-configuration *configuration-path*))
           (observed (if *observation-path* (read-observation *observation-path*) (observe-debian)))
           (plan (make-plan configuration observed)))
      ;; Publish together only after configuration and observation succeed.
      (setf *configuration* configuration *current-plan* plan)
      plan)))

(defun data-response (data)
  (setf (hunchentoot:content-type*) "text/plain; charset=utf-8"
        (hunchentoot:header-out "Cache-Control") "no-store"
        (hunchentoot:header-out "X-Content-Type-Options") "nosniff")
  (let ((*print-pretty* t) (*package* (find-package :cl-user))) (write-to-string data)))

(defun status-handler ()
  (data-response (list :name "hearth" :version +version+ :mode (if *management-root* :managed :preview)
                       :machine-name *machine-name*
                       :host-mutation-enabled (not (null *management-root*))
                       :state *management-status*
                       :network-policy (when *configuration* (firewall-data (machine-firewall *configuration*)))
                       :ssh-protection (when *configuration* (ssh-protection-data (machine-ssh-protection *configuration*)))
                       :generation (plan-generation *current-plan*)
                       :changes (length (plan-actions *current-plan*)))))

(defun plan-handler () (data-response (plan-data *current-plan*)))

(defun logs-handler ()
  (let* ((name (hunchentoot:get-parameter "service"))
         (service (and *configuration* (find name (machine-services *configuration*) :key #'service-name :test #'equal))))
    (unless service (setf (hunchentoot:return-code*) 404) (return-from logs-handler "Unknown service"))
    (setf (hunchentoot:content-type*) "text/plain; charset=utf-8"
          (hunchentoot:header-out "Cache-Control") "no-store")
    (when (equal (hunchentoot:get-parameter "download") "1")
      (setf (hunchentoot:header-out "Content-Disposition")
            (format nil "attachment; filename=hearth-~A.log" name)))
    (uiop:run-program (list "journalctl" "--unit" (if (service-run service) (application-unit-name name) "nginx.service")
                            "--no-pager" "--lines" "1000" "--output" "short-iso") :output :string)))

(defun escape-html (value)
  (with-output-to-string (stream)
    (loop for char across (princ-to-string value) do
      (write-string (case char (#\& "&amp;") (#\< "&lt;") (#\> "&gt;") (#\" "&quot;")
                          (#\' "&#39;") (otherwise (string char))) stream))))

(defun dashboard-handler ()
  (setf (hunchentoot:content-type*) "text/html; charset=utf-8"
        (hunchentoot:header-out "Cache-Control") "no-store"
        (hunchentoot:header-out "Content-Security-Policy")
        "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'")
  (with-output-to-string (stream)
    (write-string "<!doctype html><html lang='en'><meta charset='utf-8'><meta name='viewport' content='width=device-width, initial-scale=1'><title>Operations · Hearth</title><style>body{font:17px/1.6 system-ui,sans-serif;max-width:1000px;margin:50px auto;padding:0 24px;color:#183c34;background:#fbfbf7}h1,h2{font-family:Georgia,serif;font-weight:400}h1{font-size:52px;margin:0}a{color:inherit;text-underline-offset:4px}nav{display:flex;gap:25px;margin:20px 0 35px}section{border-top:1px solid #dce1d7;padding:15px 0}pre{white-space:pre-wrap;overflow-wrap:anywhere;font-size:14px;background:#eef1e8;padding:22px;border-radius:5px}li{margin:12px 0}small{color:#5e6f67;overflow-wrap:anywhere}</style><h1>hearth.</h1><p>Your machine, in view.</p><nav><a href='/'>Refresh</a><a href='/status'>Machine state</a><a href='/plan'>Change plan</a></nav>" stream)
    (when *machine-name* (format stream "<p>~A’s place.</p>" (escape-html *machine-name*)))
    (format stream "<section><h2>~A</h2><p>~D planned changes.</p><small>Generation ~A</small></section>"
            (if *management-root* "Machine management" "Read-only planning preview")
            (length (plan-actions *current-plan*)) (escape-html (plan-generation *current-plan*)))
    (when *management-status*
      (format stream "<section><h2>Latest operation</h2><p>~A</p><details><summary>Inspect operation data</summary><pre>~A</pre></details></section>"
              (escape-html (string-downcase (symbol-name (getf *management-status* :phase :unknown))))
              (escape-html *management-status*)))
    (when *configuration*
      (let ((policy (machine-firewall *configuration*)))
        (write-string "<section><h2>Network policy</h2><p>Default deny · incoming, outgoing, and forwarded traffic.</p><ul>" stream)
        (dolist (entry (list (cons "Incoming" (firewall-incoming policy)) (cons "Outgoing" (firewall-outgoing policy))))
          (format stream "<li>~A: ~A</li>" (car entry)
                  (if (cdr entry)
                      (escape-html (format nil "~{~A~^, ~}" (loop for (protocol port) in (cdr entry)
                                                              collect (format nil "~A ~D" protocol port)))) "no application ports allowed")))
        (write-string "</ul><small>Desired policy from Git. Established connections, loopback, and essential network control traffic are preserved.</small></section>" stream))
      (format stream "<section><h2>SSH protection</h2><p>Key-only authentication. Fail2ban blocks an address for ~D seconds after ~D failures in ~D seconds.</p></section>"
              (ssh-protection-ban-time (machine-ssh-protection *configuration*))
              (ssh-protection-max-retries (machine-ssh-protection *configuration*))
              (ssh-protection-find-time (machine-ssh-protection *configuration*)))
      (when (public-services *configuration*)
        (write-string "<section><h2>Public websites</h2><ul>" stream)
        (dolist (service (public-services *configuration*))
          (let ((url (format nil "~A://~A/" (if (eq :automatic (service-tls service)) "https" "http") (service-hostname service))))
            (format stream "<li>~A · <a href='~A'>~A</a></li>" (escape-html (service-name service)) url url)))
        (write-string "</ul></section>" stream)))
    (format stream "<section><h2>Machine load</h2><pre>~A</pre></section>"
            (escape-html (uiop:read-file-string #P"/proc/loadavg")))
    (write-string "<section><h2>Application logs</h2><ul>" stream)
    (dolist (service (when *configuration* (machine-services *configuration*)))
      (let ((name (service-name service)))
        (format stream "<li>~A · <a href='/logs?service=~A'>Read logs</a> · <a href='/logs?service=~A&amp;download=1'>Download logs</a></li>"
                (escape-html name) name name)))
    (write-string "</ul><small>Latest 1,000 journal entries per service. Refresh to see new output.</small></section></html>" stream)))

(defclass hearth-acceptor (hunchentoot:acceptor) ())

(defmethod hunchentoot:acceptor-dispatch-request ((acceptor hearth-acceptor) request)
  (declare (ignore acceptor))
  (if (string= (hunchentoot:request-method request) "GET")
      (cond ((equal (hunchentoot:script-name request) "/") (dashboard-handler))
            ((equal (hunchentoot:script-name request) "/logs") (logs-handler))
            ((equal (hunchentoot:script-name request) "/health")
             (setf (hunchentoot:content-type*) "text/plain; charset=utf-8") "ok")
            ((equal (hunchentoot:script-name request) "/status") (status-handler))
            ((equal (hunchentoot:script-name request) "/plan") (plan-handler))
            (t (setf (hunchentoot:return-code*) 404) "Not found"))
      (progn (setf (hunchentoot:return-code*) 405
                   (hunchentoot:header-out "Allow") "GET") "Method not allowed")))

(defun stop-server ()
  (when *stop-management-hook* (funcall *stop-management-hook*))
  (when *http-server*
    (hunchentoot:stop *http-server*) (setf *http-server* nil))
  (when *swank-port*
    (swank:stop-server *swank-port*) (setf *swank-port* nil)))

(defun serve (configuration &key observed (port 7474) (swank-port 4005))
  "Start an inspectable planning controller. Both listeners are loopback-only."
  (when *http-server* (error "Hearth is already serving."))
  (setf *configuration-path* configuration *observation-path* observed)
  (if configuration (refresh-plan)
      (setf *current-plan* (%plan "waiting-for-first-push" nil nil)))
  (handler-case
      (progn
        (setf *http-server* (make-instance 'hearth-acceptor :address "127.0.0.1" :port port
                                           :access-log-destination nil :message-log-destination *error-output*))
        (hunchentoot:start *http-server*)
        ;; Recent Swank uses the control connection for output. Older versions
        ;; expose a switch; disable the extra connection when that switch exists.
        (let ((switch (find-symbol "*USE-DEDICATED-OUTPUT-STREAM*" :swank)))
          (when switch (set switch nil)))
        (swank:create-server :interface "127.0.0.1" :port swank-port :dont-close t)
        (setf *swank-port* swank-port)
        (format t "~&Hearth ~A: ~A controller at http://127.0.0.1:~D~%Swank: 127.0.0.1:~D~%"
                +version+ (if *management-root* "machine-management" "read-only planning") port swank-port)
        (finish-output))
    (error (condition) (stop-server) (error condition)))
  *http-server*)
