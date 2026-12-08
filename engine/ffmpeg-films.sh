#!/bin/sh
# What the Windows and Linux engines' FFmpeg reads: the same choice as Android's
# (engine/android/build.sh, plan Z2), less what only Android has (MediaCodec, android_content)
# and DASH (FFmpeg's DASH demuxer needs libxml2, which the computer engines leave out), plus
# FFmpeg's own AV1 decoder, which the Windows engine's D3D11 and DXVA2 decoding goes through.
# Hardware decoding (hwaccels) is left as each Dockerfile sets it.
#   ffmpeg-films.sh args     the configure options, on one line
#   ffmpeg-films.sh check    in FFmpeg's build folder after configure: fails if any is off
set -eu
set -f

VIDEO_DECODERS="h264 hevc av1 libdav1d vp8 vp9 mpeg1video mpeg2video mpegvideo mpeg4 msmpeg4v1
  msmpeg4v2 msmpeg4v3 h263 h263i h263p flv vc1 vc1image wmv1 wmv2 wmv3 wmv3image mjpeg mjpegb
  theora vp3 vp6 vp6a vp6f rv10 rv20 rv30 rv40 png rawvideo yuv4 wrapped_avframe"
AUDIO_DECODERS="aac aac_latm ac3 eac3 dca truehd mlp mp1 mp1float mp2 mp2float mp3 mp3float
  opus vorbis flac alac pcm_* wmav1 wmav2 wmapro wmalossless wmavoice cook ra_144 ra_288 sipr
  atrac3 nellymoser adpcm_ms adpcm_ima_wav adpcm_ima_qt adpcm_swf s302m"
SUBTITLE_DECODERS="ass ssa srt subrip text webvtt movtext pgssub dvbsub dvdsub xsub ccaption
  microdvd mpl2 jacosub pjs realtext sami stl subviewer subviewer1 vplayer"
DEMUXERS="mov matroska mpegts hls avi flv live_flv ogg wav w64 aiff caf mp3 aac ac3 eac3
  dts dtshd truehd mlp flac loas mpegps mpegvideo m4v h264 hevc av1 obu ivf asf rm
  yuv4mpegpipe spdif concat srt ass webvtt subviewer subviewer1 microdvd sami mpl2 jacosub
  realtext pjs vplayer stl lrc vobsub sup"
PARSERS="aac aac_latm ac3 av1 cook dca dvbsub dvdsub dvd_nav flac h263 h264 hevc mjpeg mlp
  mpeg4video mpegaudio mpegvideo opus png rv34 sipr vc1 vorbis vp3 vp8 vp9"
BSFS="av1_frame_split extract_extradata h264_mp4toannexb hevc_mp4toannexb mpeg4_unpack_bframes
  null vp9_superframe_split"
PROTOCOLS="async cache concat concatf crypto data fd file http httpproxy https pipe subfile tcp
  tls"
# The filters mpv and the app use (lib/player/engine.dart, prefs.dart, seek_preview.dart; mpv's
# deinterlacing; the conversions FFmpeg puts in by itself). buffer, abuffer and their sinks are
# always in.
FILTERS="aformat format noformat aresample scale anull null acopy copy ebur128 equalizer bass
  treble highpass lowpass lowshelf highshelf bandpass bandreject acompressor alimiter dynaudnorm
  loudnorm volume pan asplit split atempo adelay crop pad rotate transpose hflip vflip yadif
  bwdif setpts asetpts setsar setdar fps trim atrim hwdownload hwupload"

list() {
  printf '%s' "$*" | tr ' ' ','
}

case "${1:-}" in
  args)
    echo --disable-decoders --disable-demuxers --disable-parsers --disable-bsfs \
      --disable-protocols --disable-filters \
      --enable-decoder=$(list $VIDEO_DECODERS $AUDIO_DECODERS $SUBTITLE_DECODERS) \
      --enable-demuxer=$(list $DEMUXERS) --enable-parser=$(list $PARSERS) \
      --enable-bsf=$(list $BSFS) --enable-protocol=$(list $PROTOCOLS) \
      --enable-filter=$(list $FILTERS)
    ;;
  check)
    missing=0
    for kind in decoder demuxer parser bsf protocol filter; do
      case $kind in
        decoder) names="$VIDEO_DECODERS $AUDIO_DECODERS $SUBTITLE_DECODERS" ;;
        demuxer) names=$DEMUXERS ;; parser) names=$PARSERS ;; bsf) names=$BSFS ;;
        protocol) names=$PROTOCOLS ;; filter) names=$FILTERS ;;
      esac
      for name in $names; do
        [ "$name" = "pcm_*" ] && name=pcm_s16le
        macro=$(echo "CONFIG_${name}_${kind}" | tr '[:lower:]' '[:upper:]')
        grep -q "^#define $macro 1" config_components.h || { echo "FFmpeg: $kind $name is off"; missing=1; }
      done
    done
    grep -c '_DECODER 1$\|_DEMUXER 1$\|_PARSER 1$\|_BSF 1$\|_PROTOCOL 1$\|_FILTER 1$\|_HWACCEL 1$' \
      config_components.h
    grep '_HWACCEL 1$' config_components.h || true
    [ $missing = 0 ]
    ;;
  *) echo "ffmpeg-films.sh args|check"; exit 1 ;;
esac
