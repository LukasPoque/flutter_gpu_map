import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

void main() => runApp(const MaterialApp(home: SpikeView()));

class SpikeView extends StatefulWidget {
  const SpikeView({super.key});
  @override
  State<SpikeView> createState() => _SpikeViewState();
}

class _SpikeViewState extends State<SpikeView> {
  final Scene scene = Scene();
  bool ready = false;
  String status = 'loading';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      await Scene.initializeStaticResources();
      final material = await loadFmatMaterial(
        'assets/materials/spike.fmat',
        package: 'scene_map',
      );
      material.parameters.setFloat('grow', 0.5);
      final geometry = MeshGeometry.fromArrays(
        positions: Float32List.fromList([
          -1, 0, -1, //
          1, 0, -1, //
          1, 0, 1, //
          -1, 0, 1, //
        ]),
        normals: Float32List.fromList([0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0]),
        colors: Float32List.fromList([
          0, 0, 1, 1, //
          0, 1, 0, 1, //
          0, 1, 1, 1, //
          1, 1, 0, 1, //
        ]),
        indices: [0, 2, 1, 0, 3, 2],
      );
      geometry.setCustomAttribute(
        'extrude',
        Float32List.fromList([-1, -1, 1, -1, 1, 1, -1, 1]),
        components: 2,
      );
      scene.add(Node(mesh: Mesh(geometry, material)));
      scene.add(
        Node(
          mesh: Mesh(CuboidGeometry(vm.Vector3(0.5, 0.5, 0.5)), PhysicallyBasedMaterial()),
        )..position = vm.Vector3(0, 0.25, 0),
      );
      if (mounted) setState(() { ready = true; status = 'ready'; });
    } catch (e, st) {
      debugPrint('SPIKE ERROR: $e\n$st');
      if (mounted) setState(() => status = 'error: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          if (ready)
            SceneView(
              scene,
              camera: PerspectiveCamera(
                position: vm.Vector3(0, 6, -3),
                target: vm.Vector3(0, 0, 0),
              ),
            ),
          Positioned(left: 8, top: 8, child: Text(status)),
        ],
      ),
    );
  }
}
