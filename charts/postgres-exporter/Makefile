# make test: run tests/*.sh in name order. They build the upstream dependency in a temporary copy
# of the chart, so they need access to the prometheus-community Helm repository.

.PHONY: test

test:
	for t in tests/*.sh; do $$t || exit 1; done
