MONGO_PORT ?= 27917
export MONGO_URI = mongodb://127.0.0.1:$(MONGO_PORT)

LANGUAGES = java kotlin dart typescript python swift go
FROM_MONGO = $(CURDIR)/fixtures/.from_mongo.json

.PHONY: parity mongo-start mongo-stop test-java java kotlin test-kotlin typescript test-typescript python test-python go test-go dart test-dart ci store store-mongo test-store-mongo $(LANGUAGES:%=store-%)

parity:
	python3 scripts/parity.py

mongo-start:
	./scripts/mongo.sh start $(MONGO_PORT)

mongo-stop:
	./scripts/mongo.sh stop

test-java:
	cd java && mvn -B -q test

java:
	$(MAKE) mongo-start
	status=0; $(MAKE) java-generate test-java || status=$$?; $(MAKE) mongo-stop; exit $$status

java-generate:
	$(MAKE) -C java generate

# The generated Kotlin client (coroutine driver) against MongoDB.
kotlin:
	$(MAKE) mongo-start
	status=0; $(MAKE) test-kotlin || status=$$?; $(MAKE) mongo-stop; exit $$status

test-kotlin:
	$(MAKE) -C kotlin generate client

# The generated TypeScript client (official mongodb driver) against MongoDB.
typescript:
	$(MAKE) mongo-start
	status=0; $(MAKE) test-typescript || status=$$?; $(MAKE) mongo-stop; exit $$status

test-typescript:
	$(MAKE) -C typescript generate install client

# The generated Python client (pymongo) against MongoDB.
python:
	$(MAKE) mongo-start
	status=0; $(MAKE) test-python || status=$$?; $(MAKE) mongo-stop; exit $$status

test-python:
	$(MAKE) -C python generate install client

# The generated Go client (mongo-go-driver v2) against MongoDB.
go:
	$(MAKE) mongo-start
	status=0; $(MAKE) test-go || status=$$?; $(MAKE) mongo-stop; exit $$status

test-go:
	$(MAKE) -C go generate client

# The generated Dart client (mongo_dart, a community driver) against MongoDB.
dart:
	$(MAKE) mongo-start
	status=0; $(MAKE) test-dart || status=$$?; $(MAKE) mongo-stop; exit $$status

test-dart:
	$(MAKE) -C dart generate install client

# toStore / fromStore on the hand-written documents; no database needed.
store: $(LANGUAGES:%=store-%)

$(filter-out store-java,$(LANGUAGES:%=store-%)): store-%:
	$(MAKE) -C $* ci

store-java:
	$(MAKE) -C java ci MVN_ARGS=-Dtest=StoreSerializationTest,StoreNullsTest

# The same suites on the documents as a real MongoDB returns them.
store-mongo:
	$(MAKE) mongo-start
	status=0; $(MAKE) test-store-mongo || status=$$?; $(MAKE) mongo-stop; exit $$status

test-store-mongo:
	./scripts/export_from_mongo.sh
	$(MAKE) store FIXTURES=$(FROM_MONGO)

ci: java kotlin typescript python go dart store-mongo
