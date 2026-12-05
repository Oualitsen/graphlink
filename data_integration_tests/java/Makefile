OUTPUT = src/main/java/dev/graphlink/data/generated
USERS_OUTPUT = src/main/java/dev/graphlink/data/users
COMPLEX_OUTPUT = src/main/java/dev/graphlink/data/complex
RESOLVED_OUTPUT = src/main/java/dev/graphlink/data/resolved
include ../store.mk

generate: generate-users generate-complex generate-resolved

.PHONY: generate-users generate-complex generate-resolved

generate-users:
	rm -rf $(USERS_OUTPUT)
	cd $(CURDIR) && fvm dart run $(ROOT)/../lib/src/main.dart -c users_config.json

install:

test:
	mvn -B -q test $(MVN_ARGS)

generate-complex:
	rm -rf $(COMPLEX_OUTPUT)
	cd $(CURDIR) && fvm dart run $(ROOT)/../lib/src/main.dart -c complex_config.json

generate-resolved:
	rm -rf $(RESOLVED_OUTPUT)
	cd $(CURDIR) && fvm dart run $(ROOT)/../lib/src/main.dart -c resolved_config.json
