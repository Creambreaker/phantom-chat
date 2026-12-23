import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import 'p5_theme.dart';

/// Subtle diagonal red/black graphic stripe background painted purely in Canvas.
class P5StripesBackground extends StatelessWidget {
  final Widget child;

  const P5StripesBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        const Positioned.fill(
          child: CustomPaint(painter: _StripesPainter()),
        ),
        child,
      ],
    );
  }
}

class _StripesPainter extends CustomPainter {
  const _StripesPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final bgPaint = Paint()..color = P5Colors.black;
    canvas.drawRect(Offset.zero & size, bgPaint);

    final stripePaint = Paint()
      ..color = P5Colors.red.withValues(alpha: 0.08)
      ..strokeWidth = 18;

    const double step = 64;
    for (double x = -size.height; x < size.width + size.height; x += step) {
      canvas.drawLine(
        Offset(x, size.height),
        Offset(x + size.height * 0.65, 0),
        stripePaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class P5Card extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color borderColor;
  final Color shadowColor;
  final Color fillColor;

  const P5Card({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(18),
    this.borderColor = P5Colors.white,
    this.shadowColor = P5Colors.red,
    this.fillColor = P5Colors.panel,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: fillColor,
        border: Border.all(color: borderColor, width: 2.5),
        boxShadow: [
          BoxShadow(
            color: shadowColor,
            offset: const Offset(6, 6),
            blurRadius: 0,
          ),
        ],
      ),
      child: child,
    );
  }
}

class P5Button extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final bool primary;
  final bool compact;
  final IconData? icon;

  const P5Button({
    super.key,
    required this.label,
    required this.onPressed,
    this.primary = true,
    this.compact = false,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final bg = primary ? P5Colors.red : P5Colors.black;
    final border = primary ? P5Colors.white : P5Colors.red;
    return GestureDetector(
      onTap: onPressed,
      child: Opacity(
        opacity: onPressed == null ? 0.5 : 1.0,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 12 : 18,
            vertical: compact ? 8 : 12,
          ),
          decoration: BoxDecoration(
            color: bg,
            border: Border.all(color: border, width: 2),
            boxShadow: const [
              BoxShadow(
                color: Colors.black,
                offset: Offset(3, 3),
                blurRadius: 0,
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(icon, size: compact ? 16 : 18, color: P5Colors.white),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                style: P5TextStyles.artButton.copyWith(
                  fontSize: compact ? 14 : 16,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class P5Avatar extends StatelessWidget {
  final String fullImageUrl;
  final String nickname;
  final double size;
  final Color borderColor;

  const P5Avatar({
    super.key,
    required this.fullImageUrl,
    required this.nickname,
    this.size = 42,
    this.borderColor = P5Colors.white,
  });

  String get _initial {
    final trimmed = nickname.trim();
    if (trimmed.isEmpty) return '?';
    return String.fromCharCode(trimmed.runes.first).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    return Transform(
      transform: Matrix4.skewX(-0.08),
      alignment: Alignment.center,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: P5Colors.red,
          border: Border.all(color: borderColor, width: 2),
          boxShadow: const [
            BoxShadow(
              color: Colors.black,
              offset: Offset(2, 2),
              blurRadius: 0,
            ),
          ],
        ),
        clipBehavior: Clip.hardEdge,
        child: fullImageUrl.isNotEmpty
            ? CachedNetworkImage(
                imageUrl: fullImageUrl,
                fit: BoxFit.cover,
                placeholder: (_, __) => _buildInitial(),
                errorWidget: (_, __, ___) => _buildInitial(),
              )
            : _buildInitial(),
      ),
    );
  }

  Widget _buildInitial() {
    return Center(
      child: Text(
        _initial,
        style: TextStyle(
          fontFamily: P5Fonts.artCn,
          color: P5Colors.white,
          fontSize: size * 0.48,
          height: 1.0,
        ),
      ),
    );
  }
}

class P5BubbleClipper extends CustomClipper<Path> {
  final bool isMine;

  const P5BubbleClipper({required this.isMine});

  @override
  Path getClip(Size size) {
    const double slant = 6;
    final path = Path();
    if (isMine) {
      path.moveTo(slant, 0);
      path.lineTo(size.width, 0);
      path.lineTo(size.width, size.height);
      path.lineTo(0, size.height);
    } else {
      path.moveTo(0, 0);
      path.lineTo(size.width, 0);
      path.lineTo(size.width - slant, size.height);
      path.lineTo(0, size.height);
    }
    path.close();
    return path;
  }

  @override
  bool shouldReclip(covariant P5BubbleClipper oldClipper) =>
      oldClipper.isMine != isMine;
}
