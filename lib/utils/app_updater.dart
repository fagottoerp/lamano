import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

class AppUpdater {
  static const String _versionUrl =
      'http://93.127.135.73/lamano/version.json';
  static const String _prefsDismissedKey = 'update_dismissed_version';
  static DateTime? _lastCheckAt;
  static bool _checking = false;

  /// Abre un modal con la última versión publicada para Android (APK) e iOS.
  /// iOS usa los campos opcionales `ios_version`, `ios_build` e `ios_url` de version.json.
  static Future<void> showVersionSheet(BuildContext context) async {
    final info = await PackageInfo.fromPlatform();
    if (!context.mounted) return;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _VersionSheet(
        parentContext: context,
        currentVersion: info.version,
        currentBuild: int.tryParse(info.buildNumber) ?? 0,
      ),
    );
  }

  /// Versión instalada en el teléfono, ej. "3.13.30 (276)".
  static Future<String> currentVersionLabel() async {
    final info = await PackageInfo.fromPlatform();
    return '${info.version} (${info.buildNumber})';
  }

  /// Última versión publicada en version.json, ej. "3.13.30 (276)". Null si no se pudo consultar.
  static Future<String?> latestVersionLabel() async {
    final data = await _fetchVersionData();
    if (data == null) return null;
    return '${data['version']} (${data['build']})';
  }

  static Future<Map<String, dynamic>?> _fetchVersionData() async {
    try {
      final response = await http
          .get(Uri.parse('$_versionUrl?t=${DateTime.now().millisecondsSinceEpoch}'))
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return null;
      return jsonDecode(response.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Checks for a new version and shows an update dialog if available.
  /// Call this from SplashPage before navigating.
  ///
  /// IMPORTANTE sobre `force: true` (usado en SplashPage antes de dejar
  /// pasar al login): esta llamada NUNCA debe retornar dejando pasar al
  /// usuario si el servidor indica `force_update: true`, ni siquiera si hay
  /// un fallo de red, timeout, o la descarga se agota tras sus reintentos.
  /// Antes, cualquiera de esos fallos caía en un `catch` silencioso (o un
  /// SnackBar de error) y la app seguía normalmente hacia el login con la
  /// versión vieja y bugueada — un "escape" real de la actualización
  /// obligatoria que no requería que nadie la cancelara a propósito, bastaba
  /// con tener mala señal al abrir la app. Ver incident notes 2026-10-06.
  static Future<void> checkAndUpdate(
    BuildContext context, {
    bool force = false,
    bool showUpToDate = false,
  }) async {
    // iOS distribution is handled outside this APK updater flow.
    if (Platform.isIOS) return;

    // Reset _checking flag in case it got stuck (e.g. previous session error)
    if (force) _checking = false;

    if (_checking) return;
    if (!force && _lastCheckAt != null) {
      final diff = DateTime.now().difference(_lastCheckAt!);
      if (diff.inSeconds < 20) return;
    }

    _checking = true;
    _lastCheckAt = DateTime.now();

    try {
      Map<String, dynamic>? data;
      int retryDelaySeconds = 3;

      // Si force=true, reintentamos indefinidamente la consulta de versión
      // ante cualquier fallo de red: nunca dejamos pasar al usuario "por las
      // dudas" cuando no sabemos si hay una actualización obligatoria
      // pendiente. Si force=false (chequeos oportunistas desde home_page),
      // un solo intento es suficiente y fallar en silencio está bien.
      while (true) {
        try {
          final cacheBust = DateTime.now().millisecondsSinceEpoch;
          final response = await http
              .get(Uri.parse('$_versionUrl?t=$cacheBust'))
              .timeout(const Duration(seconds: 8));

          if (response.statusCode == 200) {
            data = jsonDecode(response.body) as Map<String, dynamic>;
            break;
          }
          if (!force) {
            if (showUpToDate && context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('No se pudo consultar actualizaciones.')),
              );
            }
            return;
          }
        } catch (_) {
          if (!force) rethrow;
        }

        // force=true y la consulta falló: reintentar, con backoff hasta 30s.
        if (!context.mounted) return;
        await Future.delayed(Duration(seconds: retryDelaySeconds));
        retryDelaySeconds = retryDelaySeconds < 30 ? retryDelaySeconds + 3 : 30;
      }

      final latestVersion = data['version'] as String;
      final latestBuild = data['build'] as int? ?? 0;
      final apkUrl = data['apk_url'] as String;
      final notes = (data['notes'] as String?) ?? '';
      final forceUpdate = data['force_update'] as bool? ?? false;

      final info = await PackageInfo.fromPlatform();
      final currentBuild = int.tryParse(info.buildNumber) ?? 0;
      
      // Comparar build number en vez de solo versión
      if (latestBuild <= currentBuild) {
        if (showUpToDate && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Ya tienes la última versión (${info.version} build $currentBuild).')),
          );
        }
        return;
      }

      // Si es actualización forzosa, NO verificar dismissed
      // Si NO es forzosa, verificar si el usuario ya la rechazó
      if (!force && !forceUpdate) {
        final prefs = await SharedPreferences.getInstance();
        final dismissed = prefs.getString(_prefsDismissedKey) ?? '';
        if (dismissed == latestVersion) return;
      }

      if (!context.mounted) return;

      final confirm = await showDialog<bool>(
        context: context,
        barrierDismissible: !forceUpdate, // No se puede cerrar si es forzosa
        builder: (_) => PopScope(
          canPop: !forceUpdate, // No se puede salir con back button si es forzosa
          child: AlertDialog(
            title: Row(
              children: [
                if (forceUpdate) ...[
                  const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 28),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(
                    forceUpdate 
                        ? '⚠️ Actualización Obligatoria'
                        : 'Nueva versión v$latestVersion disponible',
                  ),
                ),
              ],
            ),
            content: Text(notes.isNotEmpty
                ? notes
                : 'Hay una actualización disponible. ¿Deseas instalarla ahora?'),
            actions: [
              if (!forceUpdate) // Solo mostrar "Después" si NO es forzosa
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Después'),
                ),
              ElevatedButton(
                onPressed: () => Navigator.pop(context, true),
                style: forceUpdate
                    ? ElevatedButton.styleFrom(
                        backgroundColor: Colors.red,
                        foregroundColor: Colors.white,
                      )
                    : null,
                child: Text(forceUpdate ? 'Actualizar Ahora' : 'Actualizar'),
              ),
            ],
          ),
        ),
      );

      // Si es forzosa, el diálogo no tiene botón "Después" ni se puede
      // cerrar (barrierDismissible/canPop en false), así que `confirm`
      // solo puede ser `true` aquí. Este chequeo queda como defensa extra.
      if (confirm != true) {
        if (forceUpdate) {
          // No debería ocurrir, pero por seguridad reintentamos el flujo
          // completo en vez de dejar pasar al usuario.
          _checking = false;
          if (!context.mounted) return;
          return checkAndUpdate(context, force: true, showUpToDate: showUpToDate);
        }
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_prefsDismissedKey, latestVersion);
        return;
      }
      if (!context.mounted) return;

      // _downloadAndInstall ya reintenta la descarga internamente (ver
      // _downloadWithRetries) y también reintenta abrir el instalador ante
      // fallos de permiso (ver dentro de la función). Si aun así no logra
      // completarse y es forzosa, reintentamos el flujo completo en vez de
      // dejar pasar al usuario con un simple aviso de error.
      final downloaded = await _downloadAndInstall(context, apkUrl, latestVersion);
      if (!downloaded && forceUpdate) {
        if (!context.mounted) return;
        await Future.delayed(const Duration(seconds: 3));
        _checking = false;
        return checkAndUpdate(context, force: true, showUpToDate: showUpToDate);
      }
    } catch (_) {
      // Con force=true nunca debería llegar aquí (los fallos de red ya se
      // reintentan arriba), pero por seguridad: si es forzosa, reintentar
      // el flujo completo en vez de dejar pasar al usuario.
      if (force) {
        _checking = false;
        if (context.mounted) {
          await Future.delayed(const Duration(seconds: 3));
          return checkAndUpdate(context, force: true, showUpToDate: showUpToDate);
        }
        return;
      }
      if (showUpToDate && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Error al verificar actualización.')),
        );
      }
    } finally {
      _checking = false;
    }
  }

  // Reintentos automáticos si la descarga se corta (pantalla bloqueada, app
  // minimizada, red inestable). El APK pesa ~370MB: en redes móviles la
  // descarga puede tardar varios minutos, y Android puede matar el socket
  // HTTP en cualquier momento si no hay un foreground service protegiéndolo.
  // En vez de dejar al usuario con el diálogo de "Actualizando..." colgado
  // para siempre si eso pasa, reintentamos automáticamente reanudando desde
  // los bytes ya descargados (HTTP Range), hasta _maxRetries veces.
  static const int _maxRetries = 5;

  /// Devuelve `true` si la descarga + apertura del instalador se completó,
  /// `false` si falló tras agotar los reintentos internos (el llamador
  /// decide qué hacer: si es una actualización forzosa, reintenta todo el
  /// flujo desde `checkAndUpdate` en vez de dejar pasar al usuario).
  static Future<bool> _downloadAndInstall(
      BuildContext context, String url, String version) async {
    final progressNotifier = ValueNotifier<double>(0.0);
    final statusNotifier = ValueNotifier<String>('Descargando...');
    final observer = _DownloadLifecycleObserver(statusNotifier);
    WidgetsBinding.instance.addObserver(observer);

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('Actualizando la app'),
          content: ValueListenableBuilder<double>(
            valueListenable: progressNotifier,
            builder: (_, value, __) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(value: value > 0 ? value : null),
                const SizedBox(height: 8),
                ValueListenableBuilder<String>(
                  valueListenable: statusNotifier,
                  builder: (_, status, __) => Text(
                    value > 0 ? '${(value * 100).toStringAsFixed(0)}% — $status' : status,
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Mantén la pantalla encendida y la app abierta hasta que '
                  'termine. Si se interrumpe, se reintentará automáticamente.',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    try {
      Directory? dir;
      try {
        dir = await getExternalStorageDirectory();
      } catch (_) {}
      dir ??= await getTemporaryDirectory();
      // El nombre incluye el build (ej. clonewhatsapp_v3.13.70_320.apk). Antes solo usaba
      // la versión: la 319 y la 320 tienen el mismo tamaño, y un archivo viejo hacía que el
      // servidor respondiera 416 y se instalara la build anterior.
      final nombreApk = Uri.parse(url).pathSegments.isNotEmpty
          ? Uri.parse(url).pathSegments.last
          : 'lamano-update-v$version.apk';
      final savePath = '${dir.path}/$nombreApk';
      final file = File(savePath);

      await _downloadWithRetries(
        url: url,
        file: file,
        progressNotifier: progressNotifier,
        statusNotifier: statusNotifier,
      );

      WidgetsBinding.instance.removeObserver(observer);
      if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
      progressNotifier.dispose();
      statusNotifier.dispose();

      // OpenFilex.open() no lanza excepción ante fallos como "permiso de
      // instalar apps desconocidas no concedido" — devuelve un OpenResult
      // con `type` distinto de `done`. Si no lo chequeamos explícitamente,
      // el usuario queda con el APK descargado pero el instalador nunca se
      // abrió, y el flujo lo marcaría como "actualización completada" sin
      // haberlo estado.
      final result = await OpenFilex.open(savePath);
      if (result.type != ResultType.done) {
        if (context.mounted) {
          String hint;
          switch (result.type) {
            case ResultType.permissionDenied:
              hint = 'Activa el permiso "Instalar apps desconocidas" para La Mano '
                  'en Ajustes, y vuelve a abrir la app.';
              break;
            case ResultType.noAppToOpen:
              hint = 'El teléfono no tiene un instalador de APK disponible.';
              break;
            case ResultType.fileNotFound:
              hint = 'El archivo descargado no se encontró, reintentando descarga.';
              break;
            default:
              hint = result.message;
          }
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('No se pudo abrir el instalador: $hint'),
                duration: const Duration(seconds: 8)),
          );
        }
        // fileNotFound amerita volver a descargar; los demás son errores de
        // permisos/entorno que no se resuelven reintentando la descarga,
        // pero igual reportamos "no completado" para que checkAndUpdate siga
        // insistiendo con la actualización obligatoria en vez de dejar
        // pasar al usuario con la versión vieja.
        return false;
      }
      return true;
    } catch (e) {
      WidgetsBinding.instance.removeObserver(observer);
      progressNotifier.dispose();
      statusNotifier.dispose();
      if (context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al descargar: $e. Reintentando...'),
            duration: const Duration(seconds: 4),
          ),
        );
      }
      return false;
    }
  }

  /// Descarga [url] a [file], reanudando por rango HTTP si una descarga
  /// previa quedó parcial, y reintentando hasta [_maxRetries] veces si la
  /// conexión se corta a mitad de camino.
  static Future<void> _downloadWithRetries({
    required String url,
    required File file,
    required ValueNotifier<double> progressNotifier,
    required ValueNotifier<String> statusNotifier,
  }) async {
    int attempt = 0;
    while (true) {
      attempt++;
      int existingBytes = 0;
      if (await file.exists()) {
        existingBytes = await file.length();
      }

      try {
        final request = http.Request('GET', Uri.parse(url));
        if (existingBytes > 0) {
          request.headers['Range'] = 'bytes=$existingBytes-';
        }
        final response = await http.Client().send(request);

        // 416 = el archivo que ya tenemos en disco es >= al tamaño real del
        // servidor (ej. una reinstalación/reintento tras ya haber terminado
        // de descargar). No hay nada más que bajar: damos por completa la
        // descarga en vez de anexar el cuerpo de error HTML del 416 al APK.
        if (response.statusCode == 416) {
          final head = await http.head(Uri.parse(url));
          final serverSize = int.tryParse(head.headers['content-length'] ?? '') ?? 0;
          if (serverSize > 0 && existingBytes != serverSize) {
            // El archivo local no coincide con el servidor: descartarlo y bajar de cero.
            await file.delete();
            throw Exception('Archivo local inválido ($existingBytes de $serverSize bytes)');
          }
          statusNotifier.value = 'Descarga ya completa.';
          progressNotifier.value = 1.0;
          return;
        }

        final isPartial = response.statusCode == 206;
        final isFullRestart = response.statusCode == 200 && existingBytes > 0;
        // Si pedimos un rango pero el servidor no lo soporta (200 en vez de
        // 206), debemos reescribir el archivo desde cero para no corromperlo.
        final startFresh = existingBytes == 0 || isFullRestart;
        if (isFullRestart) existingBytes = 0;

        final contentLength = response.contentLength ?? 0;
        final total = isPartial ? existingBytes + contentLength : contentLength;
        int received = existingBytes;

        final sink = file.openWrite(
          mode: startFresh ? FileMode.write : FileMode.append,
        );
        statusNotifier.value = attempt > 1
            ? 'Reanudando descarga (intento $attempt)...'
            : 'Descargando...';

        await for (final chunk in response.stream) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) {
            progressNotifier.value = received / total;
          }
        }
        await sink.close();
        // Si el servidor cortó la conexión sin error, el stream termina
        // antes de tiempo. Lanzamos error para que el bucle reanude por rango
        // en vez de instalar un APK incompleto ("error al actualizar el paquete").
        if (total > 0 && received < total) {
          throw Exception('Descarga incompleta ($received de $total bytes)');
        }
        return; // Éxito.
      } catch (e) {
        if (attempt >= _maxRetries) {
          throw Exception('Descarga interrumpida tras $_maxRetries intentos ($e)');
        }
        statusNotifier.value = 'Conexión interrumpida, reintentando...';
        await Future.delayed(Duration(seconds: 2 * attempt));
        // Loop reintenta, reanudando desde los bytes ya escritos en [file].
      }
    }
  }

}

