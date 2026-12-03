MONGO_PORT ?= 27917
export MONGO_URI = mongodb://127.0.0.1:$(MONGO_PORT)

.PHONY: mongo-start mongo-stop test-java java ci

mongo-start:
	./scripts/mongo.sh start $(MONGO_PORT)

mongo-stop:
	./scripts/mongo.sh stop

test-java:
	cd java && mvn -B -q test

java: mongo-start
	status=0; $(MAKE) test-java || status=$$?; $(MAKE) mongo-stop; exit $$status

ci: java
