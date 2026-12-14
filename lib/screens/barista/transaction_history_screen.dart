import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../providers/auth_provider.dart';
import '../../providers/product_provider.dart';
import '../../services/supabase_service.dart';
import '../../theme/thema.dart';
import '../../utils/number_formatter.dart';
import '../../utils/sale_edit.dart';
import '../../utils/stock_guard.dart';
import '../../utils/timezone_formatter.dart';
import '../../models/sale.dart';
import '../../widgets/screen_skeleton.dart';

class TransactionHistoryScreen extends StatefulWidget {
  const TransactionHistoryScreen({super.key});

  @override
  State<TransactionHistoryScreen> createState() =>
      _TransactionHistoryScreenState();
}

class _TransactionHistoryScreenState extends State<TransactionHistoryScreen>
    with AutomaticKeepAliveClientMixin {
  final SupabaseService _supabase = SupabaseService();
  List<Sale> _transactions = [];
  bool _isLoading = true;
  late DateTime _selectedDate;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _selectedDate = _supabase.resolveBusinessDayDate(
      DateTime.now(),
      businessDayStartHour: 4,
    );
    _loadTransactions();
  }

  Future<void> _loadTransactions() async {
    setState(() => _isLoading = true);

    try {
      final auth = context.read<AuthProvider>();
      // Load sales for current outlet only and default to the selected date.
      final sales = await _supabase.getSales(
        outletId: auth.currentUser!.outletId,
        selectedDate: _selectedDate,
      );

      setState(() {
        _transactions = sales;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error: $e')));
      }
    }
  }

  bool _isEditAllowedByRole(Sale transaction) {
    try {
      final auth = context.read<AuthProvider>();
      final user = auth.currentUser;

      // If no user information, be conservative and disallow
      if (user == null) return false;

      // Only restrict barista role. Managers/admins can edit/delete.
      if (user.role != 'barista') return true;

      final txDate = toJakartaDate(transaction.createdAt);
      final now = toJakartaDate(DateTime.now());

      final isSameDay =
          txDate.year == now.year &&
          txDate.month == now.month &&
          txDate.day == now.day;

      return isSameDay;
    } catch (e) {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        title: const Text('Riwayat Pesanan'),
        elevation: 2,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loadTransactions,
            tooltip: 'Refresh',
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Tanggal: ${DateFormat('dd MMM yyyy', 'id_ID').format(_selectedDate)}',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.calendar_today),
                  tooltip: 'Pilih tanggal',
                  onPressed: _pickDate,
                ),
              ],
            ),
          ),
          Expanded(
            child: _isLoading
                ? const ScreenSkeleton(lineCount: 8, showTitle: false)
                : _transactions.isEmpty
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.receipt_long_outlined,
                          size: 48,
                          color: Colors.grey[400],
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Tidak ada pesanan',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ],
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: _transactions.length,
                    addAutomaticKeepAlives:
                        false, // Disable keep alive to force rebuild
                    addRepaintBoundaries:
                        false, // Disable repaint boundaries for full rebuild
                    itemBuilder: (context, index) {
                      final transaction = _transactions[index];
                      final itemCountStr = transaction.items.length.toString();
                      // Special tracking for target transaction
                      return TransactionCard(
                        key: ValueKey(
                          '${transaction.id}-${transaction.totalAmount}-$itemCountStr-${transaction.isEdited}',
                        ), // Include all data in key
                        transaction: transaction,
                        onTap: () => _showTransactionDetail(transaction),
                        onDelete: () => _confirmDelete(transaction),
                        canEdit: _isEditAllowedByRole(transaction),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  void _showTransactionDetail(Sale transaction) {
    // Guard: barista can only edit today's business-day transactions
    if (!_isEditAllowedByRole(transaction)) {
      showDialog(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Tidak Bisa Edit'),
          content: const Text(
            'Barista hanya dapat mengedit transaksi untuk hari bisnis (hari ini). Transaksi sebelumnya tidak dapat diedit di aplikasi ini.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Tutup'),
            ),
          ],
        ),
      );
      return;
    }

    showDialog(
      context: context,
      builder: (context) => _TransactionEditDialog(
        transaction: transaction,
        onSave: (editedTransaction, deletedItemIds) async {
          final navigator = Navigator.of(context);

          // Update transaction in database
          await _updateTransaction(
            editedTransaction,
            deletedItemIds: deletedItemIds,
          );

          // Close dialog only after update is done
          if (!mounted) return;
          if (navigator.canPop()) {
            navigator.pop();
          }
        },
      ),
    );
  }

  Future<void> _updateTransaction(
    Sale transaction, {
    List<String> deletedItemIds = const [],
  }) async {
    try {
      // Update sales table with new payment method and edit tracking
      final updatedData = {
        'is_edited': true,
        'edited_at': DateTime.now().toIso8601String(),
        'payment_method': transaction.paymentMethod,
        'total_amount': transaction.totalAmount,
        'hpp_total': transaction.totalHpp,
        'profit': transaction.profit,
      };

      await _supabase.client
          .from('sales')
          .update(updatedData)
          .eq('id', transaction.id);

      // Update sale items - update each existing item with new values
      for (var item in transaction.items) {
        // Check if this is a new item (id is empty string or doesn't exist in original)
        final isNewItem =
            item.id.isEmpty ||
            !_transactions.any(
              (t) =>
                  t.id == transaction.id && t.items.any((i) => i.id == item.id),
            );

        if (isNewItem) {
          // Let a server-side stock rejection reach the outer catch instead of
          // reporting a silent success.
          await _supabase.client.from('sale_items').insert({
            'sale_id': item.saleId,
            'product_id': item.productId,
            'quantity': item.quantity,
            'price': item.unitPrice,
            'hpp': item.hpp,
            'created_at': DateTime.now().toIso8601String(),
          });
        } else {
          await _supabase.client
              .from('sale_items')
              .update({
                'product_id': item.productId,
                'quantity': item.quantity,
                'price': item.unitPrice,
                'hpp': item.hpp,
              })
              .eq('id', item.id);
        }
      }

      // 🆕 BUG-03: remove sale_item rows the barista deleted in the dialog.
      if (deletedItemIds.isNotEmpty) {
        await _supabase.client
            .from('sale_items')
            .delete()
            .inFilter('id', deletedItemIds);
      }

      // Add delay to ensure all updates are committed to database
      await Future.delayed(const Duration(seconds: 1));

      // Reload transactions
      await _loadTransactions();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('✅ Pesanan berhasil diperbarui')),
        );
      }
    } catch (e) {
      // A server stock rejection can leave earlier single-row writes applied;
      // reload so the list shows what actually reached the database.
      await _loadTransactions();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error: $e')));
      }
    }
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      locale: const Locale('id', 'ID'),
    );

    if (picked != null && picked != _selectedDate) {
      setState(() {
        _selectedDate = picked;
      });
      await _loadTransactions();
    }
  }

  Future<void> _confirmDelete(Sale transaction) async {
    // Guard delete for barista role
    if (!_isEditAllowedByRole(transaction)) {
      showDialog(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Tidak Bisa Hapus'),
          content: const Text(
            'Barista hanya dapat menghapus transaksi untuk hari bisnis (hari ini). Transaksi sebelumnya tidak dapat dihapus di aplikasi ini.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Tutup'),
            ),
          ],
        ),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Hapus Pesanan'),
        content: const Text(
          'Anda yakin ingin menghapus pesanan ini? Tindakan ini tidak dapat dibatalkan.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await _deleteTransaction(transaction);
    }
  }

  Future<void> _deleteTransaction(Sale transaction) async {
    try {
      await _supabase.client
          .from('sale_items')
          .delete()
          .eq('sale_id', transaction.id);
      await _supabase.client.from('sales').delete().eq('id', transaction.id);
      await _loadTransactions();
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('✅ Pesanan dihapus')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Error menghapus: $e')));
    }
  }
}

