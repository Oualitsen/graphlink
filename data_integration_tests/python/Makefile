OUTPUT = generated
include ../store.mk

PY := .venv/bin/python

.venv:
	python3 -m venv .venv

install: .venv
	$(PY) -m pip install -q -r requirements.txt

test:
	$(PY) -m unittest discover -s tests -t .
