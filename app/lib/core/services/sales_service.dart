import '../models/sales.dart';
import 'api_client.dart';

/// Client for /api/sales, /api/customers and /api/cash-sessions (see API/src/routes).
class SalesService {
  static Future<List<PaymentMethod>> getPaymentMethods(int locationId) async {
    final body = await ApiClient.request('GET', '/api/sales/payment-methods', query: {'location_id': locationId});
    return ApiClient.list(body, 'paymentMethods', PaymentMethod.fromJson);
  }

  /// Server-side price of a cart (voucher, discounts, PPN) without saving it.
  /// [body]: location_id, lines, voucher_code?. Returns the API's JSON (grand_total, tax_total, ...).
  static Future<Map<String, dynamic>> quote(Map<String, dynamic> body) =>
      ApiClient.request('POST', '/api/sales/quote', data: body);

  /// [body] is the full POST /api/sales payload (see API/src/routes/sales.js). It carries its own
  /// `id`, so sending it again (e.g. from the offline queue) never creates a second sale.
  static Future<SaleResult> createSale(Map<String, dynamic> body) async =>
      ApiClient.one(await ApiClient.request('POST', '/api/sales', data: body), 'sale', SaleResult.fromJson);

  /// One sale with its lines, payments and location (for showing or reprinting the receipt).
  static Future<SaleResult> getSale(String id) async =>
      ApiClient.one(await ApiClient.request('GET', '/api/sales/$id'), 'sale', SaleResult.fromJson);

  // ── customers ─────────────────────────────────────────────────────────────

  static Future<List<Customer>> searchCustomers(String query) async {
    final body = await ApiClient.request('GET', '/api/customers', query: {'search': query});
    return ApiClient.list(body, 'customers', Customer.fromJson);
  }

  // ── shifts ────────────────────────────────────────────────────────────────

  /// The signed-in cashier's active (open or closing) shift at [locationId]. The server may open
  /// one automatically when the branch has auto-open on ([CurrentShift.autoOpened]).
  static Future<CurrentShift> currentShift(int locationId) async {
    final body = await ApiClient.request('GET', '/api/cash-sessions/current', query: {'location_id': locationId});
    return CurrentShift(
      session: body['session'] is Map ? CashSession.fromJson(Map<String, dynamic>.from(body['session'] as Map)) : null,
      autoOpened: body['auto_opened'] == true,
      settings: ShiftSettings.fromJson(body['settings'] is Map ? Map<String, dynamic>.from(body['settings'] as Map) : null),
    );
  }

  static Future<CashSession> getShift(String id) async =>
      ApiClient.one(await ApiClient.request('GET', '/api/cash-sessions/$id'), 'session', CashSession.fromJson);

  static Future<CashSession> openShift({required int locationId, required double openingCash}) async {
    final body = await ApiClient.request('POST', '/api/cash-sessions', data: {'location_id': locationId, 'opening_cash': openingCash});
    return ApiClient.one(body, 'session', CashSession.fromJson);
  }

  /// Requests the close: the shift becomes `closing` and is finalized at 00:00 (cancellable until
  /// then). [immediate] finalizes now. Returns the shift and the API's message.
  static Future<(CashSession, String)> closeShift(String id, {required double countedCash, String? note, bool immediate = false}) async {
    final body = await ApiClient.request('POST', '/api/cash-sessions/$id/close', data: {
      'counted_cash': countedCash,
      if (note != null && note.isNotEmpty) 'note': note,
      if (immediate) 'immediate': true,
    });
    return (ApiClient.one(body, 'session', CashSession.fromJson), body['message']?.toString() ?? '');
  }

  /// Undoes a close request before 00:00; the same shift is open again.
  static Future<CashSession> cancelCloseShift(String id) async =>
      ApiClient.one(await ApiClient.request('POST', '/api/cash-sessions/$id/cancel-close'), 'session', CashSession.fromJson);
}
