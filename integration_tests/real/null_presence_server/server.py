#!/usr/bin/env python3
"""Stdlib-only GraphQL server for the "null written or left out" client tests.

POST /graphql answers every operation of `schema_null_presence` with a JSON text that reports what the request carried:
"missing" (no key), "null" (key with a null value), or the value itself. For a mutation the report is on the fields of
its input (`variables.profile`, `variables.contact`, `variables.by`), with nested inputs reported the same way; for a
query it is on the keys of `variables`.
"""
import argparse
import json
import re
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ADDRESS = {'street': None, 'city': None}

PROFILE = {
    'name': None, 'age': None, 'color': None, 'tags': None, 'address': ADDRESS,
    'nickname': None, 'score': None, 'mood': None, 'aliases': None, 'home': ADDRESS,
}

CONTACT = {
    'reference': None, 'email': None, 'phone': None, 'fax': None, 'color': None, 'labels': None, 'address': ADDRESS,
}

LOOKUP = {'email': None, 'phone': None}

SEARCH = {'term': None, 'limit': None, 'color': None, 'tags': None, 'filter': ADDRESS, 'id': None}

CACHED_SEARCH = {'term': None, 'limit': None, 'id': None}

ENTRIES = {'entriesFilter': None, 'entriesPage': None}

ITEMS = {'itemsSize': None}

WITH_DEFAULTS = {'limit': None, 'plain': None, 'tags': None, 'plainTags': None, 'id': None}

# root field -> (the variable holding its input, or None to report `variables` itself; the keys to report)
OPERATIONS = {
    'saveProfile': ('profile', PROFILE),
    'saveContact': ('contact', CONTACT),
    'lookup': ('by', LOOKUP),
    'searchProfiles': (None, SEARCH),
    'cachedSearch': (None, CACHED_SEARCH),
    'directory': (None, ENTRIES),
    'catalog': (None, ITEMS),
    'withDefaults': (None, WITH_DEFAULTS),
}

# root field -> the field of its type that holds the report
NESTED = {'directory': 'entries', 'catalog': 'items'}

ROOT_FIELD = re.compile(r'\{\s*(' + '|'.join(OPERATIONS) + r')\b')


def report(source, shape):
    result = {}
    for name, nested in shape.items():
        if name not in source:
            result[name] = 'missing'
            continue
        value = source[name]
        if value is None:
            result[name] = 'null'
        elif nested is not None and isinstance(value, dict):
            result[name] = report(value, nested)
        else:
            result[name] = value
    return result


def answer(query, variables):
    match = ROOT_FIELD.search(query)
    if match is None:
        return {'errors': [{'message': 'unknown operation: ' + query}]}
    field = match.group(1)
    holder, shape = OPERATIONS[field]
    source = variables if holder is None else variables.get(holder) or {}
    text = json.dumps(report(source, shape))
    return {'data': {field: {NESTED[field]: text} if field in NESTED else text}}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == '/health':
            self.reply(200, {'ok': True})
        else:
            self.reply(404, {})

    def do_POST(self):
        if self.path == '/_shutdown':
            self.reply(200, {})
            threading.Thread(target=self.server.shutdown).start()
            return
        body = json.loads(self.rfile.read(int(self.headers.get('Content-Length', 0))) or b'{}')
        self.reply(200, answer(body.get('query') or '', body.get('variables') or {}))


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--port', type=int, default=9932)
    ThreadingHTTPServer(('127.0.0.1', parser.parse_args().port), Handler).serve_forever()
