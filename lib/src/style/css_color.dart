import 'dart:ui' show Color;

/// What separates the arguments of `rgb()` and `hsl()`.
final _separators = RegExp(r'[\s,/]+');

/// Parses a CSS color: `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`, `rgb()`,
/// `rgba()`, `hsl()`, `hsla()`, `transparent` or a color name. Returns null
/// for anything else.
Color? parseCssColor(String value) {
  final text = value.trim().toLowerCase();
  if (text.isEmpty) return null;
  if (text.startsWith('#')) return _hex(text.substring(1));
  final open = text.indexOf('(');
  if (open > 0 && text.endsWith(')')) {
    final name = text.substring(0, open).trim();
    final arguments = text
        .substring(open + 1, text.length - 1)
        .split(_separators)
        .where((part) => part.isNotEmpty)
        .toList();
    return switch (name) {
      'rgb' || 'rgba' => _rgb(arguments),
      'hsl' || 'hsla' => _hsl(arguments),
      _ => null,
    };
  }
  if (text == 'transparent') return const Color(0x00000000);
  final named = _named[text];
  return named == null ? null : Color(0xFF000000 | named);
}

Color? _hex(String hex) {
  final value = int.tryParse(hex, radix: 16);
  if (value == null) return null;
  switch (hex.length) {
    case 3:
      final r = (value >> 8) & 0xF, g = (value >> 4) & 0xF, b = value & 0xF;
      return Color.fromARGB(255, r * 17, g * 17, b * 17);
    case 4:
      final r = (value >> 12) & 0xF, g = (value >> 8) & 0xF;
      final b = (value >> 4) & 0xF, a = value & 0xF;
      return Color.fromARGB(a * 17, r * 17, g * 17, b * 17);
    case 6:
      return Color(0xFF000000 | value);
    case 8:
      return Color.fromARGB(
        value & 0xFF,
        (value >> 24) & 0xFF,
        (value >> 16) & 0xFF,
        (value >> 8) & 0xFF,
      );
  }
  return null;
}

/// A number, or a percentage of [whole].
double? _number(String text, double whole) {
  if (text.endsWith('%')) {
    final v = double.tryParse(text.substring(0, text.length - 1));
    return v == null ? null : v / 100 * whole;
  }
  return double.tryParse(text);
}

double _alpha(List<String> arguments) {
  if (arguments.length < 4) return 1;
  return (_number(arguments[3], 1) ?? 1).clamp(0.0, 1.0);
}

Color? _rgb(List<String> arguments) {
  if (arguments.length < 3) return null;
  final r = _number(arguments[0], 255);
  final g = _number(arguments[1], 255);
  final b = _number(arguments[2], 255);
  if (r == null || g == null || b == null) return null;
  return Color.fromARGB(
    (_alpha(arguments) * 255).round(),
    r.round().clamp(0, 255),
    g.round().clamp(0, 255),
    b.round().clamp(0, 255),
  );
}

Color? _hsl(List<String> arguments) {
  if (arguments.length < 3) return null;
  final hueText = arguments[0].replaceAll('deg', '');
  final hue = double.tryParse(hueText);
  final saturation = _number(arguments[1], 1);
  final lightness = _number(arguments[2], 1);
  if (hue == null || saturation == null || lightness == null) return null;
  final h = (hue % 360 + 360) % 360 / 360;
  // Without a percent sign the CSS numbers are still percentages.
  final s = (arguments[1].endsWith('%') ? saturation : saturation / 100).clamp(
    0.0,
    1.0,
  );
  final l = (arguments[2].endsWith('%') ? lightness : lightness / 100).clamp(
    0.0,
    1.0,
  );
  final q = l < 0.5 ? l * (1 + s) : l + s - l * s;
  final p = 2 * l - q;
  double channel(double t) {
    var x = t;
    if (x < 0) x += 1;
    if (x > 1) x -= 1;
    if (x < 1 / 6) return p + (q - p) * 6 * x;
    if (x < 1 / 2) return q;
    if (x < 2 / 3) return p + (q - p) * (2 / 3 - x) * 6;
    return p;
  }

  int byte(double v) => (v * 255).round().clamp(0, 255);
  return Color.fromARGB(
    (_alpha(arguments) * 255).round(),
    byte(channel(h + 1 / 3)),
    byte(channel(h)),
    byte(channel(h - 1 / 3)),
  );
}

