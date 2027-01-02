.PHONY: dart-mappers typescript-mappers java-mappers kotlin-mappers swift-mappers python-mappers go-mappers mappers dart-errors-real typescript-errors-real python-errors-real go-errors-real kotlin-errors-real swift-errors-real java-errors-real java-reactor-errors-real java-rxjava3-errors-real java-mutiny-errors-real persisted-queries dart typescript java java-rest java-rest-reactor java-rest-rxjava3 java-rest-mutiny kotlin swift python go dart-real dart-rest-real dart-rest-dio-real dart-include-nulls-real java-include-nulls-real kotlin-include-nulls-real swift-include-nulls-real typescript-include-nulls-real python-include-nulls-real go-include-nulls-real dart-upload-real dart-upload-dio-real java-upload-real java-upload-reactor-real java-rest-real java-rest-reactor-real java-rest-rxjava3-real java-rest-mutiny-real kotlin-upload-real typescript-upload-real python-upload-real swift-upload-real go-upload-real typescript-rest typescript-rest-real kotlin-rest kotlin-rest-real python-rest python-rest-real swift-rest swift-rest-real go-rest go-rest-real typescript-real java-real java-reactor-real java-rxjava3-real java-mutiny-real kotlin-real swift-real python-real go-real server upload-server all all-real kill-servers kill-ports start-server start-upload-server start-main-server start-servers generate-all clean-all

# Delete every previously generated output dir across all client projects.
# Prune node_modules/build/target/.gradle/.dart_tool so we only ever touch
# glink's own output, never dependency or compiler build artifacts.
clean-all:
	find . \( -path '*/node_modules' -o -path '*/build' -o -path '*/target' \
	          -o -path '*/.gradle' -o -path '*/.dart_tool' \) -prune \
	          -o -type d -name generated -print -exec rm -rf {} +

# Regenerate every client in a single `dart run` process — generate.dart
# discovers every */config.json under integration_tests/ itself.
generate-all:
	dart run generate.dart
	dart run real/generate_reactor_tests.dart

dart:
	$(MAKE) -C mock/dart_client_tests ci

dart-rest:
	$(MAKE) -C mock/dart_rest_tests ci

typescript-rest:
	$(MAKE) -C mock/typescript_rest_tests ci

typescript:
	$(MAKE) -C mock/typescript_client_tests install
	$(MAKE) -C mock/typescript_client_tests ci

java:
	$(MAKE) -C mock/java_client_tests ci

java-rest:
	$(MAKE) -C mock/java_rest_tests ci

java-rest-reactor:
	$(MAKE) -C mock/java_rest_reactor_tests ci

java-rest-rxjava3:
	$(MAKE) -C mock/java_rest_rxjava3_tests ci

java-rest-mutiny:
	$(MAKE) -C mock/java_rest_mutiny_tests ci

kotlin:
	$(MAKE) -C mock/kotlin_client_tests ci

kotlin-rest:
	$(MAKE) -C mock/kotlin_rest_tests ci

swift:
	$(MAKE) -C mock/swift_client_tests ci

swift-rest:
	$(MAKE) -C mock/swift_rest_tests ci

python:
	$(MAKE) -C mock/python_client_tests ci

python-rest:
	$(MAKE) -C mock/python_rest_tests ci

go:
	$(MAKE) -C mock/go_client_tests ci

go-rest:
	$(MAKE) -C mock/go_rest_tests ci

persisted-queries:
	$(MAKE) -C persisted_queries all

server:
	$(MAKE) -C real/spring_server build

upload-server:
	$(MAKE) -C real/spring_upload_server build

dart-real:
	$(MAKE) -C real/dart_client_tests_real ci

dart-include-nulls-real:
	$(MAKE) -C real/dart_include_nulls_tests_real ci

java-include-nulls-real:
	$(MAKE) -C real/java_include_nulls_tests_real ci

kotlin-include-nulls-real:
	$(MAKE) -C real/kotlin_include_nulls_tests_real ci

