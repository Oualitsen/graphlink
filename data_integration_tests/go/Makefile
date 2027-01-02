OUTPUT = generated
CLIENTS = users complex resolved native nativew engine aggregate
NULLS_OUTPUT = clients/nulls
include ../store.mk

# The store suite alone needs no database; `make client` runs the generated clients against MongoDB.
generate: $(CLIENTS:%=generate-%)

.PHONY: client $(CLIENTS:%=generate-%)

$(CLIENTS:%=generate-%): generate-%:
	rm -rf clients/$*
	cd $(CURDIR) && $(DART) run $(ROOT)/../lib/src/main.dart -c $*_config.json

install:

test:
	go vet ./...
	go test -count=1 -run 'TestDocuments|TestUnknown|TestInvalid|TestStoreNulls' ./...

client:
	go test -count=1 ./...
