/// `client/graph_link_data.py`: the runtime of the Python database client. `GLQuery` writes MongoDB filters.
const pythonDataRuntime = r'''
from __future__ import annotations

from typing import Any, Callable, Dict, List, Optional, Protocol, Set

from .graph_link_store import GLDbErrorKind, GLDbException

Doc = Dict[str, Any]

_SLOT = "$gl"
_LITERAL = "$glLiteral"


class GLDbAdapter(Protocol):
    """Runs a command and returns its result. Values that JSON lacks are Extended JSON tags, such as {"$oid": "..."}.

    A command written in the schema arrives as {"native": <command>} in MongoDB's own words; an adapter you write must
    handle it too. find and aggregate return {"documents": [...]}, distinct {"values": [...]}, count {"n": ...}, update
    {"matched", "modified", "upsertedId"}, delete {"deleted"} and findAndModify {"document"}.
    """

    def execute(self, command: Doc) -> Doc: ...


class GLDbBinder:
    """Fills the slots of a command template. A slot bound to None removes its key, and a parent left empty with it."""

    @staticmethod
    def bind(template: Doc, variables: Doc) -> Doc:
        command: Doc = {}
        for key, value in template.items():
            resolved = _resolve(value, variables)
            if resolved is not _ABSENT:
                command[key] = resolved
        return command

    @staticmethod
    def part(command: Doc, statements: Optional[str], key: str) -> Any:
        """A part of a write: in its one statement under statements, or in the command itself when statements is None."""
        holder = command if statements is None else next(iter(command.get(statements) or []), None)
        return None if holder is None else holder.get(key)

    @staticmethod
    def require_filter(filter: Optional[Doc], operation: str) -> None:
        if filter is None or GLQuery.matches_all(filter):
            raise GLDbException(f"{operation}: the filter is empty or matches every document")

    @staticmethod
    def require_update(update: Any, operation: str) -> None:
        """Empty: no update at all, no stage, or only operators without a field."""
        if isinstance(update, dict):
            empty = all(value == {} for value in update.values())
        else:
            empty = not update
        if empty:
            raise GLDbException(f"{operation}: the update changes nothing")

    @staticmethod
    def options(store: Optional[Doc], tie_breakers: List[Any]) -> Optional[Doc]:
        """The options of a read, refused when a limit or a skip is negative or the time zone is empty. A sort, or a page
        without one, ends with the tie breakers: equal sort keys have no order of their own, so pages would overlap."""
        if store is None:
            return None
        for name in ("limit", "skip"):
            value = store.get(name)
            if value is not None and value < 0:
                raise GLDbException(f"options.{name} cannot be negative")
        if store.get("timezone") == "":
            raise GLDbException("options.timezone cannot be empty")
        sort = store.get("sort") or []
        if not sort and store.get("limit") is None and store.get("skip") is None:
            return store
        ordered = list(sort)
        used = {pair[0] for pair in ordered}
        ordered.extend(tie for tie in tie_breakers if tie[0] not in used)
        return {**store, "sort": ordered}

    @staticmethod
    def no_rows(store: Optional[Doc]) -> bool:
        return store is not None and store.get("limit") == 0

    @staticmethod
    def require_insertable(filter: Optional[Doc], update: Doc, required: List[str], operation: str) -> None:
        """An upsert may insert: the document it inserts must hold the required paths, or no read can decode it. A path is
        held when the update writes it or a path under it, or the filter says it equals a value."""
        removing = {"$unset", "$pull", "$pullAll", "$pop"}
        written = set(_equalities(filter))
        for operator, fields in update.items():
            if operator not in removing and isinstance(fields, dict):
                written.update(fields.keys())
        missing = [path for path in required if not any(key == path or key.startswith(path + ".") for key in written)]
        if missing:
            raise GLDbException(f"{operation}: an inserted document would miss {', '.join(missing)}")

    @staticmethod
    def sort_document(pairs: Any) -> Optional[Doc]:
        """The [field, direction] pairs of the options of an operation, as the document a sort stage takes."""
        if pairs is None:
            return None
        sort = {field: direction for field, direction in pairs}
        return sort or None

    @staticmethod
    def document(result: Doc) -> Optional[Doc]:
        return result.get("document")

    @staticmethod
    def documents(result: Doc) -> List[Doc]:
        return result["documents"]


def _equalities(filter: Optional[Doc]) -> Any:
    if filter is None:
        return
    for key, value in filter.items():
        if key == "$and":
            for part in value:
                yield from _equalities(part)
        elif not key.startswith("$"):
            tag = isinstance(value, dict) and len(value) == 1 and next(iter(value)) in ("$oid", "$date", "$numberDecimal", "$numberLong", "$numberInt", "$numberDouble")
            operators = isinstance(value, dict) and not tag and len(value) > 0 and all(name.startswith("$") for name in value)
            if not operators or value.get("$eq") is not None:
                yield key


_ABSENT: Any = object()


def _resolve(value: Any, variables: Doc) -> Any:
    if isinstance(value, dict):
        if _SLOT in value:
            found = _lookup(variables, value[_SLOT])
            if found is None:
                return _ABSENT
            return {"$literal": found} if _LITERAL in value else found
        bound = GLDbBinder.bind(value, variables)
        return _ABSENT if not bound and value else bound
    if isinstance(value, list):
        items = [item for item in (_resolve(item, variables) for item in value) if item is not _ABSENT]
        return _ABSENT if not items and value else items
    return value


def _lookup(variables: Doc, path: str) -> Any:
    value: Any = variables
    for part in path.split("."):
        if value is None:
            return None
        value = value.get(part)
    return value


class GLQuery:
    """Collects the conditions of a filter."""

    def __init__(self) -> None:
        self._conditions: Doc = {}
        self._all: List[Doc] = []
        self._nor: List[Doc] = []

    @staticmethod
    def list(values: List[Any], encode: Callable[[Any], Any]) -> List[Any]:
        if any(value is None for value in values):
            raise GLDbException("A filter list cannot hold None")
        return [encode(value) for value in values]

    def field(self, key: str, equal: Any, operators: Optional[Doc]) -> None:
        """An equality, operators on the same field, or both, which are AND-ed."""
        if operators is None:
            if equal is not None:
                self._put(key, equal)
            return
        if equal is None:
            self._put(key, operators)
            return
        if "$eq" in operators:
            self._put(key, operators)
            self._all.append({key: equal})
            return
        self._put(key, {"$eq": equal, **operators})

    def element_match(self, key: str, operator: str, filter: Doc) -> None:
        if filter:
            self._put(key, {operator: filter})

    def and_(self, filters: List[Doc]) -> None:
        self._all.extend(filter for filter in filters if filter)

    def or_(self, filters: List[Doc]) -> None:
        """No alternative matches nothing; an alternative without conditions matches everything, so nothing is added."""
        if any(not filter for filter in filters):
            return
        self._all.append({"$or": filters} if filters else {"_id": {"$in": []}})

    def not_(self, filter: Doc) -> None:
        self._nor.append(filter)

    @staticmethod
    def matches_all(filter: Doc) -> bool:
        """True when the conditions alone show that every document matches: none at all, or such as {"$nin": []}."""
        return all(_always_true(key, value) for key, value in filter.items())

    def _put(self, key: str, value: Any) -> None:
        if key in self._conditions:
            self._all.append({key: value})
        else:
            self._conditions[key] = value

    def to_map(self) -> Doc:
        query: Doc = dict(self._conditions)
        rest: List[Doc] = []
        for condition in self._all:
            if list(condition) == ["$or"] and "$or" not in query:
                query["$or"] = condition["$or"]
            else:
                rest.append(condition)
        if rest:
            query["$and"] = rest
        if self._nor:
            query["$nor"] = list(self._nor)
        return query


def _matches_none(filter: Doc) -> bool:
    return any(_always_false(key, value) for key, value in filter.items())


def _always_true(key: str, value: Any) -> bool:
    if key == "$and":
        return all(GLQuery.matches_all(item) for item in value)
    if key == "$or":
        return any(GLQuery.matches_all(item) for item in value)
    if key == "$nor":
        return all(_matches_none(item) for item in value)
    return isinstance(value, dict) and bool(value) and all(
        operator == "$nin" and value[operator] == [] for operator in value)


def _always_false(key: str, value: Any) -> bool:
    if key == "$and":
        return any(_matches_none(item) for item in value)
    if key == "$or":
        return all(_matches_none(item) for item in value)
    if key == "$nor":
        return any(GLQuery.matches_all(item) for item in value)
    return isinstance(value, dict) and (value.get("$in") == [] or value.get("$all") == [])


class GLUpdate:
    """Collects the changes of a patch. One patch changes a field once."""

    def __init__(self) -> None:
        self._operators: Dict[str, Doc] = {}
        self._paths: Set[str] = set()
        self._filters: List[Doc] = []
        self._lists: List[str] = []
        self._edited: Optional[str] = None
        self._elements = 0
        self._changes = 0

    def add(self, operator: str, path: str, value: Any) -> None:
        if self._elements > 0 and operator == "$setOnInsert":
            raise GLDbException(f"setOnInsert cannot change an element of '{path}'")
        self._claim(path)
        self._changes += 1
        self._operators.setdefault(operator, {})[path] = value

    def _claim(self, path: str) -> None:
        if path in self._paths:
            raise GLDbException(f"The patch changes '{path}' twice")
        self._paths.add(path)

    def edit(self, path: str, filter: Doc, patch: Callable[[str], None]) -> None:
        """Changes the elements of the list at path that match the filter."""
        if GLQuery.matches_all(filter):
            raise GLDbException(f"The element filter of '{path}' is empty or matches every element: use updateAll")
        self._claim(path)
        self._edited = self._edited or path
        identifier = f"e{len(self._filters)}"
        self._filters.append(GLUpdate._prefixed(filter, f"{identifier}."))
        self._element(path, f"{path}.$[{identifier}].", patch)

    def edit_all(self, path: str, patch: Callable[[str], None]) -> None:
        """Changes every element of the list at path."""
        self._claim(path)
        self._edited = self._edited or path
        identifier = f"e{len(self._filters)}"
        self._filters.append({identifier: {"$type": "object"}})
        self._element(path, f"{path}.$[{identifier}].", patch)

    def refuse_insert(self, operation: str) -> None:
        """An upsert may insert, and an insert has no element to change."""
        if self._edited is not None:
            raise GLDbException(f"{operation}: an element edit cannot be inserted; use an update for '{self._edited}'")

    def require_list(self, path: str) -> None:
        """The list at path is optional: a document or an element without it has nothing to change, and is not matched."""
        at = path.rfind(".$[")
        if at < 0:
            self._lists.append(path)
            return
        end = path.index("]", at)
        identifier = path[at + 3:end]
        index = int(identifier[1:])
        self._filters[index] = {"$and": [self._filters[index], {f"{identifier}.{path[end + 2:]}": {"$type": "array"}}]}

    def guard(self, filter: Optional[Doc]) -> Optional[Doc]:
        """The filter of the document, with the lists it must hold."""
        parts: List[Doc] = ([filter] if filter else []) + [{name: {"$type": "array"}} for name in self._lists]
        if not parts:
            return filter
        return parts[0] if len(parts) == 1 else {"$and": parts}

    def _element(self, path: str, prefix: str, patch: Callable[[str], None]) -> None:
        before = self._changes
        self._elements += 1
        patch(prefix)
        self._elements -= 1
        if self._changes == before:
            raise GLDbException(f"The element patch of '{path}' changes nothing")

    @staticmethod
    def _prefixed(filter: Doc, prefix: str) -> Doc:
        """The keys of a filter name fields of the element; the logical operators hold more filters."""
        return {
            (key if key.startswith("$") else prefix + key):
                ([GLUpdate._prefixed(child, prefix) for child in value] if key.startswith("$") else value)
            for key, value in filter.items()
        }

    def array_filters(self) -> Optional[List[Doc]]:
        """One filter per edit, in the order of their identifiers; None when there is none."""
        return self._filters or None

    def replace(self, set: str, unset: str, prefix: str, document: Doc, columns: List[str]) -> None:
        """Writes the columns of an object: the ones the document holds are set, the others are removed."""
        for column in columns:
            if column in document:
                self.add(set, prefix + column, document[column])
            else:
                self.add(unset, prefix + column, "")

    def add_each(self, operator: str, path: str, values: List[Any]) -> None:
        self.add(operator, path, {"$each": values})

    def to_map(self) -> Doc:
        if not self._operators:
            raise GLDbException("The patch changes nothing")
        return dict(self._operators)
''';

