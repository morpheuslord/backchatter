import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

export 'package:lucide_icons_flutter/lucide_icons.dart';
export 'package:material_ui/material_ui.dart' hide Chip, Step;

/// The two colour schemes. Black, white and grey carry the screens; each other colour has one job.
class Tones {
  const Tones({
    required this.dark, required this.bg, required this.p1, required this.p2, required this.p3, required this.ink,
    required this.dim, required this.faint, required this.line, required this.read, required this.ok, required this.wait,
    required this.stop, required this.leak,
  });

  final bool dark;
  final Color bg, p1, p2, p3, ink, dim, faint, line;

  /// Readable contents, and links.
  final Color read;
  final Color ok;

  /// Needs the owner.
  final Color wait;

  /// Blocked or failed.
  final Color stop;

  /// Trackers and personal data.
  final Color leak;

  static const night = Tones(
    dark: true, bg: Color(0xff000000), p1: Color(0xff101010), p2: Color(0xff1c1c1c), p3: Color(0xff2a2a2a), ink: Color(0xfffafafa),
    dim: Color(0xffa5a5a5), faint: Color(0xff717171), line: Color(0xff292929), read: Color(0xff5aa9ff), ok: Color(0xff3ecf7a),
    wait: Color(0xffffd60a), stop: Color(0xffff6161), leak: Color(0xffff9838),
  );
  static const day = Tones(
    dark: false, bg: Color(0xffffffff), p1: Color(0xfff5f5f5), p2: Color(0xffececec), p3: Color(0xffdedede), ink: Color(0xff090909),
    dim: Color(0xff5d5d5d), faint: Color(0xff797979), line: Color(0xffe1e1e1), read: Color(0xff0a5bd3), ok: Color(0xff0b7a3e),
    wait: Color(0xff806000), stop: Color(0xffc4142b), leak: Color(0xffb04a00),
  );

  static Tones of(BuildContext c) => Theme.of(c).brightness == Brightness.dark ? night : day;

  Color state(String s) => switch (s) { 'ok' => ok, 'wait' => wait, 'stop' => stop, 'leak' => leak, 'read' => read, _ => dim };
}

extension Look on BuildContext {
  Tones get t => Tones.of(this);
  Future<T?> go<T>(Widget page) => Navigator.of(this).push<T>(MaterialPageRoute(builder: (_) => page));
  void say(String words) => ScaffoldMessenger.of(this)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(words)));
}

TextStyle sans(double size, {int w = 400, Color? c, double? h}) => TextStyle(
  fontFamily: 'Archivo', fontSize: size, height: h ?? 1.35, color: c, fontWeight: FontWeight.values[w ~/ 100 - 1],
  fontVariations: [FontVariation('wght', w.toDouble()), const FontVariation('wdth', 96)],
);
TextStyle mono(double size, {int w = 400, Color? c}) =>
    TextStyle(fontFamily: 'Iosevka', fontSize: size, height: 1.35, color: c, fontWeight: w >= 600 ? FontWeight.w600 : FontWeight.w400);

ThemeData look(Tones t) {
  final scheme = ColorScheme(
    brightness: t.dark ? Brightness.dark : Brightness.light,
    primary: t.ink, onPrimary: t.bg, secondary: t.read, onSecondary: t.bg, error: t.stop, onError: t.bg,
    surface: t.bg, onSurface: t.ink, outline: t.line, surfaceTint: Colors.transparent,
  );
  return ThemeData(
    colorScheme: scheme, scaffoldBackgroundColor: t.bg, canvasColor: t.bg, fontFamily: 'Archivo',
    textTheme: TextTheme(bodyMedium: sans(14.5, c: t.ink), bodyLarge: sans(14.5, c: t.ink)),
    splashFactory: NoSplash.splashFactory, highlightColor: t.p2.withValues(alpha: .7), hoverColor: Colors.transparent,
    iconTheme: IconThemeData(color: t.ink, size: 20),
    textSelectionTheme: TextSelectionThemeData(cursorColor: t.ink, selectionColor: t.read.withValues(alpha: .35), selectionHandleColor: t.read),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: t.ink, contentTextStyle: sans(14, w: 500, c: t.bg), behavior: SnackBarBehavior.floating, elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: t.p1, elevation: 0, modalBarrierColor: Colors.black.withValues(alpha: .6),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(14))),
    ),
  );
}

