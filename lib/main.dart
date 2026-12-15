import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb, debugPrint;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

import 'app.dart';
import 'core/services/push_service.dart';
import 'firebase_options.dart';
import 'core/services/storage_service.dart';
import 'core/services/notification_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // ✅ Inicializar Firebase
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );

  // ✅ Inicializar store persistente de notificaciones
  await NotificationStore.instance.init();

  // ✅ Inicializar Push SOLO en mobile
  if (!kIsWeb) {
    FirebaseMessaging.onBackgroundMessage(
      PushService.firebaseMessagingBackgroundHandler,
    );

    // ⚡ Rendimiento: pedir permisos de notificaciones NO bloquea el arranque
    // (en la primera apertura espera la respuesta del usuario al cartel).
    unawaited(PushService.init().catchError((e) {
      debugPrint('[FCM] init falló: $e');
    }));

    // 🔔 Si Firebase renueva el identificador del celular, se vuelve a registrar en el servidor.
    PushService.escucharCambioDeToken(StorageService.loadSession);
  }

  // ======================================================
  // 🔔 NOTIFICACIÓN EN FOREGROUND
  // ======================================================
  FirebaseMessaging.onMessage.listen((RemoteMessage message) async {
    print("🔥 PUSH RECIBIDA (FOREGROUND)");
    print("DATA: ${message.data}");
    print("NOTIF: ${message.notification?.title}");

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

      print("✅ GUARDADA EN STORE (FOREGROUND)");
    } else {
      print("⚠️ notification es NULL");
    }
  });

  // ======================================================
  // 🔔 APP ABIERTA DESDE NOTIFICACIÓN (BACKGROUND)
  // ======================================================
  FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) async {
    print("📲 APP ABIERTA DESDE PUSH");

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

      print("✅ GUARDADA (openedApp)");
    }
  });

  // ======================================================
  // 🔔 APP ABIERTA DESDE ESTADO CERRADO
  // ======================================================
  // ⚡ Rendimiento: se procesa sin frenar el arranque (la pantalla ya se puede mostrar).
  unawaited(_procesarMensajeInicial());

  // ======================================================
  // 🚀 RUN APP
  // ======================================================
  runApp(const MyApp());

  // ⚡ Rendimiento: todo lo que sigue corre DESPUÉS de mostrar la app (antes se
  // esperaba acá —hasta 6 suscripciones de red una tras otra— con la pantalla en blanco).
  unawaited(_tareasPostArranque());
}

/// Procesa el aviso con el que se abrió la app desde estado cerrado (si lo hubo).
Future<void> _procesarMensajeInicial() async {
  try {
    final initialMessage = await FirebaseMessaging.instance.getInitialMessage();
    if (initialMessage == null) return;

    print("🚀 APP ABIERTA DESDE NOTIFICACIÓN (KILLED)");

    final notif = initialMessage.notification;
    if (notif != null) {
      await NotificationStore.instance.agregar(
        AppNotification(
          titulo: notif.title ?? 'SIN TITULO',
          mensaje: notif.body ?? 'SIN MENSAJE',
          fecha: DateTime.now(),
          idNotificacion: initialMessage.data['notificacionId']?.toString(),
        ),
      );

      print("✅ GUARDADA (initialMessage)");
    }
  } catch (e) {
    debugPrint('[FCM] getInitialMessage falló: $e');
  }
}

/// Suscripción a topics del socio (club, actividad, categoría, año de nacimiento y falta de
/// pago) + registro del celular en el servidor. Nunca lanza: si algo falla se reintenta en la
/// próxima apertura.
Future<void> _tareasPostArranque() async {
  if (kIsWeb) return;
  try {
    final session = await StorageService.loadSession();
    if (session == null) {
      print("⚠️ No hay sesión → no se suscribe a topics");
      return;
    }

    // Con la sesión vencida (8 hs) NO se sincronizan los topics: sus datos (por ej. "en falta
    // de pago") pueden estar viejos y re-suscribirían al celular a un topic que ya no
    // corresponde. Se sincroniza en el próximo login.
    final sesionVencida = await StorageService.isSessionExpired();

    // 🔔 Registrar este celular en el servidor (envío directo): con cualquier sesión guardada.
    unawaited(PushService.registrarDispositivo(session));

    if (!sesionVencida) {
      final clubId = session.club['id'].toString();
      final socioObj = session.socioObj;

      print("📡 Sincronizando topics para club_$clubId");

      await PushService.syncTopicsForSocio(
        clubId: clubId,
        socioId: socioObj.id,
        actividad: socioObj.actividad,
        categoria: socioObj.categoria,
        anioNacimiento:
            socioObj.anioNacimiento == '—' ? null : socioObj.anioNacimiento,
        enFaltaPago: !socioObj.alDia,
      );

      print("✅ Topics sincronizados para club_$clubId");
    }
  } catch (e) {
    debugPrint('[FCM] tareas post-arranque fallaron: $e');
  }
}