class _VersionSheet extends StatefulWidget {
  const _VersionSheet({
    required this.parentContext,
    required this.currentVersion,
    required this.currentBuild,
  });

  final BuildContext parentContext;
  final String currentVersion;
  final int currentBuild;

  @override
  State<_VersionSheet> createState() => _VersionSheetState();
}

class _VersionSheetState extends State<_VersionSheet> {
  late Future<Map<String, dynamic>?> _future = AppUpdater._fetchVersionData();

  Widget _versionRow(String label, String version, int build, bool isNewer) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          Text('v$version ($build)'),
          const SizedBox(width: 8),
          Icon(
            isNewer ? Icons.system_update_alt_rounded : Icons.check_circle,
            color: isNewer ? Colors.orange : const Color(0xFF22C58B),
            size: 20,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isIOS = Platform.isIOS;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: FutureBuilder<Map<String, dynamic>?>(
          future: _future,
          builder: (_, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const SizedBox(
                height: 120,
                child: Center(child: CircularProgressIndicator()),
              );
            }
            final data = snapshot.data;
            if (data == null) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('No se pudo consultar actualizaciones. Revisa tu conexión.'),
                  const SizedBox(height: 12),
                  TextButton(
                    onPressed: () => setState(() {
                      _future = AppUpdater._fetchVersionData();
                    }),
                    child: const Text('Reintentar'),
                  ),
                ],
              );
            }

            final androidVersion = (data['version'] ?? '').toString();
            final androidBuild = (data['build'] as num?)?.toInt() ?? 0;
            final androidNewer = androidBuild > widget.currentBuild;
            final iosBuild = (data['ios_build'] as num?)?.toInt();
            final iosVersion = (data['ios_version'] ?? '').toString();
            final iosUrl = (data['ios_url'] ?? '').toString();
            final iosNewer = iosBuild != null && iosBuild > widget.currentBuild;
            final notes = (data['notes'] ?? '').toString();

            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Actualizaciones',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                Text(
                  'Tu versión instalada: v${widget.currentVersion} (${widget.currentBuild})',
                  style: const TextStyle(fontSize: 12, color: Colors.black54),
                ),
                const Divider(height: 24),
                _versionRow('Android (APK)', androidVersion, androidBuild,
                    !isIOS && androidNewer),
                if (iosBuild != null)
                  _versionRow('iOS', iosVersion, iosBuild, isIOS && iosNewer)
                else
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 6),
                    child: Text('iOS: sin versión publicada todavía',
                        style: TextStyle(color: Colors.black54)),
                  ),
                if (notes.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Text('Novedades', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Text(notes),
                ],
                const SizedBox(height: 16),
                if (!isIOS && androidNewer)
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      icon: const Icon(Icons.download_rounded),
                      label: const Text('Actualizar app'),
                      onPressed: () {
                        Navigator.pop(context);
                        AppUpdater.checkAndUpdate(widget.parentContext, showUpToDate: true);
                      },
                    ),
                  ),
                if (isIOS && iosNewer && iosUrl.isNotEmpty)
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      icon: const Icon(Icons.open_in_new_rounded),
                      label: const Text('Actualizar en iOS'),
                      onPressed: () => launchUrl(Uri.parse(iosUrl),
                          mode: LaunchMode.externalApplication),
                    ),
                  ),
                if (!(isIOS ? iosNewer : androidNewer))
                  const Center(
                    child: Text('Estás al día ✅',
                        style: TextStyle(color: Color(0xFF22C58B), fontWeight: FontWeight.w600)),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Detecta si la app pasa a segundo plano mientras se descarga la
/// actualización, para avisar claramente al usuario (en vez de dejarlo
/// adivinar por qué la descarga se congeló o reinició) que debe mantener
/// la pantalla encendida y la app abierta durante todo el proceso.
class _DownloadLifecycleObserver extends WidgetsBindingObserver {
  _DownloadLifecycleObserver(this._statusNotifier);
  final ValueNotifier<String> _statusNotifier;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        _statusNotifier.value =
            '⚠️ App en segundo plano: la descarga puede detenerse. '
            'Vuelve a abrir la app.';
        break;
      case AppLifecycleState.resumed:
        _statusNotifier.value = 'Reanudando...';
        break;
      case AppLifecycleState.inactive:
        break;
    }
  }
}