class TransactionCard extends StatelessWidget {
  final Sale transaction;
  final VoidCallback onTap;
  final VoidCallback? onDelete;
  final bool canEdit;

  const TransactionCard({
    super.key,
    required this.transaction,
    required this.onTap,
    this.onDelete,
    this.canEdit = true,
  });

  @override
  Widget build(BuildContext context) {
    // fixed width for amount column so items align with top amount
    const double amountColWidth = 110;

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 8),
      elevation: 1,
      child: ListTile(
        onTap: onTap,
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: AppColors.primary.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(Icons.receipt_long, color: AppColors.primary),
        ),
        title: Row(
          children: [
            // Tanggal (kolom 1) - expand to take remaining space so amount sits at right
            Expanded(
              child: Text(
                formatTimestampForJakartaDisplay(
                  transaction.createdAt,
                  pattern: 'dd MMM yyyy',
                ),
                style: const TextStyle(fontWeight: FontWeight.bold),
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
            ),
            // Rupiah (kolom 2) - fixed width column, right aligned
            SizedBox(
              width: amountColWidth,
              child: Container(
                alignment: Alignment.centerRight,
                padding: EdgeInsets.zero,
                child: Text(
                  NumberFormatter.formatRupiah(transaction.totalAmount),
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    color: AppColors.primary,
                  ),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
              ),
            ),
            // (Edit/Delete moved to bottom row)
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 4),
            // show time under the date heading
            Text(
              formatTimestampForJakartaDisplay(
                transaction.createdAt,
                pattern: 'HH:mm',
              ),
              style: const TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 6),
            // divider separating header/time from item details (light grey)
            Divider(color: Colors.grey.shade200, height: 1, thickness: 1),
            const SizedBox(height: 6),
            // show each item as a row with left description and right subtotal
            ...transaction.items.map((it) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 4.0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${it.quantity}x ${it.productName}',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    SizedBox(
                      width: amountColWidth,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Text(
                          NumberFormatter.formatRupiah(
                            it.unitPrice * it.quantity,
                          ),
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }),
            const SizedBox(height: 8),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: transaction.paymentMethod.toUpperCase() == 'GRATIS'
                        ? Colors.orange.shade100
                        : transaction.paymentMethod.toUpperCase() == 'QRIS'
                        ? Colors.blue.shade100
                        : Colors.green.shade100,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        transaction.paymentMethod.toUpperCase() == 'GRATIS'
                            ? Icons.card_giftcard
                            : transaction.paymentMethod.toUpperCase() == 'QRIS'
                            ? Icons.qr_code_scanner
                            : Icons.money,
                        size: 14,
                        color:
                            transaction.paymentMethod.toUpperCase() == 'GRATIS'
                            ? Colors.orange.shade800
                            : transaction.paymentMethod.toUpperCase() == 'QRIS'
                            ? Colors.blue.shade800
                            : Colors.green.shade800,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'Metode: ${transaction.paymentMethod.toUpperCase() == 'GRATIS'
                            ? 'Gratis'
                            : transaction.paymentMethod.toUpperCase() == 'QRIS'
                            ? 'QRIS'
                            : 'Cash'}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color:
                              transaction.paymentMethod.toUpperCase() ==
                                  'GRATIS'
                              ? Colors.orange.shade800
                              : transaction.paymentMethod.toUpperCase() ==
                                    'QRIS'
                              ? Colors.blue.shade800
                              : Colors.green.shade800,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                SizedBox(
                  width: 44,
                  height: 44,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 44,
                      height: 44,
                    ),
                    icon: const Icon(Icons.edit, size: 22),
                    color: canEdit ? AppColors.primary : Colors.grey,
                    onPressed: canEdit
                        ? onTap
                        : () {
                            showDialog<void>(
                              context: context,
                              builder: (context) => AlertDialog(
                                title: const Text('Tidak Bisa Edit'),
                                content: const Text(
                                  'Barista hanya dapat mengedit transaksi untuk hari bisnis (hari ini). Transaksi sebelumnya tidak dapat diedit di aplikasi ini.',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(context),
                                    child: const Text('Tutup'),
                                  ),
                                ],
                              ),
                            );
                          },
                    tooltip: canEdit ? 'Edit' : 'Tidak dapat diedit',
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 44,
                  height: 44,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 44,
                      height: 44,
                    ),
                    icon: const Icon(Icons.delete_forever, size: 22),
                    color: canEdit ? Colors.red : Colors.grey,
                    onPressed: canEdit
                        ? onDelete
                        : () {
                            showDialog<void>(
                              context: context,
                              builder: (context) => AlertDialog(
                                title: const Text('Tidak Bisa Hapus'),
                                content: const Text(
                                  'Barista hanya dapat menghapus transaksi untuk hari bisnis (hari ini). Transaksi sebelumnya tidak dapat dihapus di aplikasi ini.',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(context),
                                    child: const Text('Tutup'),
                                  ),
                                ],
                              ),
                            );
                          },
                    tooltip: canEdit ? 'Hapus' : 'Tidak dapat dihapus',
                  ),
                ),
              ],
            ),
          ],
        ),
        isThreeLine: true,
      ),
    );
  }
}

