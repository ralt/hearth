(in-package :hearth)

(defvar *http-server* nil)
(defvar *swank-port* nil)
(defvar *configuration-path* nil)
(defvar *observation-path* nil)
(defvar *plan-lock* (sb-thread:make-mutex :name "hearth plan"))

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
  (data-response (list :name "hearth" :version +version+ :mode :preview
                       :host-mutation-enabled nil
                       :generation (plan-generation *current-plan*)
                       :changes (length (plan-actions *current-plan*)))))

(defun plan-handler () (data-response (plan-data *current-plan*)))

(defclass hearth-acceptor (hunchentoot:acceptor) ())

(defmethod hunchentoot:acceptor-dispatch-request ((acceptor hearth-acceptor) request)
  (declare (ignore acceptor))
  (if (string= (hunchentoot:request-method request) "GET")
      (cond ((equal (hunchentoot:script-name request) "/health")
             (setf (hunchentoot:content-type*) "text/plain; charset=utf-8") "ok")
            ((equal (hunchentoot:script-name request) "/status") (status-handler))
            ((equal (hunchentoot:script-name request) "/plan") (plan-handler))
            (t (setf (hunchentoot:return-code*) 404) "Not found"))
      (progn (setf (hunchentoot:return-code*) 405
                   (hunchentoot:header-out "Allow") "GET") "Method not allowed")))

(defun stop-server ()
  (when *http-server*
    (hunchentoot:stop *http-server*) (setf *http-server* nil))
  (when *swank-port*
    (swank:stop-server *swank-port*) (setf *swank-port* nil)))

(defun serve (configuration &key observed (port 7474) (swank-port 4005))
  "Start an inspectable planning controller. Both listeners are loopback-only."
  (when *http-server* (error "Hearth is already serving."))
  (setf *configuration-path* configuration *observation-path* observed)
  (refresh-plan)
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
        (format t "~&Hearth ~A: planning controller at http://127.0.0.1:~D~%Swank: 127.0.0.1:~D~%Host changes are disabled in this prototype.~%"
                +version+ port swank-port)
        (finish-output))
    (error (condition) (stop-server) (error condition)))
  *http-server*)
