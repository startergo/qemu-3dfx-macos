#!/bin/bash
# Build the Windows guest wrappers (32-bit: 3dfx, Mesa, openglide/g2xwrap) as a Linux cross build.
#
# qemu-3dfx-macos copy of qemu-3dfx-arch/.github/scripts/build_wrappers_linux.sh: the sources are
# those of the qemu-3dfx-arch submodule, and the wrappers carry this repository's commit
# (COMMIT_SHORT, as the former MSYS2 Wrappers job of build-windows.yml did): GIT= of the 3dfx
# build, the OVL stamp, SOFTGPU= of the Mesa build, commit.txt and the ISO volume name. The Mesa
# Makefile's SOFTGPU CFLAGS filter is removed to keep -march=x86-64-v2.
#
# This is the "Wrappers" job of .github/workflows/build.yaml. It replaces the MSYS2 MINGW32 job,
# which fails since MSYS2 began retiring MINGW32 (deprecated, its packages removed one by one;
# mingw-w64-i686-tools was gone on 2026-11-30), with the mingw-w64 i686 cross toolchain of
# Ubuntu. The make invocations are the ones the MSYS2 job ran
# (scripts/conf_wrapper rewrites the Makefiles for CROSS=i686-w64-mingw32-).
#
# Usage (from the repository root, submodules checked out):
#   COMMIT_SHORT=<id> .github/scripts/build_wrappers_linux.sh
# Needs: the packages of qemu-3dfx-arch/.github/scripts/wrappers-apt-packages.txt.
set -euo pipefail

: "${COMMIT_SHORT:?set COMMIT_SHORT to the commit id of this repository}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)/qemu-3dfx-arch"
cd "$ROOT"
WORK="$ROOT/wrappers/.linux-build"      # downloaded toolchains (watcom, djgpp), not part of the artifact
mkdir -p "$WORK"

echo "== toolchain"
for t in i686-w64-mingw32-gcc i686-w64-mingw32-g++ i686-w64-mingw32-dlltool i686-w64-mingw32-windres \
         i686-w64-mingw32-strip i686-w64-mingw32-objdump gendef; do
   command -v "$t" >/dev/null || { echo "missing tool: $t" >&2; exit 1; }
done
i686-w64-mingw32-gcc --version | head -1
i686-w64-mingw32-ld --version | head -1
gendef --version 2>&1 | head -1 || true

echo "== optional support (Watcom for the DOS .ovl, DJGPP for the .dxe)"
# Watcom: the same archive as the MSYS2 job (it carries every host OS; binl is the Linux one).
# DJGPP: the same release (v3.4, gcc 12.2.0) as the MSYS2 job's djgpp-mingw-gcc1220.zip, its Linux build.
WATCOM_URL=https://github.com/open-watcom/open-watcom-v2/releases/download/2025-01-03-Build/ow-snapshot.tar.xz
DJGPP_URL=https://github.com/andrewwutw/build-djgpp/releases/download/v3.4/djgpp-linux64-gcc1220.tar.bz2
if [ ! -d "$WORK/watcom/binl" ]; then
   curl -sSL -o "$WORK/ow-snapshot.tar.xz" "$WATCOM_URL"
   mkdir -p "$WORK/watcom"
   tar xf "$WORK/ow-snapshot.tar.xz" -C "$WORK/watcom" --strip-components=1
fi
if [ ! -d "$WORK/djgpp/bin" ]; then
   curl -sSL -o "$WORK/djgpp-linux64-gcc1220.tar.bz2" "$DJGPP_URL"
   mkdir -p "$WORK/djgpp"
   tar xf "$WORK/djgpp-linux64-gcc1220.tar.bz2" -C "$WORK/djgpp" --strip-components=1
   cp "$WORK"/djgpp/i586-pc-msdosdjgpp/bin/dxe* "$WORK/djgpp/bin/"
fi
ls "$WORK/watcom/binl" | grep -E '^(wcc386|wlink|wlib|wasm|wdis)$' | tr '\n' ' '; echo
ls "$WORK/djgpp/bin" | grep dxe | tr '\n' ' '; echo

