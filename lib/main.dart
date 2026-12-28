import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'file_explorer.dart';

const String kManifestUrl =
    'https://github.com/eliac-d/dix-bot/releases/latest/download/latest.json';

const kBg = Color(0xFF09090B);
const kSurface = Color(0xFF131316);
const kLine = Color(0x14FFFFFF);
const kAccent = Color(0xFFFF7A00);
const kMuted = Color(0xFF9A9AA5);
const kGreen = Color(0xFF3DDC97);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const KiritiBotApp());
}

class KiritiBotApp extends StatelessWidget {
  const KiritiBotApp({super.key});

  @override
  Widget build(BuildContext context) {
    final shape =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));
    return MaterialApp(
      title: 'Kiriti-Bot-MD',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: kBg,
        colorScheme: const ColorScheme.dark(
          primary: kAccent,
          onPrimary: Colors.black,
          secondary: kAccent,
          surface: kSurface,
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: kBg,
          surfaceTintColor: Colors.transparent,
        ),
        navigationBarTheme: const NavigationBarThemeData(
          backgroundColor: kSurface,
          indicatorColor: Color(0x33FF7A00),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(54),
            shape: shape,
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(54),
            foregroundColor: Colors.white,
            side: const BorderSide(color: kLine),
            shape: shape,
          ),
        ),
      ),
      home: const BotDashboardScreen(),
    );
  }
}

class BotRelease {
  final Map<String, dynamic> json;

  BotRelease(this.json);

  String get tag => (json['tag'] ?? '') as String;
  String get version => (json['version'] ?? '0.0.0') as String;
  String get entry => (json['entry'] ?? 'bot/index.js') as String;
  String get nodeBinary => (json['nodeBinary'] ?? 'runtime/bin/node') as String;
  String get url => json['url'] as String;
  String get hash => (json['sha256'] as String).toLowerCase();
}

class Bridge {
  static const _method = MethodChannel('dix.bot/runtime');
  static const _events = EventChannel('dix.bot/logs');

  Stream<String> logs() => _events
      .receiveBroadcastStream()
      .map((e) => e.toString())
      .handleError((_) {});

  Future<bool> flag(String name, [Map<String, dynamic>? args]) async {
    try {
      return await _method.invokeMethod<bool>(name, args) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> call(String name, [Map<String, dynamic>? args]) =>
      _method.invokeMethod(name, args);
}

Future<void> extractBundle(String archive, String target) =>
    Isolate.run(() async {
      final bytes = await File(archive).readAsBytes();
      final tar = TarDecoder().decodeBytes(GZipDecoder().decodeBytes(bytes));
      for (final file in tar) {
        final path = '$target/${file.name.replaceAll('..', '')}';
        if (file.isFile) {
          final out = File(path);
          await out.parent.create(recursive: true);
          await out.writeAsBytes(file.content as List<int>);
        } else {
          await Directory(path).create(recursive: true);
        }
      }
    });

class Installer {
  Future<String> basePath() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}/kiriti_bot');
    await dir.create(recursive: true);
    return dir.path;
  }

  Future<String> dataPath() async {
    final path = '${await basePath()}/data';
    await Directory('$path/auth_info').create(recursive: true);
    return path;
  }

  Future<BotRelease?> local() async {
    final file = File('${await basePath()}/manifest.json');
    if (!await file.exists()) return null;
    return BotRelease(
        jsonDecode(await file.readAsString()) as Map<String, dynamic>);
  }

