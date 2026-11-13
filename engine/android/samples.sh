#!/bin/bash
# Makes the small films integration_test/engine_test.dart plays on a phone or emulator: two
# seconds of moving test picture and a tone in each video codec, audio codec, subtitle format and
# container the Android engine keeps (engine/android/build.sh), 160 by 96. Run inside
# engine/android.Dockerfile with Ubuntu's own ffmpeg (which has the encoders ours leaves out):
#   samples.sh <folder>
# Not made, as no ffmpeg can write them: VC-1/WMV3 and the picture subtitles (PGS, DVB, VobSub);
# the build checks their decoders are in. The test's list of files is kept beside its code.
set -euo pipefail
out=$1
mkdir -p "$out" "$out/hls" "$out/dash"
cd "$out"

pic=(-f lavfi -i testsrc2=s=160x96:r=25:d=2)
tone=(-f lavfi -i sine=f=440:d=2:sample_rate=48000)
ff() { ffmpeg -hide_banner -loglevel error -y "$@"; }
both() { local name=$1; shift; ff "${pic[@]}" "${tone[@]}" "$@" -shortest "$name"; }
sound() { local name=$1; shift; ff "${tone[@]}" "$@" "$name"; }

# Video, each with a different sound where it's natural for the container.
both h264-aac.mp4 -c:v libx264 -pix_fmt yuv420p -c:a aac
both hevc-eac3.mkv -c:v libx265 -x265-params log-level=error -pix_fmt yuv420p -c:a eac3
both hevc10-aac.mp4 -c:v libx265 -x265-params log-level=error -pix_fmt yuv420p10le -tag:v hvc1 \
  -c:a aac
both av1-opus.webm -c:v libaom-av1 -cpu-used 8 -row-mt 1 -c:a libopus
both vp9-vorbis.webm -c:v libvpx-vp9 -deadline realtime -c:a libvorbis
both vp8-vorbis.webm -c:v libvpx -deadline realtime -c:a libvorbis
both theora-vorbis.ogv -c:v libtheora -c:a libvorbis
both mpeg2-mp2.ts -c:v mpeg2video -c:a mp2
both mpeg2-ac3.vob -f vob -c:v mpeg2video -c:a ac3
both mpeg1-mp2.mpg -f mpeg -c:v mpeg1video -c:a mp2
both xvid-mp3.avi -c:v mpeg4 -vtag XVID -c:a libmp3lame
both divx3-mp3.avi -c:v msmpeg4 -c:a libmp3lame
both wmv2-wmav2.wmv -c:v wmv2 -c:a wmav2
both wmv1-wmav1.asf -c:v wmv1 -c:a wmav1
both flv1-mp3.flv -c:v flv -c:a libmp3lame -ar 44100
ff -f lavfi -i testsrc2=s=128x96:r=25:d=2 "${tone[@]}" -shortest -c:v h263 -c:a aac h263-aac.3gp
both mjpeg-pcm.avi -c:v mjpeg -pix_fmt yuvj420p -c:a pcm_s16le
both rv20-ac3.rm -c:v rv20 -c:a ac3

# Sound in the containers films carry it in.
both h264-dts.mkv -c:v libx264 -pix_fmt yuv420p -c:a dca -strict -2
both h264-truehd.mkv -c:v libx264 -pix_fmt yuv420p -c:a truehd -strict -2
both h264-flac.mkv -c:v libx264 -pix_fmt yuv420p -c:a flac
both h264-alac.mov -c:v libx264 -pix_fmt yuv420p -c:a alac
both h264-pcm24.mov -c:v libx264 -pix_fmt yuv420p -c:a pcm_s24le

# Sound alone.
sound tone.mp3 -c:a libmp3lame
sound tone.aac -c:a aac
sound tone.m4a -c:a aac
sound tone.ac3 -c:a ac3
sound tone.eac3 -c:a eac3
sound tone.dts -c:a dca -strict -2
sound tone.flac -c:a flac
sound tone.opus -c:a libopus
sound tone.ogg -c:a libvorbis
sound tone.wma -c:a wmav2

# Streams: HLS (MPEG-TS parts) and DASH (MP4 parts), as add-ons hand them over.
both hls/index.m3u8 -c:v libx264 -pix_fmt yuv420p -g 25 -c:a aac -f hls -hls_time 1 \
  -hls_list_size 0 -hls_playlist_type vod
both dash/index.mpd -c:v libx264 -pix_fmt yuv420p -g 25 -c:a aac -f dash -seg_duration 1 \
  -use_template 1 -use_timeline 1

# Subtitles: one line, "Hello", over the whole film; in the file and as files of their own.
cat > hello.srt <<'EOF'
1
00:00:00,000 --> 00:00:05,000
Hello
EOF
cat > hello.vtt <<'EOF'
WEBVTT

00:00:00.000 --> 00:00:05.000
Hello
EOF
ff -i hello.srt hello.ass
# Cut at 2 s rather than by -shortest, which drops a subtitle that outlasts the film.
subs() {
  local name=$1 file=$2 codec=$3
  ff "${pic[@]}" "${tone[@]}" -i "$file" -map 0:v -map 1:a -map 2 -c:v libx264 -pix_fmt yuv420p \
    -c:a aac -c:s "$codec" -t 2 "$name"
}
subs srt.mkv hello.srt srt
subs ass.mkv hello.ass ass
subs movtext.mp4 hello.srt mov_text
subs webvtt.mkv hello.vtt webvtt

ffmpeg -version | head -1 > made-with.txt
ls -l
