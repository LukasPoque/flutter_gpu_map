import 'package:flutter/foundation.dart';

import '../geometry/tile_builder.dart';
import '../geometry/tile_mesh.dart';

/// Builds the meshes of one tile without blocking the UI: on a background
/// isolate where the platform has them, in time slices on the web.
Future<TileMeshData> buildTileMeshInBackground(TileBuildJob job) => kIsWeb
    ? buildTileMeshSliced(job)
    : compute(
        buildTileMesh,
        job,
        debugLabel: 'flutter_gpu_map tile ${job.tile}',
      );
