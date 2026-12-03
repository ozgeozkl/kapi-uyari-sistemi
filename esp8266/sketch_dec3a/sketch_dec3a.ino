#include <ESP8266WiFi.h>
#include <WiFiManager.h>
#include <ESP8266HTTPClient.h>
#include <WiFiClientSecure.h>
#include <time.h>

// --- UYGULAMA & FIREBASE AYARLARI ---
const char* FIREBASE_URL  = "https://kapi-uyari-sistemi-default-rtdb.europe-west1.firebasedatabase.app";
const char* SENSOR_ID     = "sensor_1";      // Uygulamadaki Cihaz Kodu ile ayni olmali

// --- SENIN MEVCUT PINLERIN ---
#define SENSOR_PIN D1
#define BUZZER_PIN D2
#define LED_R D5
#define LED_G D6
#define LED_B D7

// Test için kısa süreler (Asıl kullanımda 30000 ve 60000 yapabilirsin)
const unsigned long ILK_UYARI_SURESI  = 5000;   // 5 saniye sonra Mavi LED
const unsigned long ALARM_SURESI      = 10000;  // 10 saniye sonra Kırmızı LED + buzzer
const unsigned long BIP_ARALIGI       = 500;    // Buzzer 0.5 sn açık, 0.5 sn kapalı
const unsigned long HEARTBEAT_ARALIGI = 20000;  // 20 sn'de bir uygulamaya bagli sinyali

unsigned long acilmaZamani = 0;
unsigned long sonBipZamani = 0;
unsigned long sonHeartbeatZamani = 0;
unsigned long acilmaEpoch = 0;

bool kapiAcikMi = false;
bool uyariVerildi = false;
bool alarmBasladi = false;
bool buzzerDurumu = false;

void ledAyarla(bool r, bool g, bool b) {
  digitalWrite(LED_R, r ? HIGH : LOW);
  digitalWrite(LED_G, g ? HIGH : LOW);
  digitalWrite(LED_B, b ? HIGH : LOW);
}

unsigned long epochAl() {
  time_t now = time(nullptr);
  if (now < 1700000000) return 0;
  return (unsigned long)now;
}

void firebaseGonder(const String& method, const String& path, const String& payload) {
  if (WiFi.status() != WL_CONNECTED) return;

  WiFiClientSecure client;
  client.setInsecure();
  client.setTimeout(3000);

  HTTPClient http;
  http.setTimeout(3000);
  String url = String(FIREBASE_URL) + path;

  if (http.begin(client, url)) {
    http.addHeader("Content-Type", "application/json");
    int httpCode = (method == "PATCH") ? http.PATCH(payload) : http.POST(payload);
    Serial.print("Firebase ");
    Serial.print(method);
    Serial.print(" -> HTTP ");
    Serial.println(httpCode);
    http.end();
  }
}

void firebaseDurumGonder() {
  unsigned long simdiEpoch = epochAl();
  if (simdiEpoch == 0) return;

  if (kapiAcikMi && acilmaEpoch == 0) {
    unsigned long gecenSn = (millis() - acilmaZamani) / 1000;
    acilmaEpoch = (simdiEpoch > gecenSn) ? (simdiEpoch - gecenSn) : simdiEpoch;
  }

  String json = "{\"isOpen\":";
  json += kapiAcikMi ? "true" : "false";
  json += ",\"openedAt\":";
  json += kapiAcikMi ? String(acilmaEpoch) : "0";
  json += ",\"lastSeen\":";
  json += String(simdiEpoch);
  json += "}";

  firebaseGonder("PATCH", "/sensors/" + String(SENSOR_ID) + ".json", json);
}

void firebaseLogGonder(unsigned long baslangicEpoch, unsigned long bitisEpoch) {
  if (baslangicEpoch == 0 || bitisEpoch == 0 || bitisEpoch < baslangicEpoch) return;

  String json = "{\"openedAt\":";
  json += String(baslangicEpoch);
  json += ",\"closedAt\":";
  json += String(bitisEpoch);
  json += "}";

  firebaseGonder("POST", "/logs/" + String(SENSOR_ID) + ".json", json);
}

