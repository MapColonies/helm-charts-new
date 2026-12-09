# make test: run tests/*.sh in name order. They render a copy of the chart without its
# dependencies, so no registry access or helm dependency build is needed.
# tests/dashboard-queries.sh evaluates dashboard queries with promtool; set PROMTOOL to use your own.
# tests/dashboards.sh rebuilds the dashboards with dashboard-builders/ in a virtualenv with the
# pinned Grafana Foundation SDK (needs Python 3.11+); set PYTHON to use your own interpreter.

PROMETHEUS_VERSION ?= v3.15.0
PROMTOOL ?= $(CURDIR)/.bin/promtool
PYTHON ?= $(CURDIR)/.bin/venv/bin/python

OS := $(shell uname -s | tr '[:upper:]' '[:lower:]')
ARCH := $(shell uname -m | sed -e 's/x86_64/amd64/' -e 's/aarch64/arm64/')

.PHONY: test clean

test: $(PROMTOOL) $(PYTHON)
	for t in tests/*.sh; do PROMTOOL=$(PROMTOOL) PYTHON=$(PYTHON) $$t || exit 1; done

$(CURDIR)/.bin/venv/bin/python: dashboard-builders/requirements.txt
	python3 -m venv $(CURDIR)/.bin/venv
	$(CURDIR)/.bin/venv/bin/pip install -q -r dashboard-builders/requirements.txt

$(CURDIR)/.bin/promtool:
	mkdir -p $(@D)
	curl -sSfL https://github.com/prometheus/prometheus/releases/download/$(PROMETHEUS_VERSION)/prometheus-$(PROMETHEUS_VERSION:v%=%).$(OS)-$(ARCH).tar.gz \
		| tar -xz -C $(@D) --strip-components=1 prometheus-$(PROMETHEUS_VERSION:v%=%).$(OS)-$(ARCH)/promtool

clean:
	rm -rf .bin
