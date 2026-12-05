OUTPUT = src/main/java/dev/graphlink/data/generated
USERS_OUTPUT = src/main/java/dev/graphlink/data/users
include ../store.mk

generate: generate-users

.PHONY: generate-users

generate-users:
	rm -rf $(USERS_OUTPUT)
	cd $(CURDIR) && fvm dart run $(ROOT)/../lib/src/main.dart -c users_config.json

install:

test:
	mvn -B -q test $(MVN_ARGS)
