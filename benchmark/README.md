# map_benchmark

An app for Windows that measures flutter_gpu_map beside
[flutter_map](https://pub.dev/packages/flutter_map). Both show the same data
over the same image tiles, made in memory, while the camera moves along the
same path: around a circle, and in and out by a zoom level. Nothing is
downloaded.

## Run it

```powershell
cd benchmark
flutter build windows --profile
dart tool/run.dart                                    # all scenes, both maps
dart tool/run.dart maps=gpu scenes=markers:100000 seconds=6
```

Leave the computer alone meanwhile, on mains power: on battery the driver of
the graphics card holds the frames at 30 a second. Every scene runs in a
process of its own, warms up for three seconds and is measured after that.

| Option | |
| --- | --- |
| `maps` | `gpu` (this package), `fm` (flutter_map), or both: `gpu,fm` |
| `scenes` | `name:count` or `name:count:spread`, separated by commas. A spread of 1 puts everything in view, 10 leaves most of it outside. |
| `seconds` | How long to measure: 4 |
| `cluster` | `1`: markers in clusters (`gpu` only) |
| `exe` | Another build of the app, to compare two versions |

| Scene | Shows |
| --- | --- |
| `tiles` | The image tiles alone |
| `markers`, `circles` | That many markers with a picture, or circles |
| `moving` | Markers that all move ten times a second |
| `lines` | That many lines of 100 points each |
| `track` | One line with that many points |
| `polygons` | That many areas with an outline |
| `splats` | A hill of that many Gaussian splats in a tilted view that turns (`gpu` only) |

The app itself takes the same words (`map=gpu scene=lines n=1000`), and
`picture=file.png` for a picture of the last frame, `still=1` for a camera
that rests.

On a computer with two graphics chips Windows gives the app the one in the
processor; `card=fast` (for the app and for `tool/run.dart`) takes the
graphics card.

`dart tool/profile.dart map=gpu scene=markers n=10000` lists the functions
that take the time of the UI thread; `at=setup` looks at the first seconds,
`under=name` shows who calls a function.

## 3D Tiles

```powershell
dart tool/run3d.dart card=fast                        # all scenes
dart tool/run3d.dart scenes=time:mesh,time:points:1000000 mbit=20
```

The tiles come from a server on this computer that answers like one far
away: after 40 ms, at 50 megabits a second. It has a made-up city, 4 km wide,
as a photogrammetry (a tree of textured meshes, 3 200 triangles and a picture
of 512 pixels each), and a building site in it, 256 m wide, captured in twelve
months as meshes, point clouds and Gaussian splats.

| Scene | Measures |
| --- | --- |
| `flight` | A flight of 1.5 km over the city in 15 seconds, everything new, then once more with all of it in the cache |
| `on:mesh`, `on:points:1000000`, `on:splats:1000000` | A capture of the site on top of the city, and the camera turns around it |
| `time:mesh`, `time:points:1000000`, `time:splats:1000000` | A time slider: from month to month, each as soon as the one before is there; the same months again; then twelve months in three seconds, twice |
| `look:mesh`, ... | Nothing: for a picture |

The app counts new pictures, not frames: while the graphics chip is behind, the
engine shows the last picture once more, and such a frame is none.

A change of the month is timed in the app: how long the place was empty, when
the first of the new capture was drawn, and when all of it was, with the city
around it pressed down.

| Option | |
| --- | --- |
| `mbit`, `latency` | The line to the server: 50 megabits a second, 40 ms |
| `cache` | `0`: the map without a cache |
| `months` | How many captures: 12 |
| `timeline`, `preload`, `budget` | `timeline=0`: a `Tiles3DLayer` whose address changes instead of a `Tiles3DTimelineLayer`. How many captures that one loads ahead, and its memory in bytes: as many as fit into its default |
| `exe` | Another build of the app, to compare two versions: in turns, since the graphics card clocks itself up and down |
| `save`, `pictures` | A file for the results as JSON, a folder for a picture of the end of each scene |
| `files`, `base` | Captures of your own, on Google's Photorealistic 3D Tiles with `base=google`; see the comment of `tool/run3d.dart` |

The files of the made-up world are kept in `build/world`. A scene that needs
files that are not there yet runs again when they are made.

## Results

Frames per second, the time between two frames that 99 % of them stay under,
and the memory of the process. *Before* is this package as it was before the
work on its speed that followed version 0.2.0.

| Scene | Count | fps | flutter_map | before | p99 ms | flutter_map | MB | flutter_map |
| --- | --: | --: | --: | --: | --: | --: | --: | --: |
| tiles |  | **166** | 165 | 165 | 7.8 | 7.8 | 327 | 237 |
| markers | 1 000 | **166** | 166 | 165 | 7.6 | 7.5 | 335 | 253 |
| markers | 10 000 | **161** | 51 | 137 | 11.6 | 31.1 | 370 | 295 |
| markers | 50 000 | **95** | 9 | 78 | 31.6 | 212.2 | 512 | 501 |
| circles | 1 000 | **166** | 165 | 165 | 7.8 | 7.6 | 336 | 236 |
| circles | 10 000 | **166** | 162 | 132 | 8.0 | 8.9 | 364 | 252 |
| circles | 50 000 | **126** | 50 | 69 | 19.5 | 37.8 | 454 | 308 |
| moving | 1 000 | **166** | 165 | 165 | 7.7 | 7.5 | 337 | 260 |
| moving | 10 000 | **159** | 49 | 119 | 12.6 | 42.1 | 419 | 307 |
| lines | 100 | **167** | 170 | 166 | 7.5 | 7.8 | 345 | 240 |
| lines | 1 000 | **167** | 166 | 118 | 7.8 | 7.9 | 394 | 264 |
| track | 10 000 | **166** | 172 | 166 | 7.9 | 7.6 | 334 | 243 |
| track | 100 000 | **165** | 167 | 114 | 12.5 | 8.0 | 383 | 258 |
| polygons | 1 000 | **167** | 110 | 110 | 7.9 | 18.4 | 436 | 280 |
| polygons | 10 000 | **106** | 11 | 32 | 25.0 | 141.2 | 1284 | 675 |

Windows 11, Intel Core i9-11900H, its Intel UHD graphics, 2560 × 1440 pixels
at 165 Hz (no map can be faster than that), Flutter 3.50.3, flutter_map 8.4.
The numbers of two runs differ by a few percent.

This table and the one under *Limits* were measured before the app counted new
pictures: they count every frame, also one that shows the last picture again
because the graphics chip is behind.

### 3D Tiles

New pictures per second, and the time from one to the next that 99 % of them
stay under. *Before* is this package before the work on its speed in 3D, at
commit `ccf57ba`.

The graphics card (`card=fast`), an NVIDIA RTX 3070 Laptop:

| Scene | pictures/s | before | p99 ms | before | longest ms | before | first view s | before |
| --- | --: | --: | --: | --: | --: | --: | --: | --: |
| flight | **166** | 148 | 10 | 16 | 14 | 21 | 4.2 | 4.4 |
| flight, from the cache | **163** | 146 | 12 | 19 | 20 | 27 | | |
| on:mesh | **164** | 144 | 9 | 18 | 47 | 195 | 4.1 | 5.5 |
| on:points:1000000 | **150** | 143 | 14 | 15 | 25 | 20 | 5.9 | 6.2 |
| on:splats:1000000 | **117** | 91 | 23 | 26 | 26 | 225 | 5.0 | 7.4 |

A time slider through twelve months in three seconds, and one month after the
other. Before, the app gave a `Tiles3DLayer` another address; now it has a
`Tiles3DTimelineLayer`, which has loaded all twelve.

| Scene | pictures/s | before | p99 ms | before | incomplete % | before | a loaded month s | before |
| --- | --: | --: | --: | --: | --: | --: | --: | --: |
| time:mesh | **165** | 38 | 8 | 78 | 0 | 70 | 0.012 | 0.54 |
| time:points:1000000 | **142** | 20 | 13 | 87 | 0 | 83 | 0.013 | 0.53 |
| time:splats:1000000 | **116** | 20 | 20 | 118 | 0 | 89 | 0.013 | 0.90 |

*Incomplete* is how much of the time a part of the capture is missing. *A loaded
month* is the time until all of a month is drawn that was shown before. The
twelve captures take 329 MB (meshes), 192 MB (points) and 1020 MB (splats) on
the graphics card, and are loaded 0.3, 25 and 14 seconds after the first view at
50 megabits a second.

The Intel UHD graphics of the processor:

| Scene | pictures/s | before | p99 ms | before | first view s | before |
| --- | --: | --: | --: | --: | --: | --: |
| flight | **77** | 63 | 34 | 31 | 4.6 | 4.2 |
| flight, from the cache | **79** | 63 | 33 | 33 | | |
| on:mesh | **76** | 61 | 36 | 36 | 4.4 | 5.2 |
| on:points:1000000 | **54** | 30 | 56 | 68 | 6.1 | 6.3 |
| on:splats:1000000 | **21** | 6 | 187 | 325 | 11.3 | 11.5 |

| Scene | pictures/s | before | p99 ms | before | incomplete % | before | a loaded month s | before |
| --- | --: | --: | --: | --: | --: | --: | --: | --: |
| time:mesh | **83** | 28 | 31 | 82 | 0 | 76 | 0.013 | 0.58 |
| time:points:1000000 | **55** | 15 | 48 | 88 | 0 | 82 | 0.020 | 0.61 |
| time:splats:1000000 | **19** | 12 | 369 | 267 | 0 | 76 | 0.016 | 1.49 |

A million splats over a city are too much for this chip: it draws them, but not
smoothly, and only 6 pictures a second while twelve such captures load.

Points take less memory: on:points 953 MB instead of 1242 on the graphics card,
and the process 785 MB instead of 1053.

The numbers of two runs differ by up to 10 %, the p99 and the longest times by
up to a quarter.

Real captures on Google's Photorealistic 3D Tiles, on the graphics card, twelve
months in three seconds: the Mud Creek landslide (USGS) as meshes, points and
splats 165 pictures a second with a p99 of 9 to 12 ms, a site in Madeira (USGS)
as splats 136 with a p99 of 20 ms. Another month is there after 13 to 16 ms.

## Limits

Everything in view, same computer:

| Scene | Count | fps |
| --- | --: | --: |
| markers | 100 000 | 74 |
| markers | 200 000 | 57 |
| markers, a tenth as dense (`spread` 10) | 100 000 | 165 |
| markers in clusters | 100 000 | 168 |
| moving | 50 000 | 90 |
| circles | 200 000 | 74 |
| lines | 10 000 (1 000 000 points) | 87 |
| track | 1 000 000 | 88 |
| polygons | 30 000 | 64 (3.3 GB) |
| splats | 100 000 | 131 |
| splats | 500 000 | 97 |
| splats | 1 000 000 | 78 |
| splats | 2 000 000 | 53 (1 GB) |

Splats on the graphics card of the same computer (`card=fast`), an NVIDIA
RTX 3070 Laptop held at 780 of its 2100 MHz by its power and heat limits:

| Scene | Count | fps |
| --- | --: | --: |
| splats | 1 000 000 | 162 |
| splats | 2 000 000 | 152 |
| splats | 4 000 000 | 130 (1 GB) |

* The graphics chip is the limit, not the UI thread, which needs about a
  millisecond per frame.
* The map takes about 90 MB more than flutter_map, and much more with
  thousands of areas, whose triangles it keeps.
* The first frame takes about a second, while the engine links its shaders.
