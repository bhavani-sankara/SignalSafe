import 'package:flutter/material.dart';

/// Asks for one line of text in a dialog. Returns the trimmed text, or null
/// on Cancel or when it's left empty.
///
/// The dialog owns its text field, so the field is disposed only after the
/// dialog has finished animating out. Disposing it from the caller right
/// after `showDialog` returns crashes the app ("_elements.contains").
Future<String?> promptText(
  BuildContext context, {
  required String title,
  String initial = '',
  String? hint,
  String action = 'Save',
}) async {
  final text = await showDialog<String>(
    context: context,
    builder: (_) =>
        _TextPrompt(title: title, initial: initial, hint: hint, action: action),
  );
  final trimmed = text?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

class _TextPrompt extends StatefulWidget {
  const _TextPrompt({
    required this.title,
    required this.initial,
    required this.hint,
    required this.action,
  });

  final String title;
  final String initial;
  final String? hint;
  final String action;

  @override
  State<_TextPrompt> createState() => _TextPromptState();
}

class _TextPromptState extends State<_TextPrompt> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(hintText: widget.hint),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: Text(widget.action),
        ),
      ],
    );
  }
}
