import 'package:flutter/material.dart';

import '../../services/auth_service.dart';
import '../../core/services/storage_service.dart';
import '../../core/services/biometric_service.dart';

/// 🔒 NUEVO: segundo paso del login de socios — código de 4 dígitos.
///
/// - Primer ingreso (pinConfigurado == false): el socio CREA su código (lo escribe dos veces).
/// - Ingresos siguientes: lo escribe para entrar. Si activó huella / Face ID, puede usar eso.
///
/// Al terminar bien hace `Navigator.pop(context, sesion)` con la respuesta del servidor
/// ({ ok, token, socio, club }); si el socio vuelve atrás, devuelve null.
class PinScreen extends StatefulWidget {
  final AuthService authService;
  final String pinToken;
  final bool pinConfigurado;
  final String numeroSocio;

  const PinScreen({
    super.key,
    required this.authService,
    required this.pinToken,
    required this.pinConfigurado,
    required this.numeroSocio,
  });

  @override
  State<PinScreen> createState() => _PinScreenState();
}

enum _PinPaso { ingresar, crear, repetir }

class _PinScreenState extends State<PinScreen> {
  static const int _largo = 4;

  late _PinPaso _paso;
  String _pin = '';
  String _primerPin = '';
  String? _error;
  bool _enviando = false;

  // Huella / Face ID
  bool _bioDisponible = false;
  String? _pinBio; // código guardado cifrado, se usa solo tras confirmar huella/rostro

  @override
  void initState() {
    super.initState();
    _paso = widget.pinConfigurado ? _PinPaso.ingresar : _PinPaso.crear;
    _prepararBiometria();
  }

  Future<void> _prepararBiometria() async {
    if (!widget.pinConfigurado) return;
    final guardado = await StorageService.loadBiometricPin(widget.numeroSocio);
    if (guardado == null) return;
    final disponible = await BiometricService.isAvailable();
    if (!mounted || !disponible) return;
    setState(() {
      _pinBio = guardado;
      _bioDisponible = true;
    });
    _usarBiometria(); // se ofrece apenas se abre la pantalla
  }

  Future<void> _usarBiometria() async {
    final pin = _pinBio;
    if (pin == null || _enviando) return;
    final ok = await BiometricService.authenticate(
      reason: 'Confirmá tu identidad para ingresar',
    );
    if (!ok || !mounted) return;
    await _enviarVerificacion(pin, desdeBiometria: true);
  }

  // ---------------- Teclado ----------------

  void _teclear(String digito) {
    if (_enviando || _pin.length >= _largo) return;
    setState(() {
      _pin += digito;
      _error = null;
    });
    if (_pin.length == _largo) {
      _completo();
    }
  }

  void _borrar() {
    if (_enviando || _pin.isEmpty) return;
    setState(() {
      _pin = _pin.substring(0, _pin.length - 1);
      _error = null;
    });
  }

  Future<void> _completo() async {
    switch (_paso) {
      case _PinPaso.ingresar:
        await _enviarVerificacion(_pin);
        break;
      case _PinPaso.crear:
        // pequeña pausa para que se vea el cuarto punto lleno
        await Future.delayed(const Duration(milliseconds: 150));
        if (!mounted) return;
        setState(() {
          _primerPin = _pin;
          _pin = '';
          _paso = _PinPaso.repetir;
        });
        break;
      case _PinPaso.repetir:
        if (_pin != _primerPin) {
          setState(() {
            _error = 'Los códigos no coinciden. Probá de nuevo.';
            _pin = '';
            _primerPin = '';
            _paso = _PinPaso.crear;
          });
          return;
        }
        await _enviarCreacion(_pin);
        break;
    }
  }

  // ---------------- Servidor ----------------

