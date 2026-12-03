import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

typedef JsonMap = Map<String, dynamic>;

const String kFirebaseUrl =
    'https://kapi-uyari-sistemi-default-rtdb.europe-west1.firebasedatabase.app';

const int kAlarmThresholdSeconds = 10;
const int kOfflineThresholdSeconds = 60;

void main() {
  runApp(const KapiUyariApp());
}

class KapiUyariApp extends StatelessWidget {
  const KapiUyariApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Kapı Uyarı Sistemi',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1E40AF)),
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFFF5F7FA),
      ),
      home: const HomeScreen(),
    );
  }
}

// --- DAHİLİ ALARM SESİ YÖNETİCİSİ ---

class AlarmAudioManager {
  static final AudioPlayer _alarmPlayer = AudioPlayer();
  static final AudioPlayer _previewPlayer = AudioPlayer();
  static final Map<String, Uint8List> _wavCache = {};

  static bool _isLooping = false;
  static String? _activeTone;

  static Uint8List _getWav(String tone) {
    return _wavCache.putIfAbsent(tone, () => _generateToneWav(tone));
  }

  static Future<void> startLoop(String tone) async {
    if (_isLooping && _activeTone == tone) return;
    _isLooping = true;
    _activeTone = tone;
    try {
      await _alarmPlayer.stop();
      await _alarmPlayer.setReleaseMode(ReleaseMode.loop);
      await _alarmPlayer.play(BytesSource(_getWav(tone)));
    } catch (_) {
      _isLooping = false;
      _activeTone = null;
    }
  }

  static Future<void> stopLoop() async {
    if (!_isLooping) return;
    _isLooping = false;
    _activeTone = null;
    try {
      await _alarmPlayer.stop();
    } catch (_) {}
  }

  static Future<void> playPreview(String tone) async {
    try {
      await _previewPlayer.stop();
      await _previewPlayer.setReleaseMode(ReleaseMode.stop);
      await _previewPlayer.play(BytesSource(_getWav(tone)));
    } catch (_) {}
  }

  static Uint8List _generateToneWav(String tone) {
    const int sampleRate = 22050;
    final double durationSec = tone == 'siren'
        ? 1.0
        : tone == 'soft'
            ? 1.4
            : 1.2;

    final int numSamples = (sampleRate * durationSec).toInt();
    final int dataSize = numSamples * 2;
    final ByteData data = ByteData(44 + dataSize);

    // RIFF/WAVE başlığı
    data.setUint8(0, 0x52); // R
    data.setUint8(1, 0x49); // I
    data.setUint8(2, 0x46); // F
    data.setUint8(3, 0x46); // F
    data.setUint32(4, 36 + dataSize, Endian.little);
    data.setUint8(8, 0x57); // W
    data.setUint8(9, 0x41); // A
    data.setUint8(10, 0x56); // V
    data.setUint8(11, 0x45); // E
    data.setUint8(12, 0x66); // f
    data.setUint8(13, 0x6D); // m
    data.setUint8(14, 0x74); // t
    data.setUint8(15, 0x20); // ' '
    data.setUint32(16, 16, Endian.little);
    data.setUint16(20, 1, Endian.little); // PCM
    data.setUint16(22, 1, Endian.little); // Mono
    data.setUint32(24, sampleRate, Endian.little);
    data.setUint32(28, sampleRate * 2, Endian.little);
    data.setUint16(32, 2, Endian.little);
    data.setUint16(34, 16, Endian.little);
    data.setUint8(36, 0x64); // d
    data.setUint8(37, 0x61); // a
    data.setUint8(38, 0x74); // t
    data.setUint8(39, 0x61); // a
    data.setUint32(40, dataSize, Endian.little);

    for (int i = 0; i < numSamples; i++) {
      final double t = i / sampleRate;
      double amp = 0.0;

      if (tone == 'siren') {
        if (t < 0.35) {
          amp = math.sin(2 * math.pi * 780 * t) * _edgeFade(t, 0.0, 0.35);
        } else if (t < 0.70) {
          amp = math.sin(2 * math.pi * 1080 * t) * _edgeFade(t, 0.35, 0.70);
        }
      } else if (tone == 'soft') {
        if (t < 0.35) {
          amp = math.sin(2 * math.pi * 523.25 * t) * math.exp(-5.0 * t);
        } else if (t < 0.90) {
          final double dt = t - 0.35;
          amp = math.sin(2 * math.pi * 659.25 * dt) * math.exp(-4.5 * dt);
        }
      } else {
        // classic: iki kısa bip
        if (t < 0.18) {
          amp = math.sin(2 * math.pi * 880 * t) * _edgeFade(t, 0.0, 0.18);
        } else if (t >= 0.28 && t < 0.46) {
          amp = math.sin(2 * math.pi * 880 * t) * _edgeFade(t, 0.28, 0.46);
        }
      }

      final int sample = (amp * 22000).round().clamp(-32767, 32767);
      data.setInt16(44 + i * 2, sample, Endian.little);
    }

    return data.buffer.asUint8List();
  }

