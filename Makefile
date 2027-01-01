.PHONY: help lint shellcheck check test test-all

help:
	@echo "Targets:"
	@echo "  make lint        - bash -n syntax check on all shell scripts"
	@echo "  make shellcheck  - run shellcheck static analysis on all shell scripts"
	@echo "  make check       - run scripts/test_notify.sh (mocked functional test)"
	@echo "  make test        - alias of check"
	@echo "  make test-all    - run all test suites (check + empty_states + comprehensive)"

lint:
	bash -n notify_to_telegram.sh
	bash -n scripts/test_notify.sh
	bash -n scripts/test_empty_states.sh
	bash -n scripts/test_comprehensive.sh

shellcheck:
	shellcheck notify_to_telegram.sh
	shellcheck scripts/test_notify.sh
	shellcheck scripts/test_empty_states.sh
	shellcheck scripts/test_comprehensive.sh

check:
	bash scripts/test_notify.sh

test: check

test-all: check
	bash scripts/test_empty_states.sh
	bash scripts/test_comprehensive.sh
