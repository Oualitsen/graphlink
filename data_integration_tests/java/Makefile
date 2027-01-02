OUTPUT = src/main/java/dev/graphlink/data/generated
USERS_OUTPUT = src/main/java/dev/graphlink/data/users
COMPLEX_OUTPUT = src/main/java/dev/graphlink/data/complex
RESOLVED_OUTPUT = src/main/java/dev/graphlink/data/resolved
NATIVE_OUTPUT = src/main/java/dev/graphlink/data/nativeq
NATIVEW_OUTPUT = src/main/java/dev/graphlink/data/nativew
ENGINE_OUTPUT = src/main/java/dev/graphlink/data/engine
AGGREGATE_OUTPUT = src/main/java/dev/graphlink/data/aggregate
NULLS_OUTPUT = src/main/java/dev/graphlink/data/nulls
include ../store.mk

generate: generate-users generate-complex generate-resolved generate-native generate-nativew generate-engine generate-aggregate

.PHONY: generate-users generate-complex generate-resolved generate-native

generate-users:
	rm -rf $(USERS_OUTPUT)
	cd $(CURDIR) && $(DART) run $(ROOT)/../lib/src/main.dart -c users_config.json

install:

test:
	mvn -B -q test $(MVN_ARGS)

generate-complex:
	rm -rf $(COMPLEX_OUTPUT)
	cd $(CURDIR) && $(DART) run $(ROOT)/../lib/src/main.dart -c complex_config.json

generate-resolved:
	rm -rf $(RESOLVED_OUTPUT)
	cd $(CURDIR) && $(DART) run $(ROOT)/../lib/src/main.dart -c resolved_config.json

generate-native:
	rm -rf $(NATIVE_OUTPUT)
	cd $(CURDIR) && $(DART) run $(ROOT)/../lib/src/main.dart -c native_config.json

.PHONY: generate-engine

generate-engine:
	rm -rf $(ENGINE_OUTPUT)
	cd $(CURDIR) && $(DART) run $(ROOT)/../lib/src/main.dart -c engine_config.json

.PHONY: generate-nativew

generate-nativew:
	rm -rf $(NATIVEW_OUTPUT)
	cd $(CURDIR) && $(DART) run $(ROOT)/../lib/src/main.dart -c nativew_config.json

generate-aggregate:
	rm -rf $(AGGREGATE_OUTPUT)
	cd $(CURDIR) && $(DART) run $(ROOT)/../lib/src/main.dart -c aggregate_config.json
