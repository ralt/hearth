SBCL ?= sbcl
export XDG_CACHE_HOME := $(CURDIR)/.cache

.PHONY: build test check smoke preview plan
build:
	$(SBCL) --no-userinit --non-interactive --load scripts/build.lisp
test:
	$(SBCL) --no-userinit --non-interactive --load scripts/test.lisp
check: test
	python3 scripts/check-site.py
smoke: build
	python3 scripts/smoke.py
preview:
	python3 -m http.server 8787 --bind 127.0.0.1 --directory website
plan: build
	./build/hearth plan examples/hearth.lisp --observed examples/observed.sexp
