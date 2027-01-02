OUTPUT = src/main/kotlin/dev/graphlink/data/generated
CLIENTS = users complex resolved native nativew engine aggregate
NULLS_OUTPUT = src/main/kotlin/dev/graphlink/data/nulls
include ../store.mk

# The store suite alone needs no database; `make client` runs the generated clients against MongoDB.
GRADLE_ARGS ?= --tests dev.graphlink.data.StoreSerializationTest --tests dev.graphlink.data.StoreNullsTest

generate: $(CLIENTS:%=generate-%)

.PHONY: client $(CLIENTS:%=generate-%)

$(CLIENTS:%=generate-%): generate-%:
	rm -rf src/main/kotlin/dev/graphlink/data/$(if $(filter native,$*),nativeq,$*)
	cd $(CURDIR) && $(DART) run $(ROOT)/../lib/src/main.dart -c $*_config.json

install:

test:
	./gradlew test -q $(GRADLE_ARGS)

client:
	./gradlew test -q
