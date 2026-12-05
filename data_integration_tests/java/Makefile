OUTPUT = src/main/java/dev/graphlink/data/generated
USERS_OUTPUT = src/main/java/dev/graphlink/data/users
COMPLEX_OUTPUT = src/main/java/dev/graphlink/data/complex
include ../store.mk

generate: generate-users generate-complex

.PHONY: generate-users generate-complex

generate-users:
	rm -rf $(USERS_OUTPUT)
	cd $(CURDIR) && fvm dart run $(ROOT)/../lib/src/main.dart -c users_config.json

install:

test:
	mvn -B -q test $(MVN_ARGS)

generate-complex:
	rm -rf $(COMPLEX_OUTPUT)
	cd $(CURDIR) && fvm dart run $(ROOT)/../lib/src/main.dart -c complex_config.json
