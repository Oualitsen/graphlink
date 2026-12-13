/// `client/graph-link-data.ts`: the runtime of the TypeScript database client. `GLQuery` writes MongoDB filters.
const typeScriptDataRuntime = r'''
import { GLDbErrorKind, GLDbException } from './graph-link-store.js';

export { GLDbErrorKind, GLDbException };

type Doc = Record<string, unknown>;

/**
 * Runs a command and returns its result. Values that JSON lacks are Extended JSON tags, such as {"$oid": "..."}.
 * A command written in the schema arrives as {"native": <command>} in MongoDB's own words; an adapter you write must
 * handle it too. find and aggregate return {"documents": [...]}, distinct {"values": [...]}, count {"n": ...}, update
 * {"matched", "modified", "upsertedId"}, delete {"deleted"} and findAndModify {"document"}.
 */
export interface GLDbAdapter {
  execute(command: Doc): Promise<Doc>;
}

const SLOT = '$gl';
const LITERAL = '$glLiteral';

function isDoc(value: unknown): value is Doc {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

/** Fills the slots of a command template. A slot bound to null removes its key, and a parent left empty with it. */
export const GLDbBinder = {
  bind(template: Doc, variables: Doc): Doc {
    const command: Doc = {};
    for (const [key, value] of Object.entries(template)) {
      const resolved = resolve(value, variables);
      if (resolved !== ABSENT) command[key] = resolved;
    }
    return command;
  },

  /** A part of a write: in its one statement under statements, or in the command itself when statements is null. */
  part(command: Doc, statements: string | null, key: string): unknown {
    const holder = statements == null ? command : (command[statements] as Doc[] | undefined)?.[0];
    return holder?.[key];
  },

  requireFilter(filter: unknown, operation: string): void {
    if (filter == null || GLQuery.matchesAll(filter as Doc)) {
      throw new GLDbException(`${operation}: the filter is empty or matches every document`);
    }
  },

  /** Empty: no update at all, no stage, or only operators without a field. */
  requireUpdate(update: unknown, operation: string): void {
    const empty = update == null
      || (Array.isArray(update) && update.length === 0)
      || (isDoc(update) && Object.values(update).every((value) => isDoc(value) && Object.keys(value).length === 0));
    if (empty) throw new GLDbException(`${operation}: the update changes nothing`);
  },

  /**
   * The options of a read, refused when a limit or a skip is negative or the time zone is empty. A sort, or a page
   * without one, ends with `tieBreakers`: equal sort keys have no order of their own, so pages would overlap.
   */
  options(store: Doc | null, tieBreakers: [string, unknown][]): Doc | null {
    if (store == null) return null;
    for (const name of ['limit', 'skip']) {
      const value = store[name];
      if (value != null && (value as number) < 0) throw new GLDbException(`options.${name} cannot be negative`);
    }
    if (store['timezone'] === '') throw new GLDbException('options.timezone cannot be empty');
    const sort = (store['sort'] ?? null) as [string, unknown][] | null;
    if ((sort == null || sort.length === 0) && store['limit'] == null && store['skip'] == null) return store;
    const ordered = [...(sort ?? [])];
    const used = new Set(ordered.map((pair) => pair[0]));
    for (const tie of tieBreakers) if (!used.has(tie[0])) ordered.push(tie);
    return { ...store, sort: ordered };
  },

  noRows(store: Doc | null): boolean {
    return store != null && store['limit'] === 0;
  },

  /**
   * An upsert may insert: the document it inserts must hold `required`, or no read can decode it. A path is held when
   * the update writes it or a path under it, or the filter says it equals a value.
   */
  requireInsertable(filter: Doc | null, update: Doc, required: string[], operation: string): void {
    const removing = new Set(['$unset', '$pull', '$pullAll', '$pop']);
    const written = new Set<string>(equalities(filter));
    for (const [operator, fields] of Object.entries(update)) {
      if (!removing.has(operator) && isDoc(fields)) for (const key of Object.keys(fields)) written.add(key);
    }
    const holds = (path: string) => [...written].some((key) => key === path || key.startsWith(`${path}.`));
    const missing = required.filter((path) => !holds(path));
    if (missing.length > 0) throw new GLDbException(`${operation}: an inserted document would miss ${missing.join(', ')}`);
  },

  /** The `[field, direction]` pairs of the options of an operation, as the document a sort stage takes. */
  sortDocument(pairs: unknown): Doc | null {
    if (pairs == null) return null;
    const sort: Doc = {};
    for (const [field, direction] of pairs as [string, unknown][]) sort[field] = direction;
    return Object.keys(sort).length === 0 ? null : sort;
  },

  document(result: Doc): Doc | null {
    return (result['document'] as Doc | null | undefined) ?? null;
  },

  documents(result: Doc): Doc[] {
    return result['documents'] as Doc[];
  },
};

function* equalities(filter: Doc | null): Generator<string> {
  if (filter == null) return;
  for (const [key, value] of Object.entries(filter)) {
    if (key === '$and') {
      for (const part of value as Doc[]) yield* equalities(part);
    } else if (!key.startsWith('$')) {
      const names = isDoc(value) ? Object.keys(value) : [];
      const tag = names.length === 1 && ['$oid', '$date', '$numberDecimal', '$numberLong', '$numberInt', '$numberDouble'].includes(names[0]);
      const operators = !tag && names.length > 0 && names.every((name) => name.startsWith('$'));
      if (!operators || ((value as Doc)['$eq'] ?? null) !== null) yield key;
    }
  }
}

const ABSENT = Symbol('absent');

function resolve(value: unknown, variables: Doc): unknown {
  if (isDoc(value)) {
    if (SLOT in value) {
      const found = lookup(variables, value[SLOT] as string);
      if (found == null) return ABSENT;
      return LITERAL in value ? { $literal: found } : found;
    }
    const bound = GLDbBinder.bind(value, variables);
    return Object.keys(bound).length === 0 && Object.keys(value).length > 0 ? ABSENT : bound;
  }
  if (Array.isArray(value)) {
    const bound = value.map((item) => resolve(item, variables)).filter((item) => item !== ABSENT);
    return bound.length === 0 && value.length > 0 ? ABSENT : bound;
  }
  return value;
}

function lookup(variables: Doc, path: string): unknown {
  let value: unknown = variables;
  for (const part of path.split('.')) {
    if (value == null) return null;
    value = (value as Doc)[part];
  }
  return value ?? null;
}

/** Collects the conditions of a filter. */
export class GLQuery {
  private readonly conditions: Doc = {};
  private readonly all: Doc[] = [];
  private readonly nor: Doc[] = [];

  static list<T>(values: readonly T[], encode: (value: T) => unknown): unknown[] {
    return values.map((value) => {
      if (value == null) throw new GLDbException('A filter list cannot hold null');
      return encode(value);
    });
  }

  /** Types are gone at runtime: an unknown member would be skipped, and its condition or change with it. */
  static checkMembers(obj: object, type: string, members: readonly string[]): void {
    for (const [key, value] of Object.entries(obj)) {
      if (value != null && !members.includes(key)) throw new GLDbException(`${type}: unknown member '${key}'`);
    }
  }

  /** An equality, operators on the same field, or both, which are AND-ed. */
  field(key: string, equal: unknown, operators: Doc | null): void {
    if (operators == null) {
      if (equal != null) this.put(key, equal);
      return;
    }
    if (equal == null) {
      this.put(key, operators);
      return;
    }
    if ('$eq' in operators) {
      this.put(key, operators);
      this.all.push({ [key]: equal });
      return;
    }
    this.put(key, { $eq: equal, ...operators });
  }

  elementMatch(key: string, operator: string, filter: Doc): void {
    if (Object.keys(filter).length > 0) this.put(key, { [operator]: filter });
  }

  and(filters: Doc[]): void {
    for (const filter of filters) {
      if (Object.keys(filter).length > 0) this.all.push(filter);
    }
  }

  /** No alternative matches nothing; an alternative without conditions matches everything, so nothing is added. */
  or(filters: Doc[]): void {
    if (filters.some((filter) => Object.keys(filter).length === 0)) return;
    this.all.push(filters.length === 0 ? { _id: { $in: [] } } : { $or: filters });
  }

  not(filter: Doc): void {
    this.nor.push(filter);
  }

  /** True when the conditions alone show that every document matches: none at all, or such as {"$nin": []}. */
  static matchesAll(filter: Doc): boolean {
    return Object.entries(filter).every(([key, value]) => alwaysTrue(key, value));
  }

  private put(key: string, value: unknown): void {
    if (key in this.conditions) this.all.push({ [key]: value });
    else this.conditions[key] = value;
  }

  toMap(): Doc {
    const query: Doc = { ...this.conditions };
    const rest: Doc[] = [];
    for (const condition of this.all) {
      const keys = Object.keys(condition);
      if (keys.length === 1 && keys[0] === '$or' && !('$or' in query)) query['$or'] = condition['$or'];
      else rest.push(condition);
    }
    if (rest.length > 0) query['$and'] = rest;
    if (this.nor.length > 0) query['$nor'] = [...this.nor];
    return query;
  }
}

function matchesNone(filter: Doc): boolean {
  return Object.entries(filter).some(([key, value]) => alwaysFalse(key, value));
}

function alwaysTrue(key: string, value: unknown): boolean {
  switch (key) {
    case '$and':
      return (value as Doc[]).every(GLQuery.matchesAll);
    case '$or':
      return (value as Doc[]).some(GLQuery.matchesAll);
    case '$nor':
      return (value as Doc[]).every(matchesNone);
    default:
      return isDoc(value) && Object.keys(value).length > 0
        && Object.entries(value).every(([operator, operand]) => operator === '$nin' && isEmptyList(operand));
  }
}

function alwaysFalse(key: string, value: unknown): boolean {
  switch (key) {
    case '$and':
      return (value as Doc[]).some(matchesNone);
    case '$or':
      return (value as Doc[]).every(matchesNone);
    case '$nor':
      return (value as Doc[]).some(GLQuery.matchesAll);
    default:
      return isDoc(value) && (isEmptyList(value['$in']) || isEmptyList(value['$all']));
  }
}

function isEmptyList(value: unknown): boolean {
  return Array.isArray(value) && value.length === 0;
}

/** Collects the changes of a patch. One patch changes a field once. */
export class GLUpdate {
  private readonly operators: Record<string, Doc> = {};
  private readonly paths = new Set<string>();
  private readonly filters: Doc[] = [];
  private readonly lists: string[] = [];
  private edited: string | null = null;
  private elements = 0;
  private changes = 0;

  add(operator: string, path: string, value: unknown): void {
    if (this.elements > 0 && operator === '$setOnInsert') throw new GLDbException(`setOnInsert cannot change an element of '${path}'`);
    this.claim(path);
    this.changes++;
    (this.operators[operator] ??= {})[path] = value;
  }

  private claim(path: string): void {
    if (this.paths.has(path)) throw new GLDbException(`The patch changes '${path}' twice`);
    this.paths.add(path);
  }

  /** Changes the elements of the list at path that match the filter. */
  edit(path: string, filter: Doc, patch: (prefix: string) => void): void {
    if (GLQuery.matchesAll(filter)) {
      throw new GLDbException(`The element filter of '${path}' is empty or matches every element: use updateAll`);
    }
    this.claim(path);
    this.edited ??= path;
    const identifier = `e${this.filters.length}`;
    this.filters.push(GLUpdate.prefixed(filter, `${identifier}.`));
    this.element(path, `${path}.$[${identifier}].`, patch);
  }

  /** Changes every element of the list at path. */
  editAll(path: string, patch: (prefix: string) => void): void {
    this.claim(path);
    this.edited ??= path;
    const identifier = `e${this.filters.length}`;
    this.filters.push({ [identifier]: { $type: 'object' } });
    this.element(path, `${path}.$[${identifier}].`, patch);
  }

  /** An upsert may insert, and an insert has no element to change. */
  refuseInsert(operation: string): void {
    if (this.edited !== null) throw new GLDbException(`${operation}: an element edit cannot be inserted; use an update for '${this.edited}'`);
  }

  /** The list at path is optional: a document or an element without it has nothing to change, and is not matched. */
  requireList(path: string): void {
    const at = path.lastIndexOf('.$[');
    if (at < 0) {
      this.lists.push(path);
      return;
    }
    const end = path.indexOf(']', at);
    const identifier = path.substring(at + 3, end);
    const index = Number(identifier.substring(1));
    this.filters[index] = { $and: [this.filters[index], { [`${identifier}.${path.substring(end + 2)}`]: { $type: 'array' } }] };
  }

  /** The filter of the document, with the lists it must hold. */
  guard(filter: Doc | null): Doc | null {
    const parts = [...(filter === null || Object.keys(filter).length === 0 ? [] : [filter]), ...this.lists.map((list) => ({ [list]: { $type: 'array' } }))];
    return parts.length === 0 ? filter : parts.length === 1 ? parts[0] : { $and: parts };
  }

  private element(path: string, prefix: string, patch: (prefix: string) => void): void {
    const before = this.changes;
    this.elements++;
    patch(prefix);
    this.elements--;
    if (this.changes === before) throw new GLDbException(`The element patch of '${path}' changes nothing`);
  }

  /** The keys of a filter name fields of the element; the logical operators hold more filters. */
  private static prefixed(filter: Doc, prefix: string): Doc {
    return Object.fromEntries(Object.entries(filter).map(([key, value]) => key.startsWith('$')
      ? [key, (value as Doc[]).map((child) => GLUpdate.prefixed(child, prefix))]
      : [prefix + key, value]));
  }

  /** One filter per edit, in the order of their identifiers; null when there is none. */
  arrayFilters(): Doc[] | null {
    return this.filters.length === 0 ? null : this.filters;
  }

  /** Writes the columns of an object: the ones the document holds are set, the others are removed. */
  replace(set: string, unset: string, prefix: string, document: Doc, columns: string[]): void {
    for (const column of columns) {
      if (column in document) this.add(set, prefix + column, document[column]);
      else this.add(unset, prefix + column, '');
    }
  }

  addEach(operator: string, path: string, values: unknown[]): void {
    this.add(operator, path, { $each: values });
  }

  toMap(): Doc {
    if (Object.keys(this.operators).length === 0) throw new GLDbException('The patch changes nothing');
    return { ...this.operators };
  }
}
''';

