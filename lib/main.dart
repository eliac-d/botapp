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
    'https://github.com/eliac-d/kirito-Bot-MD/releases/latest/download/latest.json';

const kBg = Color(0xFF09090B);
const kSurface = Color(0xFF131316);
const kLine = Color(0x14FFFFFF);
const kAccent = Color(0xFFFF7A00);
const kMuted = Color(0xFF9A9AA5);
const kGreen = Color(0xFF3DDC97);
const kWhatsApp = Color(0xFF25D366);
const kChannelUrl = 'https://whatsapp.com/channel/0029VbC195k9xVJWUtGQ2m29';
const kSupportUrl =
    'https://wa.me/50432955554?text=Hola%2C%20necesito%20soporte%20con%20Kirito-Bot%20MD';
const kSteps = ['Descarga', 'Verificación', 'Descompresión', 'Instalación'];

class InstallProgress {
  final double value;
  final int step;
  final String detail;

  const InstallProgress(this.value, this.step, this.detail);
}

String megabytes(int bytes) => (bytes / 1048576).toStringAsFixed(1);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const KiritoBotApp());
}

class KiritoBotApp extends StatelessWidget {
  const KiritoBotApp({super.key});

  @override
  Widget build(BuildContext context) {
    final shape =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));
    return MaterialApp(
      title: 'Kirito-Bot MD',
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
  static const _method = MethodChannel('kirito.bot/runtime');
  static const _events = EventChannel('kirito.bot/logs');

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

  Future<Map<String, dynamic>> stats() async {
    try {
      return await _method.invokeMapMethod<String, dynamic>('stats') ?? {};
    } catch (_) {
      return {};
    }
  }

  Future<void> call(String name, [Map<String, dynamic>? args]) =>
      _method.invokeMethod(name, args);
}

Future<void> extractBundle(String tar, String target, SendPort port) =>
    Isolate.run(() async {
      final files = TarDecoder().decodeBytes(await File(tar).readAsBytes());
      var done = 0;
      var last = -1;
      for (final file in files) {
        final path = '$target/${file.name.replaceAll('..', '')}';
        if (file.isFile) {
          final out = File(path);
          await out.parent.create(recursive: true);
          await out.writeAsBytes(file.content as List<int>);
        } else {
          await Directory(path).create(recursive: true);
        }
        done++;
        final percent = done * 100 ~/ files.length;
        if (percent != last) {
          last = percent;
          port.send([done, files.length]);
        }
      }
    });

