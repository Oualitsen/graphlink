# Shared by every language. The including Makefile defines `install` (optional) and `test`.
ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
FIXTURES ?= $(ROOT)/fixtures/store_cases.json
export FIXTURES
DART ?= fvm dart
GLINK = cd $(ROOT)/.. && $(DART) run lib/src/main.dart

.PHONY: generate install test ci

# The same schema with `mongodbConfig.includeNulls`, in a second output.
generate:
	rm -rf $(OUTPUT) $(NULLS_OUTPUT)
	cd $(CURDIR) && $(DART) run $(ROOT)/../lib/src/main.dart -c config.json
	cd $(CURDIR) && $(DART) run $(ROOT)/../lib/src/main.dart -c nulls_config.json

ci: generate install test
