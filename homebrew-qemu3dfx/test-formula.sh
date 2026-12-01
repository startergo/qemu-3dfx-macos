#!/bin/bash

# Test script for QEMU 3dfx Homebrew formula
# This script builds the formula from source and runs debugging tests
# Patch stack replicated from qemu-3dfx-arch/.github/workflows/build.yaml

set -e  # Exit on any error

echo "=== QEMU 3dfx Formula Test and Debug Script ==="
echo "Starting at: $(date)"
echo

# ── Version configuration (must match build.yaml) ──────────────────────
QEMU_VERSION="11.0.0"
QEMU_REF="v${QEMU_VERSION}"
PRIMARY_PATCH="00-qemu110x-mesa-glide.patch"

# ── Set up environment ─────────────────────────────────────────────────
export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_INSTALL_CLEANUP=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FORMULA_DIR="$SCRIPT_DIR"
FORMULA_FILE="$FORMULA_DIR/Formula/qemu-3dfx.rb"

# Install directly into Homebrew prefix so binaries are in PATH
BREW_PREFIX="$(brew --prefix)"
INSTALL_PREFIX="$BREW_PREFIX"

echo "Formula directory: $FORMULA_DIR"
echo "Formula file: $FORMULA_FILE"
echo "Install prefix: $INSTALL_PREFIX"
echo

if [ ! -f "$FORMULA_FILE" ]; then
    echo "ERROR: Formula file not found at $FORMULA_FILE"
    exit 1
fi

# ── Locate submodule repository root ───────────────────────────────────
# The qemu-3dfx-arch submodule contains the patches and scripts
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
ARCH_SUBMODULE="$REPO_ROOT/qemu-3dfx-arch"

if [ ! -d "$ARCH_SUBMODULE" ]; then
    echo "ERROR: qemu-3dfx-arch submodule not found at $ARCH_SUBMODULE"
    echo "Run: git submodule update --init --remote"
    exit 1
fi

echo "Repository root: $REPO_ROOT"
echo "qemu-3dfx-arch submodule: $ARCH_SUBMODULE"
echo

# ── Step 1: Validate Formula Syntax ────────────────────────────────────
echo "=== Step 1: Validating Formula Syntax ==="
cd "$FORMULA_DIR"
echo "Skipping brew audit (requires tap) - will validate during install"
echo

# ── Step 2: Install Dependencies ───────────────────────────────────────
echo "=== Step 2: Installing Dependencies ==="

echo "Installing Xcode command line tools..."
xcode-select --install 2>/dev/null || true

echo "Installing build tools and dependencies..."

# Install ANGLE (provides libEGL.dylib, libGLESv2.dylib for macOS via Metal)
brew tap startergo/gn
brew tap startergo/angle
brew tap startergo/libepoxy
# Homebrew's tap trust: installing startergo/angle/angle by name trusts that
# formula only, and Homebrew refuses to load its dependency startergo/gn/gn
# from an untrusted tap. Trust the three formulae this build installs.
if brew help trust >/dev/null 2>&1; then
    brew trust --formula startergo/gn/gn startergo/angle/angle startergo/libepoxy/libepoxy
fi
brew install startergo/angle/angle || true
brew link --overwrite angle 2>/dev/null || true

# Install patched libepoxy with EGL 1.5 support on macOS
brew install startergo/libepoxy/libepoxy || true
brew link --overwrite libepoxy 2>/dev/null || true
# QEMU's configure needs epoxy/egl.h, which only the patched libepoxy ships;
# stop here when Homebrew core's libepoxy (no EGL on macOS) got installed.
if [ ! -f "$(brew --prefix libepoxy)/include/epoxy/egl.h" ]; then
    echo "ERROR: $(brew --prefix libepoxy)/include/epoxy/egl.h missing: the patched startergo/libepoxy is not installed"
    exit 1
fi