swift-include-nulls-real:
	$(MAKE) -C real/swift_include_nulls_tests_real ci

typescript-include-nulls-real:
	$(MAKE) -C real/typescript_include_nulls_tests_real ci

python-include-nulls-real:
	$(MAKE) -C real/python_include_nulls_tests_real ci

go-include-nulls-real:
	$(MAKE) -C real/go_include_nulls_tests_real ci

dart-rest-real:
	$(MAKE) -C real/dart_rest_client_tests_real ci

dart-rest-dio-real:
	$(MAKE) -C real/dart_rest_dio_client_tests_real ci

dart-upload-real:
	$(MAKE) -C real/dart_client_upload_tests_real ci

dart-upload-dio-real:
	$(MAKE) -C real/dart_client_upload_dio_tests_real ci

java-upload-real:
	$(MAKE) -C real/java_client_upload_tests_real ci

java-upload-reactor-real:
	$(MAKE) -C real/java_client_upload_reactor_tests_real ci

typescript-rest-real:
	$(MAKE) -C real/typescript_rest_client_tests_real ci

typescript-upload-real:
	$(MAKE) -C real/typescript_client_upload_tests_real ci

typescript-real:
	$(MAKE) -C real/typescript_client_tests_real install
	$(MAKE) -C real/typescript_client_tests_real ci

java-real:
	$(MAKE) -C real/java_client_tests_real ci

java-reactor-real:
	$(MAKE) -C real/java_client_tests_reactor_real ci

java-rxjava3-real:
	$(MAKE) -C real/java_client_tests_rxjava3_real ci

java-mutiny-real:
	$(MAKE) -C real/java_client_tests_mutiny_real ci

kotlin-upload-real:
	$(MAKE) -C real/kotlin_client_upload_tests_real ci

kotlin-real:
	$(MAKE) -C real/kotlin_client_tests_real ci

kotlin-rest-real:
	$(MAKE) -C real/kotlin_rest_client_tests_real ci

java-rest-real:
	$(MAKE) -C real/java_rest_client_tests_real ci

java-rest-reactor-real:
	$(MAKE) -C real/java_rest_reactor_client_tests_real ci

java-rest-rxjava3-real:
	$(MAKE) -C real/java_rest_rxjava3_client_tests_real ci

java-rest-mutiny-real:
	$(MAKE) -C real/java_rest_mutiny_client_tests_real ci

swift-upload-real:
	$(MAKE) -C real/swift_client_upload_tests_real ci

swift-real:
	$(MAKE) -C real/swift_client_tests_real ci

swift-rest-real:
	$(MAKE) -C real/swift_rest_client_tests_real ci

python-upload-real:
	$(MAKE) -C real/python_client_upload_tests_real ci

python-real:
	$(MAKE) -C real/python_client_tests_real ci

python-rest-real:
	$(MAKE) -C real/python_rest_client_tests_real ci

go-upload-real:
	$(MAKE) -C real/go_client_upload_tests_real ci

go-real:
	$(MAKE) -C real/go_client_tests_real ci

go-rest-real:
	$(MAKE) -C real/go_rest_client_tests_real ci

dart-errors-real:
	$(MAKE) -C real/dart_client_errors_tests_real ci

typescript-errors-real:
	$(MAKE) -C real/typescript_client_errors_tests_real ci

python-errors-real:
	$(MAKE) -C real/python_client_errors_tests_real ci

go-errors-real:
	$(MAKE) -C real/go_client_errors_tests_real ci

kotlin-errors-real:
	$(MAKE) -C real/kotlin_client_errors_tests_real ci

swift-errors-real:
	$(MAKE) -C real/swift_client_errors_tests_real ci

java-errors-real:
	$(MAKE) -C real/java_client_errors_tests_real ci

java-reactor-errors-real:
	$(MAKE) -C real/java_client_errors_reactor_tests_real ci

java-rxjava3-errors-real:
	$(MAKE) -C real/java_client_errors_rxjava3_tests_real ci

java-mutiny-errors-real:
	$(MAKE) -C real/java_client_errors_mutiny_tests_real ci

