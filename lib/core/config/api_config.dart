class ApiConfig {
  /// Base URL de tu backend en producción
  /// Importante: sin "www" para evitar redirects en CORS (preflight)
  static const String baseUrl = 'https://todosobremiclub.com.ar';

/// Endpoint de login de la app (socios)
  static const String appLogin = '/app/login';

  /// 🔒 Código de 4 dígitos (segundo paso del login de socios)
  static const String appPinCrear = '/app/pin/crear';
  static const String appPinVerificar = '/app/pin/verificar';
  static String get appPinCrearUrl => '$baseUrl$appPinCrear';
  static String get appPinVerificarUrl => '$baseUrl$appPinVerificar';

  /// URL completa del login (por si la querés usar directo)
  static String get appLoginUrl => '$baseUrl$appLogin';

  /// Endpoint de login de administradores (mismo que usa la web de gestión)
  static const String adminLogin = '/auth/login';

  /// URL completa del login de administradores
  static String get adminLoginUrl => '$baseUrl$adminLogin';
  /// Transferencias - App Socio
  static const String transferStart = '/app/payments/transfer/start';
  static const String transferProof = '/app/payments/transfer/proof';
  static const String transferConfig = '/app/club/transferencia-config';

  /// Mercado Pago - App Socio
  /// :clubId se reemplaza en tiempo de ejecución
  static const String mpPreference = '/mp/preference';

  /// URLs completas
  static String get transferStartUrl => '$baseUrl$transferStart';
  static String get transferProofUrl => '$baseUrl$transferProof';
  static String get transferConfigUrl => '$baseUrl$transferConfig';
  static String mpPreferenceUrl(String clubId) => '$baseUrl$mpPreference/$clubId';

  /// Config remota de la app (versión mínima para forzar actualización)
  static const String appConfig = '/app/config';
  static String get appConfigUrl => '$baseUrl$appConfig';
}