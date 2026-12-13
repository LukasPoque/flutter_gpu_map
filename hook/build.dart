import 'package:flutter_scene/build_hooks.dart';
import 'package:hooks/hooks.dart';

/// Compiles flutter_gpu_map's map materials for whatever app is being built,
/// so `flutter pub add flutter_gpu_map` is the whole setup. A shader bundle is
/// only valid for the engine that consumes it, so it is compiled here rather
/// than published.
void main(List<String> args) async {
  await build(args, (input, output) async {
    await buildMaterials(
      buildInput: input,
      buildOutput: output,
      bundleName: 'flutter_gpu_map',
      discoveryRoot: 'assets/materials/',
    );
  });
}
