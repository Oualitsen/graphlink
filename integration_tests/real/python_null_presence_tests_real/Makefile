NULL_PRESENCE_PORT = 9938
PY := .venv/bin/python

.PHONY: install generate test clean ci ci-no-generate run start-server stop-server

.venv:
	python3 -m venv .venv

install: .venv
	$(PY) -m pip install -q -r requirements.txt

generate:
	dart pub get 2>/dev/null || true
	dart run ../../generate.dart

test:
	$(PY) -m unittest discover -s tests -t .

clean:
	rm -rf generated

start-server:
	python3 ../null_presence_server/server.py --port $(NULL_PRESENCE_PORT) > /tmp/null-presence-server-$(NULL_PRESENCE_PORT).log 2>&1 &
	for i in $$(seq 1 60); do curl -sf http://127.0.0.1:$(NULL_PRESENCE_PORT)/health > /dev/null && exit 0; sleep 0.25; done; echo "null presence server did not start"; exit 1

stop-server:
	curl -s -X POST http://127.0.0.1:$(NULL_PRESENCE_PORT)/_shutdown > /dev/null || true

run: install generate test

ci: start-server
	status=0; $(MAKE) run || status=$$?; $(MAKE) stop-server; exit $$status

ci-no-generate: start-server
	status=0; ($(MAKE) install && $(MAKE) test) || status=$$?; $(MAKE) stop-server; exit $$status
