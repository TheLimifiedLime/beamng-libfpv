{
  lib,
  stdenv,
  zip,
}:

stdenv.mkDerivation {
  pname = "libfpv-mod";
  version = "7";

  src = ../mod;

  nativeBuildInputs = [ zip ];

  installPhase = ''
    runHook preInstall
    mkdir -p $out/share/beamng/mods
    cd $src
    zip -qr $out/share/beamng/mods/libfpv.zip \
      lua scripts shaders settings LICENSE.txt
    runHook postInstall
  '';

  meta = {
    description = "Fork of the libfpv BeamNG.drive mod (Lua + HLSL)";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
  };
}