/// `client/graph_link_resolving.py`: written only when the client calls resolvers.
const pythonResolverRuntime = r'''
from __future__ import annotations

from typing import Any, Callable, Dict, Hashable, List, Optional, Tuple, TYPE_CHECKING, TypeVar

if TYPE_CHECKING:
    from .graph_link_data_client import GraphLinkDataClient
    from .graph_link_data_rows import GraphLinkDataRows

Doc = Dict[str, Any]
K = TypeVar("K", bound=Hashable)
V = TypeVar("V")


class GLSelection:
    """The selected paths, each with its stored path: None for what is not stored with the target."""

    def __init__(self, paths: Dict[str, Optional[str]]) -> None:
        self._selected = dict(paths)

    def paths(self) -> List[str]:
        return list(self._selected)

    def store_paths(self) -> List[str]:
        return [stored for stored in self._selected.values() if stored is not None]

    def store_name(self, path: str) -> Optional[str]:
        return self._selected.get(path)

    def contains(self, path: str) -> bool:
        return path in self._selected


class GLDbContext:
    """
    What a resolver gets besides the keys. Read with rows, which resolves nothing. client is for a value computed from
    resolved fields. selection says what the operation selects under the field.
    """

    def __init__(self, client: "GraphLinkDataClient", rows: "GraphLinkDataRows", selection: GLSelection) -> None:
        self.client = client
        self.rows = rows
        self.selection = selection


class GLResolveException(Exception):
    """A resolved field could not be filled."""


class GLResolutionPath:
    """The resolved fields being filled above a read, with their keys."""

    NONE: "GLResolutionPath"

    def __init__(self, steps: Tuple[Tuple[str, Dict[Any, None]], ...]) -> None:
        self._steps = steps

    def extend(self, field: str, keys: List[Any]) -> "GLResolutionPath":
        return GLResolutionPath(self._steps + ((field, dict.fromkeys(keys)),))

    def check(self, field: str, keys: List[Any]) -> None:
        """Fails when one of the keys is already being resolved above: a resolver read it through the client."""
        for resolving, held in self._steps:
            if resolving != field:
                continue
            for key in keys:
                if key in held:
                    raise GLResolveException(
                        f"{field} resolves back into itself for key {key}: {self._describe(key)}. Read with context.rows."
                    )

    def _describe(self, key: Any) -> str:
        return " → ".join(
            f"{field}[{key if key in held or not held else next(iter(held))}]" for field, held in self._steps
        )


GLResolutionPath.NONE = GLResolutionPath(())


class GLResolving:
    """Fills resolved fields into stored documents: one call per field and level, with every distinct key."""

    @staticmethod
    def copies(documents: List[Doc]) -> List[Doc]:
        return [dict(document) for document in documents]

    @staticmethod
    def resolve(
        documents: List[Doc],
        field: str,
        name: str,
        inherited: GLResolutionPath,
        above: GLResolutionPath,
        key: Callable[[Doc], Optional[K]],
        resolver: Callable[[List[K], GLResolutionPath], Dict[K, Any]],
        missing: Callable[[Optional[K]], Any],
    ) -> GLResolutionPath:
        """Returns the resolution path below the field."""
        keys = [key(document) for document in documents]
        distinct = list(dict.fromkeys(value for value in keys if value is not None))
        inherited.check(name, distinct)
        below = above.extend(name, distinct)
        found: Dict[K, Any] = dict(resolver(distinct, below)) if distinct else {}
        for document, value in zip(documents, keys):
            resolved = None if value is None else found.get(value)
            document[field] = resolved if resolved is not None else missing(value)
        return below

    @staticmethod
    def documents(parents: List[Doc], field: str) -> List[Doc]:
        """The documents a resolved field holds, in whatever lists."""
        found: List[Doc] = []

        def add(value: Any) -> None:
            if isinstance(value, list):
                for element in value:
                    add(element)
            elif isinstance(value, dict):
                found.append(value)

        for parent in parents:
            add(parent.get(field))
        return found

    @staticmethod
    def stored(found: Dict[K, V], store: Callable[[V], Any]) -> Dict[K, Any]:
        return {key: None if value is None else store(value) for key, value in found.items()}

    @staticmethod
    def group_many(rows: List[Doc], key: Callable[[Doc], K]) -> Dict[K, Any]:
        found: Dict[K, Any] = {}
        for row in rows:
            found.setdefault(key(row), []).append(row)
        return found

    @staticmethod
    def group_one(rows: List[Doc], field: str, key: Callable[[Doc], K]) -> Dict[K, Any]:
        found: Dict[K, Any] = {}
        for row in rows:
            value = key(row)
            if value in found:
                raise GLResolveException(f"{field} has more than one value for {value}")
            found[value] = row
        return found

    @staticmethod
    def each(keys: List[K], resolver: Callable[[K], V]) -> Dict[K, V]:
        """One call per key."""
        return {key: resolver(key) for key in keys}

    @staticmethod
    def required(field: str) -> Callable[[Any], Any]:
        def fail(key: Any) -> Any:
            raise GLResolveException(f"{field} has a null key" if key is None else f"{field} has no value for {key}")

        return fail
''';

