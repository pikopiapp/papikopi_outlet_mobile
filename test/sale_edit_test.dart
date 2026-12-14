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

  group('editedSaleProfit', () {
    test('subtracts the stored bonus like the web edit route', () {
      // 100.000 − 30.000 HPP − 5.000 bonus.
      expect(
        editedSaleProfit(
          totalAmount: 100000,
          totalHpp: 30000,
          bonusAmount: 5000,
        ),
        65000,
      );
    });

    test('equals total minus HPP when the sale carried no bonus', () {
      expect(
        editedSaleProfit(
          totalAmount: 50000,
          totalHpp: 20000,
          bonusAmount: 0,
        ),
        30000,
      );
    });

    test('stays negative for a GRATIS edit with a stored bonus', () {
      expect(
        editedSaleProfit(
          totalAmount: 0,
          totalHpp: 12000,
          bonusAmount: 3000,
        ),
        -15000,
      );
    });
  });
}