/// Shown in place of a screen whose build threw, so a crash leaves a plain page, not a blank one.
/// Wired app-wide through [ErrorWidget.builder]. [t] comes in because the broken subtree may have
/// no theme above it. A tap goes back where there is somewhere to go.
class FailPage extends StatelessWidget {
  const FailPage(this.error, this.t, {super.key});
  final FlutterErrorDetails error;
  final Tones t;

  @override
  Widget build(BuildContext context) {
    final nav = Navigator.maybeOf(context);
    var why = error.exceptionAsString();
    if (why.length > 300) why = '${why.substring(0, 300)}…';
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Material(color: t.bg, child: SafeArea(child: Center(child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(LucideIcons.circleAlert, size: 22, color: t.stop), const SizedBox(width: 8),
            Text('Stopped', style: sans(15, w: 700, c: t.stop)),
          ]),
          const SizedBox(height: 10),
          Text('Something went wrong on this screen. The rest of the app still works.', textAlign: TextAlign.center, style: sans(14, c: t.dim)),
          const SizedBox(height: 16),
          Container(
            decoration: BoxDecoration(color: t.p1, borderRadius: BorderRadius.circular(8)), padding: const EdgeInsets.all(12),
            child: Text(why, style: mono(12, c: t.dim)),
          ),
          if (nav?.canPop() ?? false) Padding(padding: const EdgeInsets.only(top: 18), child: Row(children: [Btn('Go back', () => nav!.maybePop(), icon: LucideIcons.arrowLeft, wide: true)])),
        ]),
      )))),
    );
  }
}

/// A page with a title bar, optional underline tabs and an optional action bar at the bottom.
class Page extends StatelessWidget {
  const Page({super.key, required this.title, required this.children, this.actions = const [], this.tabs, this.bottom, this.refresh, this.root = false, this.scroll, this.lead, this.head, this.data = false, this.pill});
  final String title;

  /// A small picture before the title, or something in place of it.
  final Widget? lead, head;

  /// The title is a server or an address.
  final bool data;

  /// Floats over the top of the list, such as how many new entries wait there.
  final Widget? pill;
  final List<Widget> children;
  final List<Widget> actions;
  final Widget? tabs;
  final List<Widget>? bottom;
  final Future<void> Function()? refresh;
  final bool root;
  final ScrollController? scroll;

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    Widget list = ListView.builder(
      controller: scroll, padding: const EdgeInsets.only(bottom: 32), physics: const AlwaysScrollableScrollPhysics(),
      itemCount: children.length, itemBuilder: (_, i) => children[i],
    );
    if (refresh != null) list = RefreshIndicator(onRefresh: refresh!, color: t.ink, backgroundColor: t.p2, child: list);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (t.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(
        statusBarColor: Colors.transparent, systemNavigationBarColor: t.bg, systemNavigationBarIconBrightness: t.dark ? Brightness.light : Brightness.dark,
      ),
      child: Scaffold(
        body: SafeArea(
          bottom: !root,
          child: Column(children: [
            SizedBox(
              height: 52,
              child: Row(children: [
                if (root) const SizedBox(width: 16) else Padding(padding: const EdgeInsets.only(left: 4, right: 4), child: Tap(LucideIcons.arrowLeft, 'Back', () => Navigator.maybePop(context))),
                if (lead != null) Padding(padding: const EdgeInsets.only(right: 8), child: lead),
                Expanded(child: head ?? Semantics(header: true, child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: data ? mono(16, w: 600, c: t.ink) : sans(root ? 19 : 17, w: 700, c: t.ink)))),
                ...actions, const SizedBox(width: 4),
              ]),
            ),
            ?tabs,
            Expanded(child: pill == null ? list : Stack(alignment: Alignment.topCenter, children: [list, Positioned(top: 6, child: pill!)])),
            if (bottom != null)
              Container(
                decoration: BoxDecoration(color: t.bg, border: Border(top: BorderSide(color: t.line))),
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
                child: Row(spacing: 8, children: bottom!),
              ),
          ]),
        ),
      ),
    );
  }
}

