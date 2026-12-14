{
  lib,
  stdenv,
  fetchFromGitHub,
  cmake,
  ninja,
  pkg-config,
  git,
  udev,
  zlib,
}:

let
  rev = "7cb4d68e392096cd84a5018b3f48f653f7529a1d";

  # The submodules are pinned in the libfpv tree; fetch them individually and
  # flatten them like cmake/SimITLCore.cmake expects. SimITL's own .gitmodules
  # point at SSH URLs and are not used by libfpv's build.
  submodule =
    owner: repo: rev: hash:
    fetchFromGitHub {
      inherit owner repo rev hash;
    };
in
stdenv.mkDerivation (finalAttrs: {
  pname = "libfpv";
  version = "1.5.1";

  src = fetchFromGitHub {
    owner = "hammerill";
    repo = "libfpv";
    inherit rev;
    hash = "sha256-wed/nqqCd5xp/lPNiWwQt0AkG2okQK/u6nNE5fXC2YU=";
  };

  sdlSrc = submodule "libsdl-org" "SDL" "829a65d769d935c4852f8159e964312c0957260a"
    "sha256-3dP4FJ5OvZI6UPykJpE3hTH6kdW+Nn7gUSf3yiPCobo=";
  simitlSrc = submodule "AJ92" "SimITL" "c881d55080ca852c8f0b5b219182b87c116526ed"
    "sha256-ycc9vVVWYq01KHhI3nJDWSxIFZBZwZonHLqydRS0rZ8=";
  betaflightSrc = submodule "AJ92" "betaflight" "7bd98d801061575fa24cdb1fb1e468a0294eceda"
    "sha256-DhEuZoX2fXiLxrPb9wTpZ22UK13R1g4ydsO4BzoogK4=";
  fmtSrc = submodule "fmtlib" "fmt" "98699719f85445e0ab4a962c0b1a2a0218289814"
    "sha256-2sCxIS5rOhoqNrG3qXtOOlBrDtn6WdCYm+z21dcosyU=";
  imguiSrc = submodule "ocornut" "imgui" "01380c579715e62fb9a8d6ec0502c4ea83bfde6e"
    "sha256-TPEiZw9hlR8+9RZ37YNrX8dKKsu63n7JNhPkv4Yvp7o=";
  lwsSrc = submodule "warmcat" "libwebsockets" "f69835e09c2c2baeb90264066a015330ec2f72b9"
    "sha256-DX7OYu6vXjyahV0NTLdmv7ZzkvngvaXjsXtSKiKbEvc=";

  nativeBuildInputs = [
    cmake
    ninja
    pkg-config
    git
  ];

  buildInputs = [
    udev
    zlib
  ];

  # Fetchgit/fetchFromGitHub drop the git databases, so the CMake patch helper
  # cannot tell a clean tree from a dirty one. Apply the series here and remove
  # its calls instead.
  postPatch = ''
    mkdir -p third_party/SDL third_party/SimITL third_party/betaflight \
      third_party/fmt third_party/imgui third_party/libwebsockets
    cp -a ${finalAttrs.sdlSrc}/. third_party/SDL/
    cp -a ${finalAttrs.simitlSrc}/. third_party/SimITL/
    cp -a ${finalAttrs.betaflightSrc}/. third_party/betaflight/
    cp -a ${finalAttrs.fmtSrc}/. third_party/fmt/
    cp -a ${finalAttrs.imguiSrc}/. third_party/imgui/
    cp -a ${finalAttrs.lwsSrc}/. third_party/libwebsockets/
    chmod -R u+w third_party/SDL third_party/SimITL third_party/betaflight \
      third_party/fmt third_party/imgui third_party/libwebsockets

    for p in patches/betaflight/*.patch; do
      ( cd third_party/betaflight && patch -p1 --batch --forward < "$OLDPWD/$p" )
    done
    for p in patches/simitl/*.patch; do
      ( cd third_party/SimITL && patch -p1 --batch --forward < "$OLDPWD/$p" )
    done

    substituteInPlace cmake/SimITLCore.cmake \
      --replace-fail \
        'libfpv_apply_patches(''${SIMITL_DIR} ''${PROJECT_SOURCE_DIR}/patches/simitl)' \
        '#' \
      --replace-fail \
        'libfpv_apply_patches(''${BF_DIR} ''${PROJECT_SOURCE_DIR}/patches/betaflight)' \
        '#'
  '';

  cmakeFlags = [
    "-DCMAKE_BUILD_TYPE=Release"
    "-DLIBFPV_SPLIT_PROCESS=ON"
    "-DLIBFPV_KAMIKAZE=ON"
    "-DLIBFPV_KAMIKAZE_PROMOTE=OFF"
    "-DLIBFPV_BUILD_TESTS=OFF"
    "-DLIBFPV_BUILD_EXAMPLES=ON"
    "-DLIBFPV_WITH_SDL=ON"
    "-DLIBFPV_WITH_OVERLAY=ON"
    # libfpv only needs SDL's joystick subsystem; do not pull in X11/Wayland.
    "-DSDL_UNIX_CONSOLE_BUILD=ON"
  ];

  doCheck = false;

  installPhase = ''
    runHook preInstall

    mkdir -p $out/lib $out/include
    cp -a libfpv.so* $out/lib/
    cp -a libfpv-server $out/lib/
    cp -a libfpv-fonts libfpv-presets $out/lib/
    cp -a ${finalAttrs.src}/include/libfpv.h $out/include/

    runHook postInstall
  '';

  meta = {
    description = "libfpv 1.5.1 split build (simulation server + client) for the BeamNG host";
    homepage = "https://github.com/hammerill/libfpv";
    license = lib.licenses.gpl3Plus;
    platforms = [ "x86_64-linux" ];
    maintainers = [ ];
  };
})
