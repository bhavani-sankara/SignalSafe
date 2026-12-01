# Offline maps

The map data is OpenStreetMap, packed by [Protomaps](https://protomaps.com) into one
**PMTiles** file for the whole planet (about 120 GB). It sits on plain file storage, not on
Supabase. Phones never download all of it:

1. Before a trip, `OfflineMaps.plan(route)` (`lib/maps/offline_maps.dart`) works out which map
   squares lie within 5 km of the route, from street level down to the whole world, and reads
   only the file's index to say how big the download is ("38 MB").
2. `OfflineMaps.download(plan, …)` fetches just those tiles with HTTP range requests and packs
   them into a small PMTiles file of its own on the phone (`lib/maps/pmtiles_writer.dart`).
3. With no signal, the map reads that file. Same format, same styling.

Hosting costs pennies: a Cloudflare R2 bucket holds the world for roughly $2 a month and
downloads from R2 are free. To set it up once (and refresh monthly):

```sh
tool/mirror_world_map.sh r2:signalsafe-maps
flutter run --dart-define=MAP_TILES_URL=https://<your R2 public domain>/world.pmtiles
```

Without `MAP_TILES_URL`, offline maps are off (`offlineMapsProvider` is null). Any map drawn
from these tiles must show `mapAttribution` ("© OpenStreetMap contributors · Protomaps").
Drawing the tiles on screen (`vector_map_tiles_pmtiles`) comes with the map screen work.