// 🔧 NEW: Edit dialog for transaction
class _TransactionEditDialog extends StatefulWidget {
  final Sale transaction;
  final Function(Sale, List<String>) onSave;

  const _TransactionEditDialog({
    required this.transaction,
    required this.onSave,
  });

  @override
  State<_TransactionEditDialog> createState() => _TransactionEditDialogState();
}

class _TransactionEditDialogState extends State<_TransactionEditDialog> {
  late String _paymentMethod;
  late Map<String, int>
  _itemQuantitiesByProduct; // Track quantity changes by product name
  late Map<String, String>
  _itemProductNamesByProduct; // Track product name changes by product name
  late Map<String, List<String>>
  _itemIdsByProduct; // Track which item IDs belong to each product
  late Map<String, double>
  _itemUnitPriceByProduct; // Track unit prices by product name
  late Map<String, double> _itemHppByProduct; // Track HPP by product name

  // 🆕 Track newly added items (not from original transaction)
  late List<
    ({
      String productId,
      String productName,
      int quantity,
      double unitPrice,
      double hpp,
    })
  >
  _newItems;

  // 🆕 Gratis limit check
  bool _gratisLimitReached = false;
  String _gratisLimitMessage = '';

  // 🛡️ BUG-02: stock guard. Remaining stock for the sale's business day,
  // derived the same way as the POS grid. Null = not loaded yet or the query
  // failed; the guard fails open so a transient query error never blocks an edit.
  final SupabaseService _stockService = SupabaseService();
  Map<String, int>? _remainingStock;
  int _businessDayStartHour = 4;
  Map<String, int> _saleQtyByProduct = const {};
  bool _isSaving = false;

  // 🆕 Rows the barista removed in this dialog, keyed by the product name the
  // row had when the dialog opened. They are skipped on save and their stored
  // sale_item ids are deleted afterwards.
  final Set<String> _deletedProductKeys = {};