/// An icon button with a full-size target and a name for screen readers.
class Tap extends StatelessWidget {
  const Tap(this.icon, this.name, this.onTap, {super.key, this.color, this.dot = false, this.size = 21});
  final IconData icon;
  final String name;
  final VoidCallback? onTap;
  final Color? color;
  final bool dot;
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true, label: name, excludeSemantics: true, onTap: onTap,
    child: InkWell(
      onTap: onTap, borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 46, height: 46,
        child: Stack(alignment: Alignment.center, children: [
          Icon(icon, size: size, color: color ?? (onTap == null ? context.t.faint : context.t.ink)),
          if (dot) Positioned(right: 10, top: 10, child: Container(width: 8, height: 8, decoration: BoxDecoration(color: context.t.stop, shape: BoxShape.circle, border: Border.all(color: context.t.bg, width: 1.5)))),
        ]),
      ),
    ),
  );
}

class Head extends StatelessWidget {
  const Head(this.text, {super.key, this.link, this.onLink, this.note, this.top = 20, this.icon, this.color});
  final String text;
  final String? link, note;
  final VoidCallback? onLink;
  final double top;
  final IconData? icon;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final name = Semantics(header: true, child: Text(text, style: sans(15, w: 700, c: t.ink)));
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: link == null ? 0 : 44),
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(child: Padding(padding: EdgeInsets.only(left: 16, top: top, bottom: 5), child: icon == null ? name : Row(children: [Icon(icon, size: 16, color: color), const SizedBox(width: 8), Flexible(child: name)]))),
        if (note != null) ConstrainedBox(constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .55), child: Padding(padding: EdgeInsets.fromLTRB(8, 0, link == null ? 16 : 0, 6), child: Text(note!, textAlign: TextAlign.end, style: sans(13, c: t.dim)))),
        // The word sits on the heading's line, and the space above it can be tapped too.
        if (link != null) InkWell(onTap: onLink, child: Container(constraints: const BoxConstraints(minHeight: 44, minWidth: 56), padding: const EdgeInsets.fromLTRB(12, 0, 16, 6), child: Align(alignment: Alignment.bottomRight, widthFactor: 1, heightFactor: 1, child: Text(link!, style: sans(13.5, w: 600, c: t.read))))),
      ]),
    );
  }
}

class Line extends StatelessWidget {
  const Line({super.key, this.icon, this.lead, required this.title, this.sub, this.subColor, this.subIcon, this.end, this.onTap, this.onLong, this.rule = true, this.lines = 1, this.data = false, this.pic, this.part});
  final IconData? icon;

