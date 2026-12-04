import 'package:flutter/material.dart';

class DragDropOverlay extends StatelessWidget {
  final Widget child;

  const DragDropOverlay({
    super.key,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return child;
  }
}
