package dev.graphlink.data;

import com.mongodb.client.FindIterable;
import com.mongodb.client.MongoCollection;
import com.mongodb.client.MongoDatabase;
import com.mongodb.client.model.FindOneAndUpdateOptions;
import com.mongodb.client.model.ReturnDocument;
import com.mongodb.client.model.UpdateOptions;
import com.mongodb.client.result.UpdateResult;
import org.bson.Document;

import java.util.ArrayList;
import java.util.List;
import java.util.stream.Collectors;

/** Hand-written, trusted executor of the command contract: it proves the expected commands against a real MongoDB. */
final class OracleAdapter {
    private final MongoDatabase database;

    OracleAdapter(MongoDatabase database) {
        this.database = database;
    }

    Document execute(Document command) {
        String name = command.keySet().iterator().next();
        MongoCollection<Document> collection = database.getCollection(command.getString(name));
        Document filter = command.get("filter", new Document());
        Document update = command.get("update", Document.class);
        boolean upsert = command.getBoolean("upsert", false);
        switch (name) {
            case "find":
                return new Document("documents", find(collection, filter, command).into(new ArrayList<>()));
            case "count":
                return new Document("n", collection.countDocuments(filter));
            case "insertOne": {
                Document document = command.get("document", Document.class);
                collection.insertOne(document);
                return new Document("insertedId", document.get("_id"));
            }
            case "insertMany": {
                List<Document> documents = command.getList("documents", Document.class);
                collection.insertMany(documents);
                return new Document("insertedIds",
                        documents.stream().map(d -> d.get("_id")).collect(Collectors.toList()));
            }
            case "updateMany": {
                UpdateOptions options = new UpdateOptions().upsert(upsert);
                List<Document> arrayFilters = command.getList("arrayFilters", Document.class);
                if (arrayFilters != null) {
                    options.arrayFilters(arrayFilters);
                }
                UpdateResult updated = collection.updateMany(filter, update, options);
                Document result = new Document("matched", updated.getMatchedCount())
                        .append("modified", updated.getModifiedCount());
                if (updated.getUpsertedId() != null) {
                    result.append("upsertedId", updated.getUpsertedId().asObjectId().getValue());
                }
                return result;
            }
            case "deleteMany":
                return new Document("deleted", collection.deleteMany(filter).getDeletedCount());
            case "findOneAndUpdate":
                return new Document("document", collection.findOneAndUpdate(
                        filter, update, new FindOneAndUpdateOptions().returnDocument(ReturnDocument.AFTER)));
            case "findOneAndDelete":
                return new Document("document", collection.findOneAndDelete(filter));
            default:
                throw new IllegalArgumentException("Unknown command: " + name);
        }
    }

    private FindIterable<Document> find(MongoCollection<Document> collection, Document filter, Document command) {
        FindIterable<Document> found = collection.find(filter);
        List<List<Object>> sort = command.get("sort", List.class);
        if (sort != null) {
            Document ordered = new Document();
            for (List<Object> pair : sort) {
                ordered.append((String) pair.get(0), pair.get(1));
            }
            found.sort(ordered);
        }
        Document projection = command.get("projection", Document.class);
        if (projection != null) {
            found.projection(projection);
        }
        return found.limit(command.getInteger("limit", 0)).skip(command.getInteger("skip", 0));
    }
}
