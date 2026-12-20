NULL_PRESENCE_PORT = 9937

.PHONY: install generate typecheck test clean ci ci-no-generate run start-server stop-server

install:
	dart pub get
	npm install

generate: install
	dart run ../../generate.dart

typecheck:
	npx tsc --noEmit

test:
	npx vitest run

clean:
	rm -rf lib/generated

start-server:
	python3 ../null_presence_server/server.py --port $(NULL_PRESENCE_PORT) > /tmp/null-presence-server-$(NULL_PRESENCE_PORT).log 2>&1 &
	for i in $$(seq 1 60); do curl -sf http://127.0.0.1:$(NULL_PRESENCE_PORT)/health > /dev/null && exit 0; sleep 0.25; done; echo "null presence server did not start"; exit 1

stop-server:
	curl -s -X POST http://127.0.0.1:$(NULL_PRESENCE_PORT)/_shutdown > /dev/null || true

run: generate typecheck test

ci: start-server
	status=0; $(MAKE) run || status=$$?; $(MAKE) stop-server; exit $$status

ci-no-generate: start-server
	status=0; (npm install && $(MAKE) typecheck test) || status=$$?; $(MAKE) stop-server; exit $$status
