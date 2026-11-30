
# --------------------------------------------------------------------------
# 4. FreeType for the PS4 target
# --------------------------------------------------------------------------
# The SDK ships old FreeType headers. Build a recent static version
# for the PS4 target.
#
# IMPORTANT:
# The OpenOrbis toolchain injects PS4 libraries into executable link tests.
# During CMake compiler detection, some target libraries may not exist yet.
# STATIC_LIBRARY avoids linking an executable during try_compile.

if [[ $FORCE -eq 1 || ! -f "$DEPS_PS4/lib/libfreetype.a" ]]; then

  echo "[build] Building FreeType for PS4 -> $DEPS_PS4"

  # Check that the FreeType version is defined.
  if [[ -z "${FREETYPE_VERSION:-}" ]]; then
    echo "[error] FREETYPE_VERSION is empty or not defined."
    echo "[error] Check the FreeType version declaration earlier in this script."
    exit 1
  fi

  work="/tmp/freetype-ps4-build"

  rm -rf "$work"
  mkdir -p "$work"

  # Download FreeType sources.
  curl -L --fail --retry 3 \
    -o "$work/freetype.tar.xz" \
    "https://mirrors.kodi.tv/build-deps/sources/freetype-${FREETYPE_VERSION}.tar.xz" \
    || {
      echo "[error] Cannot download FreeType $FREETYPE_VERSION."
      exit 1
    }

  # Extract sources.
  tar xf "$work/freetype.tar.xz" -C "$work" \
    || {
      echo "[error] Cannot extract FreeType sources."
      exit 1
    }

  # Verify extracted source directory.
  if [[ ! -f "$work/freetype-${FREETYPE_VERSION}/CMakeLists.txt" ]]; then
    echo "[error] FreeType source directory is missing or invalid."
    echo "[error] Expected: $work/freetype-${FREETYPE_VERSION}"
    exit 1
  fi

  # Configure FreeType for the PS4 target.
  cmake \
    -S "$work/freetype-${FREETYPE_VERSION}" \
    -B "$work/build" \
    -DCMAKE_TOOLCHAIN_FILE="$REPO_ROOT/cmake/ps4sdk-direct.cmake" \
    -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$DEPS_PS4" \
    -DCMAKE_SYSTEM_NAME=Orbis \
    -DCMAKE_SYSTEM_PROCESSOR=x86_64 \
    -DBUILD_SHARED_LIBS=OFF \
    -DFT_DISABLE_ZLIB=ON \
    -DFT_DISABLE_BZIP2=ON \
    -DFT_DISABLE_PNG=ON \
    -DFT_DISABLE_HARFBUZZ=ON \
    -DFT_DISABLE_BROTLI=ON \
    >"$work/freetype.log" 2>&1 \
    || {
      echo "[error] FreeType configuration failed."
      tail -80 "$work/freetype.log"
      exit 1
    }

  # Compile FreeType.
  cmake --build "$work/build" -j"$(nproc)" \
    >>"$work/freetype.log" 2>&1 \
    || {
      echo "[error] FreeType compilation failed."
      tail -80 "$work/freetype.log"
      exit 1
    }

  # Install FreeType.
  cmake --install "$work/build" \
    >>"$work/freetype.log" 2>&1 \
    || {
      echo "[error] FreeType installation failed."
      tail -80 "$work/freetype.log"
      exit 1
    }

  # Verify installation.
  if [[ ! -f "$DEPS_PS4/lib/libfreetype.a" ]]; then
    echo "[error] FreeType installation completed but libfreetype.a is missing."
    exit 1
  fi

  echo "[success] FreeType successfully built and installed."

else

  echo "[info] FreeType already present: $DEPS_PS4/lib/libfreetype.a"

fi

# Remove old SDK FreeType headers to prevent them from overriding
# the newly installed FreeType headers.
rm -rf "$STAGE_SDK/freetype" "$STAGE_SDK/ft2build.h"
