// lib/main.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:open_filex/open_filex.dart';
import 'package:multicast_dns/multicast_dns.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Pi File Browser',
      theme: ThemeData(
        primarySwatch: Colors.blue,
        useMaterial3: true,
      ),
      home: const DiscoveryScreen(),
    );
  }
}

// --- Discovery Screen using mDNS ---
class DiscoveryScreen extends StatefulWidget {
  const DiscoveryScreen({super.key});

  @override
  State<DiscoveryScreen> createState() => _DiscoveryScreenState();
}

class _DiscoveryScreenState extends State<DiscoveryScreen> {
  bool _isSearching = true;
  final TextEditingController _ipController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _startDiscovery();
  }

  /// Uses mDNS to find the IP address of 'pi.local'.
  Future<void> _startDiscovery() async {
    setState(() {
      _isSearching = true;
    });

    const String hostname = 'pi.local';
    final MDnsClient client = MDnsClient();
    
    try {
      await client.start();
      print('MDNS client started, searching for $hostname...');

      final Completer<String> completer = Completer();

      final stream = client.lookup<IPAddressResourceRecord>(
        ResourceRecordQuery.addressIPv4(hostname),
      );
      
      StreamSubscription? subscription;
      subscription = stream.listen((IPAddressResourceRecord record) {
        final String ip = record.address.address;
        print('SUCCESS: Found Raspberry Pi (IPv4) at: $ip');
        if (!completer.isCompleted) {
          subscription?.cancel();
          client.stop();
          completer.complete(ip);
        }
      });
      
      final String foundIp = await completer.future.timeout(const Duration(seconds: 10));
      _navigateToBrowser(foundIp);

    } catch (e) {
      print('Error or Timeout during mDNS discovery: $e');
      client.stop();
      if (mounted) {
        setState(() {
          _isSearching = false; 
        });
      }
    }
  }

  void _navigateToBrowser(String ip) {
    if (mounted) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (context) => FileBrowserScreen(raspberryPiIp: ip),
        ),
      );
    }
  }

  @override
  void dispose() {
    _ipController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("Connect to Raspberry Pi")),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(20.0),
          child: _isSearching
              ? Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: const [
                    CircularProgressIndicator(),
                    SizedBox(height: 20),
                    Text("Searching for Raspberry Pi..."),
                  ],
                )
              : Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Text(
                      "Could not find Pi automatically.",
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 16),
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      "Please enter the IP address manually.",
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 20),
                    TextField(
                      controller: _ipController,
                      decoration: const InputDecoration(
                        labelText: "Raspberry Pi IP Address",
                        border: OutlineInputBorder(),
                      ),
                      keyboardType: TextInputType.number,
                    ),
                    const SizedBox(height: 20),
                    ElevatedButton(
                      onPressed: () {
                        if (_ipController.text.isNotEmpty) {
                          _navigateToBrowser(_ipController.text);
                        }
                      },
                      child: const Text("Connect"),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}


// --- FileBrowserScreen with Shutdown Button ---
class FileBrowserScreen extends StatefulWidget {
  final String raspberryPiIp;

  const FileBrowserScreen({super.key, required this.raspberryPiIp});

  @override
  State<FileBrowserScreen> createState() => _FileBrowserScreenState();
}

class _FileBrowserScreenState extends State<FileBrowserScreen> {
  late String serverUrl;
  List<dynamic> _items = [];
  bool _isLoading = true;
  String _currentPath = '';
  final List<String> _pathHistory = [''];

  @override
  void initState() {
    super.initState();
    serverUrl = "http://${widget.raspberryPiIp}:5000";
    _fetchFiles();
  }

