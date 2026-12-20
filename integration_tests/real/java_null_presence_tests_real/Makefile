NULL_PRESENCE_PORT = 9933
CLIENT_DIR = client-app
GENERATED_DIR = client-app/src/main/java/dev/graphlink/nullpresence/generated

.PHONY: install generate test clean ci ci-no-generate start-server stop-server

install:
	dart pub get

clean:
	rm -rf $(GENERATED_DIR)

generate: clean install
	dart run ../../generate.dart

start-server:
	python3 ../null_presence_server/server.py --port $(NULL_PRESENCE_PORT) > /tmp/null-presence-server-$(NULL_PRESENCE_PORT).log 2>&1 &
	for i in $$(seq 1 60); do curl -sf http://127.0.0.1:$(NULL_PRESENCE_PORT)/health > /dev/null && exit 0; sleep 0.25; done; echo "null presence server did not start"; exit 1

stop-server:
	curl -s -X POST http://127.0.0.1:$(NULL_PRESENCE_PORT)/_shutdown > /dev/null || true

test:
	cd $(CLIENT_DIR) && mvn -B -q test -Dnullpresence.port=$(NULL_PRESENCE_PORT)

ci: start-server generate test stop-server

ci-no-generate: start-server install test stop-server