  static double _edgeFade(double t, double start, double end) {
    const double fade = 0.012;
    if (t - start < fade) return (t - start) / fade;
    if (end - t < fade) return (end - t) / fade;
    return 1.0;
  }
}

// --- VERİ MODELLERİ ---

class SensorItem {
  final String id;
  final String name;
  final String icon;
  final String alarmTone;
  final bool isOpen;
  final int openedAt;
  final int lastSeen;
  final bool alarmEnabled;
  final int snoozeUntil;

  SensorItem({
    required this.id,
    required this.name,
    required this.icon,
    required this.alarmTone,
    required this.isOpen,
    required this.openedAt,
    required this.lastSeen,
    required this.alarmEnabled,
    required this.snoozeUntil,
  });

  factory SensorItem.fromMap(String id, JsonMap map) {
    return SensorItem(
      id: id,
      name: (map['name'] ?? id).toString(),
      icon: (map['icon'] ?? 'door').toString(),
      alarmTone: (map['alarmTone'] ?? 'classic').toString(),
      isOpen: map['isOpen'] == true,
      openedAt: (map['openedAt'] is num) ? (map['openedAt'] as num).toInt() : 0,
      lastSeen: (map['lastSeen'] is num) ? (map['lastSeen'] as num).toInt() : 0,
      alarmEnabled: map['alarmEnabled'] != false,
      snoozeUntil:
          (map['snoozeUntil'] is num) ? (map['snoozeUntil'] as num).toInt() : 0,
    );
  }

  bool isOffline(int nowSec) =>
      lastSeen == 0 || (nowSec - lastSeen) > kOfflineThresholdSeconds;

  bool isSnoozed(int nowSec) => snoozeUntil > nowSec;

  int openDuration(int nowSec) {
    if (!isOpen || openedAt == 0) return 0;
    final diff = nowSec - openedAt;
    return diff < 0 ? 0 : diff;
  }

  bool isAlarmActive(int nowSec, bool globalAlarmEnabled) {
    if (!globalAlarmEnabled || !alarmEnabled || isOffline(nowSec)) return false;
    if (isSnoozed(nowSec)) return false;
    return isOpen && openDuration(nowSec) >= kAlarmThresholdSeconds;
  }
}

class LogItem {
  final String id;
  final String sensorId;
  final String sensorName;
  final int openedAt;
  final int closedAt;

  LogItem({
    required this.id,
    required this.sensorId,
    required this.sensorName,
    required this.openedAt,
    required this.closedAt,
  });
}

// --- FIREBASE SERVİSİ ---

class FirebaseService {
  static String get _baseUrl => kFirebaseUrl.endsWith('/')
      ? kFirebaseUrl.substring(0, kFirebaseUrl.length - 1)
      : kFirebaseUrl;

  static bool get isConfigured => kFirebaseUrl.startsWith('https://');

  static Future<JsonMap?> fetchAll() async {
    final res = await http.get(Uri.parse('$_baseUrl/.json'));
    if (res.statusCode == 200 && res.body != 'null') {
      final decoded = jsonDecode(res.body);
      if (decoded is JsonMap) return decoded;
    }
    return null;
  }