  Future<BotRelease> latest() async {
    final res = await http
        .get(Uri.parse(kManifestUrl))
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw Exception('Error al consultar latest.json (${res.statusCode})');
    }
    return BotRelease(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<void> install(
      BotRelease release, void Function(double, String) progress) async {
    final base = await basePath();
    final archive = File('$base/bundle-${release.version}.tar.gz');
    progress(0.05, 'Descargando ${release.tag}...');

    final client = http.Client();
    try {
      final res =
          await client.send(http.Request('GET', Uri.parse(release.url)));
      if (res.statusCode != 200) {
        throw Exception('Error descargando bundle (${res.statusCode})');
      }
      final total = res.contentLength ?? 0;
      var received = 0;
      final sink = archive.openWrite();
      try {
        await for (final chunk in res.stream) {
          received += chunk.length;
          sink.add(chunk);
          if (total > 0) {
            final part = (received / total).clamp(0.0, 1.0);
            progress(0.05 + part * 0.65,
                'Descargando... ${(part * 100).toStringAsFixed(0)}%');
          }
        }
      } finally {
        await sink.close();
      }
    } finally {
      client.close();
    }

    progress(0.75, 'Verificando integridad...');
    final digest = await sha256.bind(archive.openRead()).first;
    if (digest.toString() != release.hash) {
      await archive.delete();
      throw Exception('Hash SHA-256 inválido. Instalación cancelada.');
    }

    progress(0.82, 'Descomprimiendo...');
    final staging = Directory('$base/runtime_staging');
    if (await staging.exists()) await staging.delete(recursive: true);
    await staging.create(recursive: true);
    await extractBundle(archive.path, staging.path);
    await ProjectEdits.apply(base, '${staging.path}/bot');
    await dataPath();

    final runtime = Directory('$base/runtime');
    final backup = Directory('$base/runtime_prev');
    if (await backup.exists()) await backup.delete(recursive: true);
    if (await runtime.exists()) await runtime.rename(backup.path);
    await staging.rename(runtime.path);
    if (await backup.exists()) await backup.delete(recursive: true);

    await File('$base/manifest.json').writeAsString(jsonEncode(release.json));
    await archive.delete();
    progress(1.0, 'Instalación completada (${release.tag}).');
  }
}

class BotDashboardScreen extends StatefulWidget {
  const BotDashboardScreen({super.key});

