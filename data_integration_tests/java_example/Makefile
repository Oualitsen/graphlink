DART ?= fvm dart
PORT ?= 27018
CONTAINER = glink-example-mongo
# The driver jars `mvn compile` downloads, so that running needs no extra Maven plugin.
M2 = $(HOME)/.m2/repository/org/mongodb
DRIVER = 5.2.1
CLASSPATH = target/classes:$(M2)/mongodb-driver-sync/$(DRIVER)/mongodb-driver-sync-$(DRIVER).jar:$(M2)/mongodb-driver-core/$(DRIVER)/mongodb-driver-core-$(DRIVER).jar:$(M2)/bson/$(DRIVER)/bson-$(DRIVER).jar

.PHONY: run generate mongo shell stop

run: generate mongo
	mvn -B -q compile
	java -cp "$(CLASSPATH)" dev.graphlink.example.Main

generate:
	rm -rf src/main/java/dev/graphlink/example/generated
	$(DART) run ../../lib/src/main.dart -c glink.json

# Left running so the data can be inspected; `make stop` removes it.
mongo:
	@docker start $(CONTAINER) >/dev/null 2>&1 || docker run -d --name $(CONTAINER) -p 127.0.0.1:$(PORT):27017 mongo:7 >/dev/null
	@until docker exec $(CONTAINER) mongosh --quiet --eval "db.adminCommand({ping: 1})" >/dev/null 2>&1; do sleep 1; done

shell: mongo
	docker exec -it $(CONTAINER) mongosh graphlink_example

stop:
	docker rm -f -v $(CONTAINER)
