import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:doantotnghiep/domain/entities/document_entity.dart';
import 'package:epub_decoder/epub_decoder.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/utils/enums.dart';
import '../../../core/utils/get_temp_dir.dart';
import '../../bloc/document/document_bloc.dart';
import '../../bloc/document/document_event.dart';

class CustomEpubReaderWebView extends StatefulWidget {
  final File file;
  final DocumentEntity document;

  const CustomEpubReaderWebView({
    super.key,
    required this.file,
    required this.document
  });

  @override
  State<CustomEpubReaderWebView> createState() => _CustomEpubReaderWebViewState();
}

class _CustomEpubReaderWebViewState extends State<CustomEpubReaderWebView> {
  late InAppWebViewController _webViewController;
  late InAppWebViewSettings _webViewSettings;
  late DocumentBloc _documentBloc;

  WebViewEnvironment? webViewEnvironment;

  List<Section> sectionEpub = [];
  List<String> content = [];
  List<Map<String, String>> chapterFiles = [];

  bool _isLoading = true;
  double _progress = 0.0;
  int _currentPage = 0;
  int _totalPages = 0;
  int? _currentChapter;
  bool _appBarVisible = true;

  double _fontSize = 16.0;
  double _lineHeight = 1.6;
  double _paragraphSpacing = 1.0;

  Timer? _progressUpdateTimer;
  double _lastSavedProgress = -1.0;

  @override
  void initState() {
    super.initState();
    _initWebViewSettings();
    _extractAndLoadEpub(widget.file);
    _initWebViewEnvironment();
    _documentBloc = context.read<DocumentBloc>();
    _startProgressUpdateTimer();
  }

  void _initWebViewEnvironment() async{
    webViewEnvironment = await WebViewEnvironment.create(
        settings: WebViewEnvironmentSettings(
            userDataFolder: (await getAnxTempDir()).path),
    );
  }
  void _initWebViewSettings() {
    _webViewSettings = InAppWebViewSettings(
      useShouldOverrideUrlLoading: true,
      mediaPlaybackRequiresUserGesture: false,
      supportZoom: true,
      javaScriptEnabled: true,
      transparentBackground: true,
    );
  }

  void _startProgressUpdateTimer() {
    _progressUpdateTimer = Timer.periodic(const Duration(seconds: 10), (timer) {
      _dispatchUpdateReadingProgress();
    });
  }

