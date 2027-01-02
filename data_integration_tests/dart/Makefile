OUTPUT = lib/generated
CLIENTS = users complex resolved native nativew engine aggregate
NULLS_OUTPUT = lib/clients/nulls
include ../store.mk

# The store suite alone needs no database; `make client` runs the generated clients against MongoDB.
generate: $(CLIENTS:%=generate-%)

.PHONY: client $(CLIENTS:%=generate-%)

# Each client also gets lib/clients/<name>.dart, exporting all its files, for the tests to import.
$(CLIENTS:%=generate-%): generate-%:
	rm -rf lib/clients/$*
	cd $(CURDIR) && $(DART) run $(ROOT)/../lib/src/main.dart -c $*_config.json
	cd lib/clients/$* && find . -name '*.dart' | sort | sed "s#^\./\(.*\)#export '$*/\1';#" > ../$*.dart

install:
	$(DART) pub get

test:
	$(DART) test test/store_serialization_test.dart test/store_nulls_test.dart

client:
	$(DART) analyze --no-fatal-warnings lib/clients test
	$(DART) test --concurrency=1 test/