  Future<void> _fetchFiles([String path = '']) async {
    setState(() => _isLoading = true);
    try {
      final url = path.isEmpty ? '$serverUrl/files' : '$serverUrl/files/$path';
      final response = await http.get(Uri.parse(url));
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        setState(() {
          _items = data['files'];
          _currentPath = data['path'];
        });
      } else {
        _showErrorDialog('Server responded with ${response.statusCode}');
      }
    } catch (e) {
      _showErrorDialog('Could not connect to the Raspberry Pi.');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  void _onItemTap(Map<String, dynamic> item) {
    final newPath = _currentPath.isEmpty ? item['name'] : '$_currentPath/${item['name']}';
    if (item['type'] == 'directory') {
      _pathHistory.add(newPath);
      _fetchFiles(newPath);
    } else {
      _downloadAndOpenFile(newPath, item['name']);
    }
  }

  Future<void> _downloadAndOpenFile(String filePath, String fileName) async {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Downloading $fileName...')));
    try {
      final response = await http.get(Uri.parse('$serverUrl/download/$filePath'));
      if (response.statusCode != 200) {
        _showErrorDialog('Download failed. Server responded with ${response.statusCode}');
        return;
      }
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/$fileName');
      await file.writeAsBytes(response.bodyBytes);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Downloaded! Opening file...')));
      final openResult = await OpenFilex.open(file.path);
      if (openResult.type != ResultType.done) {
        _showErrorDialog('Could not open file: ${openResult.message}');
      }

    } catch (e) {
      _showErrorDialog('An error occurred during download: $e');
    }
  }

  void _showErrorDialog(String message) {
    if (!mounted) return;
    showDialog(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Error'),
      content: Text(message),
      actions: [TextButton(child: const Text('Okay'), onPressed: () => Navigator.of(ctx).pop())],
    ));
  }
  
  // --- NEW: Shutdown Logic ---
  Future<void> _shutdownPi() async {
    try {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sending shutdown command...')),
      );

      final response = await http.post(Uri.parse('$serverUrl/shutdown'));

      if (response.statusCode == 200) {
        if (!mounted) return;
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            title: const Text('Shutdown Initiated'),
            content: const Text('The Raspberry Pi is shutting down. The app will now be unresponsive.'),
            actions: [
              TextButton(
                child: const Text('Okay'),
                onPressed: () => Navigator.of(ctx).pop(),
              ),
            ],
          ),
        );
      } else {
        _showErrorDialog('Failed to send command. Server responded with ${response.statusCode}');
      }
    } catch (e) {
      _showErrorDialog('Could not connect to send shutdown command.');
    }
  }

  void _showShutdownConfirmationDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm Shutdown'),
        content: const Text('Are you sure you want to shut down the Raspberry Pi?'),
        actions: [
          TextButton(
            child: const Text('Cancel'),
            onPressed: () => Navigator.of(ctx).pop(),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Shutdown'),
            onPressed: () {
              Navigator.of(ctx).pop();
              _shutdownPi();
            },
          ),
        ],
      ),
    );
  }
  // --- END of Shutdown Logic ---

  Future<bool> _onWillPop() async {
    if (_pathHistory.length > 1) {
      _pathHistory.removeLast();
      _fetchFiles(_pathHistory.last);
      return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return WillPopScope(
      onWillPop: _onWillPop,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_currentPath.isEmpty ? 'Pi Files' : _currentPath.split('/').last),
          leading: _pathHistory.length > 1 ? IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => _onWillPop()) : null,
          // --- NEW: Shutdown Button ---
          actions: [
            IconButton(
              icon: const Icon(Icons.power_settings_new),
              tooltip: 'Shutdown Pi',
              onPressed: _showShutdownConfirmationDialog,
            ),
          ],
        ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: () => _fetchFiles(_currentPath),
                child: ListView.builder(
                  itemCount: _items.length,
                  itemBuilder: (context, index) {
                    final item = _items[index];
                    return ListTile(
                      leading: Icon(item['type'] == 'directory' ? Icons.folder : Icons.insert_drive_file),
                      title: Text(item['name']),
                      onTap: () => _onItemTap(item),
                    );
                  },
                ),
              ),
      ),
    );
  }
}
