#!/bin/bash
# Builds a small, self-contained ffmpeg + ffprobe (arm64) for bundling inside Stickmate.app.
# Only the formats Stickmate uses; MP3 encoding via LAME, linked statically. Output: build-deps/out/bin
set -euo pipefail
cd "$(dirname "$0")/.."
B="$PWD/build-deps"; V=8.0.1
mkdir -p "$B/src" "$B/lame-static"
[ -d "$B/src/FFmpeg-n$V" ] || { curl -sSL --fail -o "$B/src/ffmpeg.tgz" "https://codeload.github.com/FFmpeg/FFmpeg/tar.gz/refs/tags/n$V"; tar xzf "$B/src/ffmpeg.tgz" -C "$B/src"; }
rm -f "$B/lame-static/libmp3lame.a"; cp /opt/homebrew/opt/lame/lib/libmp3lame.a "$B/lame-static/"     # brew install lame
cd "$B/src/FFmpeg-n$V"
./configure --prefix="$B/out" --arch=arm64 --cc=clang \
  --disable-everything --disable-autodetect --disable-doc --disable-network --disable-shared --enable-static --disable-ffplay \
  --enable-gpl --enable-libmp3lame --extra-cflags="-I/opt/homebrew/opt/lame/include -mmacosx-version-min=14.0" --extra-ldflags="-L$B/lame-static -mmacosx-version-min=14.0" \
  --enable-protocol=file,pipe \
  --enable-demuxer=mov,mp3,aac,flac,wav,aiff,ogg,matroska,image2,mjpeg,png_pipe,jpeg_pipe,webp_pipe,hls \
  --enable-muxer=mp3,ipod,mp4,mov,adts,aiff,wav,flac,image2,mjpeg,matroska,webm,ogg,opus,null,pcm_f32le,pcm_s16le \
  --enable-decoder=mp3,mp3float,aac,aac_fixed,alac,flac,pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,pcm_s32le,pcm_s32be,pcm_f32le,pcm_f32be,pcm_u8,opus,vorbis,mjpeg,png,webp,bmp,h264 \
  --enable-encoder=libmp3lame,pcm_s16be,pcm_s24be,pcm_s16le,pcm_f32le,mjpeg,png,aac \
  --enable-parser=mpegaudio,aac,flac,opus,vorbis,mjpeg,png,h264 \
  --enable-bsf=aac_adtstoasc \
  --enable-filter=scale,crop,aresample,format,aformat,anull,null,volume \
  --enable-swscale --enable-swresample
make -j"$(sysctl -n hw.ncpu)" && make install
otool -L "$B/out/bin/ffmpeg"
