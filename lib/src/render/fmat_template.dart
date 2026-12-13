import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';

/// A compiled `.fmat` material of this package, from which any number of
/// independent material instances can be created without waiting.
///
/// Every tile on screen needs its own instance, because parameters such as
/// the clip rectangle differ per tile.
class FmatTemplate {
  FmatTemplate._(this._fragmentShader, this._metadata, this._vertexShaders);

  final gpu.Shader _fragmentShader;
  final Map<String, Object?> _metadata;
  final Map<String, gpu.Shader>? _vertexShaders;

  /// Loads `assets/materials/[name].fmat` from this package.
  static Future<FmatTemplate> load(String name) async {
    FmatTemplate? template;
    await loadFmatMaterial(
      'assets/materials/$name.fmat',
      package: 'flutter_gpu_map',
      factory: ({required fragmentShader, required metadata, vertexShaders}) {
        template = FmatTemplate._(fragmentShader, metadata, vertexShaders);
        return template!.create();
      },
    );
    return template!;
  }

  /// A new material instance with default parameters.
  PreprocessedMaterial create() => PreprocessedMaterial(
    fragmentShader: _fragmentShader,
    metadata: _metadata,
    vertexShaders: _vertexShaders,
  );
}
