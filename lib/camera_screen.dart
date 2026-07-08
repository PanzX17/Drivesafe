import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:http/http.dart' as http;
import 'package:audioplayers/audioplayers.dart';
import 'package:geolocator/geolocator.dart';

class CameraScreen extends StatefulWidget {
  final List<CameraDescription> cameras;
  const CameraScreen({super.key, required this.cameras});

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen> {
  CameraController? _controller;
  Timer? _timer;
  Timer? _gpsTimer;
  bool _isProcessing = false;
  
  double _currentLat = 0.0;
  double _currentLng = 0.0;
  
  // API URL - Menggunakan localhost (dikombinasikan dengan adb reverse via Kabel USB)
  final String apiUrl = 'http://127.0.0.1:5000/api/flutter_frame'; 
  
  String _status = "MEMUAT...";
  String _severity = "safe";
  double _ear = 0.0;
  
  final AudioPlayer _audioMengantuk = AudioPlayer();
  final AudioPlayer _audioSirine = AudioPlayer();

  @override
  void initState() {
    super.initState();
    _requestPermissionsAndInit();
  }

  Future<void> _requestPermissionsAndInit() async {
    // Minta izin lokasi terlebih dahulu
    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    
    // Mulai pengambilan GPS secara asinkron setiap 5 detik agar kamera tidak lag
    _updateGPS();
    _gpsTimer = Timer.periodic(const Duration(seconds: 5), (timer) {
      _updateGPS();
    });

    _initCamera();
    _initAudio();
  }

  Future<void> _updateGPS() async {
    try {
      Position position = await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.low, 
          timeLimit: const Duration(seconds: 3));
      _currentLat = position.latitude;
      _currentLng = position.longitude;
    } catch (e) {
      // Abaikan error timeout
    }
  }

  Future<void> _initAudio() async {
    await _audioSirine.setReleaseMode(ReleaseMode.loop);
  }

  Future<void> _initCamera() async {
    if (widget.cameras.isEmpty) return;
    
    // Cari kamera depan
    CameraDescription? frontCamera;
    for (var camera in widget.cameras) {
      if (camera.lensDirection == CameraLensDirection.front) {
        frontCamera = camera;
        break;
      }
    }
    frontCamera ??= widget.cameras.first;

    _controller = CameraController(
      frontCamera,
      ResolutionPreset.medium, // Ditingkatkan agar tidak burik
      enableAudio: false,
    );

    try {
      await _controller!.initialize();
      if (!mounted) return;
      setState(() {});
      
      // Mulai proses pengiriman frame berkala (ditingkatkan menjadi 10 frame per detik)
      _timer = Timer.periodic(const Duration(milliseconds: 100), (timer) {
        _captureAndSendFrame();
      });
    } catch (e) {
      debugPrint("Error initializing camera: $e");
    }
  }

  Future<void> _captureAndSendFrame() async {
    if (_isProcessing || _controller == null || !_controller!.value.isInitialized) return;
    
    try {
      _isProcessing = true;
      
      // Ambil foto
      final XFile file = await _controller!.takePicture();
      final bytes = await File(file.path).readAsBytes();
      final base64Image = base64Encode(bytes);
      
      // Hapus file sementara
      File(file.path).delete().catchError((e) => debugPrint("Gagal hapus file: $e"));

      // Kirim ke API Flask beserta data GPS terakhir yang didapat dari latar belakang
      final response = await http.post(
        Uri.parse(apiUrl),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'image': base64Image,
          'latitude': _currentLat,
          'longitude': _currentLng,
        }),
      ).timeout(const Duration(seconds: 2));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (mounted) {
          setState(() {
            _status = data['status'] ?? "TIDAK ADA WAJAH";
            _severity = data['severity'] ?? "safe";
            _ear = data['ear'] ?? 0.0;
          });
          _handleAudioAlarm(_severity);
        }
      } else {
        if (mounted) setState(() => _status = "SERVER ERROR: ${response.statusCode}");
      }
    } catch (e) {
      debugPrint("Gagal mengirim frame: $e");
      if (mounted) setState(() => _status = "KONEKSI GAGAL/TERPUTUS");
    } finally {
      _isProcessing = false;
    }
  }

  void _handleAudioAlarm(String severity) async {
    if (severity == 'critical' || severity == 'danger') {
      if (_audioMengantuk.state == PlayerState.playing) {
        await _audioMengantuk.stop();
      }
      if (_audioSirine.state != PlayerState.playing) {
        await _audioSirine.play(AssetSource('audio/sirine.m4a'));
      }
    } else if (severity == 'warning') {
      if (_audioSirine.state == PlayerState.playing) {
        await _audioSirine.stop();
      }
      if (_audioMengantuk.state != PlayerState.playing) {
        await _audioMengantuk.play(AssetSource('audio/NOTIF_MENGANTUK.mp3'));
      }
    } else {
      // Aman atau tidak ada wajah
      if (_audioSirine.state == PlayerState.playing) await _audioSirine.stop();
      if (_audioMengantuk.state == PlayerState.playing) await _audioMengantuk.stop();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _gpsTimer?.cancel();
    _controller?.dispose();
    _audioMengantuk.dispose();
    _audioSirine.dispose();
    super.dispose();
  }

  Color _getStatusColor() {
    switch (_severity) {
      case 'critical':
      case 'danger':
        return Colors.red;
      case 'warning':
        return Colors.orange;
      case 'safe':
        return Colors.green;
      default:
        return Colors.grey;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_controller == null || !_controller!.value.isInitialized) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Supir - DriveSafe'),
        centerTitle: true,
      ),
      body: Column(
        children: [
          Expanded(
            flex: 2,
            child: Container(
              width: double.infinity,
              color: Colors.black,
              child: CameraPreview(_controller!),
            ),
          ),
          Expanded(
            flex: 1,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Theme.of(context).cardColor,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    _severity == 'safe' ? Icons.check_circle : Icons.warning,
                    color: _getStatusColor(),
                    size: 60,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _status,
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color: _getStatusColor(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'EAR: ${_ear.toStringAsFixed(4)}',
                    style: const TextStyle(fontSize: 18),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