brew install git wget meson ninja pkg-config gpatch \
    capstone glib gettext gnutls libgcrypt libslirp libusb jpeg-turbo \
    lz4 opus sdl2 zstd swtpm libffi ncurses pixman sdl2_image \
    spice-protocol spice-server libx11 libxext libxfixes libxrandr \
    libxinerama libxi libxcursor libxxf86vm \
    autoconf automake libtool cmake || true

# Force-link packages that QEMU configure needs via pkg-config
for pkg in glib pixman spice-server libx11 libxext libxfixes libxrandr \
    libxinerama libxi libxcursor libxxf86vm libxcb xorgproto gettext \
    capstone libslirp libusb sdl2 sdl2_image libxau libxdmcp; do
    brew link --overwrite "$pkg" 2>/dev/null || true
done

# Install mesa first and force-link (conflicts with angle EGL and xorgproto GL headers)
brew install mesa || true
brew link --overwrite mesa || true

# Install mesa-glu for GL/glu.h (needed by OpenGLide)
brew install mesa-glu || true
brew link --overwrite mesa-glu || true

echo "Dependencies installed"
echo

# ── Step 2.5: Setup Build Environment ──────────────────────────────────
echo "=== Step 2.5: Setup Build Environment ==="

export PKG_CONFIG_PATH="/opt/homebrew/lib/pkgconfig:/opt/homebrew/opt/angle/lib/pkgconfig"
echo "PKG_CONFIG_PATH: $PKG_CONFIG_PATH"

# Verify OpenGL framework
echo "Verifying OpenGL framework availability:"
if [ -d "/System/Library/Frameworks/OpenGL.framework" ]; then
    echo "  macOS OpenGL framework found"
    if echo '#include <OpenGL/OpenGL.h>
int main() { return 0; }' | clang -x c - -framework OpenGL -o /tmp/gl_test 2>/dev/null; then
        echo "  OpenGL framework linkable"
        rm -f /tmp/gl_test
    else
        echo "  WARNING: OpenGL framework found but not linkable"
    fi
else
    echo "  WARNING: macOS OpenGL framework missing"
fi

# Check epoxy
if pkg-config --exists epoxy; then
    echo "  libepoxy pkg-config available"
else
    echo "  WARNING: libepoxy pkg-config missing"
fi

echo "Build environment setup complete"
echo

# ── Step 3: Build virglrenderer (replicating build.yaml PKGBUILD) ──────
echo "=== Step 3: Building virglrenderer (replicating MINGW-packages/PKGBUILD) ==="

VIRGL_VERSION="1.3.0"
VIRGL_BUILD_DIR="/tmp/virglrenderer-build"
VIRGL_PREFIX="$INSTALL_PREFIX/opt/virglrenderer-3dfx"

echo "Virglrenderer version: $VIRGL_VERSION"
echo "Build directory: $VIRGL_BUILD_DIR"
echo "Install prefix: $VIRGL_PREFIX"

# Clean any previous build
rm -rf "$VIRGL_BUILD_DIR"
mkdir -p "$VIRGL_BUILD_DIR"
cd "$VIRGL_BUILD_DIR"

# Download virglrenderer source (matching PKGBUILD source)
echo "Downloading virglrenderer ${VIRGL_VERSION}..."
curl -L -o "virglrenderer-${VIRGL_VERSION}.tar.bz2" \
    "https://gitlab.freedesktop.org/virgl/virglrenderer/-/archive/${VIRGL_VERSION}/virglrenderer-${VIRGL_VERSION}.tar.bz2"

# Extract
echo "Extracting virglrenderer..."
tar -xjf "virglrenderer-${VIRGL_VERSION}.tar.bz2"
cd "virglrenderer-${VIRGL_VERSION}"

# Replicate PKGBUILD prepare() — apply all 8 patches from virgil3d/MINGW-packages/
echo "Applying virglrenderer patches (replicating PKGBUILD prepare())..."

VIRGL_PATCHES_DIR="$ARCH_SUBMODULE/virgil3d/MINGW-packages"

