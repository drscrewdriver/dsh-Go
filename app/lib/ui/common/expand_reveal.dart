import 'package:flutter/widgets.dart';

import '../theme/motion.dart';

/// 带外投影的内容收展时的裁剪。沿内容的方框硬切会把投影也切成方的,圆角外面
/// 露出一块灰底;这里左右和上方放开,下方随 [shown](0–1)放开,到 1 时和不裁剪
/// 一样,换成不裁剪也不跳。
///
/// 下方放开的一段连内容本身也会露出来,是有意的:内容正在淡出,整个滑到下面那件
/// 东西(输入条、下一行)背后,而不是被平着切掉半截。所以用它的内容,下面要有
/// 后画的东西盖着,或者留有空白。
class RevealClipper extends CustomClipper<Rect> {
  const RevealClipper(this.shown);

  final double shown;

  /// 投影最远伸到哪里。
  static const reach = 40.0;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(-reach, -reach, size.width + reach, size.height + reach * shown);

  @override
  bool shouldReclip(RevealClipper old) => old.shown != shown;
}

/// 展开 / 收起:**高度从上往下长 + 内容淡入**,收起时内容先淡出、高度再收。
///
/// 和 `AnimatedSize` + 条件子树的区别:收起的整个过程里内容一直在,高度
/// 平滑地收回去,而不是内容"啪"地消失后留一块空白再缩。完全收起后子树
/// 才从树上拿掉(不占布局、不跑里面的动画)。
///
/// 时长走 [AppMotion.of]:系统关闭动画时直接到位。
class ExpandReveal extends StatefulWidget {
  const ExpandReveal({
    super.key,
    required this.open,
    required this.child,
    this.duration = AppMotion.collapse,
    this.curve = AppMotion.collapseCurve,
    this.clipWhenOpen = true,
  });

  final bool open;
  final Widget child;
  final Duration duration;

  /// 高度的缓动;要和别处同时动的东西(比如输入条上的胶囊)同步时换掉。
  final Curve curve;

  /// 带外投影的控件设为 false:收展期间按 [RevealClipper] 裁,完全展开后不裁。
  final bool clipWhenOpen;

  @override
  State<ExpandReveal> createState() => _ExpandRevealState();
}

class _ExpandRevealState extends State<ExpandReveal> with SingleTickerProviderStateMixin {
  late final AnimationController _controller =
      AnimationController(vsync: this, duration: widget.duration, value: widget.open ? 1 : 0)
        ..addStatusListener((status) {
          if (status == AnimationStatus.dismissed && mounted) setState(() {});
        });

  // 收起也是先快后慢(不是展开倒放),和同时在动的东西同一节奏。
  late final Animation<double> _size = CurvedAnimation(
    parent: _controller,
    curve: widget.curve,
    reverseCurve: widget.curve.flipped,
  );

  // 展开时后 70% 才淡入(先让出空间);收起时前 70% 就淡完(先藏内容)。
  late final Animation<double> _fade = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0.3, 1, curve: Curves.easeOut),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller.duration = AppMotion.of(context, widget.duration);
  }

  @override
  void didUpdateWidget(ExpandReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.duration = AppMotion.of(context, widget.duration);
    if (widget.open != oldWidget.open) {
      if (widget.open) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.open && _controller.isDismissed) {
      return const SizedBox.shrink();
    }
    // SizeTransition 内部用 Align 摆放子组件,横向约束会被放松;这里把
    // 宽度钉回父级的宽度,内容不会缩成一团居中。
    return LayoutBuilder(
      builder: (context, constraints) {
        Widget child = FadeTransition(opacity: _fade, child: widget.child);
        if (constraints.hasBoundedWidth) {
          child = SizedBox(width: constraints.maxWidth, child: child);
        }
        if (widget.clipWhenOpen) {
          return SizeTransition(sizeFactor: _size, alignment: AlignmentDirectional.topStart, child: child);
        }
        // SizeTransition keeps its rectangular clip even at full height. Keep
        // the child mounted and switch only the clip, not the widget tree.
        return AnimatedBuilder(
          animation: _size,
          builder: (context, child) => ClipRect(
            clipper: RevealClipper(_size.value),
            clipBehavior: _size.isCompleted ? Clip.none : Clip.hardEdge,
            child: Align(alignment: AlignmentDirectional.topStart, heightFactor: _size.value, child: child),
          ),
          child: child,
        );
      },
    );
  }
}
