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

A change of the month is timed in the app: how long the place was empty, when
the first of the new capture was drawn, and when all of it was, with the city
around it pressed down.

| Option | |
| --- | --- |
| `mbit`, `latency` | The line to the server: 50 megabits a second, 40 ms |
| `cache` | `0`: the map without a cache |
| `months` | How many captures: 12 |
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

### 3D Tiles

The graphics card (`card=fast`), an NVIDIA RTX 3070 Laptop:

| Scene | fps | p99 ms | longest ms | first view s | MB |
| --- | --: | --: | --: | --: | --: |
| flight | 149 | 14 | 17 | 4.7 | 1294 |
| flight, from the cache | 158 | 12 | 20 | 4.7 | 1341 |
| on:mesh | 158 | 11 | 92 | 5.2 | 883 |
| on:points:1000000 | 164 | 9 | 17 | 6.1 | 1044 |
| on:splats:1000000 | 124 | 20 | 217 | 7.5 | 988 |

| Scene | new month s | same month again s | fps | p99 ms | empty % | incomplete % |
| --- | --: | --: | --: | --: | --: | --: |
| time:mesh | 0.7 | 0.52 | 63 | 60 | 10 | 66 |
| time:points:1000000 | 2.5 | 0.51 | 35 | 47 | 13 | 83 |
| time:splats:1000000 | 1.9 | 0.86 | 37 | 89 | 5 | 90 |

*New month* and *same month again* are the times until all of a capture is
drawn, the first with 50 megabits a second, the second from the cache. The
other columns are those of twelve months in three seconds: the frames, and how
much of the time the site is empty or a part of the capture is missing.

The Intel UHD graphics of the processor:

| Scene | fps | p99 ms | longest ms | first view s | MB |
| --- | --: | --: | --: | --: | --: |
| flight | 134 | 20 | 27 | 4.4 | 2822 |
| flight, from the cache | 137 | 21 | 31 | 4.4 | 2894 |
| on:mesh | 125 | 25 | 170 | 4.8 | 1881 |
| on:points:1000000 | 65 | 50 | 55 | 6.1 | 2253 |
| on:splats:1000000 | 12 | 397 | 397 | 10.3 | 1944 |

| Scene | new month s | same month again s | fps | p99 ms | empty % | incomplete % |
| --- | --: | --: | --: | --: | --: | --: |
| time:mesh | 0.7 | 0.55 | 60 | 58 | 14 | 74 |
| time:points:1000000 | 2.5 | 0.62 | 30 | 61 | 13 | 83 |
| time:splats:1000000 | 2.6 | 1.39 | 21 | 215 | 18 | 77 |

The times and the fps of two runs differ by up to 10 %, the p99 and the longest
frames by up to a quarter.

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
