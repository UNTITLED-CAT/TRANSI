import 'package:material_ui/material_ui.dart';

import '../logic/data.dart';
import '../logic/words.dart';
import 'theme.dart';

/// What the filters and the layers of the map are made of.

/// Opens a small window from below. What stands above it stays readable: it changes with every touch.
Future<void> openSheet(BuildContext context, Widget sheet) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  barrierColor: const Color(0x26142628),
  builder: (_) => sheet,
);

/// A window from below: its title with one deed beside it, and the rows.
class SheetBody extends StatelessWidget {
  const SheetBody(this.title, {required this.children, this.action, super.key});

  final String title;
  final Widget? action;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // As high with the deed as without it, or the rows would jump.
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(
              children: [
                Expanded(child: Text(title, style: Theme.of(context).textTheme.titleLarge)),
                ?action,
              ],
            ),
          ),
          const SizedBox(height: 4),
          ...children,
        ],
      ),
    ),
  );
}

/// Something that is on or off: tinted while it is on.
class ToggleTile extends StatelessWidget {
  const ToggleTile({required this.icon, required this.label, required this.on, required this.onChanged, super.key});

  final IconData icon;
  final String label;
  final bool on;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Semantics(
      button: true,
      toggled: on,
      child: Material(
        color: on ? Hue.tint : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: on ? Hue.accent : Hue.line, width: 1.2),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onChanged(!on),
          child: Container(
            constraints: const BoxConstraints(minHeight: 60),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 22, color: on ? Hue.accent : Hue.soft),
                const SizedBox(height: 3),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: on ? FontWeight.w500 : FontWeight.w400,
                    color: on ? Hue.text : Hue.soft,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// Tiles side by side, equally wide.
class TileRow extends StatelessWidget {
  const TileRow(this.tiles, {super.key});

  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      children: [
        for (final (i, t) in tiles.indexed) ...[if (i > 0) const SizedBox(width: 8), Expanded(child: t)],
      ],
    ),
  );
}

/// A tile for every kind of transport, and one for the Deutschlandticket.
class ModeTiles extends StatelessWidget {
  const ModeTiles({
    required this.isOn,
    required this.onChanged,
    required this.ticket,
    required this.onTicket,
    super.key,
  });

  final bool Function(ModeGroup) isOn;
  final void Function(ModeGroup group, bool on) onChanged;
  final bool ticket;
  final ValueChanged<bool> onTicket;

  @override
  Widget build(BuildContext context) {
    final tiles = [
      for (final g in ModeGroup.values)
        ToggleTile(icon: _iconOf(g), label: groupName(g), on: isOn(g), onChanged: (on) => onChanged(g, on)),
      ToggleTile(icon: Icons.confirmation_number_outlined, label: 'DTICKET', on: ticket, onChanged: onTicket),
    ];
    return Column(children: [for (var i = 0; i < tiles.length; i += 3) TileRow(tiles.skip(i).take(3).toList())]);
  }

  static IconData _iconOf(ModeGroup g) => switch (g) {
    ModeGroup.city => Icons.tram,
    ModeGroup.bus => Icons.directions_bus,
    ModeGroup.regional => Icons.directions_railway,
    ModeGroup.longDistance => Icons.train,
    ModeGroup.rest => Icons.directions_boat,
  };
}
