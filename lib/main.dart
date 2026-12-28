import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

const String kManifestUrl =
    'https://github.com/eliac-d/dix-bot/releases/latest/download/latest.json';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const KiritiBotApp());
}

class KiritiBotApp extends StatelessWidget {
  const KiritiBotApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Kiriti-Bot-MD',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0B0B0C),
        colorScheme: const ColorScheme.dark(
          primary: Colors.white,
          secondary: Color(0xFFFF7A00),
          surface: Color(0xFF141417),
        ),
        useMaterial3: true,
      ),
      home: const BotDashboardScreen(),
    );
  }
}

class BotRelease {
  final String name;
  final String version;
  final String tag;
  final String arch;
  final String entry;
  final String nodeBinary;
  final String url;
  final String sha256;

  BotRelease({
    required this.name,
    required this.version,
    required this.tag,
    required this.arch,
    required this.entry,
    required this.nodeBinary,
    required this.url,
    required this.sha256,
  });

  factory BotRelease.fromJson(Map<String, dynamic> json) {
    return BotRelease(
      name: (json['name'] ?? 'Kiriti-Bot-MD') as String,
      version: (json['version'] ?? '0.0.0') as String,
      tag: (json['tag'] ?? '') as String,
      arch: (json['arch'] ?? 'android-arm64') as String,
      entry: (json['entry'] ?? 'bot/index.js') as String,
      nodeBinary: (json['nodeBinary'] ?? 'runtime/bin/node') as String,
      url: json['url'] as String,
      sha256: (json['sha256'] as String).toLowerCase(),
    );
  }
}

class BotBridgeService {
  static const MethodChannel _methodChannel = MethodChannel('dix.bot/runtime');
  static const EventChannel _logChannel = EventChannel('dix.bot/logs');

  Stream<String> logStream() {
    return _logChannel
        .receiveBroadcastStream()
        .map((event) => event.toString())
        .handleError((_) {});
  }

