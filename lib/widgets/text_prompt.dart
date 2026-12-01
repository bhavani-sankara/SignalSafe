// A small dialog that asks for one line of text.
//
// The dialog owns its TextEditingController and throws it away only when
// the dialog itself is gone. Disposing a controller right after
// `await showDialog(...)` returns crashes the app, because the dialog is
// still animating closed and still reading the controller.

import 'package:flutter/material.dart';

/// Shows a one-field dialog and returns the trimmed text, or null if the
/// person cancelled or left it empty.
Future<String?> showTextPrompt(
  BuildContext context, {
  required String title,
  String initial = '',
  String? hint,
  String saveLabel = 'Save',
}) async {
  final text = await showDialog<String>(
    context: context,
    builder: (_) => TextPromptDialog(
      title: title,
      initial: initial,
      hint: hint,
      saveLabel: saveLabel,
    ),
  );
  final trimmed = text?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

class TextPromptDialog extends StatefulWidget {
  const TextPromptDialog({
    super.key,
    required this.title,
    this.initial = '',
    this.hint,
    this.saveLabel = 'Save',
  });

  final String title;
  final String initial;
  final String? hint;
  final String saveLabel;

  @override
  State<TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<TextPromptDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() => Navigator.pop(context, _controller.text);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _save(),
        decoration: InputDecoration(hintText: widget.hint),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: Text(widget.saveLabel)),
      ],
    );
  }
}
