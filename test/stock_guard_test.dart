import 'package:flutter_test/flutter_test.dart';
import 'package:papikopi/utils/stock_guard.dart';

void main() {
  group('remainingStockByProduct', () {
    test('allocated - sold - returned - sent + received', () {
      final remaining = remainingStockByProduct(
        allocated: {'p1': 10},
        sold: {'p1': 3},
        returned: {'p1': 1},
        transfers: {
          'p1': {'dikirim': 2, 'diterima': 5},
        },
      );

      expect(remaining['p1'], 9);
    });

    test('missing keys count as zero and the union of ids is used', () {
      final remaining = remainingStockByProduct(
        allocated: {'p1': 5},
        sold: {'p2': 2},
        returned: const {},
        transfers: const {},
      );

      expect(remaining['p1'], 5);
      expect(remaining['p2'], -2);
    });

    test('is not clamped: already-oversold products stay negative', () {
      final remaining = remainingStockByProduct(
        allocated: {'p1': 2},
        sold: {'p1': 5},
        returned: const {},
        transfers: const {},
      );

      expect(remaining['p1'], -3);
    });

    test('transfer maps without both keys default to zero', () {
      final remaining = remainingStockByProduct(
        allocated: {'p1': 4},
        sold: const {},
        returned: const {},
        transfers: {
          'p1': {'dikirim': 0},
        },
      );

      expect(remaining['p1'], 4);
    });
  });

  group('quantitiesInSale', () {
    test('aggregates repeated product ids and skips empty ids', () {
      final totals = quantitiesInSale([
        (productId: 'p1', qty: 2),
        (productId: 'p1', qty: 3),
        (productId: 'p2', qty: 1),
        (productId: '', qty: 7),
      ]);

      expect(totals, {'p1': 5, 'p2': 1});
    });
  });

  group('findStockOverages', () {
    test('equal to what remains passes', () {
      final overages = findStockOverages(
        requestedByProduct: {'p1': 4},
        remainingByProduct: {'p1': 4},
      );

      expect(overages, isEmpty);
    });

    test('one unit over is flagged', () {
      final overages = findStockOverages(
        requestedByProduct: {'p1': 5},
        remainingByProduct: {'p1': 4},
      );

      expect(overages, hasLength(1));
      expect(overages.single.productId, 'p1');
      expect(overages.single.requested, 5);
      expect(overages.single.allowed, 4);
    });

    test('quantity already in the sale is credited back', () {
      // The sale already holds 3 pcs, which are counted as sold in remaining.
      final overages = findStockOverages(
        requestedByProduct: {'p1': 3},
        remainingByProduct: {'p1': 0},
        currentInSale: {'p1': 3},
      );

      expect(overages, isEmpty);
    });

    test('credit does not hide a real overage', () {
      final overages = findStockOverages(
        requestedByProduct: {'p1': 6},
        remainingByProduct: {'p1': 0},
        currentInSale: {'p1': 3},
      );

      expect(overages, hasLength(1));
      expect(overages.single.allowed, 3);
    });

    test('product missing from remaining is treated as zero stock', () {
      final overages = findStockOverages(
        requestedByProduct: {'p9': 1},
        remainingByProduct: const {},
      );

      expect(overages, hasLength(1));
      expect(overages.single.allowed, 0);
    });

    test('zero or negative requests are ignored', () {
      final overages = findStockOverages(
        requestedByProduct: {'p1': 0, 'p2': -2},
        remainingByProduct: const {},
      );

      expect(overages, isEmpty);
    });

    test('negative remaining is respected, not clamped', () {
      final overages = findStockOverages(
        requestedByProduct: {'p1': 1},
        remainingByProduct: {'p1': -2},
        currentInSale: {'p1': 1},
      );

      expect(overages, hasLength(1));
      expect(overages.single.allowed, -1);
    });
  });
}
