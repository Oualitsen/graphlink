OUTPUT = generated
CLIENTS = users complex resolved native nativew engine aggregate
NULLS_OUTPUT = clients/nulls
include ../store.mk

PY := .venv/bin/python

# The store suite alone needs no database; `make client` runs the generated clients against MongoDB.
generate: $(CLIENTS:%=generate-%)

.PHONY: client $(CLIENTS:%=generate-%)

$(CLIENTS:%=generate-%): generate-%:
	rm -rf clients/$*
	cd $(CURDIR) && $(DART) run $(ROOT)/../lib/src/main.dart -c $*_config.json
	touch clients/__init__.py

.venv:
	python3 -m venv .venv

install: .venv
	$(PY) -m pip install -q -r requirements.txt

test:
	$(PY) -m unittest discover -s tests -t . -p 'test_store*.py'

client:
	$(PY) -m unittest discover -s tests -t .
