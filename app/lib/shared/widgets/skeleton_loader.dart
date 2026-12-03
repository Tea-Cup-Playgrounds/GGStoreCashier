import 'package:material_ui/material_ui.dart';

/// Animated shimmer skeleton loader for loading states
class SkeletonLoader extends StatefulWidget {
  final double? width;
  final double? height;
  final BorderRadius? borderRadius;
  final EdgeInsets? margin;

  const SkeletonLoader({
    super.key,
    this.width,
    this.height = 16,
    this.borderRadius,
    this.margin,
  });

  const SkeletonLoader.card({
    super.key,
    this.width,
    this.height = 120,
    this.margin,
  }) : borderRadius = const BorderRadius.all(Radius.circular(12));

  const SkeletonLoader.text({
    super.key,
    this.width,
    this.height = 14,
    this.margin,
  }) : borderRadius = const BorderRadius.all(Radius.circular(4));

  const SkeletonLoader.circle({
    super.key,
    required double size,
    this.margin,
  })  : width = size,
        height = size,
        borderRadius = null;

  @override
  State<SkeletonLoader> createState() => _SkeletonLoaderState();
}

class _SkeletonLoaderState extends State<SkeletonLoader>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(milliseconds: 1500),
      vsync: this,
    )..repeat();
    _animation = Tween<double>(begin: -1, end: 2).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final baseColor = isDark ? const Color(0xFF1F1F1F) : const Color(0xFFE3E6EB);
    final highlightColor = isDark ? const Color(0xFF292929) : const Color(0xFFF5F6F8);

    return Container(
      width: widget.width,
      height: widget.height,
      margin: widget.margin,
      decoration: BoxDecoration(
        borderRadius: widget.borderRadius ??
            (widget.width == widget.height
                ? BorderRadius.circular(widget.height! / 2)
                : const BorderRadius.all(Radius.circular(8))),
      ),
      child: AnimatedBuilder(
        animation: _animation,
        builder: (context, child) {
          return Container(
            decoration: BoxDecoration(
              borderRadius: widget.borderRadius ??
                  (widget.width == widget.height
                      ? BorderRadius.circular(widget.height! / 2)
                      : const BorderRadius.all(Radius.circular(8))),
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: [baseColor, highlightColor, baseColor],
                stops: [
                  _animation.value - 0.3,
                  _animation.value,
                  _animation.value + 0.3,
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Pre-built skeleton layouts for common patterns
class SkeletonCard extends StatelessWidget {
  final bool showAvatar;
  final int lines;

  const SkeletonCard({
    super.key,
    this.showAvatar = false,
    this.lines = 2,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF141414)
            : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFF292929)
              : const Color(0xFFE3E6EB),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showAvatar)
            Row(
              children: [
                const SkeletonLoader.circle(size: 40),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SkeletonLoader.text(width: 120),
                      const SizedBox(height: 4),
                      SkeletonLoader.text(width: 80, height: 12),
                    ],
                  ),
                ),
              ],
            ),
          if (showAvatar) const SizedBox(height: 16),
          ...List.generate(
            lines,
            (index) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: SkeletonLoader.text(
                width: index == lines - 1 ? 200 : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Dashboard stats skeleton
class SkeletonDashboardStats extends StatelessWidget {
  const SkeletonDashboardStats({super.key});

  @override
  Widget build(BuildContext context) {
    return GridView.count(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      crossAxisCount: 2,
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      childAspectRatio: 1.5,
      children: List.generate(
        4,
        (_) => Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF141414)
                : Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xFF292929)
                  : const Color(0xFFE3E6EB),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              SkeletonLoader.text(width: 80, height: 12),
              SkeletonLoader.text(width: 120, height: 24),
              SkeletonLoader.text(width: 100, height: 12),
            ],
          ),
        ),
      ),
    );
  }
}

/// List skeleton
class SkeletonList extends StatelessWidget {
  final int itemCount;
  final bool showAvatar;

  const SkeletonList({
    super.key,
    this.itemCount = 5,
    this.showAvatar = true,
  });

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: itemCount,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (_, __) => SkeletonCard(
        showAvatar: showAvatar,
        lines: 2,
      ),
    );
  }
}