/// The CSS color names, as `0xRRGGBB`.
const Map<String, int> _named = {
  'aliceblue': 0xF0F8FF,
  'antiquewhite': 0xFAEBD7,
  'aqua': 0x00FFFF,
  'aquamarine': 0x7FFFD4,
  'azure': 0xF0FFFF,
  'beige': 0xF5F5DC,
  'bisque': 0xFFE4C4,
  'black': 0x000000,
  'blanchedalmond': 0xFFEBCD,
  'blue': 0x0000FF,
  'blueviolet': 0x8A2BE2,
  'brown': 0xA52A2A,
  'burlywood': 0xDEB887,
  'cadetblue': 0x5F9EA0,
  'chartreuse': 0x7FFF00,
  'chocolate': 0xD2691E,
  'coral': 0xFF7F50,
  'cornflowerblue': 0x6495ED,
  'cornsilk': 0xFFF8DC,
  'cream': 0xFFFDD0,
  'crimson': 0xDC143C,
  'cyan': 0x00FFFF,
  'darkblue': 0x00008B,
  'darkcyan': 0x008B8B,
  'darkgoldenrod': 0xB8860B,
  'darkgray': 0xA9A9A9,
  'darkgreen': 0x006400,
  'darkgrey': 0xA9A9A9,
  'darkkhaki': 0xBDB76B,
  'darkmagenta': 0x8B008B,
  'darkolivegreen': 0x556B2F,
  'darkorange': 0xFF8C00,
  'darkorchid': 0x9932CC,
  'darkred': 0x8B0000,
  'darksalmon': 0xE9967A,
  'darkseagreen': 0x8FBC8F,
  'darkslateblue': 0x483D8B,
  'darkslategray': 0x2F4F4F,
  'darkslategrey': 0x2F4F4F,
  'darkturquoise': 0x00CED1,
  'darkviolet': 0x9400D3,
  'deeppink': 0xFF1493,
  'deepskyblue': 0x00BFFF,
  'dimgray': 0x696969,
  'dimgrey': 0x696969,
  'dodgerblue': 0x1E90FF,
  'firebrick': 0xB22222,
  'floralwhite': 0xFFFAF0,
  'forestgreen': 0x228B22,
  'fuchsia': 0xFF00FF,
  'gainsboro': 0xDCDCDC,
  'ghostwhite': 0xF8F8FF,
  'gold': 0xFFD700,
  'goldenrod': 0xDAA520,
  'gray': 0x808080,
  'green': 0x008000,
  'greenyellow': 0xADFF2F,
  'grey': 0x808080,
  'honeydew': 0xF0FFF0,
  'hotpink': 0xFF69B4,
  'indianred': 0xCD5C5C,
  'indigo': 0x4B0082,
  'ivory': 0xFFFFF0,
  'khaki': 0xF0E68C,
  'lavender': 0xE6E6FA,
  'lavenderblush': 0xFFF0F5,
  'lawngreen': 0x7CFC00,
  'lemonchiffon': 0xFFFACD,
  'lightblue': 0xADD8E6,
  'lightcoral': 0xF08080,
  'lightcyan': 0xE0FFFF,
  'lightgoldenrodyellow': 0xFAFAD2,
  'lightgray': 0xD3D3D3,
  'lightgreen': 0x90EE90,
  'lightgrey': 0xD3D3D3,
  'lightpink': 0xFFB6C1,
  'lightsalmon': 0xFFA07A,
  'lightseagreen': 0x20B2AA,
  'lightskyblue': 0x87CEFA,
  'lightslategray': 0x778899,
  'lightslategrey': 0x778899,
  'lightsteelblue': 0xB0C4DE,
  'lightyellow': 0xFFFFE0,
  'lime': 0x00FF00,
  'limegreen': 0x32CD32,
  'linen': 0xFAF0E6,
  'magenta': 0xFF00FF,
  'maroon': 0x800000,
  'mediumaquamarine': 0x66CDAA,
  'mediumblue': 0x0000CD,
  'mediumorchid': 0xBA55D3,
  'mediumpurple': 0x9370DB,
  'mediumseagreen': 0x3CB371,
  'mediumslateblue': 0x7B68EE,
  'mediumspringgreen': 0x00FA9A,
  'mediumturquoise': 0x48D1CC,
  'mediumvioletred': 0xC71585,
  'midnightblue': 0x191970,
  'mintcream': 0xF5FFFA,
  'mistyrose': 0xFFE4E1,
  'moccasin': 0xFFE4B5,
  'navajowhite': 0xFFDEAD,
  'navy': 0x000080,
  'oldlace': 0xFDF5E6,
  'olive': 0x808000,
  'olivedrab': 0x6B8E23,
  'orange': 0xFFA500,
  'orangered': 0xFF4500,
  'orchid': 0xDA70D6,
  'palegoldenrod': 0xEEE8AA,
  'palegreen': 0x98FB98,
  'paleturquoise': 0xAFEEEE,
  'palevioletred': 0xDB7093,
  'papayawhip': 0xFFEFD5,
  'peachpuff': 0xFFDAB9,
  'peru': 0xCD853F,
  'pink': 0xFFC0CB,
  'plum': 0xDDA0DD,
  'powderblue': 0xB0E0E6,
  'purple': 0x800080,
  'rebeccapurple': 0x663399,
  'red': 0xFF0000,
  'rosybrown': 0xBC8F8F,
  'royalblue': 0x4169E1,
  'saddlebrown': 0x8B4513,
  'salmon': 0xFA8072,
  'sandybrown': 0xF4A460,
  'seagreen': 0x2E8B57,
  'seashell': 0xFFF5EE,
  'sienna': 0xA0522D,
  'silver': 0xC0C0C0,
  'skyblue': 0x87CEEB,
  'slateblue': 0x6A5ACD,
  'slategray': 0x708090,
  'slategrey': 0x708090,
  'snow': 0xFFFAFA,
  'springgreen': 0x00FF7F,
  'steelblue': 0x4682B4,
  'tan': 0xD2B48C,
  'teal': 0x008080,
  'thistle': 0xD8BFD8,
  'tomato': 0xFF6347,
  'turquoise': 0x40E0D0,
  'violet': 0xEE82EE,
  'wheat': 0xF5DEB3,
  'white': 0xFFFFFF,
  'whitesmoke': 0xF5F5F5,
  'yellow': 0xFFFF00,
  'yellowgreen': 0x9ACD32,
};
