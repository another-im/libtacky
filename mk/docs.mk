# mk/docs.mk -- the generated documentation: check-api and gen-api
# (schema/tacky.schema.json against the Tcl modules and HANDBOOK.md), stats
# (README.md's generated sections) and doap (schema/tacky.doap), with docs
# the one goal that runs all of them plus mk/rust.mk's doc. Reached only
# through mk/floor.mk, last of the parts.

.PHONY: check-api gen-api

## check-api: schema/tacky.schema.json against the Tcl modules, tackywire's
##   reply table and the files generated from it (tools/api/api.py check)
## gen-api: rewrite lib/wire/methods.tcl and HANDBOOK.md from the
##   schema. A program embedding libtacky writes its own bindings with
##   `tools/api/api.py gen --ts FILE` or `--swift FILE`.
check-api:
	@python3 $(TACKY_DIR)/tools/api/api.py check

gen-api:
	@python3 $(TACKY_DIR)/tools/api/api.py gen

## stats: README.md's generated sections (tools/stats.py --readme): the
##   lines of code by part and the test cases the tree defines, always; the
##   coverage section only from a finished run named by STATS_COV (e.g.
##   `make stats STATS_COV=_build/cov` after coverage-all), so a tree whose
##   README is current is left unchanged whatever an old COV_DIR holds
## docs: every generated document at once -- gen-api (HANDBOOK.md and the
##   dispatch table), doc (rustdoc of the three crates into
##   $(CARGO_TARGET_DIR)/doc, never committed; it checks tacky_ffi.h first)
##   and stats. Generated files are never edited by hand. HANDBOOK.md is
##   held to the schema by check-api, in the gate; README.md's counts move
##   with every change to the code, so they are refreshed by `make docs` for
##   a release or a docs commit (tools/stats.py --readme --check says whether
##   they are current) and are not a gate
## doap: schema/tacky.doap (XEP-0453), generated from README.md's feature
##   table by tools/doap.py; `python3 tools/doap.py --check` says whether it
##   is current. Part of `docs`; like stats, not a gate
STATS_COV ?=
.PHONY: stats doap docs
stats:
	python3 $(TACKY_DIR)/tools/stats.py --readme $(if $(STATS_COV),--cov $(abspath $(STATS_COV))) $(TACKY_DIR)

doap:
	python3 $(TACKY_DIR)/tools/doap.py $(TACKY_DIR)

docs: gen-api doc stats doap
