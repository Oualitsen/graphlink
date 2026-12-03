# Shared by every language. The including Makefile defines `install` (optional) and `test`.
ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
FIXTURES ?= $(ROOT)/fixtures/store_cases.json
export FIXTURES
GLINK = cd $(ROOT)/.. && fvm dart run lib/src/main.dart

.PHONY: generate install test ci

generate:
	rm -rf $(OUTPUT)
	cd $(CURDIR) && fvm dart run $(ROOT)/../lib/src/main.dart -c config.json

ci: generate install test
