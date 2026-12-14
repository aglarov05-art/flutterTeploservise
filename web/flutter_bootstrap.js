{{flutter_js}}
{{flutter_build_config}}

// The application owns the service worker, including its upgrade lifecycle.
_flutter.loader.load({config: {canvasKitBaseUrl: new URL('canvaskit/', document.baseURI).href}});
