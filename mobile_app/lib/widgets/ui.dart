import 'package:flutter/material.dart';

import '../theme.dart';

/// Rounded card with a soft shadow. Tappable when [onTap] is given.
class AppCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final Color? color;
  final Border? border;

  const AppCard({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.onTap, this.color, this.border});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final radius = BorderRadius.circular(cardRadius);
    return DecoratedBox(
      decoration: BoxDecoration(color: color ?? p.card, borderRadius: radius, boxShadow: p.cardShadow, border: border),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}

/// Icon in a tinted circle. Defaults to the teal accent.
class IconBubble extends StatelessWidget {
  final IconData icon;
  final Color? color;
  final Color? background;
  final double size;

  const IconBubble(this.icon, {super.key, this.color, this.background, this.size = 40});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: background ?? p.tealSoft, shape: BoxShape.circle),
      child: Icon(icon, color: color ?? p.teal, size: size * 0.5),
    );
  }
}

/// Small rounded status label ("Normal", "Online", ...).
class StatusPill extends StatelessWidget {
  final String text;
  final Color color;
  final Color background;
  const StatusPill(this.text, {super.key, required this.color, required this.background});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(20)),
        child: Text(text, style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w600)),
      );
}

/// Section heading with an optional action on the right.
class SectionTitle extends StatelessWidget {
  final String text;
  final String? action;
  final VoidCallback? onAction;
  const SectionTitle(this.text, {super.key, this.action, this.onAction});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 22, bottom: 10),
        child: Row(children: [
          Expanded(child: Text(text, style: Theme.of(context).textTheme.titleMedium)),
          if (action != null)
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8), minimumSize: const Size(0, 32)),
              child: Text(action!),
            ),
        ]),
      );
}

/// Circle with the user's initial.
class Avatar extends StatelessWidget {
  final String? name;
  final double size;
  const Avatar(this.name, {super.key, this.size = 40});

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: const LinearGradient(colors: [Color(0xFF8FD3E4), Color(0xFF2A9FC4)]),
          border: Border.all(color: context.palette.card, width: 2),
        ),
        alignment: Alignment.center,
        child: Text(
          (name == null || name!.isEmpty) ? '?' : name!.substring(0, 1).toUpperCase(),
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: size * 0.42),
        ),
      );
}

/// Friendly empty / error state inside a card.
class InfoCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;
  final bool error;
  const InfoCard({super.key, required this.icon, required this.title, required this.message, this.action, this.error = false});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return AppCard(
      padding: const EdgeInsets.all(20),
      child: Column(children: [
        IconBubble(icon, size: 52, color: error ? p.rose : p.teal, background: error ? p.roseSoft : p.tealSoft),
        const SizedBox(height: 12),
        Text(title, style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
        const SizedBox(height: 6),
        Text(message, style: Theme.of(context).textTheme.bodySmall, textAlign: TextAlign.center),
        if (action != null) ...[const SizedBox(height: 14), action!],
      ]),
    );
  }
}