  Future<void> _extractAndLoadEpub(File file) async {
    try {
      final epub = await _readEpubFromFile(file);
      final dir = await getApplicationDocumentsDirectory();

      sectionEpub = epub.sections;

      for (var section in sectionEpub) {
        final href = section.content.href;
        final filename = href.split('/').last;
        final name = section.content.fileName;
        final bytes = section.content.fileContent;

        final path = '${dir.path}/$filename';
        final file = File(path);
        await file.writeAsBytes(bytes);

        chapterFiles.add({'title': name, 'path': path});
      }

      await _loadAllContent();

      setState(() {
        _isLoading = false;
        _totalPages = content.length;
      });
    } catch (e) {
      print('Error extract Epub file: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error extracting EPUB: ${e.toString()}')),
        );
      }
    }
  }

  Future<Epub> _readEpubFromFile(File file) async {
    final bytes = await file.readAsBytes();
    return Epub.fromBytes(bytes);
  }

  Future<void> _loadAllContent() async {
    for (var chapter in chapterFiles) {
      final htmlPath = chapter['path'] ?? '';
      await _loadHtmlContent(htmlPath);
    }
  }

  Future<void> _loadHtmlContent(String htmlFilePath) async {
    try {
      final rawHtml = await File(htmlFilePath).readAsString();

      String htmlContent = rawHtml;
      final bodyStart = rawHtml.indexOf('<body');
      final bodyEnd = rawHtml.indexOf('</body>');

      if (bodyStart != -1 && bodyEnd != -1) {
        final startTagEnd = rawHtml.indexOf('>', bodyStart) + 1;
        htmlContent = rawHtml.substring(startTagEnd, bodyEnd);
      }

      setState(() {
        content.add(htmlContent);
      });
    } catch (e) {
      print('Error loading HTML: $e');
      setState(() {
        content.add('<p>Không đọc được nội dung</p>');
      });
    }
  }

  // Đọc tiến độ đã lưu và cuộn đến vị trí đó
  Future<void> _loadAndApplyReadingProgress() async {
    final initialProgress = widget.document.readingProgress ?? 0.0;

    if(mounted){
      setState(() {
        _progress = initialProgress;
        _lastSavedProgress = initialProgress; // Cập nhật tiến độ đã lưu ban đầu
      });
    }

    await Future.delayed(const Duration(milliseconds: 300));
    _goToPercentage(initialProgress);
    print('Reading progress restored to: ${initialProgress * 100}%');
  }

  Future<void> _onWebViewCreated(InAppWebViewController controller) async {
    _webViewController = controller;

    _webViewController.addJavaScriptHandler(
      handlerName: 'onScroll',
      callback: (args) {
        double scrollY = args[0].toDouble();
        double scrollHeight = args[1].toDouble();

        if (scrollHeight > 0) {
          double progress = scrollY / scrollHeight;
          setState(() {
            _progress = progress.clamp(0.0, 1.0);
          });
          // _updateReadingProgressWithThrottle();
        }
      },
    );
  }

  Future<void> _injectJavascriptHandlers(InAppWebViewController controller) async {
    await controller.evaluateJavascript(source: '''
    // Đảm bảo không thêm listener nhiều lần
    if (!window.scrollListenerAdded) {
      let scrollTimeout;
      window.addEventListener('scroll', function() {
        clearTimeout(scrollTimeout);
        scrollTimeout = setTimeout(function() {
          // Kiểm tra chắc chắn bridge đã tồn tại trước khi gọi
          if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
            window.flutter_inappwebview.callHandler('onScroll', 
              window.scrollY, 
              document.documentElement.scrollHeight - window.innerHeight
            );
          }
        }, 150); 
      });
      window.scrollListenerAdded = true;
    }
  ''');
  }

  Future<String> _generateHtmlContent() async {
    // Kombinasi tất cả HTML content thành một trang duy nhất
    StringBuffer htmlBuffer = StringBuffer();

    htmlBuffer.write('''
      <!DOCTYPE html>
      <html>
      <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <style>
          body {
            /* ... */
            font-size: ${_fontSize}px;
            line-height: ${_lineHeight};
            /* ... */
          }
          p, h1, h2, h3, h4, h5, h6 {
            margin: 0.5em 0;
            margin-bottom: ${_paragraphSpacing}em; /* Áp dụng khoảng cách đoạn */
          }
          .chapter {
            margin-bottom: 40px;
            padding-bottom: 20px;
            border-bottom: 1px solid #eee;
          }
          img {
            max-width: 100%;
            height: auto;
          }
          a {
            color: #0066cc;
            text-decoration: none;
          }
          a:hover {
            text-decoration: underline;
          }
        </style>
      </head>
      <body>
    ''');

    for (int i = 0; i < content.length; i++) {
      htmlBuffer.write('''
        <div class="chapter">
          <div class="chapter-content">
            ${content[i]}
          </div>
        </div>
      ''');
    }

    htmlBuffer.write('''
      </body>
      </html>
    ''');

    return htmlBuffer.toString();
  }

  void _nextPage() {
    _webViewController.evaluateJavascript(source: '''
      window.scrollBy({
        top: window.innerHeight * 0.8,
        behavior: 'smooth'
      });
    ''');
  }

  void _previousPage() {
    _webViewController.evaluateJavascript(source: '''
      window.scrollBy({
        top: -(window.innerHeight * 0.8),
        behavior: 'smooth'
      });
    ''');
  }

  Future<void> _goToPercentage(double percentage) async {
    await _webViewController.evaluateJavascript(source: '''
      const scrollHeight = document.documentElement.scrollHeight - window.innerHeight;
      window.scrollTo({
        top: scrollHeight * $percentage,
        behavior: 'smooth'
      });
    ''');
  }

  void _changeTheme({
    required String backgroundColor,
    required String textColor,
  }) {
    _webViewController.evaluateJavascript(source: '''
      document.body.style.backgroundColor = '#$backgroundColor';
      document.body.style.color = '#$textColor';
    ''');
  }

  // Cập nhật _changeStyle
  void _changeStyle({
    double? fontSize,
    double? lineHeight,
    double? paragraphSpacing,
  }) {
      String script = '';
      if (fontSize != null) {
        script += "document.body.style.fontSize = '${fontSize}px';";
      }
      if (lineHeight != null) {
        script += "document.body.style.lineHeight = '$lineHeight';";
      }
      if (paragraphSpacing != null) {
        // Chúng ta sẽ dùng margin-bottom cho các thẻ <p>
        script += "document.querySelectorAll('p').forEach(el => el.style.marginBottom = '${paragraphSpacing}em');";
      }
      _webViewController.evaluateJavascript(source: script);
  }

  void _dispatchUpdateReadingProgress() {
    // Chỉ gửi event nếu tiến độ đã thay đổi
    if (_progress != _lastSavedProgress) {
      _documentBloc.add(
        UpdateReadingProgressEvent(
          id: widget.document.id,
          progress: _progress,
          lastPosition: _progress.toString(),
        ),
      );
      _lastSavedProgress = _progress; // Cập nhật lại tiến độ đã lưu
      print('Dispatched UpdateReadingProgressEvent with progress: $_progress');
    }
  }

  void _toggleAppBar() {
    setState(() {
      _appBarVisible = !_appBarVisible;
    });
  }

  void _showDocumentInfo() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Thông tin tài liệu'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.document.author != null)
              Text('Tác giả: ${widget.document.author}'),
              SizedBox(height: 8),
              Text('Ngày tải lên: ${_formatDate(widget.document.uploadDate)}'),
              SizedBox(height: 8),
              Text('Định dạng: ${widget.document.type == DocumentType.pdf ? "PDF" : "EPUB"}'),
              SizedBox(height: 8),
              Text('Tiến độ đọc: ${((widget.document.readingProgress ?? 0) * 100).toInt()}%'),
            if (widget.document.lastReadTime != null) ...[
                SizedBox(height: 8),
                Text('Lần đọc cuối: ${_formatDate(widget.document.lastReadTime!)}'),
            ]
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Đóng'),
          ),
        ],
      ),
    );
  }

  String _formatDate(DateTime date) {
    return '${date.day}/${date.month}/${date.year} ${date.hour}:${date.minute}';
  }

  @override
  void dispose() {
    super.dispose();
    _progressUpdateTimer?.cancel(); // <-- Hủy Timer
    _dispatchUpdateReadingProgress();
  }


  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }


    if (content.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Lỗi')),
        body: const Center(
          child: Text('Không có nội dung để hiển thị'),
        ),
      );
    }

    return Scaffold(
      appBar: _appBarVisible ?
        AppBar(
          title: Text(widget.document.title),
          actions: [
            IconButton( icon: const Icon(Icons.info_outline),
              onPressed: _showDocumentInfo, ),
            IconButton( icon: const Icon(Icons.settings),
              onPressed: _showSettingsBottomSheet,
            ),
          ],
        ) : null,
      body: GestureDetector(
        onTap: _toggleAppBar,
        child: Stack(
          children: [
            FutureBuilder<String>(
              future: _generateHtmlContent(),
              builder: (context, snapshot) {
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }

                return InAppWebView(
                  webViewEnvironment: webViewEnvironment,
                  initialSettings: _webViewSettings,
                  initialData: InAppWebViewInitialData(
                    data: snapshot.data!,
                    mimeType: 'text/html',
                    encoding: 'utf-8',
                  ),
                  onLoadStop: (controller, url) {
                    // Khi webview đã tải xong HTML, ta khôi phục vị trí đọc
                    _loadAndApplyReadingProgress();

                    // 2. Inject JavaScript để theo dõi sự kiện
                    _injectJavascriptHandlers(controller);
                  },
                  onWebViewCreated: _onWebViewCreated,
                  shouldOverrideUrlLoading: (controller, navigationAction) async {
                    // Xử lý click link
                    final uri = navigationAction.request.url;
                    // Nếu là một link web thông thường
                    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
                    // Kiểm tra xem có thể mở URL này không
                    if (await canLaunchUrl(uri)) {
                      // Mở URL trong trình duyệt mặc định của thiết bị
                      await launchUrl(
                          uri,
                          mode: LaunchMode.externalApplication, // Đảm bảo mở bên ngoài ứng dụng
                      );
                    } else {
                        // Có thể hiển thị thông báo lỗi ở đây
                        print('Could not launch $uri');
                    }
                        // Sau khi đã xử lý, yêu cầu WebView hủy hành động gốc
                        return NavigationActionPolicy.CANCEL;
                    }
                    // Đối với các loại link khác (ví dụ: file://), cho phép WebView xử lý
                    return NavigationActionPolicy.ALLOW;
                  },
                  onConsoleMessage: (controller, consoleMessage) {
                    debugPrint("JS LOG: ${consoleMessage.message}");
                  },
                  onLoadError: (controller, url, code, message) {
                    debugPrint("WebView Error: $message ($code)");
                  },
                  onReceivedError: (controller, request, error) {
                    debugPrint("Received Error: ${error.description}");
                  },
                );
              },
            ),
            // Hiển thị tiến độ ở trên
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: LinearProgressIndicator(
                value: _progress,
                minHeight: 3,
              ),
            ),
            // Thanh điều hướng dưới
            if (_appBarVisible)
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: _buildBottomNavigation(),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomNavigation() {
    return Container(
      color: Theme.of(context).scaffoldBackgroundColor,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          IconButton(
            icon: const Icon(Icons.navigate_before),
            onPressed: _previousPage,
            tooltip: 'Trang trước',
          ),
          // Text hiển thị tiến độ
          Expanded(
            child: Center(
              child: Text(
                '${(_progress * 100).toStringAsFixed(1)}%',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.navigate_next),
            onPressed: _nextPage,
            tooltip: 'Trang sau',
          )
        ],
      ),
    );
  }


  // Hiển thị bottom sheet cài đặt
  void _showSettingsBottomSheet() {
    showModalBottomSheet(
      context: context,
      builder: (context) {
        // Dùng StatefulBuilder để bottom sheet có thể tự cập nhật state của chính nó
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setModalState) {
            return Container(
              padding: const EdgeInsets.all(16.0),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // -- Thay đổi Theme --
                    const Text('Giao diện', style: TextStyle(fontWeight: FontWeight.bold)),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        _buildThemeChip('Sáng', 'FFFFFF', '333333', setModalState),
                        _buildThemeChip('Vàng', 'FBF0D9', '5B4636', setModalState),
                        _buildThemeChip('Tối', '121212', 'E0E0E0', setModalState),
                      ],
                    ),
                    const Divider(),

                    // -- Cỡ chữ --
                    const Text('Cỡ chữ', style: TextStyle(fontWeight: FontWeight.bold)),
                    Slider(
                      value: _fontSize,
                      min: 10.0,
                      max: 30.0,
                      divisions: 20,
                      label: _fontSize.round().toString(),
                      onChanged: (value) {
                        setModalState(() {
                          _fontSize = value;
                        });
                        _changeStyle(fontSize: _fontSize);
                      },
                    ),

                    // -- Giãn dòng --
                    const Text('Giãn dòng', style: TextStyle(fontWeight: FontWeight.bold)),
                    Slider(
                      value: _lineHeight,
                      min: 1.0,
                      max: 2.5,
                      divisions: 15,
                      label: _lineHeight.toStringAsFixed(1),
                      onChanged: (value) {
                        setModalState(() {
                          _lineHeight = value;
                        });
                        _changeStyle(lineHeight: _lineHeight);
                      },
                    ),

                    // -- Giãn đoạn --
                    const Text('Giãn đoạn', style: TextStyle(fontWeight: FontWeight.bold)),
                    Slider(
                      value: _paragraphSpacing,
                      min: 0.5,
                      max: 2.0,
                      divisions: 15,
                      label: _paragraphSpacing.toStringAsFixed(1),
                      onChanged: (value) {
                        setModalState(() {
                          _paragraphSpacing = value;
                        });
                        _changeStyle(paragraphSpacing: _paragraphSpacing);
                      },
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  // Widget phụ trợ cho việc chọn theme
  Widget _buildThemeChip(String label, String bgColor, String textColor, StateSetter setModalState) {
    return ChoiceChip(
      label: Text(label),
      selected: false, // Không cần trạng thái selected, chỉ cần hành động
      onSelected: (selected) {
        _changeTheme(backgroundColor: bgColor, textColor: textColor);
      },
    );
  }
}