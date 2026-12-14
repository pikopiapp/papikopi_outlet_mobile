/// Stock guards for the POS and the Edit Order dialog.
///
/// Stock is derived, never stored: for a business day
/// `remaining = allocated - sold - returned - sent + received`,
/// the same figure the POS grid shows as "Tersedia". These helpers only do the
/// arithmetic; the caller supplies maps from the live Supabase queries.
library;

/// Compute the remaining quantity per product id.
///
/// Missing keys count as zero. The result is NOT clamped: a negative value
/// means the database is already oversold for that product and the UI should
/// still know it (it is what the POS shows as 0).
Map<String, int> remainingStockByProduct({
  required Map<String, int> allocated,
  required Map<String, int> sold,
  required Map<String, int> returned,
  required Map<String, Map<String, int>> transfers,
}) {
  final productIds = <String>{
    ...allocated.keys,
    ...sold.keys,
    ...returned.keys,
    ...transfers.keys,
  };

  final remaining = <String, int>{};
  for (final productId in productIds) {
    final sent = transfers[productId]?['dikirim'] ?? 0;
    final received = transfers[productId]?['diterima'] ?? 0;
    remaining[productId] =
        (allocated[productId] ?? 0) -
        (sold[productId] ?? 0) -
        (returned[productId] ?? 0) -
        sent +
        received;
  }
  return remaining;
}

/// Quantity of each product already recorded in the sale being edited, from
/// the sale's own items (product id -> total pcs).
Map<String, int> quantitiesInSale(Iterable<({String productId, int qty})> items) {
  final totals = <String, int>{};
  for (final item in items) {
    if (item.productId.isEmpty) continue;
    totals[item.productId] = (totals[item.productId] ?? 0) + item.qty;
  }
  return totals;
}

/// One product whose requested quantity would push the day's stock below zero.
class StockOverage {
  final String productId;
  final int requested;
  final int allowed;

  const StockOverage({
    required this.productId,
    required this.requested,
    required this.allowed,
  });
}

/// Return products whose requested quantity exceeds what the day still allows.
///
/// [currentInSale] is the quantity of the same product already stored in the
/// sale being edited. Those units are already counted in [sold], so they are
/// credited back before validating — otherwise keeping an unchanged quantity
/// could look like overselling.
///
/// A product missing from [remainingByProduct] is treated as having zero stock,
/// matching what the POS grid does for products without an allocation today.
List<StockOverage> findStockOverages({
  required Map<String, int> requestedByProduct,
  required Map<String, int> remainingByProduct,
  Map<String, int> currentInSale = const {},
}) {
  final overages = <StockOverage>[];
  requestedByProduct.forEach((productId, requested) {
    if (requested <= 0) return;
    final allowed = (remainingByProduct[productId] ?? 0) +
        (currentInSale[productId] ?? 0);
    if (requested > allowed) {
      overages.add(
        StockOverage(productId: productId, requested: requested, allowed: allowed),
      );
    }
  });
  return overages;
}