  @override
  void initState() {
    super.initState();
    // 🔧 Validate payment method from database
    const validMethods = ['CASH', 'QRIS', 'GRATIS'];
    _paymentMethod = validMethods.contains(widget.transaction.paymentMethod)
        ? widget.transaction.paymentMethod
        : 'CASH'; // Default to CASH if invalid

    // Initialize by product name (aggregated)
    _itemQuantitiesByProduct = {};
    _itemProductNamesByProduct = {};
    _itemIdsByProduct = {};
    _itemUnitPriceByProduct = {};
    _itemHppByProduct = {};
    _newItems = []; // 🆕 Initialize new items list

    for (var item in widget.transaction.items) {
      final key = item.productName;
      _itemQuantitiesByProduct.putIfAbsent(key, () => 0);
      _itemQuantitiesByProduct[key] =
          _itemQuantitiesByProduct[key]! + item.quantity;
      _itemProductNamesByProduct[key] = item.productName;
      _itemUnitPriceByProduct[key] = item.unitPrice;
      _itemHppByProduct[key] = item.hpp;

      if (!_itemIdsByProduct.containsKey(key)) {
        _itemIdsByProduct[key] = [];
      }
      _itemIdsByProduct[key]!.add(item.id);
    }

    // 🛡️ Quantities already stored in this sale, keyed by product id. They are
    // already counted as sold for the day, so the guard credits them back.
    _saleQtyByProduct = quantitiesInSale(
      widget.transaction.items.map(
        (item) => (productId: item.productId, qty: item.quantity),
      ),
    );
    _loadRemainingStock();
  }

  /// Fetch the day's remaining stock for this outlet. Fail-open: on any error
  /// [_remainingStock] stays null and the guard simply does not block.
  Future<void> _loadRemainingStock() async {
    try {
      final startHour = await _stockService.getBusinessDayStartHour(
        outletId: widget.transaction.outletId,
      );
      final businessDate = _stockService.resolveBusinessDayDate(
        DateTime.now(),
        businessDayStartHour: startHour,
      );
      final remaining = await _stockService.getRemainingStockByProduct(
        outletId: widget.transaction.outletId,
        businessDate: businessDate,
      );
      if (!mounted) return;
      setState(() {
        _businessDayStartHour = startHour;
        _remainingStock = remaining;
      });
    } catch (e) {
      debugPrint('Failed to load remaining stock: $e');
    }
  }

  /// Guard is active only once the remaining-stock query succeeded.
  bool get _stockGuardEnabled => _remainingStock != null;

  /// Total units of [productId] the sale may contain after editing: what is
  /// left on the day plus what this sale already holds.
  int _allowedTotalFor(String productId) {
    return (_remainingStock?[productId] ?? 0) +
        (_saleQtyByProduct[productId] ?? 0);
  }

  /// Resolve the product id currently selected for an aggregated row. Falls
  /// back to the original item's id, then null (guard skipped for that row).
  String? _resolvedProductIdFor(String originalProductName) {
    final currentName =
        _itemProductNamesByProduct[originalProductName] ?? originalProductName;
    try {
      return context
          .read<ProductProvider>()
          .products
          .firstWhere((p) => p.name == currentName)
          .id;
    } catch (_) {
      // fall through to the original item
    }
    final itemIds = _itemIdsByProduct[originalProductName] ?? const [];
    for (final item in widget.transaction.items) {
      if (itemIds.contains(item.id)) return item.productId;
    }
    return null;
  }

  /// Quantities the dialog would save, keyed by product id.
  Map<String, int> _requestedByProductId() {
    final requested = <String, int>{};
    _itemQuantitiesByProduct.forEach((originalProductName, quantity) {
      if (_deletedProductKeys.contains(originalProductName)) return;
      final productId = _resolvedProductIdFor(originalProductName);
      if (productId == null) return;
      requested[productId] = (requested[productId] ?? 0) + quantity;
    });
    for (final newItem in _newItems) {
      requested[newItem.productId] =
          (requested[newItem.productId] ?? 0) + newItem.quantity;
    }
    return requested;
  }

  /// True when one more unit of [productId] would exceed the day's stock.
  /// Fail-open when the guard is disabled or the product cannot be resolved.
  bool _wouldExceedStock(String? productId) {
    if (!_stockGuardEnabled || productId == null) return false;
    final requested = _requestedByProductId()[productId] ?? 0;
    return requested >= _allowedTotalFor(productId);
  }

  String _productNameForId(String productId, ProductProvider provider) {
    try {
      return provider.products.firstWhere((p) => p.id == productId).name;
    } catch (_) {
      for (final item in widget.transaction.items) {
        if (item.productId == productId) return item.productName;
      }
      for (final item in _newItems) {
        if (item.productId == productId) return item.productName;
      }
      return productId;
    }
  }

