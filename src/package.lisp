(defpackage :hearth
  (:use :cl)
  (:export :apt-repository :apt-pin :machine :application :valkey :postgresql :data-volume :s3 :maintenance :firewall :ssh-protection :configure-machine :load-configuration :validate-machine
           :make-plan :plan :plan-actions :plan-generation :plan-blockers
           :action :action-kind :action-target :action-details
           :maintenance-open-p :next-maintenance :observe-debian :read-observation
           :write-observation :render-units :render-service-unit
           :repository-head :initialize-repository :git-dispatch-command
           :apply-configuration :bootstrap :manage :notify :serve :stop-server :main
           :*configuration* :*current-plan* :*statistics* :*request-statistics*
           :*metrics-history* :*metrics-snapshot* :*metric-counters* :*process-counters*
           :*metrics-error* :*deployment-journal* :*package-observation* :statistics-snapshot :metric-history-snapshot))

(defpackage :hearth-user
  (:use :cl :hearth))

(in-package :hearth)

(defparameter +version+ "0.4.2")
(defvar *configuration* nil)
(defvar *current-plan* nil)
