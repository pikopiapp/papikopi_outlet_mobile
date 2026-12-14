/// Helpers for the Edit Order dialog.
///
/// Sales are stored as a `sales` row plus one `sale_items` row per line. The
/// dialog aggregates those rows by product name, so removing an aggregated row
/// must delete every underlying `sale_items.id` belonging to it.
library;

/// Collect the stored sale_item ids that belong to rows the barista removed in
/// the Edit Order dialog.
///
/// [removedOriginalNames] are the aggregated row keys (the product name each
/// row had when the dialog opened). [itemIdsByProduct] maps those keys to the
/// stored `sale_items.id` values. Unknown keys are ignored, empty ids are
/// skipped and duplicates are dropped so each id is deleted at most once.
List<String> saleItemIdsForRemovedRows({
  required Iterable<String> removedOriginalNames,
  required Map<String, List<String>> itemIdsByProduct,
}) {
  final ids = <String>{};
  for (final name in removedOriginalNames) {
    final rowIds = itemIdsByProduct[name];
    if (rowIds == null) continue;
    for (final id in rowIds) {
      if (id.isEmpty) continue;
      ids.add(id);
    }
  }
  return ids.toList();
}
