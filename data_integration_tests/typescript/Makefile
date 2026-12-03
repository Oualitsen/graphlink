OUTPUT = lib/generated
include ../store.mk

# Needs Node 18 or later.
NODE_BIN ?= /opt/homebrew/bin
export PATH := $(NODE_BIN):$(PATH)

install:
	npm install --silent

test:
	npx tsc --noEmit
	npx vitest run