void setup() {
  Serial.begin(115200);
  pinMode(SENSOR_PIN, INPUT_PULLUP);
  pinMode(BUZZER_PIN, OUTPUT);
  pinMode(LED_R, OUTPUT);
  pinMode(LED_G, OUTPUT);
  pinMode(LED_B, OUTPUT);

  digitalWrite(BUZZER_PIN, LOW);
  ledAyarla(false, false, true); // Kurulum / baglanti beklenirken Mavi LED yanar

  WiFiManager wm;
  wm.setConnectTimeout(15);       // Kayitli agi en fazla 15 sn arar
  wm.setConfigPortalTimeout(120); // 2 dk kurulum yapilmazsa yerel moda gecer

  // Kayitli ag yoksa "KapiUyari_Kurulum" adinda Wi-Fi acar
  bool baglandi = wm.autoConnect("KapiUyari_Kurulum");

  ledAyarla(false, false, false);

  if (baglandi) {
    Serial.print("Wi-Fi baglandi! IP: ");
    Serial.println(WiFi.localIP());
    configTime(0, 0, "pool.ntp.org", "time.nist.gov");

    unsigned long ntpBaslangic = millis();
    while (epochAl() == 0 && millis() - ntpBaslangic < 5000) {
      delay(200);
    }
    firebaseDurumGonder();
  } else {
    Serial.println("Wi-Fi kurulmadi, yerel modda devam ediliyor.");
  }

  sonHeartbeatZamani = millis();
}

void loop() {
  int durum = digitalRead(SENSOR_PIN);
  unsigned long simdi = millis();

  if (durum == HIGH) { // Kapı AÇIK (Mıknatıs uzak)
    if (!kapiAcikMi) {
      kapiAcikMi = true;
      acilmaZamani = simdi;
      acilmaEpoch = epochAl();
      uyariVerildi = false;
      alarmBasladi = false;
      Serial.println("Kapi acildi, sayac basladi...");
      firebaseDurumGonder();
      sonHeartbeatZamani = simdi;
    }

    unsigned long gecenSure = simdi - acilmaZamani;

    if (gecenSure >= ALARM_SURESI) {
      if (!alarmBasladi) {
        alarmBasladi = true;
        Serial.println("ALARM: Kirmizi LED + Buzzer aktif!");
      }
      ledAyarla(true, false, false); // Kırmızı LED
      if (simdi - sonBipZamani >= BIP_ARALIGI) {
        sonBipZamani = simdi;
        buzzerDurumu = !buzzerDurumu;
        digitalWrite(BUZZER_PIN, buzzerDurumu ? HIGH : LOW);
      }
    } else if (gecenSure >= ILK_UYARI_SURESI) {
      if (!uyariVerildi) {
        uyariVerildi = true;
        Serial.println("UYARI: Mavi LED aktif.");
      }
      ledAyarla(false, false, true); // Sadece Mavi LED (D7)
      digitalWrite(BUZZER_PIN, LOW);
    } else {
      ledAyarla(false, false, false);
      digitalWrite(BUZZER_PIN, LOW);
    }
  } else { // Kapı KAPALI (Mıknatıs bitişik)
    if (kapiAcikMi) {
      Serial.println("Kapi kapandi, sistem sifirlandi.");
      unsigned long kapanmaEpoch = epochAl();
      unsigned long eskiAcilmaEpoch = acilmaEpoch;

      kapiAcikMi = false;
      uyariVerildi = false;
      alarmBasladi = false;
      buzzerDurumu = false;
      acilmaEpoch = 0;
      ledAyarla(false, false, false);
      digitalWrite(BUZZER_PIN, LOW);

      firebaseDurumGonder();
      firebaseLogGonder(eskiAcilmaEpoch, kapanmaEpoch);
      sonHeartbeatZamani = simdi;
    } else {
      kapiAcikMi = false;
      uyariVerildi = false;
      alarmBasladi = false;
      buzzerDurumu = false;
      ledAyarla(false, false, false);
      digitalWrite(BUZZER_PIN, LOW);
    }
  }

  // Her 20 saniyede bir uygulamanin "Bagli" gormesi icin lastSeen guncelle
  if (simdi - sonHeartbeatZamani >= HEARTBEAT_ARALIGI) {
    sonHeartbeatZamani = simdi;
    firebaseDurumGonder();
  }
}