echo "== environment"
export WATCOM="$WORK/watcom"
export EDPATH="$WATCOM/eddat"
export PATH="$WATCOM/binl:$PATH"
export PATH="$WORK/djgpp/bin:$PATH"
# The wrapper Makefiles (and g2xwrap of the submodule) call the MinGW tools unprefixed: gcc, g++,
# dlltool, windres, strip, objdump -- and dlltool runs `as` from PATH (the host ELF assembler
# fails with "cannot represent relocation type BFD_RELOC_RVA"). A shim directory of symlinks to the
# i686-w64-mingw32-* tools is put first; no unprefixed host `gcc` leaks into a 32-bit build.
SHIM="$WORK/shims"
rm -rf "$SHIM" && mkdir -p "$SHIM"
for t in gcc g++ dlltool windres strip objdump as; do
   ln -s "$(command -v i686-w64-mingw32-$t)" "$SHIM/$t"
done
export PATH="$SHIM:$PATH"
# g2xwrap's Makefile (wrappers/extra) refuses to build unless MSYSTEM=MINGW32; conf_wrapper
# deletes that guard from the fork's Makefiles.
export MSYSTEM=MINGW32

echo "== 3dfx wrappers"
cd "$ROOT/wrappers/3dfx" && mkdir -p build && cd build
bash ../../../scripts/conf_wrapper
# The OVL Makefile stamps `git rev-parse --short HEAD` of the submodule; use this repository's id.
sed -i "s/git rev-parse --short HEAD/echo $COMMIT_SHORT/" ../ovl/Makefile
make GIT="$COMMIT_SHORT-"
make clean

echo "== Mesa wrappers"
cd "$ROOT/wrappers/mesa" && mkdir -p build && cd build
bash ../../../scripts/conf_wrapper
# Remove the SOFTGPU CFLAGS filter to keep the -march=x86-64-v2 optimizations.
sed -i '/CFLAGS.*filter-out/d' Makefile
make all+ SOFTGPU="$COMMIT_SHORT"
make clean

echo "== Guest openglide + g2xwrap (submodule wrappers/extra)"
cd "$ROOT/wrappers/extra/openglide"
bash ./bootstrap
mkdir -p ../build && cd ../build
# --build names the host so that configure does not try to run a cross-compiled C++ program.
BUILD="$(../openglide/config.guess 2>/dev/null || echo x86_64-pc-linux-gnu)"
../openglide/configure --host=i686-w64-mingw32 --build="$BUILD" --disable-sdl
make
cd ../g2xwrap
make

echo "== Wrapper disk"
cd "$ROOT/wrappers/iso"
rm -rf wrapgl wrapfx g2xwrap
mkdir -p wrapgl/icd wrapfx g2xwrap
cp -v ../3dfx/build/*.{vxd,sys,dll,dxe,ovl,exe} ./wrapfx/
cp -v ../mesa/build/*.{dll,exe} wrapgl/
cp -v ../extra/g2xwrap/*.dll g2xwrap/
bash ../../scripts/sign_binary
# commit.txt names this repository's commit, not the submodule's.
printf 'QEMU-3dfx-arch VMAddons ISO\n=================================================\nCommit %s\n\nrefer to readme.txt for more information\n' "$COMMIT_SHORT" > commit.txt
cp ../texts/readme.txt readme.txt
cp ../../LICENSE license.txt
cp -v ../texts/readme_icd.txt ../mesa/registry/*.reg wrapgl/icd
mv wrapgl/icd/readme_icd.txt wrapgl/icd/readme.txt
mv wrapgl/qmfxgl32.dll wrapgl/icd/qmfxgl32.dll
unix2dos commit.txt license.txt readme.txt autorun.inf open.bat wrapgl/icd/readme.txt wrapgl/icd/*.reg
cd ..
rm -f wrappers.iso
xorriso -as mkisofs -JR -V "VMWRAPPER-$COMMIT_SHORT" -o wrappers.iso iso
# A wrapper must not import a toolchain runtime DLL (the guest could not load it; docs/ci.md).
# (The working directory is $ROOT/wrappers here: the globs are relative to it, the script is not.)
echo "== wrapper imports"
bash "$ROOT/.github/scripts/check_wrapper_imports.sh" iso/wrapfx/*.dll iso/wrapfx/*.exe iso/wrapfx/*.sys \
   iso/wrapgl/*.dll iso/wrapgl/*.exe iso/wrapgl/icd/*.dll iso/g2xwrap/*.dll
# The job uploads the whole ./wrappers tree: the downloaded toolchains are not part of it.
rm -rf "$WORK"
echo "Finished build at $(date)"
