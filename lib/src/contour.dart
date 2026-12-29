import 'dart:math' as math;
import 'dart:typed_data';

/// A control point of a contour, in normalized 0..1 coordinates.
final class ContourPoint {
  /// Position along the effect's falloff.
  final double x;

  /// Coverage the contour gives that position.
  final double y;

  /// Whether the curve turns sharply at this point instead of passing through smoothly.
  final bool corner;

  /// Creates a contour point.
  const ContourPoint(this.x, this.y, {this.corner = false});

  @override
  bool operator ==(Object other) => other is ContourPoint && other.x == x && other.y == y && other.corner == corner;

  @override
  int get hashCode => Object.hash(x, y, corner);

  @override
  String toString() => 'ContourPoint($x, $y, $corner)';
}

/// The curve that reshapes an effect's falloff, as Photoshop's contour editor defines it.
///
/// Unlike a tone curve, a contour may rise and fall again, as a ring does.
/// Smooth points are joined by a natural cubic spline; a corner point ends one
/// spline and starts the next, which keeps a cone's peak sharp.
final class ContourCurve {
  /// The neutral curve, which leaves coverage unchanged.
  static const ContourCurve linear = ContourCurve._([ContourPoint(0, 0), ContourPoint(1, 1)]);

  /// Number of entries in the lookup table a contour compiles to.
  static const int lookupSize = 256;

  /// Preferred editor gap; smaller imported gaps remain editable without widening them.
  static const double minimumSpacing = 1 / 255;

  /// Largest normalized point count, including synthesized endpoints.
  static const int maximumPointCount = 256;

  /// Compiled spline derivatives, owned weakly by each immutable curve.
  static final Expando<Float64List> _derivatives = Expando();

  /// Read-only samples reused without retaining discarded editor revisions.
  static final Expando<Float32List> _tables = Expando();

  /// Control points sorted by x, always including both endpoints.
  final List<ContourPoint> points;

  /// Builds a curve from arbitrary points.
  ///
  /// Points are clamped to the unit square and sorted by x. A later point at
  /// the same x replaces an earlier one, and missing endpoints are added at the
  /// height of the nearest point.
  /// Throws [FormatException] if finite points and both endpoints cannot fit
  /// within [maximumPointCount].
  factory ContourCurve(Iterable<ContourPoint> points) {
    final List<ContourPoint> source = points.take(maximumPointCount + 1).toList();
    if (source.length > maximumPointCount || source.any((point) => !point.x.isFinite || !point.y.isFinite)) {
      throw const FormatException('A contour needs at most 256 finite control points.');
    }
    final List<ContourPoint> sorted = [
      for (final ContourPoint point in source)
        ContourPoint(point.x.clamp(0.0, 1.0), point.y.clamp(0.0, 1.0), corner: point.corner),
    ]..sort((first, second) => first.x.compareTo(second.x));
    final List<ContourPoint> cleaned = [];
    for (final ContourPoint point in sorted) {
      if (cleaned.isNotEmpty && (point.x - cleaned.last.x).abs() < 1e-6) {
        cleaned[cleaned.length - 1] = point;
      } else {
        cleaned.add(point);
      }
    }
    if (cleaned.isEmpty) {
      return linear;
    }
    if (cleaned.first.x > 0) {
      cleaned.insert(0, ContourPoint(0, cleaned.first.y, corner: cleaned.first.corner));
    }
    if (cleaned.last.x < 1) {
      cleaned.add(ContourPoint(1, cleaned.last.y, corner: cleaned.last.corner));
    }
    if (cleaned.length > maximumPointCount) {
      throw const FormatException('A contour must fit 256 points including its endpoints.');
    }
    return ContourCurve._(List.unmodifiable(cleaned));
  }

  /// Creates a curve from already normalized [points].
  const ContourCurve._(this.points);

  /// Whether this curve maps every input to itself.
  bool get isLinear => points.every((point) => (point.x - point.y).abs() < 1e-6);

  /// Evaluates the curve at [x], clamped to 0..1.
  double evaluate(double x) {
    final double input = x.clamp(0.0, 1.0);
    int lower = 0;
    int upper = points.length - 1;
    while (upper - lower > 1) {
      final int middle = (lower + upper) ~/ 2;
      if (points[middle].x < input) {
        lower = middle;
      } else {
        upper = middle;
      }
    }
    final ContourPoint start = points[lower];
    final ContourPoint end = points[upper];
    final double width = end.x - start.x;
    final double t = (input - start.x) / width;
    final double a = 1 - t;
    final Float64List second = _derivatives[this] ??= _compileDerivatives();
    return (a * start.y +
            t * end.y +
            ((a * a * a - a) * second[lower] + (t * t * t - t) * second[upper]) * width * width / 6)
        .clamp(0.0, 1.0);
  }

