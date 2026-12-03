#!/bin/sh
# protoc for the fork's build scripts: protox (deps.mk's, $PROTOX), minus the
# --experimental_allow_proto3_optional flag libsignal's build.rs passes, which
# protoc before 3.15 needed and protox, which takes proto3's `optional` as it
# is, does not know.
for a in "$@"; do
    shift
    [ "$a" = --experimental_allow_proto3_optional ] || set -- "$@" "$a"
done
exec "${PROTOX:?PROTOX names protox}" "$@"
