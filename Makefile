# Developer entry points. mariaduet itself needs no build: bin/mariaduet is the whole tool.
#
#   make lint               syntax of the tool and the scripts; shellcheck if it is installed
#   make test               all failure scenarios (two MariaDB containers on this machine)
#   make test T="t01 t06"   only these scenarios
#   make compare            replay the same partition on GTID and Galera pairs
#   make clean              list retained runs, then use make clean RUN=<run-id>
#
# The runtime is Podman, or Docker where there is no Podman; MARIADUET_RUNTIME=docker forces Docker.

SHELL := /bin/bash
SCRIPTS := $(wildcard test/*.sh)

.PHONY: lint unit test clean compare

lint:
	python3 -m py_compile bin/mariaduet
	@for f in $(SCRIPTS); do echo "bash -n $$f"; bash -n "$$f" || exit 1; done
	@if command -v shellcheck >/dev/null 2>&1; then \
	  echo "shellcheck -S warning $(SCRIPTS)"; shellcheck -S warning $(SCRIPTS); \
	elif [ -n "$(STRICT)" ]; then \
	  echo "shellcheck not found (STRICT is set)" >&2; exit 1; \
	else \
	  echo "shellcheck not found: skipped"; \
	fi

unit:
	python3 -B test/test_replay.py
	python3 test/test_operations.py
	python3 test/test_writer.py
	python3 test/test_serve.py
	python3 test/test_sandbox.py
	python3 test/test_compare_galera.py

compare:
	test/compare-galera.sh

test: unit
	test/scenarios.sh $(T)

clean:
	python3 test/sandbox.py clean
