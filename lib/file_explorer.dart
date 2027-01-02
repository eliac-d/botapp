import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

const _surface = Color(0xFF131316);
const _accent = Color(0xFFFF7A00);
const _muted = Color(0xFF9A9AA5);
const _maxEdit = 1024 * 1024;
const _protected = ['sessions', 'database_data', 'database/local_db.json'];

String _name(String path) => path.split('/').last;

class ProjectEdits {
  static bool _persistent(String rel) =>
      _protected.any((p) => rel == p || rel.startsWith('$p/'));

  static Future<List<String>> _deleted(String base) async {
    final file = File('$base/edits/deleted.json');
    if (!await file.exists()) return [];
    return List<String>.from(jsonDecode(await file.readAsString()) as List);
  }

  static Future<void> _saveDeleted(String base, List<String> list) async {
    final file = File('$base/edits/deleted.json');
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(list));
  }

  static Future<void> _copy(String from, String to) async {
    final type = await FileSystemEntity.type(from);
    if (type == FileSystemEntityType.directory) {
      await Directory(to).create(recursive: true);
      await for (final item in Directory(from).list()) {
        await _copy(item.path, '$to/${_name(item.path)}');
      }
    } else if (type == FileSystemEntityType.file) {
      await File(to).parent.create(recursive: true);
      await File(from).copy(to);
    }
  }

  static Future<void> _remove(String path) async {
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.directory) {
      await Directory(path).delete(recursive: true);
    } else if (type == FileSystemEntityType.link) {
      await Link(path).delete();
    } else if (type == FileSystemEntityType.file) {
      await File(path).delete();
    }
  }

  static Future<void> changed(String base, String root, String rel) async {
    if (_persistent(rel)) return;
    final deleted = await _deleted(base);
    deleted.remove(rel);
    await _saveDeleted(base, deleted);
    await _copy('$root/$rel', '$base/edits/files/$rel');
  }

  static Future<void> removed(String base, String rel) async {
    if (_persistent(rel)) return;
    await _remove('$base/edits/files/$rel');
    final deleted = await _deleted(base);
    if (!deleted.contains(rel)) deleted.add(rel);
    await _saveDeleted(base, deleted);
  }

  static Future<void> apply(String base, String target) async {
    for (final rel in await _deleted(base)) {
      await _remove('$target/$rel');
    }
    await _copy('$base/edits/files', target);
  }

  static Future<void> discard(String base) async {
    await _remove('$base/edits');
  }
}

class FileExplorer extends StatefulWidget {
  final bool active;
  final String? version;

  const FileExplorer({super.key, required this.active, this.version});

  @override
  State<FileExplorer> createState() => _FileExplorerState();
}

class _FileExplorerState extends State<FileExplorer> {
  String _base = '';
  String _rel = '';
  String _query = '';
  List<FileSystemEntity> _items = [];

  String get _root => '$_base/runtime/bot';