if [ ! -d "$VIRGL_PATCHES_DIR" ]; then
    echo "ERROR: Virglrenderer patches not found at $VIRGL_PATCHES_DIR"
    exit 1
fi

# macOS-specific sed fixes (adapted from PKGBUILD MSYS fixes)
# PKGBUILD: sed "s/\(error=switch\)/\1','\-Wno\-unknown\-attributes','\-Wno\-unused-parameter/" -i meson.build
echo "  Adjusting meson.build compiler flags for macOS..."
sed -i '' "s/\(error=switch\)/\1','-Wno-unknown-attributes','-Wno-unused-parameter/" meson.build

# PKGBUILD: sed "s/\(fvisibility=hidden\)/\1','\-mno\-ms\-bitfields/" -i meson.build
# (mno-ms-bitfields is MSYS-specific, skip on macOS)

# PKGBUILD: sed "s/\(strstr.*Quadro.*\ NULL\)/1\ ||\ \1/" -i src/vrend/vrend_renderer.c
echo "  Patching vrend_renderer.c for non-Quadro GPUs..."
sed -i '' "s/\(strstr.*Quadro.*\ NULL\)/1 || \1/" src/vrend/vrend_renderer.c

# Initialize git for patch application
git init
git add -A
git commit -m "virglrenderer ${VIRGL_VERSION} source" --quiet

# Apply patch 0001 — main Windows/macOS compatibility (p2 as in PKGBUILD)
echo "  Applying 0001-Virglrenderer-on-Windows-and-macOS.patch (p2)..."
patch -p2 -i "$VIRGL_PATCHES_DIR/0001-Virglrenderer-on-Windows-and-macOS.patch"

# Apply patches 0002-0008 (p1 as in PKGBUILD)
for patch_num in 0002 0003 0004 0005 0006 0007 0008; do
    patch_file="$VIRGL_PATCHES_DIR/${patch_num}-"*.patch
    patch_file=$(ls $patch_file 2>/dev/null | head -1)
    if [ -n "$patch_file" ] && [ -f "$patch_file" ]; then
        echo "  Applying $(basename "$patch_file") (p1)..."
        patch -p1 -i "$patch_file"
    else
        echo "  WARNING: Patch ${patch_num} not found in $VIRGL_PATCHES_DIR"
    fi
done

echo "Virglrenderer patches applied successfully"

# Build virglrenderer with meson (replicating PKGBUILD build())
echo "Building virglrenderer..."

# Install PyYAML if needed (PKGBUILD uses a venv)
python3 -m pip install --break-system-packages PyYAML 2>/dev/null || true

# Ensure Homebrew meson/ninja are in PATH
export PATH="$(brew --prefix)/bin:$PATH"

# ANGLE and libepoxy paths for EGL support
ANGLE_INCLUDE="$(brew --prefix)/opt/angle/include"
COMBINED_PC_PATH="$(brew --prefix)/opt/angle/lib/pkgconfig:$(brew --prefix)/opt/libepoxy/lib/pkgconfig:${PKG_CONFIG_PATH}"

mkdir -p build
cd build
"$(brew --prefix)/bin/meson" setup .. \
    --prefix="$VIRGL_PREFIX" \
    --buildtype=release \
    -Dc_args="-I${ANGLE_INCLUDE}" \
    -Dcpp_args="-I${ANGLE_INCLUDE}" \
    --pkg-config-path="$COMBINED_PC_PATH" \
    -Dtests=false \
    -Dplatforms= \
    -Dminigbm_allocation=false \
    -Dvenus=false

"$(brew --prefix)/bin/ninja" -j$(sysctl -n hw.ncpu)
"$(brew --prefix)/bin/ninja" install

# Update PKG_CONFIG_PATH to include our custom virglrenderer
export PKG_CONFIG_PATH="$VIRGL_PREFIX/lib/pkgconfig:$PKG_CONFIG_PATH"
echo "virglrenderer installed. PKG_CONFIG_PATH updated."
echo

