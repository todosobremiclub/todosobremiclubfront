import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/auth_service.dart';
import '../../core/services/storage_service.dart';
import '../../core/services/push_service.dart'; // ✅ NUEVO: FCM topic subscribe
import '../../core/config/app_theme.dart'; // 👈 tema dinámico del club (reemplaza el import de app.dart)
import '../home/home_screen.dart'; // 👈 pantalla de socio (reemplaza el import de app.dart)
import '../admin/admin_home_screen.dart'; // ✅ NUEVO: pantalla de administración
import 'pin_screen.dart'; // 🔒 NUEVO: código de 4 dígitos (segundo paso)

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final TextEditingController _numeroController = TextEditingController();
  final TextEditingController _dniController = TextEditingController();

  final AuthService _authService = AuthService();
  bool _loading = false;

  // ✅ NUEVO: toggle socio / administrador
  bool _isAdminMode = false;

  // ✅ NUEVO: "Recordarme" (disponible en login de socio Y de administrador,
  // cada uno con sus propios datos guardados — ver StorageService)
  bool _recordarme = false;

  @override
  void initState() {
    super.initState();
    _cargarCredencialesRecordadas();
  }

  /// Carga las credenciales recordadas del modo actual (socio o admin).
  /// Se llama al abrir la pantalla y cada vez que se cambia de modo.
  Future<void> _cargarCredencialesRecordadas() async {
    final recordadas = _isAdminMode
        ? await StorageService.loadRememberedAdminCredentials()
        : await StorageService.loadRememberedCredentials();

    if (!mounted) return;

    if (recordadas == null) {
      setState(() => _recordarme = false);
      return;
    }

    setState(() {
      _numeroController.text = recordadas.usuario;
      _dniController.text = recordadas.contrasena;
      _recordarme = true;
    });
  }

  void _toggleAdminMode() {
    setState(() {
      _isAdminMode = !_isAdminMode;
      _numeroController.clear();
      _dniController.clear();
      _recordarme = false;
    });

    // Al cambiar de modo, si el modo al que se pasa tiene datos
    // recordados, los mostramos (se habían borrado al limpiar los
    // controllers arriba).
    _cargarCredencialesRecordadas();
  }

  Future<void> _login() async {
    if (_isAdminMode) {
      await _loginAdmin();
    } else {
      await _loginSocio();
    }
  }

  // ======================================================
  // Login SOCIO (flujo original, sin cambios de lógica)
  // ======================================================
  Future<void> _loginSocio() async {
    final usuario = _numeroController.text.trim();
    final contrasena = _dniController.text.trim();

    if (usuario.isEmpty || contrasena.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Completá número de socio y DNI')),
      );
      return;
    }

    setState(() => _loading = true);

    try {
      final data = await _authService.login(
        numeroSocio: usuario,
        dni: contrasena,
      );

      // 🔒 NUEVO: segundo paso. Si el servidor pide el código de 4 dígitos, todavía NO hay
      // sesión: se abre la pantalla del código y de ahí vuelve la sesión completa.
      Map<String, dynamic> sesionData = data;
      if (data['requiere_pin'] == true) {
        if (!mounted) return;
        final resultado = await Navigator.push<Map<String, dynamic>>(
          context,
          MaterialPageRoute(
            builder: (_) => PinScreen(
              authService: _authService,
              pinToken: (data['pin_token'] ?? '').toString(),
              pinConfigurado: data['pin_configurado'] == true,
              numeroSocio: usuario,
            ),
          ),
        );
        if (resultado == null) return; // volvió atrás sin completar el código
        sesionData = resultado;
      }

      final token = sesionData['token'] as String?;
      final socio = sesionData['socio'] as Map<String, dynamic>?;
      final club = sesionData['club'] as Map<String, dynamic>?;

      if (token == null || socio == null || club == null) {
        throw Exception(
          'Respuesta inválida del servidor (faltan token/socio/club)',
        );
      }

      await StorageService.saveSession(
        token: token,
        socio: socio,
        club: club,
      );

      // ✅ NUEVO: "Recordarme" — guarda o borra usuario/contraseña según
      // haya quedado marcado el checkbox, para prellenar el próximo login.
      if (_recordarme) {
        await StorageService.saveRememberedCredentials(
          usuario: usuario,
          contrasena: contrasena,
        );
      } else {
        await StorageService.clearRememberedCredentials();
      }

      final session = await StorageService.loadSession();
      if (session == null) {
        throw Exception('No se pudo recuperar la sesión después del login');
      }

      final socioObj = session.socioObj;
      // ⚡ Rendimiento: las suscripciones a topics de push se hacen en segundo plano.
      // Antes se esperaban (varias llamadas a Firebase seguidas) y el socio veía el login
      // "colgado" varios segundos antes de entrar a la app.
      unawaited(
        PushService.syncTopicsForSocio(
          clubId: session.clubObj.id,
          socioId: socioObj.id,
          actividad: socioObj.actividad,
          categoria: socioObj.categoria,
          anioNacimiento:
              socioObj.anioNacimiento == '—' ? null : socioObj.anioNacimiento,
          enFaltaPago: !socioObj.alDia,
        ).catchError((Object e) {
          debugPrint('FCM ERROR (sync topics tras login): $e');
        }),
      );

      // 🔔 Registrar este celular en el servidor (envío directo). Sin esperar: no demora el login.
      PushService.registrarDispositivo(session);

      if (!mounted) return;

      // ⚠️ IMPORTANTE: antes acá se navegaba a `const MyApp()` (el widget
      // raíz de toda la app). Eso montaba un SEGUNDO `MaterialApp` con el
      // mismo `navigatorKey: SessionService.navigatorKey` que ya tiene
      // asignado el `MaterialApp` original (el de `main.dart`, que sigue
      // vivo debajo de este Navigator mientras tanto) — un GlobalKey no
      // puede estar en dos widgets del árbol a la vez. Eso disparaba
      // "Duplicate GlobalKey detected in widget tree" y corrompía el árbol
      // de widgets (visible como pantalla roja apenas logueaba en Flutter
      // Web; en el celular, en modo release, estos asserts se eliminan del
      // build así que no se veía el error, pero el problema de fondo
      // existía igual). La solución es navegar directo a HomeScreen (igual
      // que ya hace el login de administrador más abajo con
      // AdminHomeScreen) y aplicarle el tema del club con un Theme(...)
      // local, sin crear un MaterialApp/Navigator nuevo.
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => Theme(
            data: AppTheme.fromClub(session.clubObj),
            child: HomeScreen(session: session),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString())),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  // ======================================================
  // Login ADMINISTRADOR (email + password → /auth/login)
  // ======================================================
  Future<void> _loginAdmin() async {
    final email = _numeroController.text.trim();
    final password = _dniController.text.trim();

    if (email.isEmpty || password.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Completá email y contraseña')),
      );
      return;
    }

    setState(() => _loading = true);

    try {
      final data = await _authService.loginAdmin(
        email: email,
        password: password,
      );

      final token = data['token'] as String?;
      final user = data['user'] as Map<String, dynamic>?;

      if (token == null || user == null) {
        throw Exception('Respuesta inválida del servidor (faltan token/user)');
      }

      final roles = (user['roles'] as List?) ?? [];
      if (roles.isEmpty) {
        throw Exception('Este usuario no tiene ningún club asignado');
      }

      // Por ahora tomamos el primer rol/club (selector múltiple, a futuro)
      final primerRol = roles.first as Map<String, dynamic>;

      await StorageService.saveAdminSession(
        token: token,
        email: user['email'] ?? email,
        role: primerRol['role']?.toString() ?? '',
        clubId: primerRol['club_id']?.toString() ?? '',
        clubName: primerRol['club_name']?.toString() ?? '',
      );

      // ✅ NUEVO: "Recordarme" — igual que en el login de socio, guarda o
      // borra email/contraseña del administrador según el checkbox.
      if (_recordarme) {
        await StorageService.saveRememberedAdminCredentials(
          email: email,
          password: password,
        );
      } else {
        await StorageService.clearRememberedAdminCredentials();
      }

      if (!mounted) return;

      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => const AdminHomeScreen(),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString())),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _numeroController.dispose();
    _dniController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const textMain = Colors.black87;
    const textMuted = Colors.black54;
    const borderEnabled = Colors.black38;
    const borderFocused = Colors.black87;

    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Image.asset(
                  'assets/img/logo-tsmc.png',
                  height: 160,
                  fit: BoxFit.contain,
                ),
                const SizedBox(height: 36),

                // Campo 1: Usuario (socio) / Email (admin)
                TextField(
                  controller: _numeroController,
                  keyboardType: _isAdminMode
                      ? TextInputType.emailAddress
                      : TextInputType.number,
                  inputFormatters: _isAdminMode
                      ? []
                      : [FilteringTextInputFormatter.digitsOnly],
                  style: const TextStyle(color: textMain),
                  decoration: InputDecoration(
                    labelText: _isAdminMode ? 'Email' : 'Número de Socio',
                    labelStyle: const TextStyle(color: textMuted),
                    prefixIcon: Icon(
                      _isAdminMode ? Icons.email : Icons.badge,
                      color: textMuted,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderSide: const BorderSide(color: borderEnabled),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderSide: const BorderSide(color: borderFocused),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    filled: true,
                    fillColor: Colors.black.withOpacity(0.04),
                  ),
                ),
                const SizedBox(height: 20),

                // Campo 2: Contraseña (mismo para ambos modos)
                TextField(
                  controller: _dniController,
                  keyboardType: _isAdminMode
                      ? TextInputType.text
                      : TextInputType.number,
                  inputFormatters: _isAdminMode
                      ? []
                      : [FilteringTextInputFormatter.digitsOnly],
                  obscureText: true,
                  style: const TextStyle(color: textMain),
                  decoration: InputDecoration(
                    labelText: _isAdminMode ? 'Contraseña' : 'DNI',
                    labelStyle: const TextStyle(color: textMuted),
                    prefixIcon: Icon(
                      _isAdminMode ? Icons.lock : Icons.credit_card,
                      color: textMuted,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderSide: const BorderSide(color: borderEnabled),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderSide: const BorderSide(color: borderFocused),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    filled: true,
                    fillColor: Colors.black.withOpacity(0.04),
                  ),
                ),

                // ✅ NUEVO: "Recordarme" — disponible tanto para socio
                // como para administrador (cada modo guarda lo suyo).
                Row(
                  children: [
                    Checkbox(
                      value: _recordarme,
                      onChanged: (v) =>
                          setState(() => _recordarme = v ?? false),
                    ),
                    GestureDetector(
                      onTap: () =>
                          setState(() => _recordarme = !_recordarme),
                      child: const Text(
                        'Recordarme',
                        style: TextStyle(color: textMuted),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 30),

                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _loading ? null : _login,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.blue,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      textStyle: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    child: _loading
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Text('Ingresar'),
                  ),
                ),
                const SizedBox(height: 16),

                // ✅ NUEVO: toggle socio / administrador
                TextButton(
                  onPressed: _loading ? null : _toggleAdminMode,
                  child: Text(
                    _isAdminMode
                        ? '¿Sos socio? Ingresá acá'
                        : '¿Sos administrador? Ingresá acá',
                    style: const TextStyle(color: Colors.blue),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}