  /// [pic] follows [lead], as on a numbered step. [part] is how far that step has come, from 0 to 1.
  final Widget? lead, pic;
  final double? part;
  final String title;
  final String? sub;
  final Color? subColor;
  final IconData? subIcon;
  final Widget? end;
  final VoidCallback? onTap, onLong;
  final bool rule, data;
  final int lines;

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    return InkWell(
      onTap: onTap, onLongPress: onLong,
      child: Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
        decoration: rule ? BoxDecoration(border: Border(bottom: BorderSide(color: t.line, width: .8))) : null,
        child: Row(children: [
          if (lead != null || icon != null) Padding(padding: const EdgeInsets.only(right: 12), child: SizedBox(width: 24, child: Center(child: lead ?? Icon(icon, size: 20, color: t.ink)))),
          if (pic != null) Padding(padding: const EdgeInsets.only(right: 12), child: SizedBox(width: 20, child: Center(child: pic))),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(title, maxLines: lines, overflow: TextOverflow.ellipsis, style: data ? mono(14, c: t.ink) : sans(14.5, w: 500, c: t.ink)),
              if (sub != null)
                Row(children: [
                  if (subIcon != null) Padding(padding: const EdgeInsets.only(right: 4), child: Icon(subIcon, size: 12.5, color: subColor ?? t.dim)),
                  Expanded(child: Text(sub!, maxLines: lines + 1, overflow: TextOverflow.ellipsis, style: sans(12.5, c: subColor ?? t.dim))),
                ]),
              if (part != null) Padding(padding: const EdgeInsets.only(top: 5), child: LinearProgressIndicator(value: part!.clamp(0, 1), minHeight: 3, color: t.ink, backgroundColor: t.p3)),
            ]),
          ),
          if (end != null) Padding(padding: const EdgeInsets.only(left: 10), child: end),
          if (end == null && onTap != null) Padding(padding: const EdgeInsets.only(left: 8), child: Icon(LucideIcons.chevronRight, size: 17, color: t.faint)),
        ]),
      ),
    );
  }
}

enum Kind { solid, outline, stop, read }

class Btn extends StatelessWidget {
  const Btn(this.label, this.onTap, {super.key, this.icon, this.kind = Kind.solid, this.wide = false, this.busy = false});
  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final Kind kind;
  final bool wide, busy;

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final off = onTap == null || busy;
    final fill = switch (kind) { Kind.solid => t.ink, Kind.read => t.read, _ => null };
    final fore = off ? t.faint : switch (kind) { Kind.solid || Kind.read => t.bg, Kind.stop => t.stop, _ => t.ink };
    final b = Semantics(
      button: true, enabled: !off,
      child: Material(
        color: off && fill != null ? t.p2 : fill ?? Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: fill == null ? BorderSide(color: kind == Kind.stop && !off ? t.stop : t.p3) : BorderSide.none),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: off ? null : onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44), padding: EdgeInsets.symmetric(horizontal: wide ? 8 : 16, vertical: 8),
            child: Row(mainAxisSize: wide ? MainAxisSize.max : MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
              if (busy) Padding(padding: const EdgeInsets.only(right: 8), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: t.faint)))
              else if (icon != null) Padding(padding: const EdgeInsets.only(right: 8), child: Icon(icon, size: 18, color: fore)),
              Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1, style: sans(14, w: 600, c: fore)))),
            ]),
          ),
        ),
      ),
    );
    return wide ? Expanded(child: b) : b;
  }
}

/// A row of choices. With [many] false exactly one is on.
class Chips<T> extends StatelessWidget {
  const Chips(this.items, this.on, this.pick, {super.key, this.pad = 16});
  final Map<T, String> items;
  final T on;
  final ValueChanged<T> pick;
  final double pad;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal, padding: EdgeInsets.symmetric(horizontal: pad),
      child: Row(spacing: 8, children: [
        for (final e in items.entries)
          Semantics(
            button: true, selected: e.key == on,
            child: InkWell(onTap: () => pick(e.key), child: Chip(e.value, on: e.key == on)),
          ),
      ]),
    );
  }
}

/// The look of one choice. The space above and below it can be tapped too.
class Chip extends StatelessWidget {
  const Chip(this.text, {super.key, this.on = false, this.icon, this.lead, this.after, this.data = false});
  final String text;
  final bool on, data;
  final IconData? icon, after;
  final Widget? lead;

  @override
  Widget build(BuildContext context) {
    final t = context.t, c = on ? t.bg : t.ink;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Container(
        constraints: const BoxConstraints(minHeight: 36), padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(color: on ? t.ink : null, borderRadius: BorderRadius.circular(6), border: Border.all(color: on ? t.ink : t.p3)),
        child: Row(mainAxisSize: MainAxisSize.min, spacing: 6, children: [
          ?lead, if (icon != null) Icon(icon, size: 16, color: c),
          if (text.isNotEmpty) Text(text, style: data ? mono(13.5, c: c) : sans(13.5, w: 500, c: c)),
          if (after != null) Icon(after, size: 15, color: on ? t.bg : t.dim),
        ]),
      ),
    );
  }
}

