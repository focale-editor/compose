import 'dart:typed_data';

import 'package:compose/src/fills.dart';

/// Dense piecewise-linear table of a gradient curve for integer targets.
///
/// Evaluating an authored curve at every pixel is exact but slow. A cell of
/// this table is interpolated only when its quarter, middle and three-quarter
/// samples stay within [tolerance] on every component. Sampling both halves
/// catches cubic inflections whose midpoint error cancels. Cells
/// holding one of the curve's breakpoints, such as a stop or a midpoint, and
/// cells failing that check, such as across a hard edge, evaluate the curve
/// itself. A feature narrower than a cell therefore never falls between
/// samples.
///
/// [sample] is a [RampSampler]. Pass it to a gradient that covers more pixels
/// than four times [cellCount], and reuse the table for every tile.
final class GradientCurveTable {
  /// Number of cells spanning positions 0 through 1.
  static const int cellCount = 4096;

  /// Maximum validation-sample error for integer targets: 1/8 of a 16-bit step.
  static const double integerTolerance = 1 / 65535 / 8;

  /// Components written by [sample].
  final int width;

  /// The exact curve, for cells that cannot be interpolated.
  final RampSampler _curve;

  /// Curve values at the cell boundaries, [width] per boundary.
  final Float64List _values;

  /// Whether each cell evaluates [_curve] instead of interpolating.
  final Uint8List _exact;

  /// Tabulates [curve] for [width] components, checking three interior samples.
  ///
  /// Callers must supply every breakpoint rather than hide features between
  /// samples. Regression tests check authored curves against twice [tolerance].
  ///
  /// [breakpoints] are the positions where the curve's pieces meet.
  factory GradientCurveTable(
    int width,
    RampSampler curve, {
    double tolerance = integerTolerance,
    Iterable<double> breakpoints = const [],
  }) {
    final Float64List values = Float64List((cellCount + 1) * width);
    final Float64List boundary = Float64List(width);
    for (int index = 0; index <= cellCount; index++) {
      curve(index / cellCount, boundary);
      values.setAll(index * width, boundary);
    }
    final Uint8List exact = Uint8List(cellCount);
    for (final double breakpoint in breakpoints) {
      // A breakpoint on a boundary belongs to both cells beside it.
      final double scaled = breakpoint.clamp(0.0, 1.0) * cellCount;
      exact[(scaled.ceil() - 1).clamp(0, cellCount - 1)] = 1;
      exact[scaled.floor().clamp(0, cellCount - 1)] = 1;
    }
    final Float64List sample = Float64List(width);
    for (int cell = 0; cell < cellCount; cell++) {
      if (exact[cell] == 1) {
        continue;
      }
      for (final double fraction in const [0.25, 0.5, 0.75]) {
        curve((cell + fraction) / cellCount, sample);
        for (int component = 0; component < width; component++) {
          final double from = values[cell * width + component];
          final double interpolated = from + (values[(cell + 1) * width + component] - from) * fraction;
          if (!((sample[component] - interpolated).abs() <= tolerance)) {
            exact[cell] = 1;
            break;
          }
        }
        if (exact[cell] == 1) {
          break;
        }
      }
    }
    return GradientCurveTable._(width, curve, values, exact);
  }

  /// Wraps already tabulated values.
  const GradientCurveTable._(this.width, this._curve, this._values, this._exact);

  /// Writes the curve at [position], clamped to 0 through 1, into [output].
  void sample(double position, Float64List output) {
    final double clamped = position <= 0 ? 0 : (position >= 1 ? 1 : position);
    final double scaled = clamped * cellCount;
    final int cell = scaled >= cellCount ? cellCount - 1 : scaled.floor();
    if (_exact[cell] == 1) {
      _curve(clamped, output);
      return;
    }
    final double fraction = scaled - cell;
    final int first = cell * width;
    for (int component = 0; component < width; component++) {
      final double from = _values[first + component];
      output[component] = from + (_values[first + width + component] - from) * fraction;
    }
  }
}
