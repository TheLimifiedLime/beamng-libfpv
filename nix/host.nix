{
  lib,
  stdenv,
  cmake,
  pkg-config,
  alsa-lib,
  zlib,
  libfpv,
}:

stdenv.mkDerivation {
  pname = "beamng-drive-libfpv-host";
  version = "0.1.0";

  src = ../host;

  nativeBuildInputs = [
    cmake
    pkg-config
  ];

  buildInputs = [
    alsa-lib
    zlib
    libfpv
  ];

  cmakeFlags = [
    "-DLIBFPV_PREFIX=${libfpv}"
  ];

  installPhase = ''
    runHook preInstall
    mkdir -p $out/bin
    cp beamng-drive-libfpv-host $out/bin/
    runHook postInstall
  '';

  meta = {
    description = "Native Linux host for the libfpv BeamNG.drive mod";
    license = lib.licenses.gpl3Plus;
    platforms = [ "x86_64-linux" ];
  };
}