class Tabs extends StatefulWidget {
  const Tabs(this.items, this.on, this.pick, {super.key});
  final List<(String, int?)> items;
  final int on;
  final ValueChanged<int> pick;
  @override
  State<Tabs> createState() => _TabsState();
}

class _TabsState extends State<Tabs> {
  final _on = GlobalKey();
  @override
  void initState() { super.initState(); _show(); }
  @override
  void didUpdateWidget(Tabs o) { super.didUpdateWidget(o); if (o.on != widget.on) _show(); }
  /// The open tab is never the one that is scrolled away.
  void _show() => WidgetsBinding.instance.addPostFrameCallback((_) { if (_on.currentContext case final c?) Scrollable.ensureVisible(c, alignment: .5); });

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    return Container(
      width: double.infinity, decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.line))),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(children: [
          for (final (i, (name, n)) in widget.items.indexed)
            Semantics(
              key: i == widget.on ? _on : null,
              button: true, selected: i == widget.on,
              child: InkWell(
                onTap: () => widget.pick(i),
                child: Container(
                  height: 44, margin: const EdgeInsets.symmetric(horizontal: 8), alignment: Alignment.center, constraints: const BoxConstraints(minWidth: 30),
                  decoration: BoxDecoration(border: Border(bottom: BorderSide(color: i == widget.on ? t.ink : Colors.transparent, width: 2))),
                  child: Text.rich(TextSpan(text: name, children: [if (n != null) TextSpan(text: ' $n', style: mono(13, c: t.dim))]), style: sans(14, w: i == widget.on ? 700 : 500, c: i == widget.on ? t.ink : t.dim)),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

class Toggle extends StatelessWidget {
  const Toggle(this.on, this.change, {super.key, this.name});
  final bool on;
  final ValueChanged<bool>? change;
  final String? name;

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    return Semantics(
      toggled: on, label: name, enabled: change != null,
      child: InkWell(
        onTap: change == null ? null : () => change!(!on), borderRadius: BorderRadius.circular(22),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140), width: 50, height: 30, padding: EdgeInsets.all(on ? 2 : 5),
            decoration: BoxDecoration(color: on ? t.ink : Colors.transparent, borderRadius: BorderRadius.circular(15), border: Border.all(color: on ? t.ink : t.faint, width: 2)),
            child: AnimatedAlign(
              duration: const Duration(milliseconds: 140), alignment: on ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(width: on ? 22 : 16, height: on ? 22 : 16, decoration: BoxDecoration(color: on ? t.bg : t.faint, shape: BoxShape.circle)),
            ),
          ),
        ),
      ),
    );
  }
}

class Box extends StatelessWidget {
  const Box({super.key, required this.child, this.onTap, this.pad = const EdgeInsets.all(12), this.fill = false, this.clip = false});
  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsets pad;
  final bool fill, clip;

  @override
  Widget build(BuildContext context) => Material(
    color: fill ? context.t.p1 : Colors.transparent,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: BorderSide(color: context.t.line)),
    clipBehavior: Clip.antiAlias,
    child: InkWell(onTap: onTap, child: Padding(padding: pad, child: child)),
  );
}

