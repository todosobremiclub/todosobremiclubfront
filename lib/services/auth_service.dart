import 'dart:convert';
import 'package:http/http.dart' as http;
import '../core/config/api_config.dart';

/// 🔒 Error del paso del código de 4 dígitos (trae el mensaje del servidor ya listo para mostrar).
class PinException implements Exception {
  final String message;
  final bool vencido; // el pin_token venció: hay que volver a escribir número y DNI
  final bool bloqueado; // demasiados intentos
  final bool necesitaCrear; // el club reseteó el código: hay que crear uno nuevo

  PinException(
    this.message, {
    this.vencido = false,
    this.bloqueado = false,
    this.necesitaCrear = false,
  });

  @override
  String toString() => message;
}

class AuthService {
  String? _token;

  String? get token => _token;

  Map<String, String> get authHeaders => {
        'Content-Type': 'application/json',
        if (_token != null) 'Authorization': 'Bearer $_token',
      };

  Future<Map<String, dynamic>> login({
    required String numeroSocio,
    required String dni,
  }) async {
    final Uri initialUrl =
        Uri.parse('${ApiConfig.baseUrl}${ApiConfig.appLogin}');

    final headers = {'Content-Type': 'application/json'};
    final body = jsonEncode({
      'numero': numeroSocio,
      'dni': dni,
      // 🔒 Avisa al servidor que esta versión de la app sabe pedir el código de 4 dígitos.
      'pin_soportado': true,
    });

    http.Response res = await http.post(
      initialUrl,
      headers: headers,
      body: body,
    );

    if ((res.statusCode == 307 || res.statusCode == 308) &&
        res.headers['location'] != null) {
      final location = res.headers['location']!;
      Uri redirectUrl;

      if (location.startsWith('http://') ||
          location.startsWith('https://')) {
        redirectUrl = Uri.parse(location);
      } else {
        redirectUrl = initialUrl.resolve(location);
      }

      res = await http.post(
        redirectUrl,
        headers: headers,
        body: body,
      );
    }

    if (res.statusCode != 200) {
      // 🔒 Si el servidor mandó un mensaje (ej: demasiados intentos), se lo mostramos al socio.
      try {
        final err = jsonDecode(res.body);
        if (err is Map && err['error'] != null) {
          throw Exception(err['error'].toString());
        }
      } on FormatException {
        // cuerpo no JSON: cae al mensaje genérico
      }
      throw Exception('Login falló (HTTP ${res.statusCode})');
    }

    final data = jsonDecode(res.body);

    if (data is! Map || data['ok'] != true) {
      throw Exception(data['error'] ?? 'Login inválido');
    }

    if (data['token'] != null) {
      _token = data['token'];
    }

    return Map<String, dynamic>.from(data);
  }

  // ======================================================
  // 🔒 Código de 4 dígitos (segundo paso del login de SOCIO)
  // Después de /app/login el servidor entrega un pin_token; con él y el código se obtiene
  // la sesión completa ({ ok, token, socio, club }).
  // ======================================================
  Future<Map<String, dynamic>> crearPin({
    required String pinToken,
    required String pin,
  }) =>
      _postPin(ApiConfig.appPinCrearUrl, pinToken, pin);

  Future<Map<String, dynamic>> verificarPin({
    required String pinToken,
    required String pin,
  }) =>
      _postPin(ApiConfig.appPinVerificarUrl, pinToken, pin);

  Future<Map<String, dynamic>> _postPin(
    String url,
    String pinToken,
    String pin,
  ) async {
    final Uri initialUrl = Uri.parse(url);
    final headers = {'Content-Type': 'application/json'};
    final body = jsonEncode({'pin_token': pinToken, 'pin': pin});

    http.Response res = await http.post(initialUrl, headers: headers, body: body);

    if ((res.statusCode == 307 || res.statusCode == 308) &&
        res.headers['location'] != null) {
      res = await http.post(
        initialUrl.resolve(res.headers['location']!),
        headers: headers,
        body: body,
      );
    }

    Map<String, dynamic> data;
    try {
      data = Map<String, dynamic>.from(jsonDecode(res.body) as Map);
    } catch (_) {
      throw PinException('No se pudo conectar. Probá de nuevo (HTTP ${res.statusCode}).');
    }

    if (res.statusCode != 200 || data['ok'] != true) {
      throw PinException(
        (data['error'] ?? 'No se pudo validar el código').toString(),
        vencido: data['vencido'] == true,
        bloqueado: data['bloqueado'] == true,
        necesitaCrear: data['necesita_crear'] == true,
      );
    }

    if (data['token'] != null) {
      _token = data['token'];
    }

    return data;
  }

  // ======================================================
  // Login de ADMINISTRADOR (email + password)
  // Mismo endpoint /auth/login que usa la web de gestión.
  // ======================================================
  Future<Map<String, dynamic>> loginAdmin({
    required String email,
    required String password,
  }) async {
    final Uri url = Uri.parse(ApiConfig.adminLoginUrl);

    final res = await http.post(
      url,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'email': email,
        'password': password,
      }),
    );

    Map<String, dynamic> data;
    try {
      data = jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      throw Exception('Respuesta inválida del servidor (HTTP ${res.statusCode})');
    }

    if (res.statusCode != 200 || data['ok'] != true) {
      throw Exception(data['error'] ?? 'Credenciales incorrectas');
    }

    if (data['token'] != null) {
      _token = data['token'];
    }

    return data;
  }
}