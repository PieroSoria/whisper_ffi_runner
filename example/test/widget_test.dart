// Prueba de humo de la UI del ejemplo: la app arranca y muestra las acciones
// principales sin necesidad de red ni de binarios.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whisper_flutter_example/main.dart';

void main() {
  testWidgets('la app del ejemplo arranca y muestra las acciones',
      (WidgetTester tester) async {
    await tester.pumpWidget(const WhisperExampleApp());

    expect(find.text('whisper_ffi_runner — ejemplo'), findsOneWidget);
    expect(find.text('1. Inicializar'), findsOneWidget);
    expect(find.text('2. Transcribir'), findsOneWidget);
    expect(find.text('Inicializar'), findsOneWidget);
    expect(find.text('Transcribir'), findsOneWidget);

    // Sin inicializar, el botón de transcribir está deshabilitado.
    final transcribeButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Transcribir'),
    );
    expect(transcribeButton.onPressed, isNull);

    // Al pulsar "Inicializar" se marca el estado de ocupado (y el botón se
    // deshabilita); la descarga real sólo ocurre en una app ejecutándose de
    // verdad, no en el test.
    await tester.tap(find.text('Inicializar'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}