class Field extends StatelessWidget {
  const Field({super.key, this.controller, this.hint, this.icon, this.onChanged, this.onSubmit, this.data = false, this.lines = 1, this.number = false, this.hide = false});
  final TextEditingController? controller;
  final String? hint;
  final IconData? icon;
  final ValueChanged<String>? onChanged, onSubmit;
  final bool data, number, hide;
  final int lines;

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final edge = OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: t.p3));
    return TextField(
      controller: controller, onChanged: onChanged, onSubmitted: onSubmit, minLines: 1, maxLines: lines, obscureText: hide,
      keyboardType: number ? TextInputType.number : lines > 1 ? TextInputType.multiline : null,
      autocorrect: !data, enableSuggestions: !data, style: data ? mono(14, c: t.ink) : sans(14.5, c: t.ink),
      decoration: InputDecoration(
        hintText: hint, hintStyle: sans(14.5, c: t.dim), filled: true, fillColor: t.p1, isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        prefixIcon: icon == null ? null : Icon(icon, size: 18, color: t.dim), prefixIconConstraints: const BoxConstraints(minWidth: 42),
        border: edge, enabledBorder: edge, focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: t.ink, width: 1.5)),
      ),
    );
  }
}

class Note extends StatelessWidget {
  const Note(this.text, {super.key, this.state, this.icon, this.action, this.onAction});
  final String text;
  final String? state, action;
  final IconData? icon;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    if (state == null && icon == null && action == null) return Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 8), child: Text(text, style: sans(13.5, c: t.dim, h: 1.45)));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: Container(
        decoration: BoxDecoration(color: t.p1, borderRadius: BorderRadius.circular(8)), padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(top: 1, right: 10), child: Icon(icon ?? (state == 'stop' ? LucideIcons.circleAlert : LucideIcons.info), size: 17, color: state == null ? t.dim : t.state(state!))),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(text, style: sans(13.5, c: t.ink)),
            if (action != null) InkWell(onTap: onAction, child: Padding(padding: const EdgeInsets.only(top: 10, bottom: 6, right: 20), child: Text(action!, style: sans(13.5, w: 600, c: t.read)))),
          ])),
        ]),
      ),
    );
  }
}

class Empty extends StatelessWidget {
  const Empty(this.icon, this.title, this.text, {super.key, this.action, this.onAction});
  final IconData icon;
  final String title, text;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(32, 40, 32, 32),
    child: Column(children: [
      Icon(icon, size: 22, color: context.t.faint), const SizedBox(height: 10),
      Text(title, textAlign: TextAlign.center, style: sans(15, w: 700, c: context.t.ink)), const SizedBox(height: 4),
      Text(text, textAlign: TextAlign.center, style: sans(14, c: context.t.dim)),
      if (action != null) ...[const SizedBox(height: 14), Btn(action!, onAction)],
    ]),
  );
}

/// Name and value pairs.
class Facts extends StatelessWidget {
  const Facts(this.rows, {super.key, this.color = const {}, this.first = false});
  final List<(String, String?)> rows;

  /// Values that need the owner's eye, by name.
  final Map<String, Color?> color;

  /// Without a line above the first pair, for a place that has one already.
  final bool first;

  /// Addresses, keys and numbers read better in the data font. Sentences don't.
  static bool _data(String v) => !v.contains(' ') && RegExp(r'[.:/_\d]').hasMatch(v) && v.length > 3;

  @override
  Widget build(BuildContext context) {
    final t = context.t, l = rows.where((r) => r.$2?.isNotEmpty ?? false).toList();
    return Column(children: [
      for (final (i, (k, v)) in l.indexed)
        InkWell(
          onLongPress: () { Clipboard.setData(ClipboardData(text: v)); context.say('Copied'); },
          child: Container(
            constraints: const BoxConstraints(minHeight: 36), padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
            decoration: first && i == 0 ? null : BoxDecoration(border: Border(top: BorderSide(color: t.line, width: .8))),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 118, child: Text(k, style: sans(13.5, c: t.dim))), const SizedBox(width: 10),
              Expanded(child: Text(v!, style: _data(v) ? mono(13.5, c: color[k] ?? t.ink) : sans(13.5, c: color[k] ?? t.ink))),
            ]),
          ),
        ),
    ]);
  }
}

