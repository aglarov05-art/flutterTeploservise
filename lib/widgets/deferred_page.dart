import 'package:flutter/material.dart';

/// Retain the same load across theme, connectivity and inherited-state changes.
class DeferredPage extends StatefulWidget {
  const DeferredPage({
    super.key,
    required this.title,
    required this.load,
    required this.builder,
  });

  final String title;
  final Future<void> Function() load;
  final WidgetBuilder builder;

  @override
  State<DeferredPage> createState() => _DeferredPageState();
}

class _DeferredPageState extends State<DeferredPage> {
  late Future<void> _loading = Future.sync(widget.load);

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: _loading,
    builder: (context, snapshot) {
      if (snapshot.connectionState == ConnectionState.done &&
          !snapshot.hasError) {
        return widget.builder(context);
      }
      return Scaffold(
        appBar: AppBar(title: Text(widget.title)),
        body: Center(
          child:
              snapshot.connectionState == ConnectionState.done &&
                  snapshot.hasError
              ? ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.all(20),
                  children: [
                    const Text(
                      'Не удалось загрузить раздел. Проверьте подключение и повторите попытку.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    Center(
                      child: FilledButton.icon(
                        onPressed: () {
                          final next = Future.sync(widget.load);
                          setState(() {
                            _loading = next;
                          });
                        },
                        icon: const Icon(Icons.refresh),
                        label: const Text('Повторить'),
                      ),
                    ),
                  ],
                )
              : const CircularProgressIndicator(),
        ),
      );
    },
  );
}
