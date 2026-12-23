import 'package:flutter/material.dart';

import '../../core/models.dart';
import 'search_screen.dart';

class TripEditor extends StatefulWidget {
  const TripEditor({
    super.key,
    required this.options,
    required this.start,
    required this.end,
  });
  final TripOptions options;
  final Place start;
  final Place end;

  @override
  State<TripEditor> createState() => _TripEditorState();
}

class _TripEditorState extends State<TripEditor> {
  late final stops = [...widget.options.stops];
  late final avoid = {...widget.options.avoid};
  late bool fastest = widget.options.fastest;

  Future<void> add() async {
    final place = await Navigator.of(context).push<Place>(
      MaterialPageRoute(builder: (_) => const SearchScreen(mode: 'stop')),
    );
    if (!mounted || place == null) return;
    if ([
      widget.start,
      ...stops,
      widget.end,
    ].any((p) => p.id == place.id || p.point == place.point)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('That place is already on this trip.')),
      );
      return;
    }
    setState(() => stops.add(place));
  }

  void move(int i, int target) => setState(() {
    final place = stops.removeAt(i);
    stops.insert(target, place);
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Route options')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          ListTile(
            leading: const Icon(Icons.trip_origin),
            title: Text(widget.start.name),
          ),
          for (final (i, stop) in stops.indexed)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: CircleAvatar(radius: 15, child: Text('${i + 1}')),
              title: Text(
                stop.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (i > 0)
                    IconButton(
                      tooltip: 'Move up',
                      icon: const Icon(Icons.arrow_upward),
                      onPressed: () => move(i, i - 1),
                    ),
                  if (i + 1 < stops.length)
                    IconButton(
                      tooltip: 'Move down',
                      icon: const Icon(Icons.arrow_downward),
                      onPressed: () => move(i, i + 1),
                    ),
                  IconButton(
                    tooltip: 'Remove stop',
                    icon: const Icon(Icons.close),
                    onPressed: () => setState(() => stops.removeAt(i)),
                  ),
                ],
              ),
            ),
          if (stops.length < 5)
            TextButton.icon(
              onPressed: add,
              icon: const Icon(Icons.add),
              label: const Text('Add stop'),
            ),
          ListTile(
            leading: const Icon(Icons.flag_outlined),
            title: Text(widget.end.name),
          ),
          const Divider(),
          if (!widget.options.mode.supportsAlternatives)
            ListTile(
              title: Text(
                '${widget.options.mode.label} directions show one route.',
              ),
            )
          else if (stops.isEmpty)
            DropdownButtonFormField<bool>(
              initialValue: fastest,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Prefer when alternatives exist',
              ),
              items: const [
                DropdownMenuItem(value: true, child: Text('Fastest route')),
                DropdownMenuItem(
                  value: false,
                  child: Text('Least time with weak signal'),
                ),
              ],
              onChanged: (value) => setState(() => fastest = value ?? false),
            )
          else
            const ListTile(
              title: Text(
                'Stops are visited in order. One route will be shown.',
              ),
            ),
          for (final entry in const {
            'tollways': 'Avoid tolls',
            'highways': 'Avoid highways',
            'ferries': 'Avoid ferries',
          }.entries)
            if (widget.options.mode.supportsAvoid(entry.key))
              SwitchListTile(
                title: Text(entry.value),
                value: avoid.contains(entry.key),
                onChanged: (value) => setState(() {
                  if (value) {
                    avoid.add(entry.key);
                  } else {
                    avoid.remove(entry.key);
                  }
                }),
              ),
        ],
      ),
    ),
    bottomNavigationBar: SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: FilledButton(
          onPressed: () => Navigator.pop(
            context,
            TripOptions(
              mode: widget.options.mode,
              stops: stops,
              avoid: avoid,
              fastest: fastest,
            ),
          ),
          child: const Text('Apply route options'),
        ),
      ),
    ),
  );
}