  Future<bool> hasNotificationPermission() async {
    try {
      final res =
          await _methodChannel.invokeMethod<bool>('hasNotificationPermission');
      return res ?? false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> requestNotificationPermission() async {
    try {
      final res = await _methodChannel
          .invokeMethod<bool>('requestNotificationPermission');
      return res ?? false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> openNotificationSettings() async {
    try {
      await _methodChannel.invokeMethod('openNotificationSettings');
    } on PlatformException {}
  }

  Future<bool> isIgnoringBatteryOptimizations() async {
    try {
      final res = await _methodChannel
          .invokeMethod<bool>('isIgnoringBatteryOptimizations');
      return res ?? false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> openBatteryOptimizationSettings() async {
    try {
      await _methodChannel.invokeMethod('openBatteryOptimizationSettings');
    } on PlatformException {}
  }

  Future<void> startBot({
    required String runtimeRoot,
    required String nodeBinary,
    required String entry,
    required String dataDir,
  }) async {
    await _methodChannel.invokeMethod('startBot', {
      'runtimeRoot': runtimeRoot,
      'nodeBinary': nodeBinary,
      'entry': entry,
      'dataDir': dataDir,
    });
  }

  Future<void> stopBot() async {
    try {
      await _methodChannel.invokeMethod('stopBot');
    } on PlatformException {}
  }

  Future<bool> isRunning() async {
    try {
      final res = await _methodChannel.invokeMethod<bool>('isRunning');
      return res ?? false;
    } on PlatformException {
      return false;
    }
  }
}

class BotInstallerService {
  final BotBridgeService bridge;

  BotInstallerService({required this.bridge});

  Future<Directory> baseDir() async {
    final supportDir = await getApplicationSupportDirectory();
    final dir = Directory('${supportDir.path}/kiriti_bot');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<String> dataDirPath() async {
    final base = await baseDir();
    final dir = Directory('${base.path}/data');
    await Directory('${dir.path}/auth_info').create(recursive: true);
    return dir.path;
  }

  Future<String> runtimeDirPath() async {
    final base = await baseDir();
    return '${base.path}/runtime';
  }

  Future<File> manifestFile() async {
    final base = await baseDir();
    return File('${base.path}/manifest.json');
  }

  Future<BotRelease?> readLocalManifest() async {
    final file = await manifestFile();
    if (!await file.exists()) return null;
    final raw = await file.readAsString();
    return BotRelease.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<BotRelease> fetchLatestRelease() async {
    final response = await http.get(Uri.parse(kManifestUrl));
    if (response.statusCode != 200) {
      throw Exception('Error al consultar latest.json (${response.statusCode})');
    }
    return BotRelease.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  Future<void> installRelease(
    BotRelease release, {
    required void Function(double progress, String status) onProgress,
  }) async {
    final base = await baseDir();
    final archivePath = '${base.path}/bundle-${release.version}.tar.gz';
    final archiveFile = File(archivePath);

    onProgress(0.05, 'Descargando bundle ${release.tag}...');

    final client = http.Client();
    try {
      final request = http.Request('GET', Uri.parse(release.url));
      final response = await client.send(request);
      if (response.statusCode != 200) {
        throw Exception('Error descargando bundle (${response.statusCode})');
      }

      final total = response.contentLength ?? 0;
      int received = 0;
      final sink = archiveFile.openWrite();

      await for (final chunk in response.stream) {
        received += chunk.length;
        sink.add(chunk);
        if (total > 0) {
          final frac = (received / total).clamp(0.0, 1.0);
          onProgress(
            0.05 + frac * 0.65,
            'Descargando... ${(frac * 100).toStringAsFixed(0)}%',
          );
        }
      }
      await sink.flush();
      await sink.close();
    } finally {
      client.close();
    }

    onProgress(0.75, 'Verificando integridad SHA-256...');
    final digest = await sha256.bind(archiveFile.openRead()).first;
    final actualHash = digest.toString().toLowerCase();
    if (actualHash != release.sha256) {
      await archiveFile.delete();
      throw Exception('Hash SHA-256 inválido. Instalación cancelada.');
    }

    onProgress(0.82, 'Descomprimiendo runtime y bot...');
    final bytes = await archiveFile.readAsBytes();
    final gzBytes = GZipDecoder().decodeBytes(bytes);
    final tarArchive = TarDecoder().decodeBytes(gzBytes);

    final stagingDir = Directory('${base.path}/runtime_staging');
    if (await stagingDir.exists()) {
      await stagingDir.delete(recursive: true);
    }
    await stagingDir.create(recursive: true);

    for (final file in tarArchive) {
      final cleanName = file.name.replaceAll('..', '');
      final outPath = '${stagingDir.path}/$cleanName';
      if (file.isFile) {
        final outFile = File(outPath);
        await outFile.parent.create(recursive: true);
        await outFile.writeAsBytes(file.content as List<int>);
      } else {
        await Directory(outPath).create(recursive: true);
      }
    }

    await ensurePersistentDataDirCopySafe();

    final runtimeDir = Directory(await runtimeDirPath());
    final backupDir = Directory('${base.path}/runtime_prev');
    if (await backupDir.exists()) {
      await backupDir.delete(recursive: true);
    }
    if (await runtimeDir.exists()) {
      await runtimeDir.rename(backupDir.path);
    }
    await stagingDir.rename(runtimeDir.path);
    if (await backupDir.exists()) {
      await backupDir.delete(recursive: true);
    }

    final localManifest = await manifestFile();
    await localManifest.writeAsString(
      jsonEncode({
        'name': release.name,
        'version': release.version,
        'tag': release.tag,
        'arch': release.arch,
        'entry': release.entry,
        'nodeBinary': release.nodeBinary,
        'url': release.url,
        'sha256': release.sha256,
      }),
    );

    if (await archiveFile.exists()) {
      await archiveFile.delete();
    }

    onProgress(1.0, 'Instalación completada (${release.tag}).');
  }

  Future<void> ensurePersistentDataDirCopySafe() async {
    await dataDirPath();
  }
}

class BotDashboardScreen extends StatefulWidget {
  const BotDashboardScreen({super.key});

  @override
  State<BotDashboardScreen> createState() => _BotDashboardScreenState();
}

class _BotDashboardScreenState extends State<BotDashboardScreen> {
  final BotBridgeService _bridge = BotBridgeService();
  late final BotInstallerService _installer =
      BotInstallerService(bridge: _bridge);

  StreamSubscription<String>? _logSub;
  final List<String> _logs = [];

  BotRelease? _remoteRelease;
  BotRelease? _localRelease;

  bool _notifGranted = false;
  bool _batteryIgnored = false;
  bool _botRunning = false;
  bool _busy = false;
  bool _startupPromptDone = false;
  double _progress = 0.0;
  String _statusText = 'Listo para verificar estado.';

  @override
  void initState() {
    super.initState();
    _logSub = _bridge.logStream().listen((line) {
      if (!mounted) return;
      setState(() {
        _logs.add(line);
        if (_logs.length > 300) {
          _logs.removeRange(0, _logs.length - 300);
        }
      });
    });
    _bootstrapPermissionsAndState();
  }

  @override
  void dispose() {
    _logSub?.cancel();
    super.dispose();
  }

  Future<void> _bootstrapPermissionsAndState() async {
    await _refreshAll(showErrorStatus: false);
    if (!mounted || _startupPromptDone) return;
    _startupPromptDone = true;

    if (!_notifGranted) {
      await _bridge.requestNotificationPermission();
      await _refreshAll(showErrorStatus: false);
    }
    if (!mounted) return;
    if (!_batteryIgnored) {
      await _bridge.openBatteryOptimizationSettings();
      await _refreshAll(showErrorStatus: false);
    }
  }

  Future<void> _refreshAll({bool showErrorStatus = true}) async {
    final notif = await _bridge.hasNotificationPermission();
    final battery = await _bridge.isIgnoringBatteryOptimizations();
    final running = await _bridge.isRunning();
    final local = await _installer.readLocalManifest();

    BotRelease? remote;
    String? remoteError;
    try {
      remote = await _installer.fetchLatestRelease();
    } catch (e) {
      remote = null;
      remoteError = e.toString();
    }

    if (!mounted) return;
    setState(() {
      _notifGranted = notif;
      _batteryIgnored = battery;
      _botRunning = running;
      _localRelease = local;
      _remoteRelease = remote;
      if (running) {
        _statusText = 'Sistema activo con notificación persistente.';
      } else if (showErrorStatus && remoteError != null) {
        _statusText = 'Aviso: $remoteError';
      } else if (local != null) {
        _statusText = 'Instalado ${local.tag} (detenido).';
      } else {
        _statusText = 'Bot no instalado.';
      }
    });
  }

  Future<bool> _ensurePrerequisitesBeforeAction() async {
    var notif = await _bridge.hasNotificationPermission();
    if (!notif) {
      notif = await _bridge.requestNotificationPermission();
    }
    final battery = await _bridge.isIgnoringBatteryOptimizations();
    await _refreshAll(showErrorStatus: false);
    if (!mounted) return false;

    if (!notif) {
      await _showNotificationPreviewDialog();
      return false;
    }
    if (!battery) {
      await _bridge.openBatteryOptimizationSettings();
    }
    return true;
  }

  Future<void> _handlePermissionButton() async {
    final granted = await _bridge.requestNotificationPermission();
    await _refreshAll(showErrorStatus: false);
    if (!mounted) return;
    if (!granted) {
      await _showNotificationPreviewDialog();
    }
  }

  Future<void> _showNotificationPreviewDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF18181D),
        title: const Text('Vista previa de notificación persistente'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF23232A),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white24),
              ),
              child: const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.smart_toy_outlined, color: Color(0xFFFF7A00)),
                  SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Kiriti-Bot-MD · Activo',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Servicio en primer plano ejecutando index.js',
                          style: TextStyle(fontSize: 12, color: Colors.white70),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Si el permiso de notificaciones está bloqueado o oculto, abre los ajustes del sistema para habilitar la canalización persistente.',
              style: TextStyle(fontSize: 13, color: Colors.white70),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cerrar'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              _bridge.openNotificationSettings();
            },
            child: const Text('Ir a ajustes de notificación'),
          ),
        ],
      ),
    );
  }

  Future<void> _handleInstallBot() async {
    if (_busy) return;
    final ok = await _ensurePrerequisitesBeforeAction();
    if (!ok || !mounted) return;

    setState(() {
      _busy = true;
      _progress = 0.0;
      _statusText = 'Consultando última release...';
    });

    try {
      final release = _remoteRelease ?? await _installer.fetchLatestRelease();
      await _installer.installRelease(
        release,
        onProgress: (p, status) {
          if (!mounted) return;
          setState(() {
            _progress = p;
            _statusText = status;
          });
        },
      );
      await _refreshAll();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusText = 'Error: $e';
      });
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _handleStartBot() async {
    final manifest = _localRelease ?? await _installer.readLocalManifest();
    if (manifest == null) {
      setState(() => _statusText = 'Primero instala el programa del Bot.');
      return;
    }

    final ok = await _ensurePrerequisitesBeforeAction();
    if (!ok || !mounted) return;

    final runtimeRoot = await _installer.runtimeDirPath();
    final dataDir = await _installer.dataDirPath();

    try {
      await _bridge.startBot(
        runtimeRoot: runtimeRoot,
        nodeBinary: manifest.nodeBinary,
        entry: manifest.entry,
        dataDir: dataDir,
      );
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() => _statusText = 'Error al iniciar: ${e.message ?? e.code}');
      return;
    }
    await _refreshAll();
  }

  Future<void> _handleStopBot() async {
    await _bridge.stopBot();
    await _refreshAll();
  }

  @override
  Widget build(BuildContext context) {
    final releaseLabel = _remoteRelease?.tag ?? 'Sin consultar';
    final installedLabel = _localRelease?.tag ?? 'No instalado';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Kiriti-Bot-MD · Local'),
        actions: [
          IconButton(
            onPressed: () => _refreshAll(),
            icon: const Icon(Icons.refresh),
            tooltip: 'Actualizar estado',
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _StatusCard(
            installedVersion: installedLabel,
            remoteVersion: releaseLabel,
            botRunning: _botRunning,
            statusText: _statusText,
            busy: _busy,
            progress: _progress,
          ),
          const SizedBox(height: 14),
          _PermissionsCard(
            notifGranted: _notifGranted,
            batteryIgnored: _batteryIgnored,
            onRequestNotif: _handlePermissionButton,
            onPreviewNotif: _showNotificationPreviewDialog,
            onOpenNotifSettings: _bridge.openNotificationSettings,
            onOpenBatterySettings: _bridge.openBatteryOptimizationSettings,
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: _busy ? null : _handleInstallBot,
            icon: const Icon(Icons.download_for_offline_outlined),
            label: Text(
              _localRelease == null
                  ? 'Instalar programa del Bot'
                  : 'Actualizar programa del Bot',
            ),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: (_busy || _localRelease == null || _botRunning)
                      ? null
                      : _handleStartBot,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Iniciar Bot'),
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: (_busy || !_botRunning) ? null : _handleStopBot,
                  icon: const Icon(Icons.stop),
                  label: const Text('Detener Bot'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          const Text(
            'Logs en tiempo real',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Container(
            height: 240,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF111114),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.white12),
            ),
            child: _logs.isEmpty
                ? const Center(
                    child: Text(
                      'Sin logs todavía.',
                      style: TextStyle(color: Colors.white54),
                    ),
                  )
                : ListView.builder(
                    itemCount: _logs.length,
                    itemBuilder: (_, i) => Text(
                      _logs[i],
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  final String installedVersion;
  final String remoteVersion;
  final bool botRunning;
  final String statusText;
  final bool busy;
  final double progress;

  const _StatusCard({
    required this.installedVersion,
    required this.remoteVersion,
    required this.botRunning,
    required this.statusText,
    required this.busy,
    required this.progress,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  botRunning ? Icons.radio_button_checked : Icons.radio_button_off,
                  color: botRunning ? const Color(0xFFFF7A00) : Colors.white54,
                ),
                const SizedBox(width: 8),
                Text(
                  botRunning ? 'Estado: Activo' : 'Estado: Detenido',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text('Instalado: $installedVersion · Última release: $remoteVersion'),
            const SizedBox(height: 6),
            Text(statusText, style: const TextStyle(color: Colors.white70)),
            if (busy) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(value: progress),
            ],
          ],
        ),
      ),
    );
  }
}

class _PermissionsCard extends StatelessWidget {
  final bool notifGranted;
  final bool batteryIgnored;
  final VoidCallback onRequestNotif;
  final VoidCallback onPreviewNotif;
  final VoidCallback onOpenNotifSettings;
  final VoidCallback onOpenBatterySettings;

  const _PermissionsCard({
    required this.notifGranted,
    required this.batteryIgnored,
    required this.onRequestNotif,
    required this.onPreviewNotif,
    required this.onOpenNotifSettings,
    required this.onOpenBatterySettings,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Permisos y persistencia',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              'Notificaciones: ${notifGranted ? "Concedido" : "Pendiente"} · '
              'Batería sin restricción: ${batteryIgnored ? "Sí" : "Revisar"}',
              style: const TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonal(
                  onPressed: onRequestNotif,
                  child: const Text('Permiso notificación'),
                ),
                OutlinedButton(
                  onPressed: onPreviewNotif,
                  child: const Text('Vista previa'),
                ),
                OutlinedButton(
                  onPressed: onOpenNotifSettings,
                  child: const Text('Config. notificación'),
                ),
                OutlinedButton(
                  onPressed: onOpenBatterySettings,
                  child: const Text('Persistencia / Batería'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
