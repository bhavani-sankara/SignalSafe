# Help tour clips

The four videos in `assets/tour/` are real recordings of the app (a demo-mode
web build), with a touch pointer drawn in and zoom-ins added afterwards.
Re-record them whenever the screens they show change.

## Re-recording

Needs Node with Playwright (`npm i playwright`), Python 3 with Pillow and
numpy, and ffmpeg.

```sh
flutter build web --release --dart-define=DEMO_MODE=true --dart-define=TOUR_RECORDING=true
(cd build/web && python3 -m http.server 8080) &
cd tool/tour_clips
for s in signal drop sos community; do
  FDSF=2 node rec.js $s out           # frames + timing in out/
  python3 post.py out/$s-frames out/$s.json ../../assets/tour/$s.mp4
  ffmpeg -y -i ../../assets/tour/$s.mp4 -frames:v 1 -q:v 4 ../../assets/tour/$s.jpg
done
```

- `scenes.js` is the script for each clip: what to tap, type and zoom into.
- `rec.js` opens the app at 390×800 (rendered at 2×, `FDSF=2`), draws the
  touch pointer in the page and captures frames.
- `post.py` cuts the clip, applies the zooms and encodes a small H.264 MP4
  (540×1108, 25 fps).

Map tiles load normally. With `LOCAL_TILES=1`, `common.js` serves them from
a local tile server on port 8099 instead, for machines that can't reach the
tile host; the current clips were made that way in the cloud sandbox, so
their map background is a stand-in. Re-record on a normal connection (or
after the MapLibre map lands) for the real map.