  @override
  State<BotDashboardScreen> createState() => _DashboardState();
}

class _DashboardState extends State<BotDashboardScreen>
    with WidgetsBindingObserver {
  final _bridge = Bridge();
  final _installer = Installer();
  final _input = TextEditingController();
  final List<String> _logs = [];
  StreamSubscription<String>? _sub;
  BotRelease? _remote;
  BotRelease? _local;
  bool _notif = false;
  bool _battery = false;
  bool _running = false;
  bool _busy = false;
  double _progress = 0;
  int _tab = 0;
  String _status = 'Verificando estado...';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sub = _bridge.logs().listen((line) {
      if (!mounted) return;
      setState(() {
        _logs.add(line);
        if (_logs.length > 300) _logs.removeRange(0, _logs.length - 300);
      });
    });
    _bootstrap();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sub?.cancel();
    _input.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_busy) _refresh();
  }

  Future<void> _bootstrap() async {
    await _refresh();
    if (!_notif) await _bridge.flag('requestNotificationPermission');
    await _refresh();
    if (!_battery) await _open('openBatteryOptimizationSettings');
  }

  Future<void> _refresh() async {
    final notif = await _bridge.flag('hasNotificationPermission');
    final battery = await _bridge.flag('isIgnoringBatteryOptimizations');
    final running = await _bridge.flag('isRunning');
    final local = await _installer.local();
    if (!mounted) return;
    setState(() {
      _notif = notif;
      _battery = battery;
      _running = running;
      _local = local;
      _status = running
          ? 'El bot está trabajando en segundo plano.'
          : local == null
              ? 'Instala el programa para comenzar.'
              : 'Listo para iniciar.';
    });
    try {
      final remote = await _installer.latest();
      if (mounted) setState(() => _remote = remote);
    } catch (_) {
      if (mounted && _remote == null) {
        setState(() => _status = 'No se pudo consultar la última versión.');
      }
    }
  }

  void _notify(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _open(String method) async {
    try {
      await _bridge.call(method);
    } catch (e) {
      _notify('No se pudo abrir: $e');
    }
  }

  Future<bool> _ready() async {
    var ok = await _bridge.flag('hasNotificationPermission');
    if (!ok) ok = await _bridge.flag('requestNotificationPermission');
    if (!ok && mounted) await _notificationDialog();
    return ok && mounted;
  }

  Future<void> _requestNotification() async {
    final ok = await _bridge.flag('requestNotificationPermission');
    await _refresh();
    if (!ok && mounted) await _notificationDialog();
  }

  Future<void> _notificationDialog() => showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: kSurface,
          title: const Text('Notificación persistente'),
          content: const ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.smart_toy_outlined, color: kAccent),
            title: Text('dix-bot · Activo'),
            subtitle: Text('Así se verá mientras el bot esté encendido.'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cerrar'),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                _open('openNotificationSettings');
              },
              child: const Text('Abrir ajustes'),
            ),
          ],
        ),
      );

  Future<void> _install() async {
    if (_busy || !await _ready()) return;
    setState(() {
      _busy = true;
      _progress = 0;
      _status = 'Consultando última versión...';
    });
    String? error;
    try {
      final release = await _installer.latest();
      await _installer.install(release, (p, text) {
        if (!mounted) return;
        setState(() {
          _progress = p;
          _status = text;
        });
      });
      await _refresh();
    } catch (e) {
      error = 'Error: $e';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (error != null) _status = error;
    });
  }

  Future<void> _toggle() async {
    try {
      if (_running) {
        await _bridge.call('stopBot');
      } else {
        final manifest = _local;
        if (manifest == null || !await _ready()) return;
        await _bridge.call('startBot', {
          'runtimeRoot': '${await _installer.basePath()}/runtime',
          'nodeBinary': manifest.nodeBinary,
          'entry': manifest.entry,
          'dataDir': await _installer.dataPath(),
        });
        if (mounted) setState(() => _tab = 1);
      }
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await _refresh();
    } catch (e) {
      _notify('Error: $e');
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    if (await _bridge.flag('sendInput', {'text': text})) {
      _input.clear();
    } else {
      _notify('El bot no está en ejecución.');
    }
  }

  @override
  Widget build(BuildContext context) {
    const titles = ['Kiriti-Bot-MD', 'Consola', 'Archivos', 'Ajustes'];
    return Scaffold(
      appBar: AppBar(
        title: Text(titles[_tab],
            style: const TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          if (_tab == 1) ...[
            IconButton(
              tooltip: 'Copiar',
              icon: const Icon(Icons.copy_rounded),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: _logs.join('\n')));
                _notify('Logs copiados.');
              },
            ),
            IconButton(
              tooltip: 'Limpiar',
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: () => setState(_logs.clear),
            ),
          ] else
            IconButton(
              tooltip: 'Actualizar estado',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _busy ? null : _refresh,
            ),
        ],
      ),
      body: IndexedStack(
        index: _tab,
        children: [
          _home(),
          _console(),
          FileExplorer(active: _tab == 2, version: _local?.tag),
          _settings(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(
              icon: Icon(Icons.home_rounded), label: 'Inicio'),
          NavigationDestination(
              icon: Icon(Icons.terminal_rounded), label: 'Consola'),
          NavigationDestination(
              icon: Icon(Icons.folder_rounded), label: 'Archivos'),
          NavigationDestination(
              icon: Icon(Icons.tune_rounded), label: 'Ajustes'),
        ],
      ),
    );
  }

  Widget _card(Widget child) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: kSurface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: kLine),
        ),
        child: child,
      );

  Widget _version(String label, String value) => Expanded(
        child: _card(Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(color: kMuted, fontSize: 12)),
            const SizedBox(height: 6),
            Text(value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          ],
        )),
      );

  Widget _home() {
    final color = _running ? kGreen : kMuted;
    final update = _local != null &&
        _remote != null &&
        _local!.tag != _remote!.tag;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        _card(Column(
          children: [
            const SizedBox(height: 8),
            Container(
              width: 108,
              height: 108,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color.withOpacity(0.10),
                border: Border.all(color: color.withOpacity(0.55), width: 2),
              ),
              child: Icon(Icons.smart_toy_rounded, size: 50, color: color),
            ),
            const SizedBox(height: 18),
            Text(_running ? 'Activo' : 'Detenido',
                style:
                    const TextStyle(fontSize: 28, fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Text(_status,
                textAlign: TextAlign.center,
                style: const TextStyle(color: kMuted)),
            if (_busy) ...[
              const SizedBox(height: 16),
              LinearProgressIndicator(
                value: _progress,
                minHeight: 6,
                borderRadius: BorderRadius.circular(6),
              ),
            ],
          ],
        )),
        const SizedBox(height: 12),
        Row(children: [
          _version('Instalada', _local?.tag ?? '—'),
          const SizedBox(width: 12),
          _version('Disponible', _remote?.tag ?? '—'),
        ]),
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: _busy || _local == null ? null : _toggle,
          icon: Icon(_running ? Icons.stop_rounded : Icons.play_arrow_rounded),
          label: Text(_running ? 'Detener bot' : 'Iniciar bot'),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: _busy || _running ? null : _install,
          icon: const Icon(Icons.download_rounded),
          label: Text(_local == null
              ? 'Instalar programa'
              : update
                  ? 'Actualizar a ${_remote!.tag}'
                  : 'Reinstalar programa'),
        ),
        if (_running)
          const Padding(
            padding: EdgeInsets.only(top: 10),
            child: Text('Detén el bot para actualizarlo.',
                textAlign: TextAlign.center,
                style: TextStyle(color: kMuted, fontSize: 12)),
          ),
      ],
    );
  }

  Widget _console() => Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        child: Column(
          children: [
            Expanded(
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.black,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: kLine),
                ),
                child: _logs.isEmpty
                    ? const Center(
                        child: Text('Sin logs todavía.',
                            style: TextStyle(color: kMuted)))
                    : SelectionArea(
                        child: ListView.builder(
                          reverse: true,
                          itemCount: _logs.length,
                          itemBuilder: (_, i) => Text(
                            _logs[_logs.length - 1 - i],
                            style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 11.5,
                                height: 1.35),
                          ),
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _input,
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (_) => _send(),
              decoration: InputDecoration(
                hintText: 'Escribe al bot...',
                filled: true,
                fillColor: kSurface,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                  borderSide: BorderSide.none,
                ),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.send_rounded, color: kAccent),
                  onPressed: _send,
                ),
              ),
            ),
          ],
        ),
      );

  Widget _tile(
          IconData icon, String title, String subtitle, VoidCallback onTap) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Material(
          color: kSurface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: const BorderSide(color: kLine),
          ),
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
            leading: Icon(icon, color: kAccent),
            title: Text(title),
            subtitle: Text(subtitle, style: const TextStyle(color: kMuted)),
            trailing: const Icon(Icons.chevron_right_rounded, color: kMuted),
            onTap: onTap,
          ),
        ),
      );

  Widget _settings() => ListView(
        padding: const EdgeInsets.all(20),
        children: [
          _tile(
              Icons.notifications_active_outlined,
              'Permiso de notificación',
              _notif ? 'Concedido' : 'Pendiente',
              _requestNotification),
          _tile(
              Icons.battery_charging_full_rounded,
              'Batería sin restricción',
              _battery ? 'Activada' : 'Toca para revisar',
              () => _open('openBatteryOptimizationSettings')),
          _tile(
              Icons.settings_outlined,
              'Ajustes de notificación',
              'Abrir los ajustes del sistema',
              () => _open('openNotificationSettings')),
          _tile(Icons.visibility_outlined, 'Vista previa',
              'Cómo se ve la notificación', _notificationDialog),
        ],
      );
}