  /// Returns a copy with [point] added, replacing any point at the same x.
  ContourCurve withPoint(ContourPoint point) {
    if (points.length >= maximumPointCount &&
        !points.any((existing) => (existing.x - point.x.clamp(0.0, 1.0)).abs() < 1e-6)) {
      return this;
    }
    return ContourCurve([...points.where((existing) => (existing.x - point.x.clamp(0.0, 1.0)).abs() >= 1e-6), point]);
  }

  /// Returns a copy where the point at [index] moves to [x] and [y].
  ///
  /// Endpoints keep their x, and an interior point stays strictly between
  /// its neighbours so the points never swap order.
  ContourCurve withMovedPoint(int index, {required double x, required double y}) {
    final ContourPoint current = points[index];
    // Imported curves can be denser than the editor grid. Preserve their
    // existing gaps rather than inverting clamp bounds or moving a vertical edit.
    final double clampedX;
    if (index == 0 || index == points.length - 1) {
      clampedX = current.x;
    } else {
      final double previous = points[index - 1].x;
      final double next = points[index + 1].x;
      final double gap = math.max(1e-6, math.min(minimumSpacing, (next - previous) / 3));
      clampedX = x.clamp(math.min(current.x, previous + gap), math.max(current.x, next - gap));
    }
    return ContourCurve._(
      List.unmodifiable([
        for (int position = 0; position < points.length; position++)
          if (position == index)
            ContourPoint(clampedX, y.clamp(0.0, 1.0), corner: current.corner)
          else
            points[position],
      ]),
    );
  }

  /// Returns a copy without the interior point at [index]; endpoints are kept.
  ContourCurve withoutPointAt(int index) =>
      index <= 0 || index >= points.length - 1 ? this : ContourCurve._(List.unmodifiable([...points]..removeAt(index)));

  /// Returns a copy where the point at [index] is a corner when [corner] is true.
  ContourCurve withCorner(int index, {required bool corner}) => ContourCurve._(
    List.unmodifiable([
      for (int position = 0; position < points.length; position++)
        if (position == index)
          ContourPoint(points[position].x, points[position].y, corner: corner)
        else
          points[position],
    ]),
  );

  /// Samples the curve at [lookupSize] evenly spaced inputs.
  Float32List toLookupTable() => _tables[this] ??= Float32List.fromList([
    for (int index = 0; index < lookupSize; index++) evaluate(index / (lookupSize - 1)),
  ]).asUnmodifiableView();

  /// Serializes this curve as its control points.
  List<Object?> toJson() => [
    for (final ContourPoint point in points) [point.x, point.y, if (point.corner) 1],
  ];

  /// Restores a curve written by [toJson], or returns `null` for malformed input.
  static ContourCurve? fromJson(Object? json) {
    if (json is! List<Object?> || json.length < 2 || json.length > maximumPointCount) {
      return null;
    }
    final List<ContourPoint> points = [];
    for (final Object? entry in json) {
      if (entry is! List<Object?> || entry.length < 2 || entry.length > 3) {
        return null;
      }
      final Object? x = entry[0];
      final Object? y = entry[1];
      if (x is! num || y is! num || !x.isFinite || !y.isFinite) {
        return null;
      }
      points.add(ContourPoint(x.toDouble(), y.toDouble(), corner: entry.length == 3 && entry[2] == 1));
    }
    try {
      return ContourCurve(points);
    } on FormatException {
      return null;
    }
  }

  /// Solves each smooth run once; corners are natural endpoints on both sides.
  Float64List _compileDerivatives() {
    final Float64List result = Float64List(points.length);
    int start = 0;
    for (int end = 1; end < points.length; end++) {
      if (points[end].corner || end == points.length - 1) {
        result.setRange(start, end + 1, _secondDerivatives(points.sublist(start, end + 1)));
        start = end;
      }
    }
    return result;
  }

  /// Solves the second derivatives of a natural cubic spline through [run].
  static List<double> _secondDerivatives(List<ContourPoint> run) {
    final int count = run.length;
    final List<double> second = List.filled(count, 0);
    final List<double> scratch = List.filled(count, 0);
    for (int index = 1; index < count - 1; index++) {
      final double sigma = (run[index].x - run[index - 1].x) / (run[index + 1].x - run[index - 1].x);
      final double pivot = sigma * second[index - 1] + 2;
      second[index] = (sigma - 1) / pivot;
      final double slope =
          (run[index + 1].y - run[index].y) / (run[index + 1].x - run[index].x) -
          (run[index].y - run[index - 1].y) / (run[index].x - run[index - 1].x);
      scratch[index] = (6 * slope / (run[index + 1].x - run[index - 1].x) - sigma * scratch[index - 1]) / pivot;
    }
    for (int index = count - 2; index >= 0; index--) {
      second[index] = second[index] * second[index + 1] + scratch[index];
    }
    return second;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! ContourCurve || other.points.length != points.length) return false;
    for (int index = 0; index < points.length; index++) {
      if (other.points[index] != points[index]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(points);

  @override
  String toString() => 'ContourCurve($points)';
}
