import 'dart:io';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_static/shelf_static.dart';

abstract class BookServer {
  Future<void> start();
  void close();
  int get port;
}

class BookServerImpl implements BookServer {
  HttpServer? _server;

  @override
  int get port => _server?.port ?? 8080;

  @override
  Future<void> start() async {
    if (_server != null) {
      print("Server already running on port $port");
      return;
    }
    var handler = createStaticHandler(
      '/',
      serveFilesOutsidePath: true,
    );

    _server = await shelf_io.serve(handler, '127.0.0.1', 8080);
    print('Server running on localhost:${_server!.port}');
  }

  @override
  void close() {
    _server?.close();
    _server = null;
  }
}