class Totals extends StatelessWidget {
  const Totals(this.items, {super.key});
  final List<(String, String)> items;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(border: Border.symmetric(horizontal: BorderSide(color: context.t.line))), padding: const EdgeInsets.fromLTRB(16, 8, 8, 9),
    child: Row(children: [
      for (final (k, v) in items)
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(k, style: sans(12.5, c: context.t.dim)), const SizedBox(height: 1),
          Text(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(19, w: 600, c: context.t.ink, h: 1.15)),
        ])),
    ]),
  );
}

/// One step of a path that runs down the page: its number, or how it ended, and the line to the next.
class Stage extends StatelessWidget {
  const Stage(this.n, this.title, {super.key, required this.child, this.state = 'next', this.last = false});
  final int n;
  final String title;

  /// next, now, ok or stop.
  final String state;
  final bool last;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = context.t, k = switch (state) { 'ok' => t.ok, 'stop' => t.stop, 'now' => t.ink, _ => t.faint };
    return Stack(children: [
      if (!last) Positioned(left: 28.25, top: 26, bottom: 0, child: Container(width: 1.5, color: state == 'ok' ? t.ok : t.p3)),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 26, height: 26, alignment: Alignment.center,
            decoration: BoxDecoration(shape: BoxShape.circle, color: state == 'now' ? t.ink : t.bg, border: Border.all(color: k, width: 1.5)),
            child: state == 'ok' || state == 'stop' ? Icon(state == 'ok' ? LucideIcons.check : LucideIcons.x, size: 15, color: k) : Text('$n', textScaler: TextScaler.noScaling, style: mono(14, w: 600, c: state == 'now' ? t.bg : t.dim)),
          ),
          const SizedBox(width: 14),
          Expanded(child: Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Semantics(header: true, child: Text(title, style: sans(15, w: 700, c: state == 'next' ? t.dim : t.ink))), const SizedBox(height: 2), child]),
          )),
        ]),
      ),
    ]);
  }
}

/// A new entry opens its own space instead of jumping in.
class Fresh extends StatefulWidget {
  const Fresh({super.key, required this.child, required this.on});
  final Widget child;
  final bool on;
  @override
  State<Fresh> createState() => _FreshState();
}

class _FreshState extends State<Fresh> with SingleTickerProviderStateMixin {
  late final a = AnimationController(vsync: this, duration: const Duration(milliseconds: 250), value: widget.on ? 0 : 1);
  @override
  void didChangeDependencies() { super.didChangeDependencies(); if (a.value < 1) MediaQuery.disableAnimationsOf(context) ? a.value = 1 : a.forward(); }
  @override
  void dispose() { a.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => widget.on ? SizeTransition(sizeFactor: CurvedAnimation(parent: a, curve: Curves.easeOut), alignment: Alignment.topLeft, child: FadeTransition(opacity: a, child: widget.child)) : widget.child;
}

Future<T?> sheet<T>(BuildContext context, String title, List<Widget> Function(BuildContext) build) => showModalBottomSheet<T>(
  context: context, isScrollControlled: true, useSafeArea: true,
  builder: (c) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
    child: SafeArea(
      top: false,
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Center(child: Container(width: 36, height: 4, margin: const EdgeInsets.only(top: 10, bottom: 4), decoration: BoxDecoration(color: c.t.faint, borderRadius: BorderRadius.circular(2)))),
        Padding(padding: const EdgeInsets.fromLTRB(16, 6, 16, 8), child: Text(title, style: sans(17, w: 700, c: c.t.ink))),
        Flexible(child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: build(c)))),
        const SizedBox(height: 12),
      ]),
    ),
  ),
);

Future<bool> sure(BuildContext context, String title, String text, String act) async =>
    await sheet<bool>(context, title, (c) => [
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text(text, style: sans(14, c: c.t.dim))),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 4),
        child: Row(spacing: 8, children: [Btn('Keep', () => Navigator.pop(c, false), kind: Kind.outline, wide: true), Btn(act, () => Navigator.pop(c, true), kind: Kind.stop, wide: true)]),
      ),
    ]) ??
    false;