/// `client/graph-link-resolving.ts`: written only when the client calls resolvers.
const typeScriptResolverRuntime = r'''
type Doc = Record<string, unknown>;

/** The selected paths, each with its stored path: null for what is not stored with the target. */
export class GLSelection {
  private readonly selected: Map<string, string | null>;

  constructor(paths: Record<string, unknown>) {
    this.selected = new Map(Object.entries(paths).map(([path, stored]) => [path, stored as string | null]));
  }

  paths(): string[] {
    return [...this.selected.keys()];
  }

  storePaths(): string[] {
    return [...this.selected.values()].filter((stored): stored is string => stored != null);
  }

  storeName(path: string): string | null {
    return this.selected.get(path) ?? null;
  }

  contains(path: string): boolean {
    return this.selected.has(path);
  }
}

/** A resolved field could not be filled. */
export class GLResolveException extends Error {}

/** Keys are compared by value, so a key object the resolver builds again still matches. */
function keyOf(key: unknown): string {
  return JSON.stringify(key);
}

function shown(key: unknown): string {
  return typeof key === 'string' ? key : keyOf(key);
}

/** The resolved fields being filled above a read, with their keys. */
export class GLResolutionPath {
  static readonly NONE = new GLResolutionPath([]);

  private constructor(private readonly steps: ReadonlyArray<readonly [string, Map<string, unknown>]>) {}

  with(field: string, keys: unknown[]): GLResolutionPath {
    return new GLResolutionPath([...this.steps, [field, new Map(keys.map((key) => [keyOf(key), key]))]]);
  }

  /** Fails when one of [keys] is already being resolved above: a resolver read it through the client. */
  check(field: string, keys: unknown[]): void {
    for (const [resolving, held] of this.steps) {
      if (resolving !== field) continue;
      for (const key of keys) {
        if (held.has(keyOf(key))) {
          throw new GLResolveException(
            `${field} resolves back into itself for key ${shown(key)}: ${this.describe(key)}. Read with context.rows.`,
          );
        }
      }
    }
  }

  private describe(key: unknown): string {
    return this.steps
      .map(([field, held]) => `${field}[${shown(held.has(keyOf(key)) || held.size === 0 ? key : held.values().next().value)}]`)
      .join(' → ');
  }
}

/** Fills resolved fields into stored documents: one call per field and level, with every distinct key. */
export const GLResolving = {
  copies(documents: Doc[]): Doc[] {
    return documents.map((document) => ({ ...document }));
  },

  /** Returns the resolution path below the field. */
  async resolve<K>(
    documents: Doc[],
    field: string,
    name: string,
    inherited: GLResolutionPath,
    above: GLResolutionPath,
    key: (document: Doc) => K | null,
    resolver: (keys: K[], below: GLResolutionPath) => Promise<Map<K | null, unknown>>,
    missing: (key: K | null) => unknown,
  ): Promise<GLResolutionPath> {
    const keys = documents.map(key);
    const distinct = new Map<string, K>();
    for (const value of keys) {
      if (value != null) distinct.set(keyOf(value), value);
    }
    const asked = [...distinct.values()];
    inherited.check(name, asked);
    const below = above.with(name, asked);
    const found = new Map<string, unknown>();
    if (asked.length > 0) {
      for (const [value, resolved] of await resolver(asked, below)) found.set(keyOf(value), resolved);
    }
    documents.forEach((document, i) => {
      const value = keys[i];
      const resolved = value == null ? null : found.get(keyOf(value)) ?? null;
      document[field] = resolved ?? missing(value);
    });
    return below;
  },

  /** The documents a resolved field holds, in whatever lists. */
  documents(parents: Doc[], field: string): Doc[] {
    const found: Doc[] = [];
    const add = (value: unknown): void => {
      if (Array.isArray(value)) value.forEach(add);
      else if (value != null && typeof value === 'object') found.push(value as Doc);
    };
    for (const parent of parents) add(parent[field]);
    return found;
  },

  stored<K, V>(found: Map<K, V | null>, store: (value: V) => unknown): Map<K, unknown> {
    return new Map([...found].map(([key, value]) => [key, value == null ? null : store(value)]));
  },

  groupMany<K>(rows: Doc[], key: (row: Doc) => K): Map<K, unknown> {
    const groups = new Map<string, [K, Doc[]]>();
    for (const row of rows) {
      const value = key(row);
      const group = groups.get(keyOf(value));
      if (group) group[1].push(row);
      else groups.set(keyOf(value), [value, [row]]);
    }
    return new Map<K, unknown>(groups.values());
  },

  groupOne<K>(rows: Doc[], field: string, key: (row: Doc) => K): Map<K, unknown> {
    const found = new Map<string, [K, Doc]>();
    for (const row of rows) {
      const value = key(row);
      if (found.has(keyOf(value))) throw new GLResolveException(`${field} has more than one value for ${shown(value)}`);
      found.set(keyOf(value), [value, row]);
    }
    return new Map<K, unknown>(found.values());
  },

  /** One call per key. */
  async each<K, V>(keys: K[], resolver: (key: K) => Promise<V>): Promise<Map<K, V>> {
    const found = new Map<K, V>();
    for (const key of keys) found.set(key, await resolver(key));
    return found;
  },

  required<K>(field: string): (key: K | null) => never {
    return (key) => {
      throw new GLResolveException(field + (key == null ? ' has a null key' : ` has no value for ${shown(key)}`));
    };
  },
};
''';