# ── Step 4: Download and patch QEMU (replicating build.yaml) ───────────
echo "=== Step 4: Downloading and Patching QEMU (replicating build.yaml) ==="

QEMU_SRC_DIR="/tmp/qemu-${QEMU_VERSION}-3dfx"

# Clean any previous build
rm -rf "$QEMU_SRC_DIR"
mkdir -p "$QEMU_SRC_DIR"

echo "Cloning QEMU source (ref: ${QEMU_REF})..."
git clone --depth 1 --branch "$QEMU_REF" https://github.com/qemu/qemu.git "$QEMU_SRC_DIR/qemu-src"
cd "$QEMU_SRC_DIR/qemu-src"
echo "Fetched QEMU tag: $(git describe --tags)"
echo

# ── Apply patches using apply_qemu_patches.sh directly ──────────────────
echo "Applying qemu-3dfx patch stack via apply_qemu_patches.sh..."

cd "$ARCH_SUBMODULE"
PATCH_ARGS=(
    --src-dir "$QEMU_SRC_DIR/qemu-src"
    --primary-patch "$ARCH_SUBMODULE/$PRIMARY_PATCH"
)
case "$(echo "${QEMU_3DFX_EXPERIMENTAL_PATCHES}" | tr '[:upper:]' '[:lower:]')" in
    true|1|yes|on)
        PATCH_ARGS+=(--with-qemu-exp)
        echo "✅ Experimental patches ENABLED"
        ;;
    *)
        echo "ℹ️  Experimental patches DISABLED"
        ;;
esac
bash scripts/apply_qemu_patches.sh "${PATCH_ARGS[@]}"

# Re-sign with main repo commit (apply_qemu_patches.sh signs with submodule commit)
if [ -f /tmp/qemu_3dfx_commit_override ]; then
    MAIN_COMMIT=$(cat /tmp/qemu_3dfx_commit_override)
else
    MAIN_COMMIT=$(cd "$REPO_ROOT" && git rev-parse --short HEAD)
fi
echo "Re-signing with main repo commit: $MAIN_COMMIT"
cd "$QEMU_SRC_DIR/qemu-src"
bash "$ARCH_SUBMODULE/scripts/sign_commit" -git="$REPO_ROOT" "$MAIN_COMMIT"

echo "All patches applied!"

# macOS fixes after patching
cd "$QEMU_SRC_DIR/qemu-src"

# Use SDL2/OpenGL backend instead of GLX/X11 for Mesa GL passthrough
# mglcntx_sdlgl.c uses native macOS OpenGL via SDL2 (no XQuartz dependency)
# mglcntx_linux.c uses GLX/X11 which crashes on macOS without XQuartz running
sed -i '' "s/'mglcntx_linux.c'/'mglcntx_sdlgl.c'/" hw/mesa/meson.build

# Add bql_lock/bql_unlock declarations for BQL deadlock fixes
sed -i '' '/#include "qemu\/timer.h"/a\
#include "qemu/main-loop.h"
' hw/mesa/mglcntx_sdlgl.c
sed -i '' '/#include "qemu\/osdep.h"/a\
#include "qemu/main-loop.h"
' hw/mesa/mesapt_mm.c

# macOS OpenGL headers via SDL_opengl.h don't define NV_texture_rectangle constants
sed -i '' '/#include "SDL2\/SDL_opengl.h"/a\
#ifndef GL_TEXTURE_RECTANGLE_NV\
#define GL_TEXTURE_RECTANGLE_NV 0x84F5\
#endif\
#ifndef GL_TEXTURE_BINDING_RECTANGLE_NV\
#define GL_TEXTURE_BINDING_RECTANGLE_NV 0x84F6\
#endif
' hw/mesa/mglcntx_sdlgl.c

