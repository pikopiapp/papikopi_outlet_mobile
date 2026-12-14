import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';
import '../providers/auth_provider.dart';
import '../providers/cart_provider.dart';
import '../providers/product_provider.dart';
import '../services/supabase_service.dart';
import '../theme/thema.dart';
import '../utils/number_formatter.dart';
import '../utils/stock_guard.dart';

class CheckoutModal extends StatefulWidget {
  final TabController? tabController;

  const CheckoutModal({super.key, this.tabController});

  @override
  State<CheckoutModal> createState() => _CheckoutModalState();
}

class _CheckoutModalState extends State<CheckoutModal> {
  String _selectedPaymentMethod = 'CASH';
  String _gratiReason = '';
  bool _isProcessing = false;
  bool _showWarning = false;
  String _warningMessage = '';

  // Reused across retries of the same cart so a retry after an ambiguous timeout
  // resolves to the sale that was already written instead of booking a second one.
  String? _pendingSaleId;

  // Get the tabController from widget prop or try to find from context
  TabController? get tabController {
    return widget.tabController ?? DefaultTabController.maybeOf(context);
  }

  Future<void> _showGratisReasonDialog() async {
    final List<String> reasons = [
      'Preman',
      'Sample',
      'Rusak/Expired',
      'Permintaan Manager',
      'Lainnya',
    ];

    return showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Alasan Gratis'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: reasons
                .map(
                  (reason) => ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      _gratiReason == reason
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      color: AppColors.primary,
                    ),
                    title: Text(reason),
                    onTap: () {
                      setState(() => _gratiReason = reason);
                      Navigator.pop(context);
                    },
                  ),
                )
                .toList(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Batal'),
          ),
        ],
      ),
    );
  }

  Future<void> _checkMonthlyGratisLimit() async {
    try {
      final authProvider = context.read<AuthProvider>();
      final cartProvider = context.read<CartProvider>();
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

      // Cup yang sedang di keranjang ikut dihitung (checkout GRATIS).
      final cartCups = _selectedPaymentMethod == 'GRATIS'
          ? cartProvider.items.fold<int>(0, (sum, item) => sum + item.quantity)
          : 0;
      final projectedGratisCups = gratisCups + cartCups;

      if (totalCups == 0) {
        setState(() {
          _showWarning = false;
          _warningMessage = '';
        });
        return;
      }

      final gratisPercentage = (projectedGratisCups / totalCups) * 100;

      if (gratisPercentage >= 3.0) {
        setState(() {
          _showWarning = true;
          _warningMessage =
              '⚠️ Limit gratis 3% sudah tercapai! ($projectedGratisCups dari $totalCups cup = ${gratisPercentage.toStringAsFixed(1)}%)';
        });
      } else {
        setState(() {
          _showWarning = false;
          _warningMessage =
              'Gratis: $projectedGratisCups/$totalCups cup (${gratisPercentage.toStringAsFixed(1)}% dari 3% limit)';
        });
      }
    } catch (e) {
      // intentionally left empty (non-fatal helper failure)
    }
  }

  Future<void> _handleCheckout() async {
    final cartProvider = context.read<CartProvider>();
    final authProvider = context.read<AuthProvider>();
    final supabaseService = SupabaseService();

    // Validation
    if (cartProvider.items.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Keranjang kosong')));
      return;
    }

    // Validate Gratis has reason selected
    if (_selectedPaymentMethod == 'GRATIS' && _gratiReason.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Pilih alasan untuk transaksi gratis')),
      );
      return;
    }

    // Check gratis limit if gratis
    if (_selectedPaymentMethod == 'GRATIS') {
      if (_showWarning) {
        // Hard block: Show error dialog - cannot proceed
        if (mounted) {
          showDialog(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('❌ Limit Gratis Tercapai'),
              content: Text(_warningMessage),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('OK'),
                ),
              ],
            ),
          );
        }
        return; // Stop checkout
      }
    }

    if (authProvider.currentUser == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('User tidak ditemukan')));
      return;
    }

    setState(() => _isProcessing = true);

    try {
      // Check if Supabase is initialized
      if (!supabaseService.isInitialized) {
        throw Exception('Sistem belum terhubung ke server');
      }

      // Calculate totals
      double totalAmount = _selectedPaymentMethod == 'GRATIS'
          ? 0
          : cartProvider.totalAmount;
      final totalHpp = cartProvider.totalHpp;
      final totalBonus = _selectedPaymentMethod == 'GRATIS'
          ? 0.0
          : (totalAmount * 0.05); // 5% bonus
      final profit = totalAmount - totalHpp;

      // Prepare sale items
      final items = cartProvider.items
          .map(
            (item) => {
              'product_id': item.product.id,
              'product_name': item.product.name,
              'quantity': item.quantity,
              'unit_price': item.product.price,
              'hpp': item.product.hpp ?? 0,
            },
          )
          .toList();

      // Capture outletId early to avoid using BuildContext after awaits
      final outletId = authProvider.currentUser!.outletId;
      final checkoutTimestamp = supabaseService.resolveCheckoutTimestamp();

      // Re-check stock live before writing. The grid only knows the snapshot
      // from the last product refresh, so a cart can still hold more units
      // than the outlet has left; block here instead of booking an oversell.
      var startHour = 4;
      try {
        startHour = await supabaseService.getBusinessDayStartHour(
          outletId: outletId,
        );
      } catch (_) {}
      final businessDate = supabaseService.resolveBusinessDayDate(
        DateTime.now(),
        businessDayStartHour: startHour,
      );
      final remaining = await supabaseService.getRemainingStockByProduct(
        outletId: outletId,
        businessDate: businessDate,
      );
      if (remaining != null) {
        final requested = <String, int>{};
        final names = <String, String>{};
        for (final cartItem in cartProvider.items) {
          requested[cartItem.product.id] =
              (requested[cartItem.product.id] ?? 0) + cartItem.quantity;
          names[cartItem.product.id] = cartItem.product.name;
        }
        final overages = findStockOverages(
          requestedByProduct: requested,
          remainingByProduct: remaining,
        );
        if (overages.isNotEmpty) {
          final lines = overages
              .map((o) {
                final name = names[o.productId] ?? 'Produk';
                final left = o.allowed > 0 ? o.allowed : 0;
                return '• $name: diminta ${o.requested}, sisa $left';
              })
              .join('\n');
          if (mounted) {
            setState(() => _isProcessing = false);
            await showDialog<void>(
              context: context,
              builder: (dialogContext) => AlertDialog(
                title: const Text('Stok Tidak Cukup'),
                content: Text(
                  'Jumlah pesanan melebihi stok hari ini:\n\n$lines\n\n'
                  'Kurangi jumlah di keranjang dulu.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    child: const Text('OK'),
                  ),
                ],
              ),
            );
          }
          return;
        }
      }

      // Create sale in POS system
      if (_selectedPaymentMethod == 'GRATIS') {}

      final saleId = _pendingSaleId ??= const Uuid().v4();

      await supabaseService.createSale(
        outletId: outletId,
        baristaId: authProvider.currentUser!.id,
        paymentMethod: _selectedPaymentMethod,
        totalAmount: totalAmount,
        totalHpp: totalHpp,
        totalBonus: totalBonus,
        profit: profit,
        items: items,
        createdAt: checkoutTimestamp,
        saleId: saleId,
      );

      // The sale is committed; a later retry must start a new one.
      _pendingSaleId = null;

      // Record sales to warehouse system (sales_records table)
      // This tracks batch sales for inventory management

      try {
        // Get available batches for this outlet
        final batches = await supabaseService.getAvailableBatches(
          authProvider.currentUser!.outletId,
        );

        if (batches.isEmpty) {
        } else {
          // Record sales for each product in cart to matching batch
          for (final cartItem in cartProvider.items) {
            // Find batch with matching product
            Map<String, dynamic>? matchingBatch;
            for (final batch in batches) {
              if (batch['product_id'] == cartItem.product.id &&
                  batch['quantity'] >= cartItem.quantity) {
                matchingBatch = batch;
                break;
              }
            }

            if (matchingBatch != null) {
              // Build notes with gratis reason if applicable
              String notes =
                  'Penjualan dari POS - ${cartItem.product.name} - Payment: $_selectedPaymentMethod';
              if (_selectedPaymentMethod == 'GRATIS') {
                notes += ' - Alasan: $_gratiReason';
              }

              await supabaseService.recordSaleToWarehouse(
                batchId: matchingBatch['id'] as String,
                outletId: outletId,
                quantitySold: cartItem.quantity,
                saleDate: checkoutTimestamp,
                notes: notes,
              );

              // Update batch quantity (reduce stock)
              await supabaseService.updateBatchQuantity(
                batchId: matchingBatch['id'] as String,
                quantitySold: cartItem.quantity,
              );
            } else {}
          }
        }
      } catch (e) {
        // Don't fail checkout if warehouse recording fails - it's a secondary system
      }

      // Perform UI/context work in a guarded helper to avoid using
      // BuildContext across async gaps.
      await _afterCheckoutCleanup(outletId, cartProvider);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error: ${e.toString()}')));
        setState(() => _isProcessing = false);
      }
    } finally {
      if (mounted) {
        // Make sure to reset processing state if not already done in catch
        if (_isProcessing) {
          setState(() => _isProcessing = false);
        }
      }
    }
  }

  Future<void> _afterCheckoutCleanup(
    String outletId,
    CartProvider cartProvider,
  ) async {
    if (!mounted) return;

    // Best-effort product refresh
    try {
      final productProvider = context.read<ProductProvider>();
      await productProvider.loadProductsWithStock(outletId);
    } catch (e) {
      // ignore - best effort
    }

    // Clear cart
    cartProvider.clear();

    if (!mounted) return;

    // Show success
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('✅ Transaksi berhasil')));

    // Add small delay to ensure data is persisted before refresh
    await Future.delayed(const Duration(milliseconds: 500));

    if (!mounted) return;

    // Close dialog and navigate to ordering tab
    if (Navigator.canPop(context)) {
      Navigator.pop(context);
      // Go to ordering tab (index 0) to start new order
      tabController?.animateTo(0);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Consumer<CartProvider>(
        builder: (context, cartProvider, _) {
          return SingleChildScrollView(
            child: Container(
              padding: EdgeInsets.only(
                left: 24,
                right: 24,
                top: 24,
                bottom: MediaQuery.of(context).viewInsets.bottom + 24,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Header
                  const Text(
                    'Konfirmasi Checkout',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 24),
                  // Order Summary
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: AppColors.background,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.altSurface),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Ringkasan Pesanan',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Item:'),
                            Text('${cartProvider.totalQuantity}'),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Total Harga:'),
                            Text(
                              NumberFormatter.formatRupiah(
                                cartProvider.totalAmount,
                              ),
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        // HPP and Profit are hidden for outlet staff but still calculated and stored
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  // Payment Method
                  const Text(
                    'Metode Pembayaran',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                  ),
                  const SizedBox(height: 12),
                  Column(
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(
                                _selectedPaymentMethod == 'CASH'
                                    ? Icons.radio_button_checked
                                    : Icons.radio_button_unchecked,
                                color: AppColors.primary,
                              ),
                              title: const Text('Cash'),
                              onTap: _isProcessing
                                  ? null
                                  : () => setState(
                                      () => _selectedPaymentMethod = 'CASH',
                                    ),
                            ),
                          ),
                          Expanded(
                            child: ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(
                                _selectedPaymentMethod == 'QRIS'
                                    ? Icons.radio_button_checked
                                    : Icons.radio_button_unchecked,
                                color: AppColors.primary,
                              ),
                              title: const Text('QRIS'),
                              onTap: _isProcessing
                                  ? null
                                  : () => setState(
                                      () => _selectedPaymentMethod = 'QRIS',
                                    ),
                            ),
                          ),
                        ],
                      ),
                      // Gratis button - only for barista
                      if (context.read<AuthProvider>().currentUser?.role ==
                          'barista')
                        Container(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Column(
                            children: [
                              ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(
                                  _selectedPaymentMethod == 'GRATIS'
                                      ? Icons.radio_button_checked
                                      : Icons.radio_button_unchecked,
                                  color: AppColors.primary,
                                ),
                                title: Row(
                                  children: [
                                    const Text('Gratis'),
                                    if (_selectedPaymentMethod == 'GRATIS')
                                      Text(
                                        ' - ${_gratiReason.isNotEmpty ? _gratiReason : "(Pilih alasan)"}',
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontStyle: FontStyle.italic,
                                        ),
                                      ),
                                  ],
                                ),
                                onTap: _isProcessing
                                    ? null
                                    : () async {
                                        if (!mounted) return;
                                        setState(
                                          () =>
                                              _selectedPaymentMethod = 'GRATIS',
                                        );
                                        await _checkMonthlyGratisLimit();
                                        if (!mounted) return;
                                        await _showGratisReasonDialog();
                                      },
                              ),
                              // Warning message
                              if (_selectedPaymentMethod == 'GRATIS' &&
                                  _warningMessage.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(
                                    left: 16,
                                    top: 4,
                                  ),
                                  child: Text(
                                    _warningMessage,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: _showWarning
                                          ? Colors.red[400]
                                          : Colors.green[400],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  // Buttons
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _isProcessing
                              ? null
                              : () {
                                  Navigator.pop(context);
                                },
                          child: const Text('Batal'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: ElevatedButton(
                          onPressed: _isProcessing ? null : _handleCheckout,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primary,
                          ),
                          child: _isProcessing
                              ? const SizedBox(
                                  height: 20,
                                  width: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    valueColor: AlwaysStoppedAnimation<Color>(
                                      Colors.white,
                                    ),
                                  ),
                                )
                              : const Text(
                                  'Checkout',
                                  style: TextStyle(color: Colors.white),
                                ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
