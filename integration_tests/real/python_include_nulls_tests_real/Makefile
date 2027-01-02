INCLUDE_NULLS_PORT = 9906
PY := .venv/bin/python

.PHONY: install generate generate-with-nulls test clean ci ci-no-generate run start-server stop-server

.venv:
	python3 -m venv .venv

install: .venv
	$(PY) -m pip install -q -r requirements.txt

generate: generate-with-nulls
	dart run ../../generate.dart

# generate-all only reads config.json, so the includeNulls output is generated here.
generate-with-nulls:
	dart pub get 2>/dev/null || true
	dart run ../../../lib/src/main.dart -c config_with_nulls.json

test:
	INCLUDE_NULLS_PORT=$(INCLUDE_NULLS_PORT) $(PY) -m unittest discover -s tests -t .

clean:
	rm -rf generated with_nulls/generated

start-server:
	python3 ../null_presence_server/server.py --port $(INCLUDE_NULLS_PORT) > /tmp/include-nulls-server-$(INCLUDE_NULLS_PORT).log 2>&1 &
	for i in $$(seq 1 60); do curl -sf http://127.0.0.1:$(INCLUDE_NULLS_PORT)/health > /dev/null && exit 0; sleep 0.25; done; echo "include nulls server did not start"; exit 1

stop-server:
	curl -s -X POST http://127.0.0.1:$(INCLUDE_NULLS_PORT)/_shutdown > /dev/null || true

run: install generate test

ci: start-server
	status=0; $(MAKE) run || status=$$?; $(MAKE) stop-server; exit $$status

# Assumes code has already been generated (e.g. by a prior `make generate-all` job).
ci-no-generate: start-server
	status=0; ($(MAKE) install generate-with-nulls test) || status=$$?; $(MAKE) stop-server; exit $$status
