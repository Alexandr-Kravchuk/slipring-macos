#!/bin/sh
# Runs the tests with optimization on: they work through many full-size pictures.
cd "$(dirname "$0")/.." && exec swift test -c release -Xswiftc -enable-testing "$@"