# Fix BQL deadlock: mesa_prepare_window schedules a timer on the main thread to
# create the SDL window, but the TCG thread holds the BQL in a tight polling loop
# so the timer never fires. Wait for wnd_ready with periodic BQL release.
perl -i -pe '$_.="    while (!qatomic_read(&wnd_ready)) { bql_unlock(); g_usleep(1000); bql_lock(); }\n" if /mesa_prepare_window.*cwnd_mesagl;/' hw/mesa/mglcntx_sdlgl.c

# Release BQL around SDL_GL_MakeCurrent and SDL_GL_SwapWindow to prevent
# macOS ANR during heavy context cycling (e.g., Wine Direct3D initialization).
# The FIFO yield alone is insufficient — rapid context create/destroy sequences
# with many MakeCurrent calls starve the iothread.
perl -i -pe 's/^(\s+)(SDL_GL_(?:SwapWindow\(window\)|MakeCurrent\(window, [^)]+\));)$/$1bql_unlock(); $2 bql_lock();/g unless /\\$/' hw/mesa/mglcntx_sdlgl.c

# Fix BQL starvation during GL rendering: the FIFO processing loop in processFifo()
# runs all pending GL commands in a tight while-loop holding BQL. During heavy rendering
# (e.g., 3DMark via Wine Direct3D), the iothread starves and macOS shows
# "Application Not Responding". Add a periodic BQL yield every 1024 GL commands
# with a minimal 50us sleep to guarantee iothread scheduling.
perl -i -pe 's/^(\s+)(j \+= numData;)$/$1$2\n${1}if (!(++fifo_yield_cnt & 0x3FF)) { bql_unlock(); g_usleep(50); bql_lock(); }/ unless /\\$/' hw/mesa/mesapt_mm.c
# Declare the static counter before the while loop in processFifo()
perl -i -pe '$_ = "    static int fifo_yield_cnt;\n$_" if /^\s+while \(i < fifoptr\[0\]\)/' hw/mesa/mesapt_mm.c

# ANGLE defines EGLNativeDisplayType as int on macOS, but eglGetPlatformDisplayEXT expects void*
sed -i '' 's/eglGetPlatformDisplayEXT(platform, native, NULL)/eglGetPlatformDisplayEXT(platform, (void *)(intptr_t)native, NULL)/' ui/egl-helpers.c

echo

# ── Step 5: Configure and build QEMU ───────────────────────────────────
echo "=== Step 5: Configuring and Building QEMU ==="

# macOS-specific build adjustments
# Remove -flto=auto from flags (as in build.yaml configure step)
export CFLAGS="${CFLAGS//-flto=auto/}"
export CXXFLAGS="${CXXFLAGS//-flto=auto/}"
export LDFLAGS="${LDFLAGS//-flto=auto/}"

# Ensure Homebrew lib path for X11/GL/Xxf86vm (needed when XQuartz is absent)
export LDFLAGS="$LDFLAGS -L/opt/homebrew/lib -L/opt/homebrew/opt/mesa/lib"

