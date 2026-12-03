// Writes every valid document to MongoDB and prints the case table with what the database gives back.
const text = JSON.parse(require('fs').readFileSync('/tmp/store_cases.json', 'utf8'));
const collection = db.getSiblingDB('glink_data_it').store_cases;
text.cases.forEach((testCase) => {
  collection.drop();
  collection.insertOne(EJSON.parse(JSON.stringify(testCase.store)));
  testCase.store = JSON.parse(EJSON.stringify(collection.findOne(), { relaxed: true }));
});
print(JSON.stringify(text));
