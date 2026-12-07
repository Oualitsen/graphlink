import { readFileSync } from 'node:fs';
import { BSON, MongoClient, type Db, type Document } from 'mongodb';

/** One MongoDB client per suite, on its own database. */
export function connect(name: string): { mongo: MongoClient; database: Db } {
  const mongo = new MongoClient(process.env.MONGO_URI ?? 'mongodb://127.0.0.1:27917');
  return { mongo, database: mongo.db(name) };
}

/** The documents the command contract seeds, by collection. */
export function seed(): Record<string, Document[]> {
  return BSON.EJSON.parse(readFileSync('../cases/binder_cases.json', 'utf8')).seed;
}
