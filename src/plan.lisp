(in-package :hearth)

(defstruct action kind target details)
(defstruct (plan (:constructor %plan (generation actions blockers))) generation actions blockers)

(defun required-packages (machine)
  (sort (remove-duplicates
         (append (copy-list (machine-packages machine))
                 (loop for service in (machine-services machine)
                       append (copy-list (service-packages service)))) :test #'equal) #'string<))

(defun build-input (service observed revision release)
  ;; Initially conservative: every package version participates. Narrowing this
  ;; requires a graph that includes headers, build tools and embedded dependencies.
  (digest-data (list :service (service-data service) :revision revision :release release
                     :packages (sort (copy-tree (getf observed :packages)) #'string< :key #'first))))

(defun make-plan (machine observed &key (revision "working-tree") (now (local-time:now)))
  "Pure planning: never writes a unit, invokes APT, runs a build or reboots."
  (validate-machine machine)
  (let* ((actions nil) (blockers nil)
         (current (getf observed :release))
         (target (machine-release machine))
         (release-change (not (equal current target)))
         (missing (set-difference (required-packages machine)
                                  (mapcar #'first (getf observed :packages)) :test #'equal))
         (open (maintenance-open-p (machine-maintenance machine) now))
         (generation (digest-data (list (machine-data machine) revision
                                        (sort (copy-tree (getf observed :packages)) #'string< :key #'first)))))
    (labels ((add (kind target &rest details)
               (push (make-action :kind kind :target target :details details) actions)))
      (when (and (machine-name machine) (not (equal (machine-name machine) (getf observed :name))))
        (add :name-machine (machine-name machine) :hostname (string-downcase (machine-name machine))))
      (when release-change
        (unless (and (equal current "bookworm") (equal target "trixie"))
          (push (format nil "Unsupported release transition: ~A to ~A." current target) blockers))
        (add :upgrade-release target :from current :disruptive t :deferred (not open)
             :requires (list :release-migrations :controller-rebuild :post-upgrade-observation)))
      (when missing
        (add :install-packages "system" :packages (sort missing #'string<)
             :disruptive t :deferred (not open)))
      (dolist (service (machine-services machine))
        (let* ((name (service-name service))
               (prior (find name (getf observed :services) :key (lambda (x) (getf x :name)) :test #'equal))
               (input (build-input service observed revision target)))
          (when (or release-change missing (not (equal input (getf prior :build-input))))
            (add :build name :commands (service-build service) :input input
                 :after-packages t :requires-replan (or release-change (not (null missing)))))
          (when (or release-change missing (not (equal input (getf prior :build-input)))
                    (not (equal (service-data service) (getf prior :configuration))))
            (add :activate name :configuration (service-data service)))
          (unless (getf prior :running) (add :ensure-running name))))
      (dolist (prior (getf observed :services))
        (unless (find (getf prior :name) (machine-services machine) :key #'service-name :test #'equal)
          (add :retire (getf prior :name) :preserve-data t)))
      (when (getf observed :reboot-required)
        (add :reboot "system" :deferred (not open)
             :next-window (local-time:format-timestring nil (next-maintenance (machine-maintenance machine) now)))))
    (%plan generation (nreverse actions) (nreverse blockers))))
