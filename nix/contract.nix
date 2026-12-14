{
  lib,
  stdenv,
  gcc,
  luajit,
  diffutils,
  libfpv,
  src ? lib.cleanSource ../.,
}:

# The host and the mod must agree on every wire struct. This check compiles
# the host's view and loads the mod's LuaJIT cdef, then diffs the layouts.
stdenv.mkDerivation {
  pname = "bngfpv-contract";
  version = "263";

  inherit src;

  nativeBuildInputs = [
    gcc
    luajit
    diffutils
  ];

  buildCommand = ''
    mkdir -p build
    cd build

    gcc -std=c11 -DLIBFPV_KAMIKAZE=1 \
      -I${libfpv}/include -I$src/host/src \
      -o abi $src/host/tests/abi.c
    ./abi > c.txt

    luajit $src/tools/contract.lua \
      $src/mod/lua/ge/extensions/libfpv/bfh_cdef.lua > lua.txt

    if ! diff -u lua.txt c.txt; then
      echo "host and mod wire layouts differ" >&2
      exit 1
    fi

    touch "$out"
  '';
}
