import 'splat_sorter.dart';

/// Browsers have no isolates.
SplatSorter createSplatSorter() => SplatSorter.inline();
