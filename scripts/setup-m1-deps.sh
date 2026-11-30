
# --------------------------------------------------------------------------
# 4. FreeType for the PS4 target
# --------------------------------------------------------------------------
# The SDK ships FreeType 2.5 headers, which are too old for the Kodi guilib.
# Build FreeType as a static library for the PS4.
#
# The cross-toolchain injects PS4 libraries into executable link tests.
# FreeType itself is static, so use STATIC_LIBRARY for CMake try_compile:
# this checks compilation without prematurely linking an executable.

if [[ $FORCE -eq 1 || ! -f "$DEPS_PS4/lib/libfreetype.a" ]]; then
  log "building FreeType $FREETYPE_VERSION for PS4 -> $DEPS_PS4"

  work=/tmp/freetype-ps4-build
  rm -rf "$work"
  mkdir -p "$work"

  curl -L --fail -o "$work/freetype.tar.xz" \
    "https://mirrors.kodi.tv/build-deps/sources/freetype-${FREETYPE_VERSION}.tar.xz" \
    || die "cannot download FreeType"

  tar xf "$work/freetype.tar.xz" -C "$work"

  cmake -S "$work/freetype-${FREETYPE_VERSION}" -B "$work/build" \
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
    -DFT_REQUIRE_ZLIB=ON \
    >"$work/freetype.log" 2>&1 \
    || {
      tail -50 "$work/freetype.log"
      die "FreeType configure failed"
    }

  cmake --build "$work/build" -j"$(nproc)" \
    >>"$work/freetype.log" 2>&1 \
    || {
      tail -50 "$work/freetype.log"
      die "FreeType build failed"
    }

  cmake --install "$work/build" \
    >>"$work/freetype.log" 2>&1 \
    || {
      tail -50 "$work/freetype.log"
      die "FreeType install failed"
    }

else
  ok "FreeType present ($DEPS_PS4/lib/libfreetype.a)"
fi

# The SDK FreeType headers are older than what Kodi needs.
rm -rf "$STAGE_SDK/freetype" "$STAGE_SDK/ft2build.h"