# Add all Homebrew pkg-config paths (covers X11 dependency chains: xau, xcb, xdmcp, etc.)
OPT_PC_PATHS=""
for pcdir in /opt/homebrew/opt/*/lib/pkgconfig; do
    [ -d "$pcdir" ] && OPT_PC_PATHS="$OPT_PC_PATHS:$pcdir"
done
export PKG_CONFIG_PATH="$VIRGL_PREFIX/lib/pkgconfig:/opt/homebrew/lib/pkgconfig${OPT_PC_PATHS}"

# Apple framework linker flags for SDL2
APPLE_FRAMEWORKS="-framework AudioToolbox -framework CoreAudio -framework CoreGraphics -framework CoreFoundation -framework AppKit -framework IOKit -framework ForceFeedback -framework GameController -framework Carbon -framework Cocoa -framework CoreHaptics -framework CoreVideo -framework Metal -framework MetalKit -framework OpenGL"
export LDFLAGS="$LDFLAGS $APPLE_FRAMEWORKS"
export LIBS="$LIBS $APPLE_FRAMEWORKS"

# Create separate build directory (matching build.yaml: working-directory: ./build)
QEMU_BUILD_DIR="$QEMU_SRC_DIR/build"
mkdir -p "$QEMU_BUILD_DIR"
cd "$QEMU_BUILD_DIR"

echo "Configuring QEMU (installing to $INSTALL_PREFIX)..."
# Adapted from build.yaml configure — macOS equivalents of Windows flags
../qemu-src/configure \
    --target-list="x86_64-softmmu,i386-softmmu,aarch64-softmmu" \
    --disable-werror \
    --disable-stack-protector \
    --disable-rust \
    --enable-virglrenderer \
    --enable-opengl \
    --enable-sdl \
    --enable-spice \
    --enable-curses \
    --enable-tpm \
    --disable-gtk \
    --disable-dbus-display \
    --disable-docs \
    --disable-cocoa \
    -Dsdl_clipboard=enabled \
    --prefix="$INSTALL_PREFIX"

echo "Compiling QEMU..."
ninja -j$(sysctl -n hw.ncpu)

echo "Installing QEMU..."
ninja install

echo "QEMU build complete!"
echo

# ── Step 5.5: Build Glide libraries from OpenGLide ─────────────────────
echo "=== Step 5.5: Building Glide Libraries (OpenGLide) ==="

GLIDE_SRC_DIR="/tmp/openglide-build"
GLIDE_INSTALL_PREFIX="$INSTALL_PREFIX"

rm -rf "$GLIDE_SRC_DIR"
mkdir -p "$GLIDE_SRC_DIR"

# OpenGLide from the qemu-xtra submodule of this checkout (qemu-3dfx-arch/wrappers/extra), the
# source the Windows host build and the guest wrappers use, so all three come from one qemu-xtra
# commit. Copied out so that bootstrap/configure do not write into the submodule.
XTRA_DIR="$REPO_ROOT/qemu-3dfx-arch/wrappers/extra"
if [ ! -f "$XTRA_DIR/openglide/configure.ac" ]; then
    echo "ERROR: $XTRA_DIR/openglide missing: run git submodule update --init --recursive" >&2
    exit 1
fi
echo "OpenGLide from the submodule: qemu-xtra $(git -C "$XTRA_DIR" rev-parse --short HEAD 2>/dev/null || echo '?')"
cp -R "$XTRA_DIR/openglide" "$GLIDE_SRC_DIR/openglide"
cd "$GLIDE_SRC_DIR/openglide"

echo "Bootstrapping OpenGLide..."
chmod +x bootstrap
./bootstrap

# The SDL2 platform (platform/sdl): OpenGLide draws into the window QEMU hands
# it (SDL_CreateWindowFrom on the NSWindow). --disable-sdl would select the
# X11/GLX platform, which opens its own X display and needs XQuartz running.
echo "Configuring OpenGLide (SDL2 platform)..."
./configure --prefix="$GLIDE_INSTALL_PREFIX"

echo "Building OpenGLide..."
make

echo "Installing Glide libraries..."
make install

echo "Verifying Glide libraries:"
ls -la "$GLIDE_INSTALL_PREFIX/lib/"*glide* 2>/dev/null || echo "  WARNING: No Glide libraries found"
for glide_lib in libglide2x.0.dylib libglide3x.0.dylib; do
    deps=$(otool -L "$GLIDE_INSTALL_PREFIX/lib/$glide_lib")
    echo "$deps"
    echo "$deps" | grep -q 'libSDL2' || { echo "ERROR: $glide_lib does not link SDL2 (X11 platform built?)"; exit 1; }
    if echo "$deps" | grep -qE 'X11|libGL\.|libGLU'; then echo "ERROR: $glide_lib links X11/GLX"; exit 1; fi
done
echo

# ── Step 6: Signing ─────────────────────────────────────────────────────
echo "=== Step 6: Signing Installed Binaries ==="

SIGN_DIR="$INSTALL_PREFIX/sign"
mkdir -p "$SIGN_DIR"

# Copy qemu.rsrc and qemu.sign into the sign directory structure
# qemu.sign expects ../bin/qemu-* and ../lib/*.dylib relative to its location
cp "$REPO_ROOT/qemu.rsrc" "$SIGN_DIR/qemu.rsrc" 2>/dev/null || echo "  Note: qemu.rsrc not found, skipping icon"
cp "$REPO_ROOT/qemu.sign" "$SIGN_DIR/qemu.sign"

# Update the commit hash in qemu.sign
MAIN_COMMIT=$(cd "$REPO_ROOT" && git rev-parse --short HEAD 2>/dev/null || echo "0000000")
sed -i '' "s/GIT_HASH=\"0000000\"/GIT_HASH=\"${MAIN_COMMIT}\"/" "$SIGN_DIR/qemu.sign"

cd "$SIGN_DIR"
chmod +x qemu.sign
echo "Running qemu.sign from $(pwd)..."
bash qemu.sign

echo "Signing complete"
echo

# ── Step 7: Verification ───────────────────────────────────────────────
echo "=== Step 7: Verification ==="

INSTALL_DIR="$INSTALL_PREFIX"
HOST_ARCH=$(uname -m)

if [ "$HOST_ARCH" = "arm64" ] || [ "$HOST_ARCH" = "aarch64" ]; then
    QEMU_TEST_BIN="$INSTALL_DIR/bin/qemu-system-x86_64"
    QEMU_NATIVE_BIN="$INSTALL_DIR/bin/qemu-system-aarch64"
else
    QEMU_TEST_BIN="$INSTALL_DIR/bin/qemu-system-x86_64"
    QEMU_NATIVE_BIN="$INSTALL_DIR/bin/qemu-system-x86_64"
fi

echo "Host architecture: $HOST_ARCH"

echo
echo "Testing x86_64 version output:"
"$QEMU_TEST_BIN" --version

echo
echo "Checking for 3dfx signature:"
if "$QEMU_TEST_BIN" --version | grep -q "qemu-3dfx"; then
    echo "  3dfx signature found in x86_64 binary"
else
    echo "  3dfx signature NOT found in x86_64 binary"
fi

echo
echo "Checking for SDL clipboard support (experimental patch):"
if strings "$QEMU_TEST_BIN" | grep -q "sdl2-clipboard"; then
    echo "  SDL clipboard support found (experimental patch applied)"
else
    echo "  SDL clipboard support NOT found"
fi

echo
echo "Checking Virgl3D device support:"
"$QEMU_TEST_BIN" -device help | grep -E "virtio-vga|virtio-gpu|3dfx" || echo "  No specialized devices found"

echo
echo "Testing display support:"
"$QEMU_TEST_BIN" -display help

echo
echo "Installed binaries:"
ls -la "$INSTALL_DIR/bin/"

echo
echo "=== Build and Test Complete ==="
echo "Finished at: $(date)"
echo
echo "Install directory: $INSTALL_PREFIX"
echo "Virglrenderer: $VIRGL_PREFIX"
echo
echo "Binaries are in PATH. Try:"
echo "  qemu-system-x86_64 --version"
echo "  qemu-system-i386 --version"
echo
echo "To uninstall:"
echo "  # Remove QEMU binaries"
echo "  rm -f $INSTALL_PREFIX/bin/qemu-system-* $INSTALL_PREFIX/bin/qemu-img $INSTALL_PREFIX/bin/qemu-io"
echo "  # Remove Glide libraries"
echo "  rm -f $INSTALL_PREFIX/lib/*glide*"
echo "  # Remove virglrenderer"
echo "  rm -rf $INSTALL_PREFIX/opt/virglrenderer-3dfx"
echo "  # Remove signing directory"
echo "  rm -rf $INSTALL_PREFIX/sign"
