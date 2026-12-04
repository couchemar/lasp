# Regenerate the checked-in dependency graphs (Graphviz).
# LASP: parser binary; DOT: Graphviz renderer (both in the dev shell).
LASP ?= zig-out/bin/lasp
DOT ?= dot
ENGINE ?= dot

.PHONY: all deps deps-functions clean-deps

all: deps deps-functions

deps:
	./tests/scripts/dep_graph.sh $(LASP) -o deps.dot
	$(DOT) -K$(ENGINE) -Tsvg deps.dot -o deps.svg

deps-functions:
	./tests/scripts/dep_graph.sh $(LASP) --functions -o deps-functions.dot
	$(DOT) -K$(ENGINE) -Tsvg deps-functions.dot -o deps-functions.svg

clean-deps:
	rm -f deps.dot deps.svg deps-functions.dot deps-functions.svg