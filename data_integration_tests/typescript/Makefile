OUTPUT = lib/generated
CLIENTS = users complex resolved native nativew engine aggregate
include ../store.mk

# Needs Node 18 or later.
NODE_BIN ?= /opt/homebrew/bin
export PATH := $(NODE_BIN):$(PATH)

# The store suite alone needs no database; `make client` runs the generated clients against MongoDB.
generate: $(CLIENTS:%=generate-%)

.PHONY: client $(CLIENTS:%=generate-%)

$(CLIENTS:%=generate-%): generate-%:
	rm -rf lib/clients/$*
	cd $(CURDIR) && $(DART) run $(ROOT)/../lib/src/main.dart -c $*_config.json

install:
	PATH="$(NODE_BIN):$$PATH" npm install --silent

test:
	PATH="$(NODE_BIN):$$PATH" npx tsc --noEmit
	PATH="$(NODE_BIN):$$PATH" npx vitest run test/store-serialization.test.ts

client:
	PATH="$(NODE_BIN):$$PATH" npx tsc --noEmit
	PATH="$(NODE_BIN):$$PATH" npx vitest run
