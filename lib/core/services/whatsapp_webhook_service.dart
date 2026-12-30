import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Sends booking confirmation / cancellation events to the n8n WhatsApp
/// automation webhook (`https://jashgodhasara06.app.n8n.cloud/webhook/nupur-booking-whatsapp`).
class WhatsappWebhookService {
  WhatsappWebhookService._();

  static const String webhookUrl =
      'https://jashgodhasara06.app.n8n.cloud/webhook/nupur-booking-whatsapp';

  /// Normalizes Indian mobile numbers to `91XXXXXXXXXX` format.
  /// Returns empty string if no valid digits are present.
  static String normalizeWhatsAppPhone(String rawPhone) {
    final digits = rawPhone.replaceAll(RegExp(r'\D'), '');
    if (digits.isEmpty) return '';
    if (digits.length == 10) return '91$digits';
    if (digits.startsWith('0') && digits.length == 11) {
      return '91${digits.substring(1)}';
    }
    return digits;
  }

  /// Sends a single booking status event (`confirmed` or `not_confirmed`)
  /// to the n8n webhook. Returns `true` when HTTP 2xx is received.
  static Future<bool> sendBookingStatusWebhook({
    required String bookingId,
    required String clientName,
    required String clientPhone,
    required String parlourName,
    required String bookingDate,
    required String bookingTime,
    required String serviceName,
    required bool isConfirmed,
    http.Client? client,
  }) async {
    final normalizedPhone = normalizeWhatsAppPhone(clientPhone);
    if (normalizedPhone.isEmpty) return false;

    final httpClient = client ?? http.Client();
    try {
      final res = await httpClient
          .post(
            Uri.parse(webhookUrl),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'booking_id': bookingId.trim(),
              'client_name': clientName.trim(),
              'client_whatsapp': normalizedPhone,
              'parlour_name': parlourName.trim(),
              'booking_date': bookingDate.trim(),
              'booking_time': bookingTime.trim(),
              'service_name': serviceName.trim(),
              'status': isConfirmed ? 'confirmed' : 'not_confirmed',
            }),
          )
          .timeout(const Duration(seconds: 8));
      return res.statusCode >= 200 && res.statusCode < 300;
    } catch (e) {
      debugPrint('n8n WhatsApp webhook error: $e');
      return false;
    } finally {
      if (client == null) {
        httpClient.close();
      }
    }
  }
}
