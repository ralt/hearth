SBCL ?= sbcl
.DEFAULT_GOAL := build
export XDG_CACHE_HOME := $(CURDIR)/.cache

.PHONY: deps build test check smoke preview plan vm-up vm-down vm-ssh vm-test vm-managed vm-apt vm-apt-upgrade vm-routing vm-security vm-bootstrap vm-git vm-apps vm-observability vm-dashboard-upgrade package repository
deps:
	$(SBCL) --script scripts/deps.lisp install
build:
	$(SBCL) --no-userinit --non-interactive --load scripts/build.lisp
test:
	PYTHONPATH=src python3 -m unittest discover -s tests -p "test_*.py"
	$(SBCL) --no-userinit --non-interactive --load scripts/test.lisp
check: test
	$(SBCL) --script scripts/check-site.lisp
smoke: build
	$(SBCL) --script scripts/smoke.lisp
preview:
	$(SBCL) --script scripts/preview.lisp
plan: build
	./build/hearth plan examples/hearth.lisp --observed examples/observed.sexp
vm-up:
	$(SBCL) --script scripts/vm.lisp up
vm-down:
	$(SBCL) --script scripts/vm.lisp down
vm-ssh:
	$(SBCL) --script scripts/vm.lisp ssh $(ARGS)
vm-test:
	$(SBCL) --script scripts/vm-test.lisp $(ARGS)
vm-managed:
	$(SBCL) --script scripts/vm-managed.lisp $(ARGS)
vm-apt:
	$(SBCL) --script scripts/vm-apt.lisp $(ARGS)
vm-apt-upgrade:
	$(SBCL) --script scripts/vm-apt-upgrade.lisp
vm-routing:
	$(SBCL) --script scripts/vm-routing.lisp $(ARGS)
vm-security:
	$(SBCL) --script scripts/vm-security.lisp $(ARGS)
vm-bootstrap:
	$(SBCL) --script scripts/vm-bootstrap.lisp
vm-git:
	$(SBCL) --script scripts/vm-git.lisp
vm-apps:
	$(SBCL) --script scripts/vm-apps.lisp
vm-observability:
	$(SBCL) --script scripts/vm-observability.lisp
vm-dashboard-upgrade:
	$(SBCL) --script scripts/vm-dashboard-upgrade.lisp
package: build
	$(SBCL) --script scripts/package.lisp
repository:
	$(SBCL) --script scripts/repository.lisp
