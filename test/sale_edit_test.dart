import 'package:flutter_test/flutter_test.dart';
import 'package:papikopi/utils/sale_edit.dart';

void main() {
  group('saleItemIdsForRemovedRows', () {
    test('collects every stored id of the removed rows', () {
      final ids = saleItemIdsForRemovedRows(
        removedOriginalNames: {'Americano'},
        itemIdsByProduct: {
          'Americano': ['i1', 'i2'],
          'Latte': ['i3'],
        },
      );

      expect(ids, unorderedEquals(['i1', 'i2']));
    });

    test('collects ids across several removed rows', () {
      final ids = saleItemIdsForRemovedRows(
        removedOriginalNames: {'Americano', 'Latte'},
        itemIdsByProduct: {
          'Americano': ['i1'],
          'Latte': ['i2', 'i3'],
          'Mocha': ['i4'],
        },
      );

      expect(ids, unorderedEquals(['i1', 'i2', 'i3']));
    });

    test('ignores unknown rows, empty ids and duplicates', () {
      final ids = saleItemIdsForRemovedRows(
        removedOriginalNames: {'Americano', 'Unknown'},
        itemIdsByProduct: {
          'Americano': ['i1', '', 'i1'],
        },
      );

      expect(ids, unorderedEquals(['i1']));
    });

    test('returns empty when nothing was removed', () {
      final ids = saleItemIdsForRemovedRows(
        removedOriginalNames: const {},
        itemIdsByProduct: {
          'Americano': ['i1'],
        },
      );

      expect(ids, isEmpty);
    });
  });
}
