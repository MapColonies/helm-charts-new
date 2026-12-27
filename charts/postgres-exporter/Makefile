# make test: run tests/*.sh in name order. tests/render.sh builds the upstream dependency in a
# temporary copy of the chart, so it needs access to the prometheus-community Helm repository.

.PHONY: test

test:
	for t in tests/*.sh; do $$t || exit 1; done
