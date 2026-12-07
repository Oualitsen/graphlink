import os
from pathlib import Path

from bson import json_util
from pymongo import MongoClient

_CASES = Path(__file__).resolve().parents[2] / "cases" / "binder_cases.json"


def connect(name: str):
    """One MongoDB client per suite, on its own database."""
    mongo = MongoClient(os.environ.get("MONGO_URI", "mongodb://127.0.0.1:27917"))
    return mongo, mongo[name]


def seed():
    """The documents the command contract seeds, by collection."""
    return json_util.loads(_CASES.read_text())["seed"]
