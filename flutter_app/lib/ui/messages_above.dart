import 'dart:math' as math;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// Around a page's Scaffold: short messages float above the [KeepClear] at the bottom of that page. A name
/// was confirmed while listening, and "Undo" lay on the Pause button until it went away.
class MessagesAbove extends StatefulWidget {
  const MessagesAbove({super.key, required this.child});
  final Widget child;

  @override
  State<MessagesAbove> createState() => _MessagesAboveState();
}

class _MessagesAboveState extends State<MessagesAbove> {
  Object? _owner;
  double _height = 0;

  void _set(Object owner, double height) {
    if (!mounted || (height == 0 && _owner != owner) || (_owner == owner && _height == height)) return;
    setState(() {
      _owner = owner;
      _height = height;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // In a very low window a message may cover the player: there is no room for both.
    final lift = math.min(_height, MediaQuery.sizeOf(context).height / 3);
    return Theme(
      data: theme.copyWith(snackBarTheme: theme.snackBarTheme.copyWith(insetPadding: EdgeInsets.fromLTRB(15, 5, 15, 10 + lift))),
      child: widget.child,
    );
  }
}

/// A short message, no larger than its words need, so that it covers little of the page.
SnackBar shortMessage(
  BuildContext context,
  String text, {
  VoidCallback? undo,
  Duration duration = const Duration(seconds: 4),
  bool? persist = false,
}) {
  const side = 14.0, end = 8.0, widest = 440.0;
  final theme = Theme.of(context).textTheme, scaler = MediaQuery.textScalerOf(context);
  final style = theme.bodyMedium!.copyWith(fontSize: 13);
  double widthOf(String words, TextStyle? style) {
    final painter = TextPainter(text: TextSpan(text: words, style: style), textDirection: TextDirection.ltr, textScaler: scaler)..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  // Around the button SnackBar puts 16 inside and half of [end] outside, on both sides.
  final button = undo == null ? side : math.max(64, widthOf('Undo', theme.labelLarge) + 32) + end * 2;
  return SnackBar(
    behavior: SnackBarBehavior.floating, // only these can be narrower than the page
    width: math.min(math.min(widest, MediaQuery.sizeOf(context).width - 30), (side + widthOf(text, style) + button + 2).ceilToDouble()),
    padding: EdgeInsets.only(left: side, right: undo == null ? side : end),
    actionOverflowThreshold: 1, // the button beside the words, never on a line of its own
    persist: persist,
    duration: duration,
    content: Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Text(text, style: TextStyle(fontSize: style.fontSize)),
    ),
    action: undo == null ? null : SnackBarAction(label: 'Undo', onPressed: undo),
  );
}

/// What must stay in reach at the bottom of a page while a message shows.
class KeepClear extends StatefulWidget {
  const KeepClear({super.key, required this.child});
  final Widget child;

  @override
  State<KeepClear> createState() => _KeepClearState();
}

class _KeepClearState extends State<KeepClear> {
  _MessagesAboveState? _page;

  void _tell(double height) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Messages already keep off the edge of the screen themselves.
      if (mounted) _page?._set(this, math.max(0, height - MediaQuery.paddingOf(context).bottom));
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _page = context.findAncestorStateOfType<_MessagesAboveState>();
  }

  @override
  void dispose() {
    final page = _page;
    WidgetsBinding.instance.addPostFrameCallback((_) => page?._set(this, 0));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _Measure(onHeight: _tell, child: widget.child);
}

class _Measure extends SingleChildRenderObjectWidget {
  const _Measure({required this.onHeight, required super.child});
  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderMeasure(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderMeasure renderObject) => renderObject.onHeight = onHeight;
}

class _RenderMeasure extends RenderProxyBox {
  _RenderMeasure(this.onHeight);
  ValueChanged<double> onHeight;
  double? _last;

  @override
  void performLayout() {
    super.performLayout();
    if (_last == size.height) return;
    onHeight(_last = size.height);
  }
}