  String _join(String name) => _rel.isEmpty ? name : '$_rel/$name';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(FileExplorer old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active || old.version != widget.version) _load();
  }

  Future<void> _load() async {
    final support = await getApplicationSupportDirectory();
    _base = '${support.path}/kirito_bot';
    var dir = Directory(_rel.isEmpty ? _root : '$_root/$_rel');
    if (!await dir.exists()) {
      _rel = '';
      dir = Directory(_root);
    }
    final items =
        await dir.exists() ? await dir.list().toList() : <FileSystemEntity>[];
    items.sort((a, b) {
      final folder = (b is Directory ? 1 : 0) - (a is Directory ? 1 : 0);
      if (folder != 0) return folder;
      return _name(a.path).toLowerCase().compareTo(_name(b.path).toLowerCase());
    });
    if (mounted) setState(() => _items = items);
  }

  void _go(String rel) {
    _rel = rel;
    _query = '';
    _load();
  }

  void _up() {
    final cut = _rel.lastIndexOf('/');
    _go(cut < 0 ? '' : _rel.substring(0, cut));
  }

  void _notify(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(text)));
  }

  Future<String?> _askName(String title, [String initial = '']) async {
    var value = initial;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _surface,
        title: Text(title),
        content: TextFormField(
          initialValue: initial,
          autofocus: true,
          autocorrect: false,
          onChanged: (v) => value = v,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, value.trim()),
              child: const Text('Aceptar')),
        ],
      ),
    );
    if (result == null || result.isEmpty) return null;
    if (result.contains('/') || result == '.' || result == '..') {
      _notify('Nombre no válido.');
      return null;
    }
    return result;
  }

  Future<bool> _confirm(String title, String message) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: _surface,
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancelar')),
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Confirmar')),
          ],
        ),
      ) ??
      false;

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      _notify('Error: $e');
    }
    await _load();
  }

  Future<void> _create(bool folder) async {
    final name = await _askName(folder ? 'Nueva carpeta' : 'Nuevo archivo');
    if (name == null) return;
    final rel = _join(name);
    final path = '$_root/$rel';
    if (await FileSystemEntity.type(path) != FileSystemEntityType.notFound) {
      _notify('Ya existe.');
      return;
    }
    await _run(() async {
      if (folder) {
        await Directory(path).create();
      } else {
        await File(path).create();
      }
      await ProjectEdits.changed(_base, _root, rel);
    });
    if (!folder) await _edit(rel);
  }

  Future<void> _rename(FileSystemEntity item) async {
    final old = _join(_name(item.path));
    if (_protected.contains(old)) {
      _notify('Este elemento guarda tus datos y no se puede renombrar.');
      return;
    }
    final name = await _askName('Renombrar', _name(item.path));
    if (name == null) return;
    final rel = _join(name);
    if (await FileSystemEntity.type('$_root/$rel') !=
        FileSystemEntityType.notFound) {
      _notify('Ya existe.');
      return;
    }
    await _run(() async {
      await item.rename('$_root/$rel');
      await ProjectEdits.removed(_base, old);
      await ProjectEdits.changed(_base, _root, rel);
    });
  }

  Future<void> _delete(FileSystemEntity item) async {
    final rel = _join(_name(item.path));
    if (_protected.contains(rel) || rel == 'database') {
      _notify('Este elemento guarda tus datos y no se puede eliminar.');
      return;
    }
    if (!await _confirm('Eliminar', '¿Eliminar "${_name(item.path)}"?')) return;
    await _run(() async {
      await item.delete(recursive: true);
      await ProjectEdits.removed(_base, rel);
    });
  }

  Future<void> _edit(String rel) async {
    final file = File('$_root/$rel');
    try {
      if (await file.length() > _maxEdit) {
        _notify('Archivo demasiado grande para editar (máximo 1 MB).');
        return;
      }
      final text = await file.readAsString();
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => CodeEditor(
            title: _name(rel),
            initial: text,
            onSave: (value) async {
              await file.writeAsString(value, flush: true);
              await ProjectEdits.changed(_base, _root, rel);
            },
          ),
        ),
      );
      await _load();
    } catch (_) {
      _notify('No es un archivo de texto o no se pudo abrir.');
    }
  }

  Future<void> _menu(String value) async {
    if (value == 'file') await _create(false);
    if (value == 'folder') await _create(true);
    if (value == 'discard' &&
        await _confirm('Descartar cambios',
            'Al pulsar "Reinstalar programa" volverán los archivos originales.')) {
      await _run(() => ProjectEdits.discard(_base));
    }
  }

  @override
  Widget build(BuildContext context) {
    final shown = _items
        .where((e) => _name(e.path).toLowerCase().contains(_query))
        .toList();
    return PopScope(
      canPop: !widget.active || _rel.isEmpty,
      onPopInvoked: (didPop) {
        if (!didPop) _up();
      },
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: Row(
              children: [
                IconButton(
                  onPressed: _rel.isEmpty ? null : _up,
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
                Expanded(
                  child: Text('/$_rel',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: _muted)),
                ),
                PopupMenuButton<String>(
                  icon: const Icon(Icons.add_circle_outline, color: _accent),
                  onSelected: _menu,
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'file', child: Text('Nuevo archivo')),
                    PopupMenuItem(
                        value: 'folder', child: Text('Nueva carpeta')),
                    PopupMenuItem(
                        value: 'discard', child: Text('Descartar mis cambios')),
                  ],
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              key: ValueKey(_rel),
              onChanged: (v) => setState(() => _query = v.toLowerCase()),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: _surface,
                prefixIcon: const Icon(Icons.search_rounded),
                hintText: 'Buscar en esta carpeta',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          Expanded(
            child: shown.isEmpty
                ? const Center(
                    child: Text('No hay archivos.',
                        style: TextStyle(color: _muted)))
                : ListView.builder(
                    padding: const EdgeInsets.all(8),
                    itemCount: shown.length,
                    itemBuilder: (_, i) {
                      final item = shown[i];
                      final name = _name(item.path);
                      final folder = item is Directory;
                      return ListTile(
                        leading: Icon(
                          folder
                              ? Icons.folder_rounded
                              : Icons.description_outlined,
                          color: folder ? _accent : _muted,
                        ),
                        title: Text(name,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        onTap: () =>
                            folder ? _go(_join(name)) : _edit(_join(name)),
                        trailing: PopupMenuButton<String>(
                          onSelected: (v) {
                            if (v == 'rename') _rename(item);
                            if (v == 'delete') _delete(item);
                            if (v == 'copy') {
                              Clipboard.setData(
                                  ClipboardData(text: _join(name)));
                            }
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                                value: 'rename', child: Text('Renombrar')),
                            PopupMenuItem(
                                value: 'copy', child: Text('Copiar ruta')),
                            PopupMenuItem(
                                value: 'delete', child: Text('Eliminar')),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class CodeEditor extends StatefulWidget {
  final String title;
  final String initial;
  final Future<void> Function(String) onSave;

  const CodeEditor({
    super.key,
    required this.title,
    required this.initial,
    required this.onSave,
  });

  @override
  State<CodeEditor> createState() => _CodeEditorState();
}

class _CodeEditorState extends State<CodeEditor> {
  late final _text = TextEditingController(text: widget.initial);
  final _undo = UndoHistoryController();
  late String _saved = widget.initial;

  bool get _dirty => _text.text != _saved;

  @override
  void dispose() {
    _text.dispose();
    _undo.dispose();
    super.dispose();
  }

  void _notify(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _save() async {
    final value = _text.text;
    try {
      if (widget.title.endsWith('.json')) jsonDecode(value);
      await widget.onSave(value);
      if (!mounted) return;
      setState(() => _saved = value);
      _notify('Guardado. Reinicia el bot para aplicar los cambios.');
    } on FormatException catch (e) {
      _notify('JSON no válido: ${e.message}');
    } catch (e) {
      _notify('No se pudo guardar: $e');
    }
  }

  void _insert(String symbol) {
    final selection = _text.selection;
    if (!selection.isValid) return;
    _text.value = TextEditingValue(
      text: _text.text.replaceRange(selection.start, selection.end, symbol),
      selection:
          TextSelection.collapsed(offset: selection.start + symbol.length),
    );
    setState(() {});
  }

  Future<void> _leave() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _surface,
        title: const Text('Cambios sin guardar'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Seguir editando')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Descartar')),
        ],
      ),
    );
    if (discard == true && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_dirty,
      onPopInvoked: (didPop) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text('${_dirty ? '• ' : ''}${widget.title}',
              style: const TextStyle(fontSize: 16)),
          actions: [
            IconButton(
                onPressed: _undo.undo, icon: const Icon(Icons.undo_rounded)),
            IconButton(
                onPressed: _undo.redo, icon: const Icon(Icons.redo_rounded)),
            IconButton(
                onPressed: _save,
                icon: const Icon(Icons.save_rounded, color: _accent)),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: TextField(
                  controller: _text,
                  undoController: _undo,
                  onChanged: (_) => setState(() {}),
                  expands: true,
                  maxLines: null,
                  autocorrect: false,
                  enableSuggestions: false,
                  smartQuotesType: SmartQuotesType.disabled,
                  smartDashesType: SmartDashesType.disabled,
                  textAlignVertical: TextAlignVertical.top,
                  style: const TextStyle(
                      fontFamily: 'monospace', fontSize: 13, height: 1.4),
                  decoration: const InputDecoration(
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.all(12),
                  ),
                ),
              ),
              Container(
                color: _surface,
                height: 46,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final s in const [
                      '  ', '{', '}', '(', ')', '[', ']', ';', ':', ',',
                      '.', '=', "'", '"', '`', r'$', '=>', '/'
                    ])
                      TextButton(
                        onPressed: () => _insert(s),
                        child: Text(s == '  ' ? 'Tab' : s,
                            style: const TextStyle(
                                fontFamily: 'monospace', color: Colors.white)),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