  Future<void> _enviarVerificacion(String pin, {bool desdeBiometria = false}) async {
    setState(() => _enviando = true);
    try {
      final data = await widget.authService.verificarPin(
        pinToken: widget.pinToken,
        pin: pin,
      );
      if (!desdeBiometria) await _ofrecerBiometria(pin);
      if (!mounted) return;
      Navigator.pop(context, data);
    } on PinException catch (e) {
      await _manejarError(e, desdeBiometria: desdeBiometria);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudo conectar. Probá de nuevo.';
        _pin = '';
        _enviando = false;
      });
    }
  }

  Future<void> _enviarCreacion(String pin) async {
    setState(() => _enviando = true);
    try {
      final data = await widget.authService.crearPin(
        pinToken: widget.pinToken,
        pin: pin,
      );
      await _ofrecerBiometria(pin);
      if (!mounted) return;
      Navigator.pop(context, data);
    } on PinException catch (e) {
      await _manejarError(e, desdeBiometria: false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudo conectar. Probá de nuevo.';
        _pin = '';
        _primerPin = '';
        _paso = _PinPaso.crear;
        _enviando = false;
      });
    }
  }

  Future<void> _manejarError(PinException e, {required bool desdeBiometria}) async {
    if (!mounted) return;

    // El ingreso venció: hay que volver a escribir número y DNI.
    if (e.vencido) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      Navigator.pop(context, null);
      return;
    }

    // Si el código guardado para huella/Face ID ya no sirve (ej: el club lo reseteó), se borra.
    if (desdeBiometria && !e.bloqueado) {
      await StorageService.clearBiometricPin(widget.numeroSocio);
      if (!mounted) return;
      setState(() {
        _pinBio = null;
        _bioDisponible = false;
      });
    }

    setState(() {
      _error = e.message;
      _pin = '';
      _enviando = false;
      if (e.necesitaCrear) {
        // El club reseteó el código mientras tanto: se pasa a crear uno nuevo.
        _paso = _PinPaso.crear;
        _primerPin = '';
      } else if (_paso == _PinPaso.repetir) {
        // Código rechazado por el servidor (muy obvio, etc.): se vuelve a empezar.
        _paso = _PinPaso.crear;
        _primerPin = '';
      }
    });
  }

  /// Después de un ingreso correcto, ofrece (una sola vez) activar huella / Face ID.
  Future<void> _ofrecerBiometria(String pin) async {
    try {
      if (_pinBio != null) return; // ya está activada
      if (await StorageService.wasBiometricAsked(widget.numeroSocio)) return;
      if (!await BiometricService.isAvailable()) return;
      if (!mounted) return;

      final quiere = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text('¿Usar huella o Face ID?'),
          content: const Text(
            'Así podés ingresar sin escribir tu código cada vez. '
            'Podés seguir usando el código cuando quieras.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Ahora no'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Activar'),
            ),
          ],
        ),
      );

      await StorageService.setBiometricAsked(widget.numeroSocio);

      if (quiere == true) {
        final ok = await BiometricService.authenticate(
          reason: 'Confirmá para activar el ingreso con huella o Face ID',
        );
        if (ok) {
          await StorageService.saveBiometricPin(widget.numeroSocio, pin);
        }
      }
    } catch (_) {
      // Ofrecer la biometría es opcional: nunca debe impedir el ingreso.
    }
  }

  // ---------------- UI ----------------

  String get _titulo {
    switch (_paso) {
      case _PinPaso.ingresar:
        return 'Ingresá tu código';
      case _PinPaso.crear:
        return 'Creá tu código de 4 dígitos';
      case _PinPaso.repetir:
        return 'Repetí tu código';
    }
  }

  String get _subtitulo {
    switch (_paso) {
      case _PinPaso.ingresar:
        return 'Es el código de 4 números que creaste la primera vez.';
      case _PinPaso.crear:
        return 'Lo vas a usar cada vez que ingreses a la app. No lo compartas.';
      case _PinPaso.repetir:
        return 'Escribilo de nuevo para confirmarlo.';
    }
  }

  Widget _puntos() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: List.generate(_largo, (i) {
        final lleno = i < _pin.length;
        return Container(
          margin: const EdgeInsets.symmetric(horizontal: 10),
          width: 18,
          height: 18,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: lleno ? Colors.black87 : Colors.transparent,
            border: Border.all(color: Colors.black54, width: 2),
          ),
        );
      }),
    );
  }

  Widget _tecla(String texto, {VoidCallback? onTap, IconData? icono}) {
    return SizedBox(
      width: 76,
      height: 76,
      child: onTap == null
          ? const SizedBox.shrink()
          : InkResponse(
              onTap: _enviando ? null : onTap,
              radius: 40,
              child: Center(
                child: icono != null
                    ? Icon(icono, size: 28, color: Colors.black87)
                    : Text(
                        texto,
                        style: const TextStyle(
                          fontSize: 30,
                          fontWeight: FontWeight.w500,
                          color: Colors.black87,
                        ),
                      ),
              ),
            ),
    );
  }

  Widget _fila(List<Widget> teclas) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: teclas,
      ),
    );
  }

  Widget _teclado() {
    Widget num(String d) => _tecla(d, onTap: () => _teclear(d));
    return Column(
      children: [
        _fila([num('1'), num('2'), num('3')]),
        _fila([num('4'), num('5'), num('6')]),
        _fila([num('7'), num('8'), num('9')]),
        _fila([
          _bioDisponible
              ? _tecla('', onTap: _usarBiometria, icono: Icons.fingerprint)
              : _tecla(''),
          num('0'),
          _tecla('', onTap: _borrar, icono: Icons.backspace_outlined),
        ]),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        foregroundColor: Colors.black87,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: _enviando ? null : () => Navigator.pop(context, null),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.lock_outline, size: 44, color: Colors.black54),
                  const SizedBox(height: 16),
                  Text(
                    _titulo,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _subtitulo,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 14, color: Colors.black54),
                  ),
                  const SizedBox(height: 28),
                  _puntos(),
                  SizedBox(
                    height: 48,
                    child: Center(
                      child: _enviando
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(
                              _error ?? '',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.red,
                                fontSize: 13,
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  _teclado(),
                  if (_paso == _PinPaso.ingresar) ...[
                    const SizedBox(height: 16),
                    const Text(
                      'Si lo olvidaste, pedile al club que lo reinicie.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: Colors.black45),
                    ),
                  ],
                  const SizedBox(height: 16),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
