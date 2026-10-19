#!/usr/bin/env bash
# Run in Ubuntu/WSL with gcc-mingw-w64-x86-64-posix, make, nasm,
# pkg-config, curl and libz-mingw-w64-dev installed.
set -euo pipefail
output="${1:?Usage: build-compact-media.sh /absolute/output/directory}"
downloads="${2:?Pass the directory containing verified source archives}"
mkdir -p "$output"
output="$(realpath "$output")"
downloads="$(realpath "$downloads")"
work="$(mktemp -d "$output/work.XXXXXXXX")"
prefix="$work/prefix"
mkdir -p "$prefix"
printf '%s\n' "$work" > "$output/build-work-directory.txt"
printf '%s  %s\n' \
  b6863adde98898f42602017462871b5f6333e65aec803fdd7a6308639c52edf3 "$downloads/ffmpeg-8.1.1.tar.xz" \
  ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e "$downloads/lame-3.100.tar.gz" |
  sha256sum --check
tar -xf "$downloads/lame-3.100.tar.gz" -C "$work"
tar -xf "$downloads/ffmpeg-8.1.1.tar.xz" -C "$work"
cd "$work/lame-3.100"
./configure --host=x86_64-w64-mingw32 --prefix="$prefix" \
  --enable-static --disable-shared --disable-frontend --disable-decoder \
  CFLAGS='-Os -ffunction-sections -fdata-sections' > "$output/lame-configure.log" 2>&1
make -j8 > "$output/lame-build.log" 2>&1
make install >> "$output/lame-build.log" 2>&1
cd "$work/ffmpeg-8.1.1"
export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig:/usr/x86_64-w64-mingw32/lib/pkgconfig"
./configure \
  --prefix="$prefix" --target-os=mingw32 --arch=x86_64 --enable-cross-compile \
  --cross-prefix=x86_64-w64-mingw32- --pkg-config=pkg-config \
  --enable-shared --disable-static --enable-small --disable-debug --disable-doc \
  --disable-autodetect --disable-ffplay --disable-avdevice --disable-devices \
  --enable-swscale --disable-hwaccels --disable-pthreads --enable-w32threads \
  --disable-encoders --enable-encoder=libmp3lame,png,mjpeg --enable-libmp3lame \
  --disable-filters --enable-filter=aresample,aformat,anull,scale,format,showinfo \
  --enable-schannel --enable-zlib \
  --extra-cflags="-I$prefix/include -Os -ffunction-sections -fdata-sections" \
  --extra-ldflags="-L$prefix/lib -static-libgcc -Wl,--gc-sections" \
  > "$output/ffmpeg-configure.log" 2>&1
cp config.h "$output/ffmpeg-config.h"
cp ffbuild/config.mak "$output/ffmpeg-config.mak"
cp ffbuild/config.log "$output/ffmpeg-config.log"
make -j8 > "$output/ffmpeg-build.log" 2>&1
make install > "$output/ffmpeg-install.log" 2>&1
mkdir -p "$output/bin" "$output/licenses"
cp "$prefix/bin/ffmpeg.exe" "$prefix/bin/ffprobe.exe" "$output/bin/"
find "$prefix/bin" -maxdepth 1 -name '*.dll' -exec cp {} "$output/bin/" \;
# Inspect all binaries: codecs also use zlib and avutil may use the
# toolchain's C11 threading runtime even when FFmpeg uses Win32 threads.
imports="$(for file in "$output/bin/"*; do x86_64-w64-mingw32-objdump -p "$file"; done)"
if [[ "$imports" == *'DLL Name: zlib1.dll'* ]]; then
  cp /usr/x86_64-w64-mingw32/lib/zlib1.dll "$output/bin/"
fi
if [[ "$imports" == *'DLL Name: libwinpthread-1.dll'* ]]; then
  cp /usr/x86_64-w64-mingw32/lib/libwinpthread-1.dll "$output/bin/"
fi
cp COPYING.LGPLv2.1 "$output/licenses/FFmpeg-LGPLv2.1.txt"
cp "$work/lame-3.100/COPYING" "$output/licenses/LAME-LGPL.txt"
cp /usr/share/doc/libz-mingw-w64/copyright "$output/licenses/zlib-copyright.txt"
cp /usr/share/doc/mingw-w64-common/copyright "$output/licenses/mingw-copyright.txt"
cp config.h "$output/licenses/FFmpeg-config.h"
printf '%s\n' 'Sources: https://ffmpeg.org/releases/ffmpeg-8.1.1.tar.xz' \
  'https://downloads.sourceforge.net/project/lame/lame/3.100/lame-3.100.tar.gz' \
  'Build script: tools/build-compact-media.sh in the accompanying project.' \
  'No changes to upstream source code. Only configure/build options were changed.' \
  > "$output/licenses/MEDIA-SOURCES.txt"
sha256sum "$output/bin/"* > "$output/tool-sha256.txt"
du -ch "$output/bin/"*
