# make test: run tests/*.sh in name order.

.PHONY: test

test:
	for t in tests/*.sh; do $$t || exit 1; done
