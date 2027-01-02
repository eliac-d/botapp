import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class BotConsoleBar extends StatefulWidget {
  final List<String> logs;
  final VoidCallback onClear;

  const BotConsoleBar({super.key, required this.logs, required this.onClear});

  @override
  State<BotConsoleBar> createState() => _BotConsoleBarState();
}

class _BotConsoleBarState extends State<BotConsoleBar> {
  static const MethodChannel _channel = MethodChannel('kirito.bot/runtime');
  final TextEditingController _input = TextEditingController();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _notify(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    final sent = await _channel.invokeMethod<bool>('sendInput', {'text': text});
    if (!mounted) return;
    if (sent == true) {
      _input.clear();
    } else {
      _notify('El bot no está en ejecución.');
    }
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.logs.join('\n')));
    if (!mounted) return;
    _notify('Logs copiados.');
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        const SizedBox(height: 10),
        TextField(
          controller: _input,
          autocorrect: false,
          enableSuggestions: false,
          onSubmitted: (_) => _send(),
          decoration: InputDecoration(
            hintText: 'Escribe aquí (número, API Key...)',
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              onPressed: _send,
              icon: const Icon(Icons.send),
            ),
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton.icon(
              onPressed: _copy,
              icon: const Icon(Icons.copy),
              label: const Text('Copiar'),
            ),
            TextButton.icon(
              onPressed: widget.onClear,
              icon: const Icon(Icons.delete_outline),
              label: const Text('Limpiar'),
            ),
          ],
        ),
      ],
    );
  }
}
