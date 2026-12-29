import 'dart:convert';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

import '../config/api_config.dart';
import 'notification_store.dart';
import 'storage_service.dart'; // ✅ NUEVO: AppSession para los helpers de topics

class PushService {
  static final FirebaseMessaging _fm = FirebaseMessaging.instance;

  // ======================================================
// Handler para mensajes cuando la app está terminada
// (ANDROID / iOS)
// ======================================================
@pragma('vm:entry-point')
static Future<void> firebaseMessagingBackgroundHandler(
  RemoteMessage message,
) async {
  debugPrint('[FCM:bg] ${message.messageId} data=${message.data}');

  try {
    final notif = message.notification;

    if (notif != null) {
      await NotificationStore.instance.agregar(
        AppNotification(
          titulo: notif.title ?? 'SIN TITULO',
          mensaje: notif.body ?? 'SIN MENSAJE',
          fecha: DateTime.now(),
          idNotificacion: message.data['notificacionId']?.toString(),
        ),
      );

      debugPrint('✅ Notificación guardada en background');
    } else {
      debugPrint('⚠️ message.notification es NULL');

      // 🔥 fallback por si viene como DATA (muy importante)
      final data = message.data;

      if (data.isNotEmpty) {
        await NotificationStore.instance.agregar(
          AppNotification(
            titulo: data['title'] ?? 'SIN TITULO',
            mensaje: data['body'] ?? 'SIN MENSAJE',
            fecha: DateTime.now(),
          ),
        );

        debugPrint('✅ Notificación guardada desde DATA');
      }
    }
  } catch (e) {
    debugPrint('❌ Error en background handler: $e');
  }
}

  // ======================================================
  // Inicialización general de FCM
  // ======================================================
  static Future<void> init() async {
    // 🔴 En WEB no inicializamos Messaging
    if (kIsWeb) {
      debugPrint('[FCM] Web detectado: init() ignorado');
      return;
    }

    // iOS / Android 13+: pedir permisos
    final settings = await _fm.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );

    debugPrint('[FCM] permission: ${settings.authorizationStatus}');

    // iOS: mostrar notificación también en foreground (opcional)
    await _fm.setForegroundNotificationPresentationOptions(
      alert: true,
      badge: true,
      sound: true,
    );
  }

  // ======================================================
  // Suscribirse a un club (TOPICS)
  // ======================================================