  static Future<void> upsertSensor(String id, JsonMap fields) async {
    await http.patch(
      Uri.parse('$_baseUrl/sensors/$id.json'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(fields),
    );
  }

  static Future<void> deleteSensor(String id) async {
    await http.delete(Uri.parse('$_baseUrl/sensors/$id.json'));
    await http.delete(Uri.parse('$_baseUrl/logs/$id.json'));
  }
}

// --- YARDIMCI FONKSİYONLAR ---

IconData getSensorIcon(String type) {
  switch (type) {
    case 'window':
      return Icons.window_rounded;
    case 'cabinet':
      return Icons.kitchen_rounded;
    default:
      return Icons.door_front_door_rounded;
  }
}

String getSensorTypeLabel(String type) {
  switch (type) {
    case 'window':
      return 'Pencere';
    case 'cabinet':
      return 'Dolap';
    default:
      return 'Kapı';
  }
}

String getToneLabel(String tone) {
  switch (tone) {
    case 'siren':
      return 'Acil Siren';
    case 'soft':
      return 'Yumuşak Uyarı';
    default:
      return 'Klasik Bip';
  }
}

String formatDuration(int seconds) {
  if (seconds < 60) return '$seconds sn';
  final mins = seconds ~/ 60;
  final secs = seconds % 60;
  return '$mins dk $secs sn';
}

String formatClock(int unixSec) {
  if (unixSec == 0) return '--:--';
  final dt = DateTime.fromMillisecondsSinceEpoch(unixSec * 1000);
  final hh = dt.hour.toString().padLeft(2, '0');
  final mm = dt.minute.toString().padLeft(2, '0');
  final dd = dt.day.toString().padLeft(2, '0');
  final mo = dt.month.toString().padLeft(2, '0');
  return '$dd.$mo $hh:$mm';
}

// --- ANA EKRAN ---

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _selectedTab = 0;
  bool _globalAlarmEnabled = true;
  bool _isLoading = true;
  String? _errorMessage;

  List<SensorItem> _sensors = [];
  List<LogItem> _logs = [];
  String? _selectedLogFilter;

