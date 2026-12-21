import 'package:cipherbook/presentation/theme/cipherbook_glyphs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/icons/glyph.dart';

void main() {
  test('vault glyph is a padlock: arched shackle, body, keyhole detail', () {
    final shapes = VaultGlyphs.vault.shapes;

    // One body (the lock body) plus shackle linework.
    expect(shapes.whereType<GlyphBox>(), hasLength(1));
    expect(shapes.whereType<GlyphArc>(), hasLength(1));
    // Two shackle legs and one keyhole stem.
    expect(shapes.whereType<GlyphPolyline>(), hasLength(3));
    // Keyhole dot + stem are details, so they thin away in filled states
    // instead of competing with the body at small sizes.
    final details = shapes.where((shape) => shape.role == GlyphRole.detail);
    expect(details, hasLength(2));
    expect(details.whereType<GlyphCircle>(), hasLength(1));

    // The shackle arc bulges upward (through the top of its circle) so the
    // mark reads as a closed padlock, not an envelope flap.
    final arc = shapes.whereType<GlyphArc>().single;
    expect(arc.radius, greaterThan(0));
    final arcTop = arc.y - arc.radius;
    expect(arcTop, lessThan(arc.y));
    expect(arcTop, greaterThanOrEqualTo(4));
  });
}
