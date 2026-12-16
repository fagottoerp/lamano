import 'package:flutter/material.dart';

class MapaMantencion extends StatelessWidget {
  const MapaMantencion({super.key});

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.construction, size: 56),
            SizedBox(height: 16),
            Text(
              'Mapa en mantención',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            SizedBox(height: 8),
            Text(
              'El mapa del admin está disponible en la versión web (GPS Vivo).',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