static Future<void> subscribeToClub(String clubId) async {
    // 🔴 Firebase Web NO soporta subscribeToTopic
    if (kIsWeb) {
      debugPrint('[FCM] Web: subscribeToClub ignorado (club_$clubId)');
      return;
    }

    final topic = 'club_$clubId';

    // ✅ En iOS, subscribeToTopic falla silenciosamente si el token
    // de APNs todavía no está registrado. Esperamos a que esté listo
    // (hasta 5 segundos) antes de intentar la suscripción.
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      try {
        String? apnsToken = await _fm.getAPNSToken();
        var intentos = 0;
        while (apnsToken == null && intentos < 10) {
          await Future.delayed(const Duration(milliseconds: 500));
          apnsToken = await _fm.getAPNSToken();
          intentos++;
        }
        debugPrint('[FCM] APNs token listo: ${apnsToken != null} (intentos=$intentos)');
      } catch (e) {
        debugPrint('[FCM] Error esperando APNs token: $e');
      }
    }

    try {
      await _fm.subscribeToTopic(topic);
      debugPrint('[FCM] subscribed topic=$topic');
    } catch (e) {
      debugPrint('FCM ERROR al suscribir a $topic: $e');
    }
  }

  // ======================================================
  // Desuscribirse de un club
  // ======================================================
  static Future<void> unsubscribeFromClub(String clubId) async {
    // 🔴 Firebase Web NO soporta unsubscribeFromTopic
    if (kIsWeb) {
      debugPrint('[FCM] Web: unsubscribeFromClub ignorado (club_$clubId)');
      return;
    }

    final topic = 'club_$clubId';
    await _fm.unsubscribeFromTopic(topic);
    debugPrint('[FCM] unsubscribed topic=$topic');
  }

  // ======================================================
  // ⚠️ IMPORTANTE: normalizeForTopic() debe ser un espejo EXACTO
  // de slugForTopic() en backend/src/routes/notificacionesRoutes.js.
  // Si se modifica una función, hay que modificar la otra igual,
  // sino los nombres de topic no van a coincidir y los push
  // segmentados van a dejar de llegar.
  // ======================================================
  static String normalizeForTopic(String? value) {
    final v = value ?? '';

    const Map<String, String> _acentos = {
      'á': 'a', 'à': 'a', 'ä': 'a', 'â': 'a', 'ã': 'a',
      'é': 'e', 'è': 'e', 'ë': 'e', 'ê': 'e',
      'í': 'i', 'ì': 'i', 'ï': 'i', 'î': 'i',
      'ó': 'o', 'ò': 'o', 'ö': 'o', 'ô': 'o', 'õ': 'o',
      'ú': 'u', 'ù': 'u', 'ü': 'u', 'û': 'u',
      'ñ': 'n', 'ç': 'c',
      'Á': 'a', 'À': 'a', 'Ä': 'a', 'Â': 'a', 'Ã': 'a',
      'É': 'e', 'È': 'e', 'Ë': 'e', 'Ê': 'e',
      'Í': 'i', 'Ì': 'i', 'Ï': 'i', 'Î': 'i',
      'Ó': 'o', 'Ò': 'o', 'Ö': 'o', 'Ô': 'o', 'Õ': 'o',
      'Ú': 'u', 'Ù': 'u', 'Ü': 'u', 'Û': 'u',
      'Ñ': 'n', 'Ç': 'c',
    };

    final sinAcentos = v.split('').map((ch) => _acentos[ch] ?? ch).join();

    var out = sinAcentos.toLowerCase();
    out = out.replaceAll(RegExp(r'[^a-z0-9]+'), '_');
    out = out.replaceAll(RegExp(r'^_+|_+$'), '');
    if (out.length > 60) out = out.substring(0, 60);

    return out;
  }

  // ======================================================
  // Helpers internos: nombres de topic (deben coincidir 1:1
  // con buildFcmTarget() del backend)
  // ======================================================
  static String _topicActividad(String clubId, String actividad) =>
      'club_${clubId}_act_${normalizeForTopic(actividad)}';

  static String _topicCategoria(String clubId, String categoria) =>
      'club_${clubId}_cat_${normalizeForTopic(categoria)}';

  static String _topicAnio(String clubId, String anio) =>
      'club_${clubId}_anio_${normalizeForTopic(anio)}';

  static String _topicFaltaPago(String clubId) => 'club_${clubId}_faltapago';

  // ✅ NUEVO (Tienda Online, paso 6): topic personal del socio, usado para
  // avisos 1 a 1 (ej: "tu reserva fue aceptada/rechazada"), que no
  // corresponden a ninguno de los topics segmentados de arriba.
  // ⚠️ Debe coincidir exactamente con topicSocio() en
  // backend/src/services/notificacionesService.js.
  static String _topicSocio(String clubId, String socioId) =>
      'club_${clubId}_socio_$socioId';

  // ======================================================
  // Suscripción / desuscripción genérica (con manejo de
  // kIsWeb y errores, igual que subscribeToClub)
  // ======================================================
  static Future<void> _subscribe(String topic) async {
    if (kIsWeb) {
      debugPrint('[FCM] Web: subscribe ignorado ($topic)');
      return;
    }
    try {
      await _fm.subscribeToTopic(topic);
      debugPrint('[FCM] subscribed topic=$topic');
    } catch (e) {
      debugPrint('FCM ERROR (subscribe $topic): $e');
    }
  }

  static Future<void> _unsubscribe(String topic) async {
    if (kIsWeb) {
      debugPrint('[FCM] Web: unsubscribe ignorado ($topic)');
      return;
    }
    try {
      await _fm.unsubscribeFromTopic(topic);
      debugPrint('[FCM] unsubscribed topic=$topic');
    } catch (e) {
      debugPrint('FCM ERROR (unsubscribe $topic): $e');
    }
  }

  // ======================================================
  // Por Actividad
  // ======================================================
  static Future<void> subscribeToActividad(String clubId, String actividad) =>
      _subscribe(_topicActividad(clubId, actividad));

  static Future<void> unsubscribeFromActividad(
    String clubId,
    String actividad,
  ) => _unsubscribe(_topicActividad(clubId, actividad));

  // ======================================================
  // Por Categoría
  // ======================================================
  static Future<void> subscribeToCategoria(String clubId, String categoria) =>
      _subscribe(_topicCategoria(clubId, categoria));

  static Future<void> unsubscribeFromCategoria(
    String clubId,
    String categoria,
  ) => _unsubscribe(_topicCategoria(clubId, categoria));

  // ======================================================
  // Por Año de nacimiento
  // ======================================================
  static Future<void> subscribeToAnioNacimiento(String clubId, String anio) =>
      _subscribe(_topicAnio(clubId, anio));

  static Future<void> unsubscribeFromAnioNacimiento(
    String clubId,
    String anio,
  ) => _unsubscribe(_topicAnio(clubId, anio));

  // ======================================================
  // Falta de pago
  // ======================================================
  static Future<void> subscribeToFaltaPago(String clubId) =>
      _subscribe(_topicFaltaPago(clubId));

  static Future<void> unsubscribeFromFaltaPago(String clubId) =>
      _unsubscribe(_topicFaltaPago(clubId));

  // ======================================================
  // ✅ NUEVO (Tienda Online, paso 6): topic personal por socio
  // ======================================================
  static Future<void> subscribeToSocio(String clubId, String socioId) =>
      _subscribe(_topicSocio(clubId, socioId));

  static Future<void> unsubscribeFromSocio(String clubId, String socioId) =>
      _unsubscribe(_topicSocio(clubId, socioId));

  // ======================================================
  // Sincroniza TODOS los topics segmentados del socio de una
  // sola vez. Se llama después del login, en el cold start
  // (main.dart) y cada vez que se re-sincroniza la sesión
  // (por ej. junto con el chequeo de expiración de 8hs).
  //
  // actividad / categoria / anioNacimiento pueden venir null
  // si el socio no tiene ese dato cargado.
  // ======================================================
  static Future<void> syncTopicsForSocio({
    required String clubId,
    required String socioId,
    String? actividad,
    String? categoria,
    String? anioNacimiento,
    required bool enFaltaPago,
  }) async {
    // club_$clubId (todos) siempre suscripto.
    // Va primero y solo: en iOS espera a que esté listo el token de APNs.
    await subscribeToClub(clubId);

    // ⚡ El resto de las suscripciones se hacen EN PARALELO (antes eran una atrás de otra,
    // y cada una es un viaje de red a Firebase). _subscribe/_unsubscribe nunca lanzan.
    await Future.wait(<Future<void>>[
      // ✅ NUEVO (Tienda Online, paso 6): topic personal, siempre suscripto
      // si hay socioId (para recibir avisos de reservas de tienda, etc.)
      if (socioId.trim().isNotEmpty) subscribeToSocio(clubId, socioId),
      if (actividad != null && actividad.trim().isNotEmpty)
        subscribeToActividad(clubId, actividad),
      if (categoria != null && categoria.trim().isNotEmpty)
        subscribeToCategoria(clubId, categoria),
      if (anioNacimiento != null && anioNacimiento.trim().isNotEmpty)
        subscribeToAnioNacimiento(clubId, anioNacimiento),
      if (enFaltaPago)
        subscribeToFaltaPago(clubId)
      else
        unsubscribeFromFaltaPago(clubId),
    ]);
  }

  // ======================================================
  // ✅ NUEVO: baja de TODOS los topics de un socio en este celular.
  // Se usa en el logout manual y al "Cambiar de socio", para que el
  // celular no siga recibiendo push del socio anterior (ej: falta de pago).
  // Nunca falla ni bloquea más de 6 segundos.
  // ======================================================
  static Future<void> unsubscribeAllForSession(AppSession session) async {
    if (kIsWeb) return;
    try {
      final socio = session.socioObj;
      final clubId = session.clubObj.id;
      final act = socio.actividad;
      final cat = socio.categoria;
      final anio = socio.anioNacimiento == '—' ? null : socio.anioNacimiento;

      final topics = <String>[
        'club_$clubId',
        _topicFaltaPago(clubId),
        if (socio.id.trim().isNotEmpty) _topicSocio(clubId, socio.id),
        if (act.trim().isNotEmpty) _topicActividad(clubId, act),
        if (cat.trim().isNotEmpty) _topicCategoria(clubId, cat),
        if (anio != null && anio.trim().isNotEmpty) _topicAnio(clubId, anio),
      ];

      await Future.wait(topics.map(_unsubscribe))
          .timeout(const Duration(seconds: 6));
    } catch (e) {
      debugPrint('FCM ERROR (unsubscribeAllForSession): $e');
    }
  }

  // ======================================================
  // 🔔 Registro del celular en el servidor (envío directo y auditable).
  // El servidor guarda el identificador de push (token FCM) de ESTE celular para el socio de
  // la sesión; así puede mandarle los avisos directo y saber cuántos celulares los aceptaron,
  // sin depender de que el celular siga suscripto al grupo del club.
  // Nunca lanza ni bloquea la app: si falla, se reintenta en la próxima apertura.
  // ======================================================
  static Future<String?> _obtenerTokenFcm() async {
    if (kIsWeb) return null;
    try {
      // En iOS el token de APNs tarda un momento en estar listo
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        String? apns = await _fm.getAPNSToken();
        var intentos = 0;
        while (apns == null && intentos < 10) {
          await Future.delayed(const Duration(milliseconds: 500));
          apns = await _fm.getAPNSToken();
          intentos++;
        }
        if (apns == null) return null;
      }
      return await _fm.getToken();
    } catch (e) {
      debugPrint('[FCM] No se pudo obtener el token: $e');
      return null;
    }
  }

  static Future<void> registrarDispositivo(AppSession session) async {
    if (kIsWeb) return;
    try {
      final token = await _obtenerTokenFcm();
      if (token == null || token.isEmpty) return;

      final info = await PackageInfo.fromPlatform();
      final plataforma =
          defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';

      final res = await http
          .post(
            Uri.parse('${ApiConfig.baseUrl}/app/dispositivos'),
            headers: {
              'Authorization': 'Bearer ${session.token}',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'token': token,
              'plataforma': plataforma,
              'app_version': '${info.version}+${info.buildNumber}',
            }),
          )
          .timeout(const Duration(seconds: 10));

      debugPrint('[FCM] registro de dispositivo: HTTP ${res.statusCode}');
    } catch (e) {
      debugPrint('[FCM] No se pudo registrar el dispositivo: $e');
    }
  }

  /// Cierre de sesión manual: este celular deja de recibir los avisos del socio.
  static Future<void> darDeBajaDispositivo(AppSession session) async {
    if (kIsWeb) return;
    try {
      final token = await _fm.getToken();
      if (token == null || token.isEmpty) return;

      await http
          .post(
            Uri.parse('${ApiConfig.baseUrl}/app/dispositivos/baja'),
            headers: {
              'Authorization': 'Bearer ${session.token}',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'token': token}),
          )
          .timeout(const Duration(seconds: 6));
    } catch (e) {
      debugPrint('[FCM] No se pudo dar de baja el dispositivo: $e');
    }
  }

  static bool _escuchandoCambioDeToken = false;

  /// Si Firebase renueva el identificador del celular, se vuelve a registrar solo.
  static void escucharCambioDeToken(Future<AppSession?> Function() cargarSesion) {
    if (kIsWeb || _escuchandoCambioDeToken) return;
    _escuchandoCambioDeToken = true;
    _fm.onTokenRefresh.listen((_) async {
      final session = await cargarSesion();
      if (session != null) await registrarDispositivo(session);
    });
  }

  // ✅ NUEVO: mismo sync que ya se hace en login, pero tomando una AppSession
  static Future<void> syncTopicsForSession(AppSession session) {
    final socio = session.socioObj;
    return syncTopicsForSocio(
      clubId: session.clubObj.id,
      socioId: socio.id,
      actividad: socio.actividad,
      categoria: socio.categoria,
      anioNacimiento: socio.anioNacimiento == '—' ? null : socio.anioNacimiento,
      enFaltaPago: !socio.alDia,
    );
  }
}
