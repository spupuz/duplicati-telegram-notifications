.PHONY: help lint check test

help:
	@echo "Targets:"
	@echo "  make lint   - bash -n syntax check on all shell scripts"
	@echo "  make check  - run scripts/test_notify.sh (mocked functional test)"
	@echo "  make test   - alias of check"

lint:
	bash -n notify_to_telegram.sh
	bash -n scripts/test_notify.sh
	bash -n scripts/test_empty_states.sh
	bash -n scripts/test_comprehensive.sh

check:
	bash scripts/test_notify.sh

test: check