  /// 🆕 BUG-03: remove one aggregated row after confirmation.
  Future<void> _confirmRemoveProduct(String originalProductName) async {
    if (aggregatedItems.length + _newItems.length <= 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Pesanan harus punya minimal satu item. Hapus transaksi lewat tombol hapus di daftar transaksi.',
          ),
        ),
      );
      return;
    }

    final productName =
        _itemProductNamesByProduct[originalProductName] ??
        originalProductName;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Hapus Item'),
        content: Text('Hapus $productName dari pesanan ini?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Batal'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _deletedProductKeys.add(originalProductName));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$productName dihapus dari pesanan')),
    );
  }

  // 🔧 NEW: Aggregate items by product name
  List<
    ({
      String originalProductName,
      String productName,
      int quantity,
      double unitPrice,
    })
  >
  get aggregatedItems {
    // Return aggregated items with updated prices based on current product
    // selection. Rows removed by the barista are hidden from the dialog.
    final result =
        <
          ({
            String originalProductName,
            String productName,
            int quantity,
            double unitPrice,
          })
        >[];
    _itemProductNamesByProduct.forEach((
      originalProductName,
      currentProductName,
    ) {
      if (_deletedProductKeys.contains(originalProductName)) return;
      final quantity = _itemQuantitiesByProduct[originalProductName] ?? 1;
      final unitPrice = _itemUnitPriceByProduct[originalProductName] ?? 0.0;
      result.add((
        originalProductName: originalProductName,
        productName:
            currentProductName, // Use current product name (may have changed)
        quantity: quantity,
        unitPrice: unitPrice, // Use stored price
      ));
    });
    return result;
  }

  void _updateProductPrice(String originalProductName, String newProductName) {
    // Get productProvider to lookup new product
    try {
      final productProvider = context.read<ProductProvider>();
      try {
        final newProduct = productProvider.products.firstWhere(
          (p) => p.name == newProductName,
        );
        _itemUnitPriceByProduct[originalProductName] = newProduct.price
            .toDouble();
        _itemHppByProduct[originalProductName] = (newProduct.hpp ?? 0)
            .toDouble();
      } catch (e) {
        debugPrint('Failed to update product price: $e');
      }
    } catch (e) {
      debugPrint('Failed to update product price: $e');
    }
  }

  // 🆕 Check monthly gratis limit
  Future<void> _checkMonthlyGratisLimit() async {
    try {
      final authProvider = context.read<AuthProvider>();
      final supabaseService = SupabaseService();

      if (authProvider.currentUser == null) return;

      // Get current month's transactions
      final now = DateTime.now();
      final monthStart = DateTime(now.year, now.month, 1);

      final result = await supabaseService.getMonthlyGratisStats(
        outletId: authProvider.currentUser!.outletId,
        monthStart: monthStart,
      );

      final totalCups = result['total_cups'] as int;
      final gratisCups = result['gratis_cups'] as int;

      if (totalCups == 0) {
        setState(() {
          _gratisLimitReached = false;
          _gratisLimitMessage = '';
        });
        return;
      }

      final gratisPercentage = (gratisCups / totalCups) * 100;

      if (gratisPercentage >= 3.0) {
        setState(() {
          _gratisLimitReached = true;
          _gratisLimitMessage =
              '⚠️ Limit gratis 3% sudah tercapai! ($gratisCups dari $totalCups cup = ${gratisPercentage.toStringAsFixed(1)}%)';
        });
      } else {
        setState(() {
          _gratisLimitReached = false;
          _gratisLimitMessage =
              'Gratis: $gratisCups/$totalCups cup (${gratisPercentage.toStringAsFixed(1)}% dari 3% limit)';
        });
      }
    } catch (e) {
      debugPrint('Failed to check gratis limit: $e');
    }
  }

  // 🆕 Add new product to transaction
  void _showAddProductDialog() {
    final productProvider = context.read<ProductProvider>();
    final requestedInDialog = _requestedByProductId();
    // 🛡️ BUG-02: only offer products that still have stock available.
    final availableProducts = productProvider.products.where((product) {
      if (!_stockGuardEnabled) return true;
      return _allowedTotalFor(product.id) - (requestedInDialog[product.id] ?? 0) >
          0;
    }).toList();

    if (availableProducts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Tidak ada product dengan sisa stok')),
      );
      return;
    }

    String? selectedProductId;
    int quantity = 1;

    int capFor(String? productId) {
      if (!_stockGuardEnabled || productId == null) return 999999;
      final cap =
          _allowedTotalFor(productId) - (requestedInDialog[productId] ?? 0);
      return cap > 0 ? cap : 0;
    }

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) {
          final cap = selectedProductId == null
              ? 999999
              : capFor(selectedProductId);
          return AlertDialog(
            title: const Text('Tambah Product'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Pilih Product',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.grey[300]!),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: DropdownButton<String>(
                      value: selectedProductId,
                      isExpanded: true,
                      underline: const SizedBox(),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      hint: const Text('Pilih product...'),
                      items: availableProducts.map((product) {
                        return DropdownMenuItem(
                          value: product.id,
                          child: Text(
                            _stockGuardEnabled
                                ? '${product.name} (sisa ${capFor(product.id)})'
                                : product.name,
                          ),
                        );
                      }).toList(),
                      onChanged: (value) {
                        setState(() {
                          selectedProductId = value;
                          final newCap = capFor(value);
                          if (quantity > newCap) {
                            quantity = newCap > 0 ? newCap : 1;
                          }
                        });
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.grey[300]!),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.remove),
                          iconSize: 18,
                          onPressed: quantity > 1
                              ? () => setState(() => quantity--)
                              : null,
                        ),
                        Expanded(
                          child: TextField(
                            textAlign: TextAlign.center,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              border: InputBorder.none,
                            ),
                            controller:
                                TextEditingController(text: quantity.toString())
                                  ..selection = TextSelection.fromPosition(
                                    TextPosition(
                                      offset: quantity.toString().length,
                                    ),
                                  ),
                            onChanged: (value) {
                              if (value.isNotEmpty) {
                                final parsed = int.tryParse(value) ?? 1;
                                setState(
                                  () => quantity = parsed.clamp(
                                    1,
                                    cap > 0 ? cap : 1,
                                  ),
                                );
                              }
                            },
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.add),
                          iconSize: 18,
                          onPressed: quantity < cap
                              ? () => setState(() => quantity++)
                              : null,
                        ),
                      ],
                    ),
                  ),
                  if (_stockGuardEnabled && selectedProductId != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Sisa stok: $cap pcs',
                      style: TextStyle(
                        fontSize: 11,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Batal'),
              ),
              ElevatedButton(
                onPressed: selectedProductId != null
                    ? () {
                        final product = availableProducts.firstWhere(
                          (p) => p.id == selectedProductId,
                        );
                        this.setState(() {
                          _newItems.add((
                            productId: product.id,
                            productName: product.name,
                            quantity: quantity,
                            unitPrice: product.price.toDouble(),
                            hpp: (product.hpp ?? 0).toDouble(),
                          ));
                        });
                        Navigator.pop(context);
                      }
                    : null,
                child: const Text('Tambah'),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: AppColors.primary,
          foregroundColor: Colors.white,
          title: Text(
            'Edit Pesanan #${widget.transaction.id.substring(0, 8)}...',
          ),
          centerTitle: true,
          elevation: 0,
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Date Info (read-only)
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Tanggal Pesanan',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    Text(
                      formatTimestampForJakartaDisplay(
                        widget.transaction.createdAt,
                        pattern: 'dd MMM yyyy HH:mm',
                      ),
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // Payment Method
              Text(
                'Metode Pembayaran',
                style: Theme.of(
                  context,
                ).textTheme.labelMedium?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Container(
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.grey[300]!),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: DropdownButton<String>(
                  value: _paymentMethod,
                  isExpanded: true,
                  underline: const SizedBox(),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  items: const [
                    DropdownMenuItem(value: 'CASH', child: Text('Tunai')),
                    DropdownMenuItem(value: 'QRIS', child: Text('QRIS')),
                    DropdownMenuItem(value: 'GRATIS', child: Text('Gratis')),
                  ],
                  onChanged: (value) async {
                    if (value != null) {
                      // If changing to GRATIS, check limit first
                      if (value == 'GRATIS') {
                        final dialogContext = context;
                        await _checkMonthlyGratisLimit();

                        // If limit reached, show confirmation dialog
                        if (_gratisLimitReached) {
                          if (!mounted) return;
                          if (!dialogContext.mounted) return;
                          final confirmed = await showDialog<bool>(
                            context: dialogContext,
                            builder: (context) => AlertDialog(
                              title: const Text('⚠️ Limit Gratis'),
                              content: Text(_gratisLimitMessage),
                              actions: [
                                TextButton(
                                  onPressed: () =>
                                      Navigator.pop(context, false),
                                  child: const Text('Batal'),
                                ),
                                TextButton(
                                  onPressed: () => Navigator.pop(context, true),
                                  child: const Text('Lanjutkan'),
                                ),
                              ],
                            ),
                          );

                          if (confirmed != true) {
                            return; // Don't change payment method
                          }
                        }
                      }

                      setState(() => _paymentMethod = value);
                    }
                  },
                ),
              ),
              const SizedBox(height: 16),

              // Items
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Item Pesanan',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  // 🆕 Add Product button
                  ElevatedButton.icon(
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('Tambah', style: TextStyle(fontSize: 12)),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: _showAddProductDialog,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (aggregatedItems.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    'Tidak ada item',
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                )
              else
                ...aggregatedItems.map((item) {
                  final originalProductName = item.originalProductName;
                  final quantity =
                      _itemQuantitiesByProduct[originalProductName] ??
                      item.quantity;

                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.grey[300]!),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // 🔧 Product dropdown + delete action (BUG-03)
                          Row(
                            children: [
                              Expanded(
                                child: Consumer<ProductProvider>(
                                  builder: (context, productProvider, _) {
                              final products = productProvider.products;
                              var currentProductName =
                                  _itemProductNamesByProduct[originalProductName] ??
                                  item.productName;

                              // 🔧 If current product is invalid, use first product
                              if (!products.any(
                                    (p) => p.name == currentProductName,
                                  ) &&
                                  products.isNotEmpty) {
                                currentProductName = products.first.name;
                                _itemProductNamesByProduct[originalProductName] =
                                    currentProductName;
                              }

                              // Create dropdown items from products
                              final dropdownItems =
                                  <DropdownMenuItem<String>>[];

                              // Add all products
                              for (var p in products) {
                                dropdownItems.add(
                                  DropdownMenuItem(
                                    value: p.name,
                                    child: Text(p.name),
                                  ),
                                );
                              }

                              return Container(
                                decoration: BoxDecoration(
                                  border: Border.all(color: Colors.grey[300]!),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: DropdownButton<String>(
                                  value: currentProductName,
                                  isExpanded: true,
                                  underline: const SizedBox(),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                  items: dropdownItems,
                                  onChanged: (value) {
                                    if (value != null) {
                                      setState(() {
                                        _itemProductNamesByProduct[originalProductName] =
                                            value;
                                        _updateProductPrice(
                                          originalProductName,
                                          value,
                                        ); // Update price
                                      });
                                    }
                                  },
                                ),
                              );
                                  },
                                ),
                              ),
                              IconButton(
                                icon: const Icon(
                                  Icons.delete_outline,
                                  color: Colors.red,
                                ),
                                iconSize: 20,
                                tooltip: 'Hapus produk',
                                onPressed: () =>
                                    _confirmRemoveProduct(originalProductName),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      NumberFormatter.formatRupiah(
                                        item.unitPrice,
                                      ),
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: AppColors.textSecondary,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'Total: ${NumberFormatter.formatRupiah(item.unitPrice * quantity)}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                        color: AppColors.primary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              // Quantity editor
                              Container(
                                decoration: BoxDecoration(
                                  border: Border.all(color: Colors.grey[300]!),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Row(
                                  children: [
                                    IconButton(
                                      icon: const Icon(Icons.remove),
                                      iconSize: 18,
                                      onPressed: (quantity > 1)
                                          ? () {
                                              setState(
                                                () =>
                                                    _itemQuantitiesByProduct[originalProductName] =
                                                        quantity - 1,
                                              );
                                            }
                                          : null,
                                    ),
                                    SizedBox(
                                      width: 40,
                                      child: Text(
                                        '$quantity',
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.add),
                                      iconSize: 18,
                                      onPressed: () {
                                        // 🛡️ BUG-02: never exceed the day's stock.
                                        if (_wouldExceedStock(
                                          _resolvedProductIdFor(
                                            originalProductName,
                                          ),
                                        )) {
                                          ScaffoldMessenger.of(context)
                                              .showSnackBar(
                                                SnackBar(
                                                  content: Text(
                                                    'Sisa stok ${_itemProductNamesByProduct[originalProductName] ?? item.productName} sudah dipakai di pesanan ini',
                                                  ),
                                                ),
                                              );
                                          return;
                                        }
                                        setState(
                                          () =>
                                              _itemQuantitiesByProduct[originalProductName] =
                                                  quantity + 1,
                                        );
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                }),
              // 🆕 Render newly added items
              ..._newItems.asMap().entries.map((entry) {
                final index = entry.key;
                final newItem = entry.value;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.orange),
                      borderRadius: BorderRadius.circular(8),
                      color: Colors.orange[50],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    newItem.productName,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    NumberFormatter.formatRupiah(
                                      newItem.unitPrice,
                                    ),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: AppColors.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              icon: const Icon(
                                Icons.delete,
                                color: Colors.red,
                                size: 18,
                              ),
                              onPressed: () {
                                setState(() => _newItems.removeAt(index));
                              },
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Total: ${NumberFormatter.formatRupiah(newItem.unitPrice * newItem.quantity)}',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: AppColors.primary,
                                ),
                              ),
                            ),
                            Container(
                              decoration: BoxDecoration(
                                border: Border.all(color: Colors.grey[300]!),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Row(
                                children: [
                                  IconButton(
                                    icon: const Icon(Icons.remove),
                                    iconSize: 18,
                                    onPressed: newItem.quantity > 1
                                        ? () {
                                            setState(() {
                                              _newItems[index] = (
                                                productId: newItem.productId,
                                                productName:
                                                    newItem.productName,
                                                quantity: newItem.quantity - 1,
                                                unitPrice: newItem.unitPrice,
                                                hpp: newItem.hpp,
                                              );
                                            });
                                          }
                                        : null,
                                  ),
                                  SizedBox(
                                    width: 40,
                                    child: Text(
                                      '${newItem.quantity}',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.add),
                                    iconSize: 18,
                                    onPressed: () {
                                      // 🛡️ BUG-02: never exceed the day's stock.
                                      if (_wouldExceedStock(newItem.productId)) {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                              SnackBar(
                                                content: Text(
                                                  'Sisa stok ${newItem.productName} sudah dipakai di pesanan ini',
                                                ),
                                              ),
                                            );
                                        return;
                                      }
                                      setState(() {
                                        _newItems[index] = (
                                          productId: newItem.productId,
                                          productName: newItem.productName,
                                          quantity: newItem.quantity + 1,
                                          unitPrice: newItem.unitPrice,
                                          hpp: newItem.hpp,
                                        );
                                      });
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.orange[200],
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text(
                            'Item Baru',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ],
          ),
        ),
        bottomNavigationBar: Container(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Batal'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton(
                  onPressed: () async {
                    if (_isSaving) return;
                    _isSaving = true;

                    final scaffoldMessenger = ScaffoldMessenger.of(context);
                    final productProvider = context.read<ProductProvider>();

                    // 🆕 Validate GRATIS payment method for limit check
                    if (_paymentMethod == 'GRATIS') {
                      // Check limit one more time at save
                      await _checkMonthlyGratisLimit();

                      if (_gratisLimitReached) {
                        if (!mounted) return;
                        scaffoldMessenger.showSnackBar(
                          SnackBar(
                            content: Text(_gratisLimitMessage),
                            backgroundColor: Colors.red,
                          ),
                        );
                        _isSaving = false;
                        return; // Don't save
                      }
                    }

                    // Create updated items with new quantities and product names
                    final updatedItems = <SaleItem>[];
                    _itemQuantitiesByProduct.forEach((
                      originalProductName,
                      newQuantity,
                    ) {
                      // 🆕 BUG-03: rows removed in the dialog are not saved.
                      if (_deletedProductKeys.contains(originalProductName)) {
                        return;
                      }
                      final originalItemIds =
                          _itemIdsByProduct[originalProductName] ?? [];
                      if (originalItemIds.isEmpty) {
                        return;
                      }

                      final originalItem = widget.transaction.items.firstWhere(
                        (item) => originalItemIds.contains(item.id),
                        orElse: () => widget.transaction.items.first,
                      );

                      // Get the new product name (might have changed via dropdown)
                      final newProductName =
                          _itemProductNamesByProduct[originalProductName] ??
                          originalProductName;
                      var newUnitPrice =
                          _itemUnitPriceByProduct[originalProductName] ??
                          originalItem.unitPrice;
                      var newHpp =
                          _itemHppByProduct[originalProductName] ??
                          originalItem.hpp;
                      var newProductId = originalItem.productId;

                      if (newProductName != originalItem.productName) {
                        // Product name changed, need to find new product ID
                        try {
                          final newProduct = productProvider.products
                              .firstWhere((p) => p.name == newProductName);
                          newProductId = newProduct.id;
                        } catch (e) {
                          debugPrint('Failed to resolve updated product: $e');
                        }
                      }

                      // Create new item with updated quantity and product info
                      updatedItems.add(
                        SaleItem(
                          id: originalItem.id,
                          saleId: originalItem.saleId,
                          productId: newProductId,
                          productName: newProductName,
                          quantity: newQuantity,
                          unitPrice: newUnitPrice,
                          hpp: newHpp,
                          createdAt: originalItem.createdAt,
                        ),
                      );
                    });

                    // 🆕 Add newly added items
                    for (var newItem in _newItems) {
                      updatedItems.add(
                        SaleItem(
                          id: '', // New item, will be generated by database
                          saleId: widget.transaction.id,
                          productId: newItem.productId,
                          productName: newItem.productName,
                          quantity: newItem.quantity,
                          unitPrice: newItem.unitPrice,
                          hpp: newItem.hpp,
                          createdAt: DateTime.now(),
                        ),
                      );
                    }

                    // 🆕 BUG-03: stored rows removed in this dialog.
                    final deletedItemIds = saleItemIdsForRemovedRows(
                      removedOriginalNames: _deletedProductKeys,
                      itemIdsByProduct: _itemIdsByProduct,
                    );

                    // 🛡️ BUG-02: re-check against fresh stock before writing.
                    // Fail-open: a failed query (null) skips the check.
                    Map<String, int>? freshRemaining;
                    try {
                      final businessDate = _stockService.resolveBusinessDayDate(
                        DateTime.now(),
                        businessDayStartHour: _businessDayStartHour,
                      );
                      freshRemaining = await _stockService
                          .getRemainingStockByProduct(
                            outletId: widget.transaction.outletId,
                            businessDate: businessDate,
                          );
                    } catch (e) {
                      debugPrint('Failed to refresh stock before save: $e');
                    }

                    if (!context.mounted) return;

                    if (freshRemaining != null) {
                      _remainingStock = freshRemaining;
                      final overages = findStockOverages(
                        requestedByProduct: _requestedByProductId(),
                        remainingByProduct: freshRemaining,
                        currentInSale: _saleQtyByProduct,
                      );
                      if (overages.isNotEmpty) {
                        await showDialog<void>(
                          context: context,
                          builder: (dialogContext) => AlertDialog(
                            title: const Text('Stok Tidak Cukup'),
                            content: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Pesanan tidak bisa disimpan karena melebihi sisa stok:',
                                ),
                                const SizedBox(height: 8),
                                ...overages.map((overage) {
                                  final name = _productNameForId(
                                    overage.productId,
                                    productProvider,
                                  );
                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 4),
                                    child: Text(
                                      '• $name: diminta ${overage.requested}, sisa ${overage.allowed}',
                                      style: const TextStyle(fontSize: 13),
                                    ),
                                  );
                                }),
                              ],
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(dialogContext),
                                child: const Text('Tutup'),
                              ),
                            ],
                          ),
                        );
                        _isSaving = false;
                        return;
                      }
                    }

                    // Calculate new totals
                    final calculatedTotalAmount = updatedItems.fold(
                      0.0,
                      (sum, item) => sum + item.subtotal,
                    );
                    // If payment method is GRATIS, set total amount to 0
                    final newTotalAmount = _paymentMethod == 'GRATIS'
                        ? 0.0
                        : calculatedTotalAmount;
                    final newTotalHpp = updatedItems.fold(
                      0.0,
                      (sum, item) => sum + item.totalHpp,
                    );
                    // Keep the stored bonus and subtract it, matching the web
                    // edit route so phone edits stop overstating profit.
                    final newProfit = editedSaleProfit(
                      totalAmount: newTotalAmount,
                      totalHpp: newTotalHpp,
                      bonusAmount: widget.transaction.totalBonus,
                    );

                    // Create updated sale
                    final updatedSale = Sale(
                      id: widget.transaction.id,
                      outletId: widget.transaction.outletId,
                      baristaId: widget.transaction.baristaId,
                      paymentMethod: _paymentMethod,
                      totalAmount: newTotalAmount,
                      totalHpp: newTotalHpp,
                      totalBonus: widget.transaction.totalBonus,
                      profit: newProfit,
                      items: updatedItems,
                      createdAt: widget.transaction.createdAt,
                      isEdited: true,
                      editedAt: DateTime.now(),
                    );
                    widget.onSave(updatedSale, deletedItemIds);
                  },
                  child: const Text('Simpan'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
