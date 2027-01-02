INCLUDE_NULLS_PORT = 9905

.PHONY: install generate generate-with-nulls typecheck test clean run ci ci-no-generate start-server stop-server

install:
	dart pub get
	npm install

generate: install generate-with-nulls
	dart run ../../generate.dart

# generate-all only reads config.json, so the includeNulls output is generated here.
generate-with-nulls: install
	dart run ../../../lib/src/main.dart -c config_with_nulls.json

typecheck:
	npx tsc --noEmit

test:
	npx vitest run

clean:
	rm -rf lib/generated lib/with_nulls/generated

start-server:
	python3 ../null_presence_server/server.py --port $(INCLUDE_NULLS_PORT) > /tmp/include-nulls-server-$(INCLUDE_NULLS_PORT).log 2>&1 &
	for i in $$(seq 1 60); do curl -sf http://127.0.0.1:$(INCLUDE_NULLS_PORT)/health > /dev/null && exit 0; sleep 0.25; done; echo "include nulls server did not start"; exit 1

stop-server:
	curl -s -X POST http://127.0.0.1:$(INCLUDE_NULLS_PORT)/_shutdown > /dev/null || true

run: generate typecheck test

ci: start-server
	status=0; $(MAKE) run || status=$$?; $(MAKE) stop-server; exit $$status

# Assumes code has already been generated (e.g. by a prior `make generate-all` job).
ci-no-generate: start-server
	status=0; (npm install && $(MAKE) generate-with-nulls typecheck test) || status=$$?; $(MAKE) stop-server; exit $$status