class Installer {
  Future<String> basePath() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}/kirito_bot');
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
      BotRelease release, void Function(InstallProgress) progress) async {
    final base = await basePath();
    final archive = File('$base/bundle-${release.version}.tar.gz');
    final tar = File('$base/bundle.tar');
    progress(const InstallProgress(0, 0, 'Conectando...'));

    final client = http.Client();
    try {
      final res =
          await client.send(http.Request('GET', Uri.parse(release.url)));
      if (res.statusCode != 200) {
        throw Exception('Error descargando bundle (${res.statusCode})');
      }
      final total = res.contentLength ?? 0;
      var received = 0;
      final watch = Stopwatch()..start();
      var shown = -250;
      final sink = archive.openWrite();
      try {
        await sink.addStream(res.stream.map((chunk) {
          received += chunk.length;
          if (watch.elapsedMilliseconds - shown >= 250) {
            shown = watch.elapsedMilliseconds;
            final speed = received * 1000 ~/ (shown + 1);
            final part = total > 0 ? received / total : 0.0;
            progress(InstallProgress(
                part * 0.65,
                0,
                '${megabytes(received)} de ${megabytes(total)} MB · '
                '${megabytes(speed)} MB/s'));
          }
          return chunk;
        }));
      } finally {
        await sink.close();
      }
    } finally {
      client.close();
    }

    final size = await archive.length();
    Stream<List<int>> tracked(double start, double span, int step) {
      var read = 0;
      var last = -1;
      return archive.openRead().map((chunk) {
        read += chunk.length;
        final percent = read * 100 ~/ size;
        if (percent != last) {
          last = percent;
          progress(InstallProgress(
              start + span * read / size, step, '$percent% procesado'));
        }
        return chunk;
      });
    }

    final digest = await sha256.bind(tracked(0.65, 0.07, 1)).first;
    if (digest.toString() != release.hash) {
      await archive.delete();
      throw Exception('Hash SHA-256 inválido. Instalación cancelada.');
    }

    await tracked(0.72, 0.10, 2).transform(gzip.decoder).pipe(tar.openWrite());

    final staging = Directory('$base/runtime_staging');
    if (await staging.exists()) await staging.delete(recursive: true);
    await staging.create(recursive: true);
    final port = ReceivePort();
    port.listen((message) {
      final done = message[0] as int;
      final total = message[1] as int;
      progress(InstallProgress(
          0.82 + 0.16 * done / total, 3, '$done de $total archivos'));
    });
    try {
      await extractBundle(tar.path, staging.path, port.sendPort);
    } finally {
      port.close();
    }
    await ProjectEdits.apply(base, '${staging.path}/bot');
    await dataPath();

    final runtime = Directory('$base/runtime');
    final backup = Directory('$base/runtime_prev');
    if (await backup.exists()) await backup.delete(recursive: true);
    if (await runtime.exists()) await runtime.rename(backup.path);
    await staging.rename(runtime.path);
    if (await backup.exists()) await backup.delete(recursive: true);

    await File('$base/manifest.json').writeAsString(jsonEncode(release.json));
    await tar.delete();
    await archive.delete();
    progress(InstallProgress(1, 3, 'Instalación completada (${release.tag}).'));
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
  InstallProgress _progress = const InstallProgress(0, 0, '');
  Timer? _timer;
  Map<String, dynamic> _stats = {};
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
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
    _bootstrap();
  }

  Future<void> _poll() async {
    if (!_running || _busy) return;
    final stats = await _bridge.stats();
    final running = await _bridge.flag('isRunning');
    if (!mounted) return;
    setState(() {
      _stats = stats;
      _running = running;
    });
  }

  Future<void> _restart() async {
    if (!await _bridge.flag('restartBot')) {
      _notify('El bot no está en ejecución.');
    }
  }

  Future<void> _link(String url) async {
    if (!await _bridge.flag('openUrl', {'url': url})) {
      _notify('No se pudo abrir el enlace.');
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sub?.cancel();
    _timer?.cancel();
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
            title: Text('Kirito-Bot MD · Activo'),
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
      _progress = const InstallProgress(0, 0, 'Preparando...');
      _status = 'Consultando última versión...';
    });
    String? error;
    try {
      final release = await _installer.latest();
      await _installer.install(release, (p) {
        if (!mounted) return;
        setState(() {
          _progress = p;
          _status = 'Instalando ${release.tag}';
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
    const titles = ['Kirito-Bot MD', 'Consola', 'Archivos', 'Ajustes'];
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

  Widget _stat(IconData icon, String label, String value) => Expanded(
        child: _card(Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: kAccent, size: 22),
            const SizedBox(height: 10),
            Text(value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(color: kMuted, fontSize: 12)),
          ],
        )),
      );

  Widget _hero() {
    final color = _running ? kGreen : kAccent;
    final state = _busy
        ? 'Instalando'
        : _running
            ? (_stats['state'] as String? ?? 'Activo')
            : 'Detenido';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: color.withOpacity(0.35)),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [color.withOpacity(0.22), kSurface],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.circle, size: 10, color: color),
            const SizedBox(width: 8),
            const Text('KIRITO SYSTEM',
                style: TextStyle(
                    color: kMuted, fontSize: 12, letterSpacing: 3)),
          ]),
          const SizedBox(height: 14),
          Text(state,
              style:
                  const TextStyle(fontSize: 30, fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text(_status, style: const TextStyle(color: kMuted)),
        ],
      ),
    );
  }

  Widget _installCard() => _card(TweenAnimationBuilder<double>(
        tween: Tween(end: _progress.value),
        duration: const Duration(milliseconds: 300),
        builder: (_, value, __) => Column(
          children: [
            SizedBox(
              width: 150,
              height: 150,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  CircularProgressIndicator(
                    value: value,
                    strokeWidth: 10,
                    strokeCap: StrokeCap.round,
                    backgroundColor: kLine,
                  ),
                  Center(
                    child: Text('${(value * 100).floor()}%',
                        style: const TextStyle(
                            fontSize: 32, fontWeight: FontWeight.w800)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            Text(_progress.detail,
                textAlign: TextAlign.center,
                style: const TextStyle(color: kMuted)),
            const SizedBox(height: 14),
            for (var i = 0; i < kSteps.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  Icon(
                    i < _progress.step || value >= 1
                        ? Icons.check_circle_rounded
                        : i == _progress.step
                            ? Icons.downloading_rounded
                            : Icons.circle_outlined,
                    size: 20,
                    color: i < _progress.step || value >= 1
                        ? kGreen
                        : i == _progress.step
                            ? kAccent
                            : kMuted,
                  ),
                  const SizedBox(width: 10),
                  Text(kSteps[i]),
                ]),
              ),
          ],
        ),
      ));

  Widget _linkButton(IconData icon, String label, String url) => Expanded(
        child: OutlinedButton(
          onPressed: () => _link(url),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(76),
            backgroundColor: kWhatsApp.withOpacity(0.08),
            side: BorderSide(color: kWhatsApp.withOpacity(0.35)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: kWhatsApp),
              const SizedBox(height: 6),
              Text(label, textAlign: TextAlign.center),
            ],
          ),
        ),
      );

  Widget _home() {
    final update =
        _local != null && _remote != null && _local!.tag != _remote!.tag;
    final up = _running ? (_stats['uptime'] as int? ?? 0) : 0;
    final time = '${up ~/ 3600}h ${(up % 3600) ~/ 60}m ${up % 60}s';
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        _hero(),
        const SizedBox(height: 12),
        if (_busy)
          _installCard()
        else ...[
          Row(children: [
            _stat(Icons.timer_outlined, 'Tiempo activo',
                _running ? time : '—'),
            const SizedBox(width: 12),
            _stat(Icons.memory_rounded, 'Memoria',
                _running ? '${_stats['ram'] ?? 0} MB' : '—'),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            _stat(Icons.inventory_2_outlined, 'Instalada', _local?.tag ?? '—'),
            const SizedBox(width: 12),
            _stat(Icons.cloud_outlined, 'Disponible', _remote?.tag ?? '—'),
          ]),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _local == null ? null : _toggle,
            icon:
                Icon(_running ? Icons.stop_rounded : Icons.play_arrow_rounded),
            label: Text(_running ? 'Detener bot' : 'Iniciar bot'),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _running ? null : _install,
            icon: const Icon(Icons.download_rounded),
            label: Text(_local == null
                ? 'Instalar programa'
                : update
                    ? 'Actualizar a ${_remote!.tag}'
                    : 'Reinstalar programa'),
          ),
        ],
        const SizedBox(height: 24),
        const Text('Comunidad y ayuda',
            style: TextStyle(color: kMuted, fontSize: 13)),
        const SizedBox(height: 10),
        Row(children: [
          _linkButton(
              Icons.campaign_rounded, 'Canal de WhatsApp', kChannelUrl),
          const SizedBox(width: 12),
          _linkButton(
              Icons.support_agent_rounded, 'Soporte en WhatsApp', kSupportUrl),
        ]),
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
            FilledButton.icon(
              onPressed: _running ? _restart : null,
              icon: const Icon(Icons.restart_alt_rounded),
              label: const Text('Reiniciar bot'),
              style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(44)),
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
