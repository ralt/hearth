(in-package :hearth-tools)

(defun free-port ()
  (let ((socket (make-instance 'sb-bsd-sockets:inet-socket :type :stream :protocol :tcp)))
    (unwind-protect (progn (sb-bsd-sockets:socket-bind socket #(127 0 0 1) 0)
                          (nth-value 1 (sb-bsd-sockets:socket-name socket)))
      (sb-bsd-sockets:socket-close socket))))
(defun swank-send (stream packet)
  (let* ((body (sb-ext:string-to-octets packet :external-format :utf-8))
         (header (sb-ext:string-to-octets (format nil "~6,'0X" (length body)) :external-format :ascii)))
    (write-sequence header stream) (write-sequence body stream) (finish-output stream)))
(defun swank-read (stream)
  (let ((header (make-array 6 :element-type '(unsigned-byte 8))))
    (unless (= 6 (read-sequence header stream)) (error "Incomplete Swank header"))
    (let* ((count (parse-integer (sb-ext:octets-to-string header :external-format :ascii) :radix 16))
           (body (make-array count :element-type '(unsigned-byte 8))))
      (assert-that (<= 0 count 1048576) "Swank packet too large")
      (unless (= count (read-sequence body stream)) (error "Incomplete Swank packet"))
      (sb-ext:octets-to-string body :external-format :utf-8))))
(defun swank-reply (stream)
  (loop repeat 100 for packet = (swank-read stream) do
    (when (uiop:string-prefix-p "(:debug " packet) (error "Swank debugger: ~A" packet))
    (when (uiop:string-prefix-p "(:return " packet)
      (assert-that (search ":ok" packet) packet) (return-from swank-reply packet)))
  (error "No Swank reply"))
(defun fetch (port path &optional (method "GET"))
  (command (list "curl" "--silent" "--show-error" "--max-time" "5" "--request" method
                  (format nil "http://127.0.0.1:~D~A" port path))))

(fiveam:def-suite live-integration)
(fiveam:in-suite live-integration)
(fiveam:test executable-and-live-workshop
  (with-temporary-directory (directory "hearth-smoke")
    (let* ((binary (project "build/hearth")) (source (merge-pathnames "source/" directory))
           (bare (merge-pathnames "repository.git/" directory))
           (identity (merge-pathnames "identity.sexp" directory))
           (ssh (merge-pathnames "ssh.sh" directory))
           (git (list "env" "GIT_SSH_VARIANT=simple" (format nil "GIT_SSH=~A" ssh) "git"))
           (remote "git@fixture:cafe-co.git")
           (http (free-port)) (swank (free-port)) (log (merge-pathnames "server.log" directory)))
      (fiveam:is (equal hearth::+version+ (string-trim '(#\Newline) (command (list binary "--version")))))
      (ensure-directories-exist source)
      (command (list binary "init-repo" bare))
      (command (list "git" "init" "-b" "main" source))
      (text-file (merge-pathnames "hello.txt" source) "hello from Hearth")
      (command (list "git" "-C" source "add" "."))
      (command (list "git" "-C" source "-c" "user.name=Hearth" "-c" "user.email=test@example.invalid"
                      "commit" "-m" "An application finds its home"))
      (hearth:write-observation identity '(:name "Café & Co." :hostname "cafe-co") :mode #o644)
      (text-file ssh
                 (format nil "#!/bin/sh~%SSH_ORIGINAL_COMMAND=\"$2\" exec ~A git-shell ~A~%"
                         (hearth::shell-word (namestring binary)) (hearth::shell-word (namestring bare))) :mode #o700)
      (command (append git (list "-C" source "push" remote "main")))
      (command (append git (list "clone" remote)) :directory directory)
      (fiveam:is (equal "hello from Hearth" (uiop:read-file-string (merge-pathnames "cafe-co/hello.txt" directory))))
      (hearth:write-observation identity '(:name "Maple" :hostname "maple") :mode #o644)
      (fiveam:is (not (zerop (nth-value 1 (command (append git (list "ls-remote" remote)) :check nil)))))
      (fiveam:is (search "refs/heads/main" (command (append git '("ls-remote" "git@fixture:maple.git")))))
      (let ((process (uiop:launch-program
                       (list "env" (format nil "HOME=~A" directory) (namestring binary) "serve"
                             (namestring (project "examples/hearth.lisp")) "--observed"
                             (namestring (project "examples/observed.sexp")) "--port" (princ-to-string http)
                             "--swank-port" (princ-to-string swank))
                       :directory directory :input nil :output log :error-output :output)))
        (unwind-protect
             (progn
               (assert-that (loop repeat 100 when (handler-case (equal "ok" (fetch http "/health")) (error () nil)) return t do (sleep .1))
                            (format nil "Server failed: ~A" (uiop:read-file-string log)))
               (fiveam:is (not (null (search ":HOST-MUTATION-ENABLED NIL" (fetch http "/status")))))
               (fiveam:is (not (null (search "Operations" (fetch http "/")))))
               (fiveam:is (not (null (search "The pulse of the place" (fetch http "/")))))
               (fiveam:is (not (null (search "EventSource('/events')" (fetch http "/assets/dashboard.js")))))
               (fiveam:is (not (null (search "\"mode\":\"preview\"" (fetch http "/api/overview")))))
               (multiple-value-bind (stream code)
                   (command (list "curl" "--silent" "--no-buffer" "--max-time" "1" (format nil "http://127.0.0.1:~D/events" http)) :check nil)
                 (fiveam:is (= 28 code))
                 (fiveam:is (not (null (search "event: snapshot" stream))))
                 (fiveam:is (not (null (search "\"history\":[" stream)))))
               (fiveam:is (equal "403" (command (list "curl" "--silent" "--output" "/dev/null" "--write-out" "%{http_code}"
                                                                       "--header" "Host: foreign.example" (format nil "http://127.0.0.1:~D/api/overview" http)))))
               (fiveam:is (equal "Method not allowed" (fetch http "/plan" "POST")))
               (fiveam:is (equal "Method not allowed" (fetch http "/api/overview" "POST")))
               (dolist (port (list http swank))
                 (let ((lines (remove-if-not (lambda (line) (and (search (format nil ":~4,'0X" port) line)
                                                                (search " 0A " line)))
                                            (uiop:split-string (uiop:read-file-string #P"/proc/net/tcp") :separator '(#\Newline)))))
                   (fiveam:is (not (null lines)))
                   (fiveam:is (every (lambda (line) (search "0100007F:" line)) lines))))
               (let ((socket (make-instance 'sb-bsd-sockets:inet-socket :type :stream :protocol :tcp)))
                 (unwind-protect
                      (progn
                        (sb-bsd-sockets:socket-connect socket #(127 0 0 1) swank)
                        (let ((stream (sb-bsd-sockets:socket-make-stream socket :input t :output t
                                                                       :element-type '(unsigned-byte 8) :buffering :none)))
                          (sb-sys:with-deadline (:seconds 10)
                            (swank-send stream "(:emacs-rex (swank:connection-info) \"CL-USER\" t 1)")
                            (fiveam:is (not (null (search ":lisp-implementation" (swank-reply stream)))))
                            (swank-send stream (format nil "(:emacs-rex (swank:eval-and-grab-output ~S) \"CL-USER\" t 3)"
                                                       "(list (hash-table-p hearth:*statistics*) (plusp (gethash :http-requests (hearth:statistics-snapshot) 0)) (vectorp (hearth:metric-history-snapshot)) (not (null hearth:*metrics-snapshot*)))"))
                            (fiveam:is (not (null (search "T T T T" (swank-reply stream)))))
                            (let ((form "(progn (defun hearth::status-handler () \"live-hearth\") :updated)"))
                              (swank-send stream (format nil "(:emacs-rex (swank:eval-and-grab-output ~S) \"CL-USER\" t 2)" form))
                              (swank-reply stream))
                            (fiveam:is (equal "live-hearth" (fetch http "/status"))))))
                   (sb-bsd-sockets:socket-close socket))))
          (uiop:terminate-process process :urgent t) (uiop:wait-process process))))))

(fiveam:test notification-channel
  (with-temporary-directory (directory "hearth-notification")
    (let ((socket (make-instance 'sb-bsd-sockets:local-socket :type :stream))
          (previous-root hearth::*management-root*)
          (previous-pending hearth::*reconciliation-pending*))
      (unwind-protect
           (progn
             (sb-bsd-sockets:socket-bind socket (hearth::control-path directory))
             (sb-posix:chmod (hearth::control-path directory) #o600)
             (sb-bsd-sockets:socket-listen socket 8)
             (setf hearth::*management-root* directory hearth::*notification-socket* socket
                   hearth::*management-running* t hearth::*reconciliation-pending* nil
                   hearth::*notification-thread* (sb-thread:make-thread #'hearth::notification-loop))
             (sb-sys:with-deadline (:seconds 5)
               (fiveam:is (eq :queued (hearth:notify :state-root directory))))
             (fiveam:is (not (null hearth::*reconciliation-pending*))))
        (hearth::stop-management)
        (setf hearth::*management-root* previous-root hearth::*reconciliation-pending* previous-pending)))))

(defun run-smoke ()
  (unless (fiveam:run! 'live-integration) (error "Executable integration failed.")))
