import 'dart:typed_data';

/// A growable `Float32List`.
class FloatBuffer {
  /// Creates a buffer with room for [capacity] floats.
  FloatBuffer([int capacity = 1024]) : _data = Float32List(capacity);

  Float32List _data;
  int _length = 0;

  /// The number of floats written.
  int get length => _length;

  void _grow(int needed) {
    var capacity = _data.length * 2;
    while (capacity < needed) {
      capacity *= 2;
    }
    final next = Float32List(capacity)..setRange(0, _length, _data);
    _data = next;
  }

  /// The float at [index].
  double operator [](int index) => _data[index];

  /// Replaces the float at [index].
  void operator []=(int index, double value) => _data[index] = value;

  /// Appends two floats.
  void add2(double a, double b) {
    if (_length + 2 > _data.length) _grow(_length + 2);
    _data[_length++] = a;
    _data[_length++] = b;
  }

  /// Appends three floats.
  void add3(double a, double b, double c) {
    if (_length + 3 > _data.length) _grow(_length + 3);
    _data[_length++] = a;
    _data[_length++] = b;
    _data[_length++] = c;
  }

  /// Appends four floats.
  void add4(double a, double b, double c, double d) {
    if (_length + 4 > _data.length) _grow(_length + 4);
    _data[_length++] = a;
    _data[_length++] = b;
    _data[_length++] = c;
    _data[_length++] = d;
  }

  /// A copy of the written floats, exactly sized.
  Float32List takeBytes() =>
      Float32List.fromList(Float32List.sublistView(_data, 0, _length));
}

/// A growable `Uint32List`.
class IndexBuffer {
  /// Creates a buffer with room for [capacity] indices.
  IndexBuffer([int capacity = 1024]) : _data = Uint32List(capacity);

  Uint32List _data;
  int _length = 0;

  /// The number of indices written.
  int get length => _length;

  void _grow(int needed) {
    var capacity = _data.length * 2;
    while (capacity < needed) {
      capacity *= 2;
    }
    final next = Uint32List(capacity)..setRange(0, _length, _data);
    _data = next;
  }

  /// Appends one triangle.
  void addTriangle(int a, int b, int c) {
    if (_length + 3 > _data.length) _grow(_length + 3);
    _data[_length++] = a;
    _data[_length++] = b;
    _data[_length++] = c;
  }

  /// A copy of the written indices, exactly sized.
  Uint32List takeBytes() =>
      Uint32List.fromList(Uint32List.sublistView(_data, 0, _length));
}
