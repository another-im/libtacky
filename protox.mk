# protox.mk -- a protoc for spqr's build script.
#
# Included by deps.mk and by platforms/*.mk, after protocols.mk. tacky-omemo's
# `pq` feature (PQ-OMEMO2, protocols.mk's WITH_OMEMO_PQ) builds Signal's spqr,
# whose build script compiles its protobuf schema with prost-build, which runs
# `protoc` (PROTOC, else the one on PATH). The build images have none, and a
# prebuilt binary dropped into _build would not be reproducible, so protox --
# a protobuf compiler written in Rust, command-line compatible with protoc for
# what prost-build asks of it (-I, -o, --include_imports,
# --include_source_info) -- is built from its crate, pinned, with its own lock
# (`cargo install --locked`), for the machine the build runs on, and PROTOC
# points at it. A PROTOC set by the caller wins.
TACKY_DIR ?= .

PROTOX_VER  := 0.10.0
PROTOX_ROOT ?= $(abspath $(TACKY_DIR)/_build/protox)
PROTOX      := $(PROTOX_ROOT)/bin/protox
PROTOX_CARGO ?= cargo

# Only a build with PQ-OMEMO2 needs it.
ifneq ($(PROTO_OMEMO_PQ),)
PROTOC ?= $(PROTOX)
export PROTOC
# The order-only prerequisite of every rule that builds tacky-omemo; empty
# when the caller brought a protoc of their own.
PROTOC_DEP := $(if $(filter $(PROTOX),$(PROTOC)),$(PROTOX))
else
PROTOC_DEP :=
endif

# For the build machine, whatever the cross target: no --target, a target tree
# of its own (never the cross builds'), the crates from CARGO_HOME like the
# rest (`make fetch` builds it, so OFFLINE=1 finds them).
$(PROTOX):
	env -u CARGO_BUILD_TARGET CARGO_TARGET_DIR=$(PROTOX_ROOT)/target \
	    $(PROTOX_CARGO) install protox --version $(PROTOX_VER) --features bin --locked --root $(PROTOX_ROOT)
	touch $@