dart-mappers:
	$(MAKE) -C mock/dart_mapper_tests ci

typescript-mappers:
	$(MAKE) -C mock/typescript_mapper_tests ci

java-mappers:
	$(MAKE) -C mock/java_mapper_tests ci

kotlin-mappers:
	$(MAKE) -C mock/kotlin_mapper_tests ci

swift-mappers:
	$(MAKE) -C mock/swift_mapper_tests ci

python-mappers:
	$(MAKE) -C mock/python_mapper_tests ci

go-mappers:
	$(MAKE) -C mock/go_mapper_tests ci

mappers: dart-mappers typescript-mappers java-mappers kotlin-mappers swift-mappers python-mappers go-mappers

all: mappers dart dart-rest typescript typescript-rest java java-rest java-rest-reactor java-rest-rxjava3 java-rest-mutiny kotlin kotlin-rest swift swift-rest python python-rest go go-rest

all-real: dart-errors-real typescript-errors-real python-errors-real go-errors-real kotlin-errors-real swift-errors-real java-errors-real java-reactor-errors-real java-rxjava3-errors-real java-mutiny-errors-real dart-real dart-rest-real dart-rest-dio-real dart-include-nulls-real java-include-nulls-real kotlin-include-nulls-real swift-include-nulls-real typescript-include-nulls-real python-include-nulls-real go-include-nulls-real dart-upload-real dart-upload-dio-real java-upload-real java-upload-reactor-real typescript-real typescript-rest-real kotlin-rest-real kotlin-upload-real typescript-upload-real python-upload-real swift-upload-real go-upload-real java-rest-real java-rest-reactor-real java-rest-rxjava3-real java-rest-mutiny-real java-real java-reactor-real java-rxjava3-real java-mutiny-real kotlin-real swift-real swift-rest-real python-real python-rest-real go-real go-rest-real

start-server:
	curl -s -X POST http://localhost:9990/actuator/shutdown || true
	lsof -ti :9999 | xargs kill -9 2>/dev/null || true
	sleep 1
	java -jar real/spring_server/build/libs/graphlink-test-server-0.0.1.jar &
	sleep 6
	@echo "Test server running on http://localhost:9999/graphql"

start-upload-server:
	curl -s -X POST http://localhost:9991/actuator/shutdown || true
	lsof -ti :9998 | xargs kill -9 2>/dev/null || true
	sleep 1
	java -jar real/spring_upload_server/build/libs/graphlink-upload-server-0.0.1.jar &
	sleep 6
	@echo "Upload server running on http://localhost:9998/graphql"

start-main-server:
	$(eval _PORT := $(word 2,$(MAKECMDGOALS)))
	@if [ -z "$(_PORT)" ]; then echo "Usage: make start-main-server <port>"; exit 1; fi
	curl -s -X POST http://localhost:9990/actuator/shutdown || true
	lsof -ti :$(_PORT) | xargs kill -9 2>/dev/null || true
	sleep 1
	java -Dserver.port=$(_PORT) -jar real/spring_server/build/libs/graphlink-test-server-0.0.1.jar &
	sleep 6
	@echo "Test server running on http://localhost:$(_PORT)/graphql"

start-servers: start-server start-upload-server

kill-servers:
	curl -s -X POST http://localhost:9990/actuator/shutdown || true
	curl -s -X POST http://localhost:9991/actuator/shutdown || true
	lsof -ti :9999 | xargs kill -9 2>/dev/null || true
	lsof -ti :9998 | xargs kill -9 2>/dev/null || true

%:
	@:

kill-ports:
	for port in $$(seq 9900 9999); do \
		pids=$$(lsof -ti :$$port 2>/dev/null); \
		if [ -n "$$pids" ]; then \
			echo "$$pids" | xargs kill -9 2>/dev/null && echo "Killed process(es) on port $$port: $$pids" || echo "Failed to kill process(es) on port $$port: $$pids"; \
		else \
			echo "No process on port $$port"; \
		fi; \
	done
