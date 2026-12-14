import 'package:flutter_test/flutter_test.dart';
import 'package:papikopi/models/product.dart';
import 'package:papikopi/providers/cart_provider.dart';

Product _product({required String id, required int tersedia}) {
  return Product(
    id: id,
    categoryId: 'cat',
    name: 'Product $id',
    price: 10000,
    isActive: true,
    tersedia: tersedia,
    createdAt: DateTime(2026, 1, 1),
  );
}

void main() {
  group('CartProvider.addableQuantity', () {
    test('empty cart can take the whole remaining stock', () {
      final cart = CartProvider();
      final product = _product(id: 'p1', tersedia: 4);

      expect(cart.addableQuantity(product), 4);
    });

    test('subtracts what is already in the cart', () {
      final cart = CartProvider();
      final product = _product(id: 'p1', tersedia: 4);
      cart.addItem(product, quantity: 3);

      expect(cart.addableQuantity(product), 1);
    });

    test('never goes negative once the stock is used up', () {
      final cart = CartProvider();
      final product = _product(id: 'p1', tersedia: 2);
      cart.addItem(product, quantity: 2);

      expect(cart.addableQuantity(product), 0);
    });

    test('out-of-stock product can take nothing', () {
      final cart = CartProvider();
      final product = _product(id: 'p1', tersedia: 0);

      expect(cart.addableQuantity(product), 0);
    });
  });
}
