# Developer entry points. mariaduet itself needs no build: bin/mariaduet is the whole tool.
#
#   make lint               syntax of the tool and the scripts; shellcheck if it is installed
#   make test               all failure scenarios (two MariaDB containers on this machine)
#   make test T="t01 t06"   only these scenarios
#   make clean              remove what an interrupted test run left behind
#
# The runtime is Podman, or Docker where there is no Podman; MARIADUET_RUNTIME=docker forces Docker.

SHELL := /bin/bash
SCRIPTS := $(wildcard test/*.sh)

.PHONY: lint unit test clean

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
	python3 test/test_operations.py

test: unit
	test/scenarios.sh $(T)

# Only the rig's own containers (md-a, md-b), volumes, networks and work directory.
clean:
	@. test/lib.sh && rig_clean && echo "removed the test containers, volumes and networks"
	rm -rf .work bin/__pycache__
