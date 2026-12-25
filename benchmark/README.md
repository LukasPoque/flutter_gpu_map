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

New pictures per second, the time from one to the next that 99 % of them stay
under, and the memory of the process. The faster map is in bold where the two
differ by more than 5 % in every run.

| Scene | Count | pictures/s | flutter_map | p99 ms | flutter_map | MB | flutter_map |
| --- | --: | --: | --: | --: | --: | --: | --: |
| tiles |  | 170 | 165 | 7.5 | 7.2 | 340 | 247 |
| markers | 1 000 | 173 | 178 | 7.8 | 7.8 | 347 | 255 |
| markers | 10 000 | **106** | 55 | 21.6 | 32.6 | 397 | 339 |
| markers | 50 000 | **39** | 10 | 64.9 | 163.1 | 514 | 628 |
| circles | 1 000 | 174 | 167 | 7.7 | 7.6 | 351 | 254 |
| circles | 10 000 | 132 | 122 | 16.6 | 10.5 | 390 | 279 |
| circles | 50 000 | **57** | 30 | 45.4 | 50.4 | 566 | 365 |
| moving | 1 000 | 165 | 167 | 7.5 | 7.6 | 351 | 254 |
| moving | 10 000 | **103** | 47 | 19.3 | 35.6 | 432 | 333 |
| lines | 100 | 159 | 165 | 12.4 | 7.2 | 355 | 249 |
| lines | 1 000 | 126 | **165** | 15.6 | 7.8 | 430 | 271 |
| track | 10 000 | 165 | 165 | 7.7 | 7.6 | 350 | 249 |
| track | 100 000 | 123 | **165** | 13.5 | 7.8 | 406 | 273 |
| polygons | 1 000 | **158** | 108 | 12.6 | 18.6 | 518 | 335 |
| polygons | 10 000 | **45** | 12 | 55.2 | 145.6 | 2174 | 785 |

Windows 11, Intel Core i9-11900H, its Intel UHD graphics, 2560 × 1440 pixels
at 165 Hz (no map can be faster than that), Flutter 3.50.3, flutter_map 8.4.
The numbers of two runs differ by a few percent, those of flutter_map with
10 000 circles more: 122 and 163.

Lines and long tracks are faster in flutter_map on this chip. The graphics chip
is the limit of this map there, the UI thread needs a millisecond.

The numbers here were higher until December 2026. The app had counted frames
that show the last picture again as new ones, and the second after the camera had
stopped as well.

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

| Scene | Count | pictures/s |
| --- | --: | --: |
| markers | 100 000 | 24 |
| markers | 200 000 | 14 |
| markers, a tenth as dense (`spread` 10) | 100 000 | 128 |
| markers in clusters | 100 000 | 176 |
| moving | 50 000 | 36 |
| circles | 200 000 | 22 |
| lines | 10 000 (1 000 000 points) | 31 |
| track | 1 000 000 | 31 |
| polygons | 30 000 | 19 (5.1 GB) |
| splats | 100 000 | 78 |
| splats | 500 000 | 53 |
| splats | 1 000 000 | 36 |
| splats | 2 000 000 | 22 (1.0 GB) |

The graphics card of the same computer (`card=fast`), an NVIDIA RTX 3070 Laptop:

| Scene | Count | pictures/s |
| --- | --: | --: |
| markers | 200 000 | 167 |
| splats | 1 000 000 | 165 |
| splats | 2 000 000 | 146 |
| splats | 4 000 000 | 85 (1.0 GB) |

* The graphics chip is the limit, not the UI thread, which needs about a
  millisecond per frame.
* The map takes about 90 MB more than flutter_map, and much more with
  thousands of areas, whose triangles it keeps.
* The first frame takes about a second, while the engine links its shaders.
