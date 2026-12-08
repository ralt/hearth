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
      (count-statistic :log-exports)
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
  (dashboard-asset "index.html" "text/html; charset=utf-8"))

(defclass hearth-acceptor (hunchentoot:acceptor) ())

(defmethod hunchentoot:acceptor-dispatch-request :around ((acceptor hearth-acceptor) request)
  (let ((route (request-started (hunchentoot:script-name request)))
        (started (get-internal-real-time)) (completed nil))
    (unwind-protect
         (prog1 (call-next-method) (setf completed t))
      (request-finished route (if completed (hunchentoot:return-code*) 500)
                        (/ (- (get-internal-real-time) started) (float internal-time-units-per-second))))))

(defmethod hunchentoot:acceptor-dispatch-request ((acceptor hearth-acceptor) request)
  (declare (ignore acceptor))
  ;; A tunnel uses a loopback Host. Reject DNS-rebinding origins rather than
  ;; letting an arbitrary website turn localhost access into a metrics API.
  (let ((host (hunchentoot:header-in* :host request)))
    (unless (and host (or (member host '("localhost" "127.0.0.1" "[::1]") :test #'equalp)
                         (some (lambda (prefix) (and (uiop:string-prefix-p prefix (string-downcase host))
                                                    (plusp (length (subseq host (length prefix))))
                                                    (every #'digit-char-p (subseq host (length prefix)))))
                               '("localhost:" "127.0.0.1:" "[::1]:"))))
      (setf (hunchentoot:return-code*) 403)
      (return-from hunchentoot:acceptor-dispatch-request "Use the localhost SSH tunnel to access Hearth.")))
  (if (string= (hunchentoot:request-method request) "GET")
      (cond ((equal (hunchentoot:script-name request) "/") (dashboard-handler))
            ((equal (hunchentoot:script-name request) "/assets/dashboard.css") (dashboard-asset "dashboard.css" "text/css; charset=utf-8"))
            ((equal (hunchentoot:script-name request) "/assets/dashboard.js") (dashboard-asset "dashboard.js" "text/javascript; charset=utf-8"))
            ((equal (hunchentoot:script-name request) "/assets/hearth.svg") (dashboard-asset "hearth.svg" "image/svg+xml"))
            ((equal (hunchentoot:script-name request) "/api/overview") (overview-handler))
            ((equal (hunchentoot:script-name request) "/events") (events-handler))
            ((equal (hunchentoot:script-name request) "/logs") (logs-handler))
            ((equal (hunchentoot:script-name request) "/health")
             (setf (hunchentoot:content-type*) "text/plain; charset=utf-8") "ok")
            ((equal (hunchentoot:script-name request) "/status") (status-handler))
            ((equal (hunchentoot:script-name request) "/plan") (plan-handler))
            (t (setf (hunchentoot:return-code*) 404) "Not found"))
      (progn (setf (hunchentoot:return-code*) 405
                   (hunchentoot:header-out "Allow") "GET") "Method not allowed")))

(defun stop-server ()
  (stop-metrics)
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
        (start-metrics)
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
