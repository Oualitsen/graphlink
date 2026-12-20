#!/usr/bin/env python3
"""Stdlib-only GraphQL server for the explicit null vs omitted client tests.

POST /graphql answers the `saveProfile(profile: ProfileInput!)` mutation with a JSON text that reports, for every
field of the profile and of its nested address, what the request carried in `variables`: "missing" (no key),
"null" (key with a null value), or the value itself.
"""
import argparse
import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PROFILE_FIELDS = ['name', 'age', 'color', 'tags', 'address']
ADDRESS_FIELDS = ['street', 'city']


def describe(source, name):
    if name not in source:
        return 'missing'
    value = source[name]
    return 'null' if value is None else value


def report(profile):
    result = {name: describe(profile, name) for name in PROFILE_FIELDS}
    address = profile.get('address')
    if isinstance(address, dict):
        result['address'] = {name: describe(address, name) for name in ADDRESS_FIELDS}
    return result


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
        variables = body.get('variables') or {}
        profile = variables.get('profile') or {}
        self.reply(200, {'data': {'saveProfile': json.dumps(report(profile))}})


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--port', type=int, default=9932)
    ThreadingHTTPServer(('127.0.0.1', parser.parse_args().port), Handler).serve_forever()
