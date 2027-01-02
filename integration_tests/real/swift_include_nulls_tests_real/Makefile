INCLUDE_NULLS_PORT = 9903
XCODE_DEVELOPER_DIR = /Applications/Xcode.app/Contents/Developer

.PHONY: install generate generate-with-nulls test ci ci-no-generate start-server stop-server

install:
	dart pub get

generate: install generate-with-nulls
	dart run ../../generate.dart

# generate-all only reads config.json, so the includeNulls output is generated here.
generate-with-nulls: install
	dart run ../../../lib/src/main.dart -c config_with_nulls.json

start-server:
	python3 ../null_presence_server/server.py --port $(INCLUDE_NULLS_PORT) > /tmp/include-nulls-server-$(INCLUDE_NULLS_PORT).log 2>&1 &
	for i in $$(seq 1 60); do curl -sf http://127.0.0.1:$(INCLUDE_NULLS_PORT)/health > /dev/null && exit 0; sleep 0.25; done; echo "include nulls server did not start"; exit 1

stop-server:
	curl -s -X POST http://127.0.0.1:$(INCLUDE_NULLS_PORT)/_shutdown > /dev/null || true

test:
	DEVELOPER_DIR=$(XCODE_DEVELOPER_DIR) swift test

ci: start-server
	status=0; $(MAKE) generate test || status=$$?; $(MAKE) stop-server; exit $$status

# Assumes code has already been generated (e.g. by a prior `make generate-all` job).
ci-no-generate: start-server
	status=0; $(MAKE) generate-with-nulls test || status=$$?; $(MAKE) stop-server; exit $$status