/// `adapters/gl_mongo_adapter.py`: the adapter on the official `pymongo` driver.
const pythonMongoAdapter = r'''
from __future__ import annotations

from datetime import datetime, timezone
from typing import Any, Dict, List, Optional

from bson import Decimal128, Int64, ObjectId
from pymongo import ReturnDocument
from pymongo.collection import Collection
from pymongo.database import Database
from bson.errors import InvalidId
from pymongo.errors import BulkWriteError, DuplicateKeyError, PyMongoError

from ..client.graph_link_data import GLDbErrorKind, GLDbException

Doc = Dict[str, Any]


class GLMongoAdapter:
    """Runs the commands with the official synchronous driver."""

    def __init__(self, database: Database) -> None:
        self._database = database

    def execute(self, command: Doc) -> Doc:
        try:
            return self._execute(command)
        except GLDbException:
            raise
        except DuplicateKeyError as error:
            raise GLDbException(str(error), kind=GLDbErrorKind.DUPLICATE_KEY, cause=error) from error
        except BulkWriteError as error:
            raise GLDbException(str(error), kind=_kind(error), cause=error) from error
        except PyMongoError as error:
            raise GLDbException(str(error), kind=GLDbErrorKind.DATABASE, cause=error) from error
        except (InvalidId, ValueError, TypeError, KeyError, AttributeError, ArithmeticError) as error:
            raise GLDbException(str(error), kind=GLDbErrorKind.INVALID_ARGUMENT, cause=error) from error
        except Exception as error:
            raise GLDbException(str(error), kind=GLDbErrorKind.DATABASE, cause=error) from error

    def _execute(self, command: Doc) -> Doc:
        if "native" in command:
            return self._native(command["native"])
        if "find" in command:
            found = self._collection(command, "find").find(
                _filter(command), projection=_projection(command), sort=_sort(command),
                limit=int(command.get("limit") or 0), skip=int(command.get("skip") or 0))
            return {"documents": _rows(found)}
        if "count" in command:
            return {"n": self._collection(command, "count").count_documents(_filter(command))}
        if "insertOne" in command:
            document = _to_bson(command["document"])
            self._collection(command, "insertOne").insert_one(document)
            return {"insertedId": _from_bson(document["_id"])}
        if "insertMany" in command:
            documents = [_to_bson(document) for document in command["documents"]]
            try:
                self._collection(command, "insertMany").insert_many(documents)
            except BulkWriteError as error:
                written = int(error.details.get("nInserted", 0))
                raise GLDbException(f"insertMany failed after {written} of {len(documents)} documents: {error}",
                                    [_plain_id(document["_id"]) for document in documents[:written]],
                                    kind=_kind(error), cause=error) from error
            return {"insertedIds": [_from_bson(document["_id"]) for document in documents]}
        if "updateMany" in command:
            return _updated(self._collection(command, "updateMany").update_many(
                _filter(command), _to_bson(command["update"]), upsert=command.get("upsert") is True,
                array_filters=_to_bson(command.get("arrayFilters"))))
        if "deleteMany" in command:
            return {"deleted": self._collection(command, "deleteMany").delete_many(_filter(command)).deleted_count}
        if "findOneAndUpdate" in command:
            found = self._collection(command, "findOneAndUpdate").find_one_and_update(
                _filter(command), _to_bson(command["update"]), projection=_projection(command), sort=_sort(command),
                return_document=ReturnDocument.AFTER, array_filters=_to_bson(command.get("arrayFilters")))
            return {"document": None if found is None else _from_bson(found)}
        if "findOneAndDelete" in command:
            found = self._collection(command, "findOneAndDelete").find_one_and_delete(
                _filter(command), projection=_projection(command), sort=_sort(command))
            return {"document": None if found is None else _from_bson(found)}
        raise GLDbException(f"Unknown command: {list(command)}")

    def _native(self, command: Doc) -> Doc:
        if "findAndModify" in command:
            return self._find_and_modify(command)
        if "update" in command:
            return self._native_update(command)
        if "delete" in command:
            statement = command["deletes"][0]
            collection = self._collection(command, "delete")
            delete = collection.delete_one if int(statement["limit"]) == 1 else collection.delete_many
            return {"deleted": delete(_optional(statement.get("q"))).deleted_count}
        if "find" in command:
            sort = command.get("sort")
            found = self._collection(command, "find").find(
                _filter(command), projection=_projection(command),
                sort=None if sort is None else list(_to_bson(sort).items()),
                limit=int(command.get("limit") or 0), skip=int(command.get("skip") or 0))
            return {"documents": _rows(found)}
        if "aggregate" in command:
            pipeline = [_to_bson(stage) for stage in command["pipeline"]]
            options = {"allowDiskUse": True} if command.get("allowDiskUse") is True else {}
            return {"documents": _rows(self._collection(command, "aggregate").aggregate(pipeline, **options))}
        if "distinct" in command:
            values = self._collection(command, "distinct").distinct(command["key"], _query(command))
            return {"values": [_from_bson(value) for value in values]}
        if "count" in command:
            options = {name: int(command[name]) for name in ("limit", "skip") if command.get(name) is not None}
            return {"n": self._collection(command, "count").count_documents(_query(command), **options)}
        raise GLDbException(f"Unknown native command: {list(command)}")

    def _native_update(self, command: Doc) -> Doc:
        statement = command["updates"][0]
        collection = self._collection(command, "update")
        update = collection.update_many if statement.get("multi") is True else collection.update_one
        options: Doc = {"upsert": statement.get("upsert") is True}
        if statement.get("arrayFilters") is not None:
            options["array_filters"] = _to_bson(statement["arrayFilters"])
        return _updated(update(_optional(statement.get("q")), _to_bson(statement["u"]), **options))

    def _find_and_modify(self, command: Doc) -> Doc:
        collection = self._collection(command, "findAndModify")
        sort = command.get("sort")
        fields = command.get("fields")
        options: Doc = {
            "sort": None if sort is None else list(_to_bson(sort).items()),
            "projection": None if fields is None else _to_bson(fields),
        }
        if command.get("remove") is True:
            found = collection.find_one_and_delete(_query(command), **options)
        else:
            if command.get("arrayFilters") is not None:
                options["array_filters"] = _to_bson(command["arrayFilters"])
            found = collection.find_one_and_update(
                _query(command), _to_bson(command["update"]), upsert=command.get("upsert") is True,
                return_document=ReturnDocument.AFTER if command.get("new") is True else ReturnDocument.BEFORE, **options)
        return {"document": None if found is None else _from_bson(found)}

    def _collection(self, command: Doc, name: str) -> Collection:
        return self._database[command[name]]


def _kind(error: BulkWriteError) -> GLDbErrorKind:
    duplicate = any(item.get("code") == 11000 for item in error.details.get("writeErrors", []))
    return GLDbErrorKind.DUPLICATE_KEY if duplicate else GLDbErrorKind.DATABASE


def _updated(updated: Any) -> Doc:
    result: Doc = {"matched": updated.matched_count, "modified": updated.modified_count}
    if updated.upserted_id is not None:
        result["upsertedId"] = _from_bson(updated.upserted_id)
    return result


def _optional(value: Any) -> Doc:
    return {} if value is None else _to_bson(value)


def _filter(command: Doc) -> Doc:
    return {} if command.get("filter") is None else _to_bson(command["filter"])


def _query(command: Doc) -> Doc:
    return {} if command.get("query") is None else _to_bson(command["query"])


def _projection(command: Doc) -> Optional[Doc]:
    return None if command.get("projection") is None else _to_bson(command["projection"])


def _sort(command: Doc) -> Optional[List[Any]]:
    pairs = command.get("sort")
    return None if pairs is None else [(key, direction) for key, direction in pairs]


def _to_bson(value: Any) -> Any:
    if isinstance(value, list):
        return [_to_bson(item) for item in value]
    if not isinstance(value, dict):
        return value
    if len(value) == 1:
        tag, content = next(iter(value.items()))
        if tag == "$oid":
            return ObjectId(content)
        if tag == "$date":
            return datetime.fromisoformat(content.replace("Z", "+00:00"))
        if tag == "$numberDecimal":
            return Decimal128(content)
        if tag == "$numberLong":
            return Int64(int(content))
        if tag == "$numberInt":
            return int(content)
        if tag == "$numberDouble":
            return float(content)
    return {key: _to_bson(item) for key, item in value.items()}


def _plain_id(value: Any) -> Any:
    return str(value) if isinstance(value, ObjectId) else value


def _from_bson(value: Any) -> Any:
    if isinstance(value, ObjectId):
        return {"$oid": str(value)}
    if isinstance(value, datetime):
        return {"$date": _iso(value)}
    if isinstance(value, Decimal128):
        return {"$numberDecimal": str(value)}
    if isinstance(value, list):
        return [_from_bson(item) for item in value]
    if isinstance(value, dict):
        return {key: _from_bson(item) for key, item in value.items()}
    return value


def _iso(value: datetime) -> str:
    """UTC, with milliseconds only when there are some, as MongoDB keeps them."""
    if value.tzinfo is not None:
        value = value.astimezone(timezone.utc).replace(tzinfo=None)
    millis = value.microsecond // 1000
    return value.strftime("%Y-%m-%dT%H:%M:%S") + (f".{millis:03d}" if millis else "") + "Z"


def _rows(documents: Any) -> List[Doc]:
    return [_from_bson(document) for document in documents]
''';