/// Appended to the resolving module when there are hand-written resolvers.
const typeScriptResolverContext = r'''
import type { GraphLinkDataClient } from './graph-link-data-client.js';
import type { GraphLinkDataRows } from './graph-link-data-rows.js';

/**
 * What a resolver gets besides the keys. Read with `rows`, which resolves nothing. `client` is for a value computed from
 * resolved fields. `selection` says what the operation selects under the field.
 */
export class GLDbContext {
  constructor(
    readonly client: GraphLinkDataClient,
    readonly rows: GraphLinkDataRows,
    readonly selection: GLSelection,
  ) {}
}
''';

/// `adapters/gl-mongo-adapter.ts`: the adapter on the official `mongodb` driver.
const typeScriptMongoAdapter = r'''
import { BSON, Decimal128, Double, Int32, Long, MongoBulkWriteError, MongoError, ObjectId, type Collection, type Db, type Document, type UpdateResult } from 'mongodb';
import { GLDbErrorKind, GLDbException, type GLDbAdapter } from '../client/graph-link-data.js';

type Doc = Record<string, unknown>;

function kindOf(error: MongoError): GLDbErrorKind {
  const failed = error instanceof MongoBulkWriteError ? Object.values(error.writeErrors ?? {}) as { code?: number }[] : [];
  const duplicate = error.code === 11000 || failed.some((item) => item.code === 11000) || (error as { result?: { writeErrors?: { code?: number }[] } }).result?.writeErrors?.some((item) => item.code === 11000);
  return duplicate ? GLDbErrorKind.DUPLICATE_KEY : GLDbErrorKind.DATABASE;
}

/** Runs the commands with the official driver. */
export class GLMongoAdapter implements GLDbAdapter {
  constructor(private readonly database: Db) {}

  async execute(command: Doc): Promise<Doc> {
    try {
      return await this.run(command);
    } catch (error) {
      if (error instanceof GLDbException) throw error;
      if (error instanceof MongoError) throw new GLDbException(error.message, [], kindOf(error), error);
      if (error instanceof BSON.BSONError) throw new GLDbException(error.message, [], GLDbErrorKind.INVALID_ARGUMENT, error);
      const message = error instanceof Error ? error.message : String(error);
      const conversion = error instanceof TypeError || error instanceof RangeError || error instanceof SyntaxError;
      throw new GLDbException(message, [], conversion ? GLDbErrorKind.INVALID_ARGUMENT : GLDbErrorKind.DATABASE, error);
    }
  }

  private async run(command: Doc): Promise<Doc> {
    if ('native' in command) return this.nativeCommand(command['native'] as Doc);
    if ('find' in command) {
      const found = this.collection(command, 'find').find(filter(command), {
        sort: sort(command), projection: projection(command), limit: number(command['limit']), skip: number(command['skip']),
      });
      return { documents: rows(await found.toArray()) };
    }
    if ('count' in command) return { n: await this.collection(command, 'count').countDocuments(filter(command)) };
    if ('insertOne' in command) {
      const document = toBson(command['document']) as Document;
      await this.collection(command, 'insertOne').insertOne(document);
      return { insertedId: fromBson(document['_id']) };
    }
    if ('insertMany' in command) {
      const documents = (command['documents'] as unknown[]).map((document) => toBson(document) as Document);
      try {
        await this.collection(command, 'insertMany').insertMany(documents);
      } catch (error) {
        if (!(error instanceof MongoBulkWriteError)) throw error;
        throw new GLDbException(`insertMany failed after ${error.insertedCount} of ${documents.length} documents: ${error.message}`,
          documents.slice(0, error.insertedCount).map((document) => plainId(document['_id'])), kindOf(error), error);
      }
      return { insertedIds: documents.map((document) => fromBson(document['_id'])) };
    }
    if ('updateMany' in command) {
      return updated(await this.collection(command, 'updateMany')
        .updateMany(filter(command), update(command), {
          upsert: command['upsert'] === true,
          arrayFilters: command['arrayFilters'] == null ? undefined : toBson(command['arrayFilters']) as Document[],
        }));
    }
    if ('deleteMany' in command) {
      return { deleted: (await this.collection(command, 'deleteMany').deleteMany(filter(command))).deletedCount };
    }
    if ('findOneAndUpdate' in command) {
      const found = await this.collection(command, 'findOneAndUpdate').findOneAndUpdate(filter(command), update(command), {
        returnDocument: 'after', sort: sort(command), projection: projection(command), includeResultMetadata: false,
        arrayFilters: command['arrayFilters'] == null ? undefined : toBson(command['arrayFilters']) as Document[],
      });
      return { document: found == null ? null : row(found) };
    }
    if ('findOneAndDelete' in command) {
      const found = await this.collection(command, 'findOneAndDelete').findOneAndDelete(filter(command), {
        sort: sort(command), projection: projection(command), includeResultMetadata: false,
      });
      return { document: found == null ? null : row(found) };
    }
    throw new GLDbException(`Unknown command: ${Object.keys(command)}`);
  }

  private async nativeCommand(command: Doc): Promise<Doc> {
    if ('findAndModify' in command) return this.findAndModify(command);
    if ('update' in command) return this.nativeUpdate(command);
    if ('delete' in command) {
      const statement = (command['deletes'] as Doc[])[0];
      const collection = this.collection(command, 'delete');
      const filtered = optional(statement['q']);
      const deleted = Number(statement['limit']) === 1
        ? await collection.deleteOne(filtered) : await collection.deleteMany(filtered);
      return { deleted: deleted.deletedCount };
    }
    if ('find' in command) {
      const found = this.collection(command, 'find').find(filter(command), {
        sort: command['sort'] == null ? undefined : toBson(command['sort']) as Document,
        projection: projection(command), limit: number(command['limit']), skip: number(command['skip']),
      });
      return { documents: rows(await found.toArray()) };
    }
    if ('aggregate' in command) {
      const pipeline = (command['pipeline'] as unknown[]).map((stage) => toBson(stage) as Document);
      const aggregated = this.collection(command, 'aggregate')
        .aggregate(pipeline, { allowDiskUse: command['allowDiskUse'] === true ? true : undefined });
      return { documents: rows(await aggregated.toArray()) };
    }
    if ('distinct' in command) {
      const values = await this.collection(command, 'distinct').distinct(command['key'] as string, query(command));
      return { values: values.map(fromBson) };
    }
    if ('count' in command) {
      const n = await this.collection(command, 'count')
        .countDocuments(query(command), { limit: number(command['limit']), skip: number(command['skip']) });
      return { n };
    }
    throw new GLDbException(`Unknown native command: ${Object.keys(command)}`);
  }

  private async nativeUpdate(command: Doc): Promise<Doc> {
    const statement = (command['updates'] as Doc[])[0];
    const collection = this.collection(command, 'update');
    const options = {
      upsert: statement['upsert'] === true,
      arrayFilters: statement['arrayFilters'] == null ? undefined : toBson(statement['arrayFilters']) as Document[],
    };
    const changes = toBson(statement['u']) as Document;
    return updated(statement['multi'] === true
      ? await collection.updateMany(optional(statement['q']), changes, options)
      : await collection.updateOne(optional(statement['q']), changes, options));
  }

  private async findAndModify(command: Doc): Promise<Doc> {
    const collection = this.collection(command, 'findAndModify');
    const options = {
      sort: command['sort'] == null ? undefined : toBson(command['sort']) as Document,
      projection: command['fields'] == null ? undefined : toBson(command['fields']) as Document,
      includeResultMetadata: false as const,
    };
    const found = command['remove'] === true
      ? await collection.findOneAndDelete(query(command), options)
      : await collection.findOneAndUpdate(query(command), toBson(command['update']) as Document, {
        ...options,
        upsert: command['upsert'] === true,
        returnDocument: command['new'] === true ? 'after' : 'before',
        arrayFilters: command['arrayFilters'] == null ? undefined : toBson(command['arrayFilters']) as Document[],
      });
    return { document: found == null ? null : row(found) };
  }

  private collection(command: Doc, name: string): Collection<Document> {
    return this.database.collection(command[name] as string);
  }
}

function updated(result: UpdateResult): Doc {
  const decoded: Doc = { matched: result.matchedCount, modified: result.modifiedCount };
  if (result.upsertedId != null) decoded['upsertedId'] = fromBson(result.upsertedId);
  return decoded;
}

function optional(map: unknown): Document {
  return map == null ? {} : toBson(map) as Document;
}

function number(value: unknown): number | undefined {
  return value == null ? undefined : Number(value);
}

function filter(command: Doc): Document {
  return command['filter'] == null ? {} : toBson(command['filter']) as Document;
}

function query(command: Doc): Document {
  return command['query'] == null ? {} : toBson(command['query']) as Document;
}

function update(command: Doc): Document {
  return toBson(command['update']) as Document;
}

function projection(command: Doc): Document | undefined {
  return command['projection'] == null ? undefined : toBson(command['projection']) as Document;
}

function sort(command: Doc): Document | undefined {
  const pairs = command['sort'] as [string, number][] | null | undefined;
  if (pairs == null) return undefined;
  const ordered: Document = {};
  for (const [key, direction] of pairs) ordered[key] = direction;
  return ordered;
}

function toBson(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(toBson);
  if (value === null || typeof value !== 'object') return value;
  const entries = Object.entries(value as Doc);
  if (entries.length === 1) {
    const [tag, content] = entries[0];
    if (tag === '$oid') return new ObjectId(content as string);
    if (tag === '$date') {
      const date = new Date(content as string);
      if (Number.isNaN(date.getTime())) {
        throw new GLDbException(`Expected a date as RFC 3339 with an offset, got "${content}"`);
      }
      return date;
    }
    if (tag === '$numberDecimal') return Decimal128.fromString(content as string);
    if (tag === '$numberLong') return Long.fromString(content as string);
    if (tag === '$numberInt') return new Int32(Number(content));
    if (tag === '$numberDouble') return new Double(Number(content));
  }
  return Object.fromEntries(entries.map(([key, inner]) => [key, toBson(inner)]));
}

function plainId(id: unknown): unknown {
  return id instanceof ObjectId ? id.toHexString() : id;
}

function fromBson(value: unknown): unknown {
  if (value instanceof ObjectId) return { $oid: value.toHexString() };
  if (value instanceof Date) return { $date: value.toISOString().replace('.000Z', 'Z') };
  if (value instanceof Decimal128) return { $numberDecimal: value.toString() };
  if (value instanceof Long) return { $numberLong: value.toString() };
  if (value instanceof Int32 || value instanceof Double) return value.value;
  if (Array.isArray(value)) return value.map(fromBson);
  if (value !== null && typeof value === 'object') {
    return Object.fromEntries(Object.entries(value as Doc).map(([key, inner]) => [key, fromBson(inner)]));
  }
  return value;
}

function row(document: Document): Doc {
  return fromBson(document) as Doc;
}

function rows(documents: Document[]): Doc[] {
  return documents.map(row);
}
''';
