# Loaded through -DCMAKE_PROJECT_INCLUDE into the *static* builds of the two
# Tcl bindings (another-tacky/Makefile). libdatachannel's installed export
# names OpenSSL::SSL and OpenSSL::Crypto in its link interface but its config
# file does not find_dependency(OpenSSL), so a consumer that has not found
# OpenSSL itself fails at configure time. The shared build never notices
# because a .so carries its own dependency. Neither binding's CMakeLists is
# ours to edit; this runs right after their project() call instead.
find_package(OpenSSL REQUIRED)
