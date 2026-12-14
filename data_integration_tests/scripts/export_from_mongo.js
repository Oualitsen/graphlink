// Writes every valid document to MongoDB and prints the case table with what the database gives back.
const tags = { $glOid: '$oid', $glDate: '$date', $glDecimal: '$numberDecimal', $glLong: '$numberLong', $glInt: '$numberInt', $glDouble: '$numberDouble' };
const rename = (value, names) => {
  if (Array.isArray(value)) return value.map((v) => rename(v, names));
  if (value === null || typeof value !== 'object') return value;
  return Object.fromEntries(Object.entries(value).map(([k, v]) => [(Object.hasOwn(names, k) ? names[k] : k), rename(v, names)]));
};
const toMongo = (value) => rename(value, tags);
const toStore = (value) => rename(value, Object.fromEntries(Object.entries(tags).map(([k, v]) => [v, k])));
const text = JSON.parse(require('fs').readFileSync('/tmp/store_cases.json', 'utf8'));
const collection = db.getSiblingDB('glink_data_it').store_cases;
text.cases.forEach((testCase) => {
  collection.drop();
  collection.insertOne(EJSON.parse(JSON.stringify(toMongo(testCase.store))));
  testCase.store = toStore(JSON.parse(EJSON.stringify(collection.findOne(), { relaxed: true })));
});
print(JSON.stringify(text));