  Timer? _syncTimer;
  Timer? _clockTimer;
  int _nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  @override
  void initState() {
    super.initState();
    _fetchData();
    _syncTimer =
        Timer.periodic(const Duration(seconds: 2), (_) => _fetchData());
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        _nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      });
      _syncAlarmAudio();
    });
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _clockTimer?.cancel();
    AlarmAudioManager.stopLoop();
    super.dispose();
  }

  void _syncAlarmAudio() {
    final activeAlarms = _sensors
        .where((s) => s.isAlarmActive(_nowSec, _globalAlarmEnabled))
        .toList();

    if (activeAlarms.isNotEmpty) {
      AlarmAudioManager.startLoop(activeAlarms.first.alarmTone);
    } else {
      AlarmAudioManager.stopLoop();
    }
  }

  Future<void> _fetchData() async {
    if (!FirebaseService.isConfigured) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage =
            'lib/main.dart içindeki kFirebaseUrl alanına Firebase adresini yapıştır.';
      });
      return;
    }

    try {
      final data = await FirebaseService.fetchAll();
      final List<SensorItem> loadedSensors = [];
      final Map<String, String> nameMap = {};

      if (data != null && data['sensors'] is JsonMap) {
        final sensorsMap = data['sensors'] as JsonMap;
        sensorsMap.forEach((key, value) {
          if (value is JsonMap) {
            final item = SensorItem.fromMap(key, value);
            loadedSensors.add(item);
            nameMap[key] = item.name;
          }
        });
      }

      final List<LogItem> loadedLogs = [];
      if (data != null && data['logs'] is JsonMap) {
        final logsBySensor = data['logs'] as JsonMap;
        logsBySensor.forEach((sensorId, entries) {
          if (entries is JsonMap) {
            entries.forEach((logId, logData) {
              if (logData is JsonMap) {
                loadedLogs.add(LogItem(
                  id: logId,
                  sensorId: sensorId,
                  sensorName: nameMap[sensorId] ?? sensorId,
                  openedAt: (logData['openedAt'] is num)
                      ? (logData['openedAt'] as num).toInt()
                      : 0,
                  closedAt: (logData['closedAt'] is num)
                      ? (logData['closedAt'] as num).toInt()
                      : 0,
                ));
              }
            });
          }
        });
      }

      loadedLogs.sort((a, b) => b.openedAt.compareTo(a.openedAt));

      if (!mounted) return;
      setState(() {
        _sensors = loadedSensors;
        _logs = loadedLogs;
        _isLoading = false;
        _errorMessage = null;
      });
      _syncAlarmAudio();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Firebase bağlantı hatası: $e';
      });
    }
  }

  Future<void> _snoozeSensor(SensorItem sensor, int minutes) async {
    final until = _nowSec + (minutes * 60);
    await FirebaseService.upsertSensor(sensor.id, {'snoozeUntil': until});
    await _fetchData();
  }

  Future<void> _silenceAllActiveAlarms(List<SensorItem> activeAlarms) async {
    await AlarmAudioManager.stopLoop();
    final until = _nowSec + (15 * 60);
    for (final sensor in activeAlarms) {
      await FirebaseService.upsertSensor(sensor.id, {'snoozeUntil': until});
    }
    await _fetchData();
  }

  Future<void> _toggleSensorAlarm(SensorItem sensor, bool enabled) async {
    await FirebaseService.upsertSensor(sensor.id, {'alarmEnabled': enabled});
    await _fetchData();
  }

  void _openAddSensorSheet() {
    final idController =
        TextEditingController(text: 'sensor_${_sensors.length + 1}');
    final nameController = TextEditingController();
    String selectedIcon = 'door';

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            return Padding(
              padding: EdgeInsets.only(
                left: 20,
                right: 20,
                top: 20,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 24,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Yeni Sensör Ekle',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: idController,
                    decoration: const InputDecoration(
                      labelText: 'Cihaz Kodu (ESP8266 ID)',
                      hintText: 'Örn: sensor_1',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: nameController,
                    decoration: const InputDecoration(
                      labelText: 'Sensör Adı',
                      hintText: 'Örn: Mutfak Dolabı, Balkon Kapısı',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Sensör Tipi',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: ['door', 'window', 'cabinet'].map((type) {
                      final isSelected = selectedIcon == type;
                      return Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: ChoiceChip(
                            label: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(getSensorIcon(type), size: 18),
                                const SizedBox(width: 4),
                                Text(getSensorTypeLabel(type)),
                              ],
                            ),
                            selected: isSelected,
                            onSelected: (_) {
                              setSheetState(() => selectedIcon = type);
                            },
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () async {
                        final id = idController.text.trim();
                        final name = nameController.text.trim();
                        if (id.isEmpty || name.isEmpty) return;

                        await FirebaseService.upsertSensor(id, {
                          'name': name,
                          'icon': selectedIcon,
                          'alarmTone': 'classic',
                          'isOpen': false,
                          'openedAt': 0,
                          'lastSeen': 0,
                          'alarmEnabled': true,
                          'snoozeUntil': 0,
                        });
                        if (!ctx.mounted) return;
                        Navigator.pop(ctx);
                        _fetchData();
                      },
                      child: const Text('Kaydet'),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeAlarms = _sensors
        .where((s) => s.isAlarmActive(_nowSec, _globalAlarmEnabled))
        .toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(_selectedTab == 0 ? 'Sensörler' : 'Geçmiş Kayıtlar'),
        actions: [
          Row(
            children: [
              Icon(
                _globalAlarmEnabled
                    ? Icons.notifications_active_rounded
                    : Icons.notifications_off_rounded,
                size: 20,
                color: _globalAlarmEnabled ? Colors.indigo : Colors.grey,
              ),
              Switch(
                value: _globalAlarmEnabled,
                onChanged: (val) {
                  setState(() => _globalAlarmEnabled = val);
                  _syncAlarmAudio();
                },
              ),
            ],
          ),
        ],
      ),
      body: _errorMessage != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Card(
                  color: Colors.amber.withAlpha(40),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      _errorMessage!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 15),
                    ),
                  ),
                ),
              ),
            )
          : _isLoading
              ? const Center(child: CircularProgressIndicator())
              : _selectedTab == 0
                  ? _buildSensorsTab(activeAlarms)
                  : _buildLogsTab(),
      floatingActionButton: _selectedTab == 0 && FirebaseService.isConfigured
          ? FloatingActionButton.extended(
              onPressed: _openAddSensorSheet,
              icon: const Icon(Icons.add),
              label: const Text('Sensör Ekle'),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedTab,
        onDestinationSelected: (i) => setState(() => _selectedTab = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.sensors_outlined),
            selectedIcon: Icon(Icons.sensors),
            label: 'Sensörler',
          ),
          NavigationDestination(
            icon: Icon(Icons.history_outlined),
            selectedIcon: Icon(Icons.history),
            label: 'Geçmiş',
          ),
        ],
      ),
    );
  }

  Widget _buildSensorsTab(List<SensorItem> activeAlarms) {
    if (_sensors.isEmpty) {
      return const Center(
        child: Text(
          'Henüz tanımlı sensör yok.\nSağ alttan ilk sensörünü ekleyebilirsin.',
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.black54, fontSize: 15),
        ),
      );
    }

    return Column(
      children: [
        if (activeAlarms.isNotEmpty)
          Container(
            width: double.infinity,
            color: Colors.red.shade700,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                const Icon(Icons.volume_up_rounded, color: Colors.white),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'ALARM: ${activeAlarms.map((e) => e.name).join(", ")} açık kaldı!',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.red.shade800,
                    backgroundColor: Colors.white,
                  ),
                  onPressed: () => _silenceAllActiveAlarms(activeAlarms),
                  child: const Text('Sustur'),
                ),
              ],
            ),
          ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 88),
            itemCount: _sensors.length,
            itemBuilder: (context, index) {
              return _buildSensorCard(_sensors[index]);
            },
          ),
        ),
      ],
    );
  }

  Widget _buildSensorCard(SensorItem sensor) {
    final offline = sensor.isOffline(_nowSec);
    final snoozed = sensor.isSnoozed(_nowSec);
    final alarm = sensor.isAlarmActive(_nowSec, _globalAlarmEnabled);
    final openSec = sensor.openDuration(_nowSec);

    Color accentColor;
    Color bgColor;
    String statusText;

    if (offline) {
      accentColor = Colors.grey.shade600;
      bgColor = Colors.grey.shade200;
      statusText = 'Bağlantı koptu';
    } else if (alarm) {
      accentColor = Colors.red.shade700;
      bgColor = Colors.red.shade50;
      statusText = 'ALARM • ${formatDuration(openSec)} süredir açık';
    } else if (snoozed) {
      final remMin = ((sensor.snoozeUntil - _nowSec) / 60).ceil();
      accentColor = Colors.orange.shade800;
      bgColor = Colors.orange.shade50;
      statusText = sensor.isOpen
          ? 'Açık (${formatDuration(openSec)}) • $remMin dk ertelendi'
          : 'Kapalı • $remMin dk ertelendi';
    } else if (sensor.isOpen) {
      accentColor = Colors.orange.shade700;
      bgColor = Colors.orange.shade50;
      statusText = '${formatDuration(openSec)} süredir açık';
    } else {
      accentColor = Colors.green.shade700;
      bgColor = Colors.white;
      statusText = 'Kapalı • Bağlı';
    }

    return Card(
      color: bgColor,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: accentColor.withAlpha(110), width: 1.5),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => SensorDetailScreen(
                sensor: sensor,
                onUpdated: _fetchData,
              ),
            ),
          );
          _fetchData();
        },
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Row(
                children: [
                  CircleAvatar(
                    backgroundColor: accentColor.withAlpha(35),
                    child: Icon(getSensorIcon(sensor.icon), color: accentColor),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          sensor.name,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          '${sensor.id} • ${getToneLabel(sensor.alarmTone)}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.black45,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    value: sensor.alarmEnabled,
                    onChanged: (val) => _toggleSensorAlarm(sensor, val),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      statusText,
                      style: TextStyle(
                        color: accentColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (sensor.isOpen && !offline && !snoozed)
                    TextButton.icon(
                      onPressed: () => _snoozeSensor(sensor, 15),
                      icon: const Icon(Icons.snooze, size: 18),
                      label: const Text('15 dk Ertele'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLogsTab() {
    final filteredLogs = _selectedLogFilter == null
        ? _logs
        : _logs.where((l) => l.sensorId == _selectedLogFilter).toList();

    return Column(
      children: [
        if (_sensors.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Row(
              children: [
                FilterChip(
                  label: const Text('Tümü'),
                  selected: _selectedLogFilter == null,
                  onSelected: (_) => setState(() => _selectedLogFilter = null),
                ),
                const SizedBox(width: 8),
                ..._sensors.map(
                  (s) => Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilterChip(
                      label: Text(s.name),
                      selected: _selectedLogFilter == s.id,
                      onSelected: (_) =>
                          setState(() => _selectedLogFilter = s.id),
                    ),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: filteredLogs.isEmpty
              ? const Center(
                  child: Text(
                    'Henüz açılma/kapanma kaydı yok.',
                    style: TextStyle(color: Colors.black54),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: filteredLogs.length,
                  separatorBuilder: (context, index) =>
                      const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final log = filteredLogs[index];
                    final duration = log.closedAt > log.openedAt
                        ? formatDuration(log.closedAt - log.openedAt)
                        : '-';
                    return ListTile(
                      leading: const Icon(Icons.history_rounded),
                      title: Text(
                        log.sensorName,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        'Açıldı: ${formatClock(log.openedAt)}  •  Kapandı: ${formatClock(log.closedAt)}',
                      ),
                      trailing: Text(
                        duration,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

// --- SENSÖR DETAY EKRANI ---

class SensorDetailScreen extends StatefulWidget {
  final SensorItem sensor;
  final VoidCallback onUpdated;

  const SensorDetailScreen({
    super.key,
    required this.sensor,
    required this.onUpdated,
  });

  @override
  State<SensorDetailScreen> createState() => _SensorDetailScreenState();
}

class _SensorDetailScreenState extends State<SensorDetailScreen> {
  late TextEditingController _nameController;
  late String _selectedIcon;
  late String _selectedTone;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.sensor.name);
    _selectedIcon = widget.sensor.icon;
    _selectedTone = widget.sensor.alarmTone;
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _saveChanges() async {
    await FirebaseService.upsertSensor(widget.sensor.id, {
      'name': _nameController.text.trim(),
      'icon': _selectedIcon,
      'alarmTone': _selectedTone,
    });
    widget.onUpdated();
    if (!mounted) return;
    Navigator.pop(context);
  }

  Future<void> _setSnooze(int minutes) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final until = minutes == 0 ? 0 : now + (minutes * 60);
    await FirebaseService.upsertSensor(
      widget.sensor.id,
      {'snoozeUntil': until},
    );
    widget.onUpdated();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          minutes == 0 ? 'Erteleme iptal edildi' : '$minutes dakika ertelendi',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.sensor.name),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete_outline, color: Colors.red),
            onPressed: () async {
              await FirebaseService.deleteSensor(widget.sensor.id);
              widget.onUpdated();
              if (!context.mounted) return;
              Navigator.pop(context);
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _nameController,
            decoration: const InputDecoration(
              labelText: 'Sensör Adı',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            'Sensör İkonu',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Row(
            children: ['door', 'window', 'cabinet'].map((type) {
              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: ChoiceChip(
                    label: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(getSensorIcon(type), size: 18),
                        const SizedBox(width: 4),
                        Text(getSensorTypeLabel(type)),
                      ],
                    ),
                    selected: _selectedIcon == type,
                    onSelected: (_) => setState(() => _selectedIcon = type),
                  ),
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 20),
          const Text(
            'Alarm Sesi',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          ...['classic', 'siren', 'soft'].map((tone) {
            final isSelected = _selectedTone == tone;
            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                  color: isSelected
                      ? Theme.of(context).colorScheme.primary
                      : Colors.black12,
                  width: isSelected ? 1.5 : 1,
                ),
              ),
              child: ListTile(
                leading: Icon(
                  isSelected
                      ? Icons.radio_button_checked
                      : Icons.radio_button_off,
                  color: isSelected
                      ? Theme.of(context).colorScheme.primary
                      : Colors.grey,
                ),
                title: Text(getToneLabel(tone)),
                trailing: IconButton(
                  icon: const Icon(Icons.volume_up_rounded),
                  tooltip: 'Sesi Dinle',
                  onPressed: () => AlarmAudioManager.playPreview(tone),
                ),
                onTap: () {
                  setState(() => _selectedTone = tone);
                  AlarmAudioManager.playPreview(tone);
                },
              ),
            );
          }),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _saveChanges,
            child: const Text('Değişiklikleri Kaydet'),
          ),
          const Divider(height: 36),
          const Text(
            'Erteleme (Snooze)',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton(
                onPressed: () => _setSnooze(5),
                child: const Text('5 dk'),
              ),
              OutlinedButton(
                onPressed: () => _setSnooze(15),
                child: const Text('15 dk'),
              ),
              OutlinedButton(
                onPressed: () => _setSnooze(30),
                child: const Text('30 dk'),
              ),
              TextButton(
                onPressed: () => _setSnooze(0),
                child: const Text('İptal Et'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}